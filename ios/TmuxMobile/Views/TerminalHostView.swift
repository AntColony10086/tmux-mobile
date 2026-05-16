import SwiftUI
import SwiftTerm
import UIKit

/// SwiftUI host for `SwiftTerm.TerminalView`, attached to a `TerminalSession`.
///
/// On first layout, the coordinator kicks off the SSH PTY at the measured
/// size. Subsequent layout changes (rotation, keyboard show/hide, Split View)
/// forward as SIGWINCH-equivalent resize messages over SSH.
///
/// Constructs its own `TerminalAccessoryBar` as `inputAccessoryView` so the
/// soft keyboard gets `Esc / Tab / Ctrl / arrows / ⌃C ⌃D ⌃Z` for free.
///
/// Installs a UIPanGestureRecognizer directly on the SwiftTerm view that
/// translates vertical drags into tmux wheel events. A SwiftUI
/// `simultaneousGesture` doesn't work here because `TerminalView` is a
/// `UIScrollView` subclass and its internal pan gesture takes priority over
/// any SwiftUI gesture attached to a wrapping view. Putting the recognizer
/// on the view itself, with a delegate that allows simultaneous recognition,
/// lets us coexist with whatever SwiftTerm has installed.
///
/// `isActive` reflects whether this terminal is the foreground one. When it
/// flips, the view becomes / resigns first responder so keyboard input goes
/// to the right warm session — the others stay alive in the ZStack with
/// opacity 0 but should not capture key events.
struct TerminalHostView: UIViewRepresentable {
    let session: TerminalSession
    let isActive: Bool

    func makeUIView(context: Context) -> TerminalView {
        let view = TerminalView()
        view.terminalDelegate = context.coordinator
        view.backgroundColor = .black
        view.layer.backgroundColor = UIColor.black.cgColor
        // We synthesize tmux wheel events ourselves from a UIPan gesture
        // (see installScrollbackGesture below). Letting SwiftTerm forward
        // iOS taps as mouse button presses would interfere with tmux's
        // pane focus/selection.
        view.allowMouseReporting = false
        // SwiftTerm.TerminalView is a UIScrollView subclass. Its built-in
        // panGestureRecognizer captures vertical touch tracking before our
        // custom recognizer can act on it (even with simultaneous delegate),
        // because the scroll view actively processes the touches to update
        // contentOffset. Disabling scrolling kills that internal pan and
        // doesn't affect SwiftTerm's display — scrollback lives in the
        // terminal buffer, not in the scroll view's contentOffset.
        view.isScrollEnabled = false
        // Slightly larger default font than SwiftTerm's tiny default —
        // legible on iPad without being absurd on iPhone.
        view.font = UIFont(name: "Menlo-Regular", size: 13)
            ?? UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)

        let bar = TerminalAccessoryBar()
        bar.terminalView = view
        view.inputAccessoryView = bar

        context.coordinator.session = session
        context.coordinator.terminalView = view
        context.coordinator.installScrollbackGesture(on: view)

        session.onBytes = { [weak view] data in
            guard let view else { return }
            let bytes = [UInt8](data)
            view.feed(byteArray: bytes[...])
        }

        if isActive {
            // Defer to the next runloop so view is in the hierarchy before
            // we try to become first responder.
            DispatchQueue.main.async {
                _ = view.becomeFirstResponder()
            }
        }
        return view
    }

    func updateUIView(_ uiView: TerminalView, context: Context) {
        if isActive {
            if !uiView.isFirstResponder {
                DispatchQueue.main.async {
                    _ = uiView.becomeFirstResponder()
                }
            }
        } else {
            if uiView.isFirstResponder {
                uiView.resignFirstResponder()
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    @MainActor
    final class Coordinator: NSObject, TerminalViewDelegate, UIGestureRecognizerDelegate {
        weak var session: TerminalSession?
        weak var terminalView: TerminalView?
        private var didStartSession = false

        /// How many points of finger travel equal one tmux wheel tick. The
        /// user's tmux config throttles wheel events to 1 page per 350ms
        /// anyway, so a larger step here keeps us comfortably under that.
        private let scrollStep: CGFloat = 40

        /// Cumulative vertical translation already converted to wheel events
        /// during the current pan. Reset on .began / .ended.
        private var emittedScroll: CGFloat = 0

        func installScrollbackGesture(on view: TerminalView) {
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handleScrollbackPan(_:)))
            pan.delegate = self
            pan.maximumNumberOfTouches = 1
            view.addGestureRecognizer(pan)
        }

        @objc private func handleScrollbackPan(_ gesture: UIPanGestureRecognizer) {
            guard let session = session, let view = terminalView else { return }
            switch gesture.state {
            case .began:
                emittedScroll = 0
                NSLog("[scrollback] pan began")
            case .changed:
                let y = gesture.translation(in: view).y
                let delta = y - emittedScroll
                guard abs(delta) >= scrollStep else { return }
                let ticks = Int(delta / scrollStep)
                if ticks > 0 {
                    // Finger moved down → reveal older content (wheel up).
                    for _ in 0..<ticks { session.sendWheelUp() }
                    NSLog("[scrollback] wheel up x\(ticks) (ready=\(session.isReady))")
                } else if ticks < 0 {
                    for _ in 0..<(-ticks) { session.sendWheelDown() }
                    NSLog("[scrollback] wheel down x\(-ticks) (ready=\(session.isReady))")
                }
                emittedScroll += CGFloat(ticks) * scrollStep
            case .ended, .cancelled, .failed:
                NSLog("[scrollback] pan ended state=\(gesture.state.rawValue)")
                emittedScroll = 0
            default:
                break
            }
        }

        // UIGestureRecognizerDelegate: let our pan coexist with the
        // UIScrollView's built-in pan and any selection / long-press gestures
        // SwiftTerm installs. Without this the scroll view swallows touches.
        nonisolated func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            return true
        }

        nonisolated func send(source: TerminalView, data: ArraySlice<UInt8>) {
            // UIKit delegate callbacks land on the main thread; safely hop
            // back onto MainActor isolation so we can touch TerminalSession.
            MainActor.assumeIsolated {
                self.session?.write(data)
            }
        }

        nonisolated func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
            MainActor.assumeIsolated {
                guard let session = self.session else { return }
                // Gate: don't open a PTY at a garbage size. SwiftTerm reports
                // (0, 0) on its first layout pass before the font has been
                // measured; opening a PTY then makes tmux paint into a tiny
                // grid and the rest of the screen stays black.
                guard newCols > 0, newRows > 0 else { return }
                if !self.didStartSession {
                    self.didStartSession = true
                    session.start(cols: newCols, rows: newRows)
                } else {
                    session.resize(cols: newCols, rows: newRows)
                }
            }
        }

        // Stubs — defaults are fine for v1.
        func setTerminalTitle(source: TerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        func scrolled(source: TerminalView, position: Double) {}
        func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
        func bell(source: TerminalView) {}
        func clipboardCopy(source: TerminalView, content: Data) {}
        func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
        func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    }
}
