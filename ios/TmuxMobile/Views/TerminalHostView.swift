import SwiftUI
import SwiftTerm
import UIKit

struct TerminalCellCoordinate: Equatable {
    let col: Int
    let row: Int
}

enum TerminalTapMapper {
    static func cellCoordinate(
        point: CGPoint,
        bounds: CGRect,
        cols: Int,
        rows: Int
    ) -> TerminalCellCoordinate? {
        guard cols > 0, rows > 0, bounds.width > 0, bounds.height > 0 else {
            return nil
        }
        guard point.x >= bounds.minX,
              point.y >= bounds.minY,
              point.x < bounds.maxX,
              point.y < bounds.maxY
        else {
            return nil
        }

        let localX = point.x - bounds.minX
        let localY = point.y - bounds.minY
        let col = min(cols - 1, max(0, Int((localX / bounds.width) * CGFloat(cols))))
        let row = min(rows - 1, max(0, Int((localY / bounds.height) * CGFloat(rows))))
        return TerminalCellCoordinate(col: col, row: row)
    }
}

final class TerminalDelegateSendGate: @unchecked Sendable {
    private let lock = NSLock()
    private var suppressed = false
    private var targetKey: WarmKey?
    private var isPopupTarget = false

    func setSuppressed(_ value: Bool) {
        lock.withLock {
            suppressed = value
        }
    }

    func isSuppressed() -> Bool {
        lock.withLock { suppressed }
    }

    func setSendTarget(key: WarmKey?, isPopup: Bool) {
        lock.withLock {
            targetKey = key
            isPopupTarget = isPopup
        }
    }

    func sendTarget() -> (key: WarmKey?, isPopup: Bool) {
        lock.withLock { (targetKey, isPopupTarget) }
    }
}

/// SwiftUI host for `SwiftTerm.TerminalView`, attached to a `TerminalSession`.
///
/// On first layout, the coordinator kicks off the SSH PTY at the measured
/// size. Subsequent layout changes (rotation, keyboard show/hide, Split View)
/// forward as SIGWINCH-equivalent resize messages over SSH.
///
/// TerminalHostView handles the SwiftTerm view lifecycle, PTY plumbing,
/// pane tap focus, and direct vertical scroll gestures.
struct TerminalHostView: UIViewRepresentable {
    @Environment(AppState.self) private var appState
    let session: TerminalSession
    let isActive: Bool
    let sendTargetKey: WarmKey?
    let isPopupSendTarget: Bool

    func makeUIView(context: Context) -> TerminalView {
        context.coordinator.appState = appState
        context.coordinator.configureSendTarget(
            key: sendTargetKey,
            isPopup: isPopupSendTarget
        )
        let view = TogglableFocusTerminalView()
        view.terminalDelegate = context.coordinator
        view.backgroundColor = .black
        view.layer.backgroundColor = UIColor.black.cgColor
        // Brighter default text. SwiftTerm's stock foreground is a dim
        // off-white; pure white is more legible against the black bg.
        view.nativeForegroundColor = .white
        view.nativeBackgroundColor = .black
        // Keep iOS taps from being forwarded as mouse-button events to
        // tmux (which would compete with our own scrollback wheel input).
        view.allowMouseReporting = false
        // SwiftTerm.TerminalView is a UIScrollView subclass. Enable scroll
        // so we can drive contentOffset programmatically. SwiftTerm's own
        // pan stays off; a custom pan below routes tmux scrolls through
        // server-side copy-mode and direct shells through local scrollback.
        view.isScrollEnabled = true
        view.panGestureRecognizer.isEnabled = false
        view.changeScrollback(10_000)
        view.font = UIFont(name: "Menlo-Regular", size: 13)
            ?? UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)

        // SwiftTerm's setupAccessoryView() installs its own default
        // `TerminalAccessory` during init — explicitly clear it so we
        // get a plain keyboard. All special keys live in InputBar.
        view.inputAccessoryView = nil
        // Match the mirror's setting: don't let UIScrollView shift content
        // by the safe area. The capsule chrome + InputBar already account
        // for safe areas at the SwiftUI level.
        view.contentInsetAdjustmentBehavior = .never

        context.coordinator.session = session
        context.coordinator.terminalView = view

        let tapRecognizer = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleTerminalTap(_:))
        )
        tapRecognizer.cancelsTouchesInView = false
        tapRecognizer.delaysTouchesBegan = false
        tapRecognizer.delaysTouchesEnded = false
        tapRecognizer.delegate = context.coordinator
        view.addGestureRecognizer(tapRecognizer)
        context.coordinator.tapRecognizer = tapRecognizer

        let directScrollPanRecognizer = UIPanGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleDirectScrollPan(_:))
        )
        directScrollPanRecognizer.cancelsTouchesInView = false
        directScrollPanRecognizer.delegate = context.coordinator
        view.addGestureRecognizer(directScrollPanRecognizer)
        context.coordinator.directScrollPanRecognizer = directScrollPanRecognizer

        // IMPORTANT: do NOT subscribe to the byte stream here.
        //
        // subscribeBytes triggers an immediate replay of `previewText`.
        // If we subscribe before SwiftTerm has been laid out at the
        // final on-screen size, all those bytes get parsed into the
        // current (zero / intermediate) terminal geometry and the
        // resulting cell layout STAYS at that wrong width even after
        // SwiftTerm resizes — appearing as content stuck in a narrow
        // strip on the left of the screen on re-entry.
        //
        // Instead, the subscription is created in the `sizeChanged`
        // delegate once SwiftTerm has measured itself at the real
        // bounds. See Coordinator.sizeChanged.

        // Bridge the session's focus-request callbacks to UIKit. The
        // TogglableFocusTerminalView refuses canBecomeFirstResponder
        // by default so taps on the terminal don't summon the soft
        // keyboard — only the InputBar's keyboard-toggle button does.
        // requestFocus arms the flag then asks for first-responder;
        // requestUnfocus resigns and disarms.
        session.requestFocus = { [weak view] in
            guard let view else { return }
            view.canFocus = true
            _ = view.becomeFirstResponder()
        }
        session.requestUnfocus = { [weak view] in
            guard let view else { return }
            _ = view.resignFirstResponder()
            view.canFocus = false
        }
        session.terminalViewRef = view

        return view
    }

    func updateUIView(_ uiView: TerminalView, context: Context) {
        context.coordinator.appState = appState
        context.coordinator.session = session
        context.coordinator.configureSendTarget(
            key: sendTargetKey,
            isPopup: isPopupSendTarget
        )
        // Nothing else per layout pass — SwiftTerm manages its own display.
    }

    static func dismantleUIView(_ uiView: TerminalView, coordinator: Coordinator) {
        if let id = coordinator.subscriberID {
            coordinator.session?.unsubscribeBytes(id)
        }
        if let tapRecognizer = coordinator.tapRecognizer {
            uiView.removeGestureRecognizer(tapRecognizer)
        }
        if let directScrollPanRecognizer = coordinator.directScrollPanRecognizer {
            uiView.removeGestureRecognizer(directScrollPanRecognizer)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    @MainActor
    final class Coordinator: NSObject, TerminalViewDelegate, UIGestureRecognizerDelegate {
        weak var session: TerminalSession?
        weak var terminalView: TerminalView?
        weak var appState: AppState?
        weak var tapRecognizer: UITapGestureRecognizer?
        weak var directScrollPanRecognizer: UIPanGestureRecognizer?
        var subscriberID: UUID?
        var lastCols: Int = 0
        var lastRows: Int = 0
        private let sendGate = TerminalDelegateSendGate()
        private var directScrollEngaged = false
        private var directScrollLastLocation: CGPoint?
        private var directScrollLastTime: Date?

        func configureSendTarget(key: WarmKey?, isPopup: Bool) {
            sendGate.setSendTarget(key: key, isPopup: isPopup)
        }

        /// True only during a synchronous replay of historical bytes
        /// into the freshly-created SwiftTerm view (now triggered by
        /// `loadHistoryRequest`). SwiftTerm's parser sometimes emits
        /// responses (DA/DSR/etc) to control sequences it encounters
        /// in the byte stream; those responses come back via the
        /// `send(source:data:)` delegate. If we forwarded them to the
        /// PTY during replay, the user's shell would see them as typed
        /// input — exactly the "string of garbage characters typed at
        /// the prompt" bug.
        private var suppressSends: Bool = false {
            didSet {
                sendGate.setSuppressed(suppressSends)
            }
        }

        @objc func handleTerminalTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended,
                  let session,
                  let view = terminalView,
                  let cell = TerminalTapMapper.cellCoordinate(
                    point: recognizer.location(in: view),
                    bounds: view.bounds,
                    cols: lastCols,
                    rows: lastRows
                  )
            else {
                return
            }

            Task { @MainActor in
                await session.selectTmuxPane(atCol: cell.col, row: cell.row)
            }
        }

        @objc func handleDirectScrollPan(_ recognizer: UIPanGestureRecognizer) {
            guard let session, let view = terminalView else {
                resetDirectScrollPan()
                return
            }

            switch recognizer.state {
            case .began:
                resetDirectScrollPan()
            case .changed:
                let translation = recognizer.translation(in: view)
                if !directScrollEngaged {
                    guard TerminalDirectScrollPolicy.shouldEngage(
                        translation: CGSize(width: translation.x, height: translation.y)
                    ) else {
                        return
                    }
                    directScrollEngaged = true
                    directScrollLastLocation = recognizer.location(in: view)
                    directScrollLastTime = Date()
                    session.requestUnfocus()
                    if session.tmuxSessionId != nil {
                        Task { @MainActor [weak appState] in
                            guard let appState else { return }
                            await appState.refreshInScrollback()
                        }
                    }
                    return
                }

                let location = recognizer.location(in: view)
                let now = Date()
                if let previousLocation = directScrollLastLocation,
                   let previousTime = directScrollLastTime {
                    let dy = location.y - previousLocation.y
                    let dt = max(now.timeIntervalSince(previousTime), 0.001)
                    let velocity = dy / CGFloat(dt)
                    if session.tmuxSessionId != nil {
                        let lines = TerminalDirectScrollPolicy.tmuxLines(
                            forFingerDelta: dy,
                            velocity: velocity
                        )
                        Task { @MainActor [weak appState] in
                            guard let appState else { return }
                            _ = await appState.scrollCurrentTmuxTargetBy(lines: lines)
                        }
                    } else {
                        let lines = TerminalDirectScrollPolicy.lines(
                            forFingerDelta: dy,
                            velocity: velocity
                        )
                        scrollLocalTerminal(by: lines)
                    }
                }
                directScrollLastLocation = location
                directScrollLastTime = now
            case .ended, .cancelled, .failed:
                resetDirectScrollPan()
            default:
                break
            }
        }

        private func scrollLocalTerminal(by lines: CGFloat) {
            guard let scrollView = terminalView else { return }
            let lineHeight: CGFloat = 17
            var offset = scrollView.contentOffset
            offset.y += lines * lineHeight
            let maxOffsetY = max(0, scrollView.contentSize.height - scrollView.bounds.height)
            offset.y = max(0, min(offset.y, maxOffsetY))
            scrollView.setContentOffset(offset, animated: false)
        }

        private func resetDirectScrollPan() {
            directScrollEngaged = false
            directScrollLastLocation = nil
            directScrollLastTime = nil
        }

        nonisolated func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }

        nonisolated func send(source: TerminalView, data: ArraySlice<UInt8>) {
            let bytes = Array(data)
            let sendTarget = sendGate.sendTarget()
            // Check the replay-suppression gate synchronously at delegate
            // emission time. If we waited until the async MainActor task ran,
            // a replay-generated DA/DSR response could slip through after
            // `suppressSends` had already been reset to false.
            guard !sendGate.isSuppressed() else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.appState?.sendBytesToTarget(
                    bytes,
                    targetKey: sendTarget.key,
                    isPopupTarget: sendTarget.isPopup
                )
            }
        }

        nonisolated func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
            Task { @MainActor [weak self] in
                guard let self,
                      let session = self.session,
                      let view = self.terminalView
                else { return }
                // SwiftTerm reports (0, 0) on its first layout pass before
                // the font has been measured; opening a PTY then makes tmux
                // paint into a tiny grid and the rest of the screen stays
                // black.
                guard newCols > 0, newRows > 0 else { return }
                guard newCols != self.lastCols || newRows != self.lastRows else { return }

                // PTY side: start() on first call, resize() once running.
                // `start()` is guarded against double-invocation, so calling
                // it again on re-mount is harmless; we route via isReady to
                // make the intent explicit.
                if session.isReady {
                    session.resize(cols: newCols, rows: newRows)
                } else {
                    session.start(cols: newCols, rows: newRows)
                }

                // SwiftTerm side: every cols × rows change → drop the
                // subscription, RIS-reset (`\u{1b}c`) the local terminal
                // buffer, re-subscribe. That makes the `previewText`
                // replay re-lay everything at the new geometry instead
                // of leaving cells stuck at whatever cols was active
                // during the first (possibly intermediate) layout pass.
                //
                // `suppressSends` is armed across the synchronous replay
                // so any DA/DSR responses SwiftTerm emits parsing the
                // historical bytes are dropped (otherwise they'd be
                // written to PTY stdin and appear as typed garbage).
                if let oldId = self.subscriberID {
                    session.unsubscribeBytes(oldId)
                    self.subscriberID = nil
                }
                self.suppressSends = true
                view.feed(byteArray: [UInt8(0x1b), UInt8(0x63)][...])
                // Subscribe to bytes. subscribeBytes synchronously invokes
                // the closure with the historical `previewText` first —
                // that replay populates SwiftTerm's local scrollback (via
                // natural cursor overflow when lines walk past the
                // visible last row), giving the right-edge scroll wheel
                // somewhere to scroll. suppressSends drops any DA/DSR
                // responses SwiftTerm emits while parsing the replay so
                // they don't end up as typed garbage in PTY stdin.
                let id = session.subscribeBytes { [weak view] data in
                    guard let view else { return }
                    view.feed(byteArray: [UInt8](data)[...])
                }
                self.suppressSends = false
                self.subscriberID = id

                self.lastCols = newCols
                self.lastRows = newRows
            }
        }

        // Stubs — defaults are fine for v1.
        nonisolated func setTerminalTitle(source: TerminalView, title: String) {}
        nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        nonisolated func scrolled(source: TerminalView, position: Double) {}
        nonisolated func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
        nonisolated func bell(source: TerminalView) {}
        nonisolated func clipboardCopy(source: TerminalView, content: Data) {}
        nonisolated func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
        nonisolated func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    }
}

/// SwiftTerm subclass with on-demand first-responder. Default is
/// `canFocus = false` so casual taps on the terminal do NOT summon
/// the soft keyboard; only the InputBar keyboard toggle flips the
/// flag (via `session.requestFocus`) and then asks for first responder.
final class TogglableFocusTerminalView: TerminalView {
    var canFocus: Bool = false
    override var canBecomeFirstResponder: Bool { canFocus }
}
