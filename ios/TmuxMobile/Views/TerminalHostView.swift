import SwiftUI
import SwiftTerm
import UIKit

struct TerminalMouseClick: Equatable {
    let col: Int
    let row: Int

    init?(point: CGPoint, bounds: CGRect, cols: Int, rows: Int) {
        guard cols > 0, rows > 0, bounds.width > 0, bounds.height > 0 else { return nil }

        let x = min(max(point.x - bounds.minX, 0), bounds.width.nextDown)
        let y = min(max(point.y - bounds.minY, 0), bounds.height.nextDown)
        let cellWidth = bounds.width / CGFloat(cols)
        let cellHeight = bounds.height / CGFloat(rows)

        col = min(cols, max(1, Int(x / cellWidth) + 1))
        row = min(rows, max(1, Int(y / cellHeight) + 1))
    }

    var pressBytes: [UInt8] {
        Array("\u{1B}[<0;\(col);\(row)M".utf8)
    }

    var releaseBytes: [UInt8] {
        Array("\u{1B}[<0;\(col);\(row)m".utf8)
    }
}

enum TerminalHostViewSizing {
    static func resolvedSize(
        proposedWidth: CGFloat?,
        proposedHeight: CGFloat?,
        fallback: CGSize
    ) -> CGSize {
        CGSize(
            width: validDimension(proposedWidth) ?? validDimension(fallback.width) ?? 1,
            height: validDimension(proposedHeight) ?? validDimension(fallback.height) ?? 1
        )
    }

    private static func validDimension(_ value: CGFloat?) -> CGFloat? {
        guard let value, value.isFinite, value > 0 else { return nil }
        return value
    }
}

enum TerminalHostViewUpdatePolicy {
    static let forcesLayoutDuringSwiftUIUpdate = false
}

enum TerminalViewportKeyboardPolicy {
    static func terminalSize(
        proposed: CGSize,
        stableSize: CGSize,
        keyboardVisible: Bool
    ) -> CGSize {
        guard keyboardVisible, isValid(stableSize) else { return proposed }
        return stableSize
    }

    static func shouldRecordStableSize(proposed: CGSize, keyboardVisible: Bool) -> Bool {
        !keyboardVisible && isValid(proposed)
    }

    private static func isValid(_ size: CGSize) -> Bool {
        size.width.isFinite && size.height.isFinite && size.width > 0 && size.height > 0
    }
}

enum TerminalHostResizePolicy {
    static func shouldIgnoreSizeChange(
        newCols: Int,
        newRows: Int,
        lastCols: Int,
        lastRows: Int,
        keyboardVisible: Bool
    ) -> Bool {
        guard lastCols > 0, lastRows > 0 else { return false }
        if keyboardVisible { return true }
        guard newCols == lastCols, newRows != lastRows else { return false }

        // Keyboard frame notifications can lag SwiftTerm's layout callback.
        // A same-column row shrink after a stable grid is an input-method
        // compression, not a tmux PTY resize.
        return newRows < lastRows
    }
}

enum TerminalHostKeyboardTransitionPolicy {
    static func shouldRecheckLayout(
        previousProtectsGeometry: Bool,
        currentProtectsGeometry: Bool
    ) -> Bool {
        previousProtectsGeometry && !currentProtectsGeometry
    }
}

enum TerminalProtectedLayoutPolicy {
    static func shouldRunSwiftTermLayout(
        protectsGeometry: Bool,
        hasReportedStableGrid: Bool
    ) -> Bool {
        !(protectsGeometry && hasReportedStableGrid)
    }
}

enum TerminalHostReplayPolicy {
    static func shouldReplay(hasSubscriber: Bool, newCols: Int, lastCols: Int) -> Bool {
        !hasSubscriber || newCols != lastCols
    }
}

/// SwiftUI host for `SwiftTerm.TerminalView`.
/// Single tap → mouse click (SGR sequence). Swipe → scroll buffer (native UIScrollView).
struct TerminalHostView: UIViewRepresentable {
    @Environment(AppState.self) private var appState
    let session: TerminalSession
    let isActive: Bool
    let keyboardVisible: Bool

    init(session: TerminalSession, isActive: Bool, keyboardVisible: Bool = false) {
        self.session = session
        self.isActive = isActive
        self.keyboardVisible = keyboardVisible
    }

    func makeUIView(context: Context) -> TerminalView {
        context.coordinator.appState = appState
        context.coordinator.keyboardVisible = keyboardVisible
        let view = NoKeyboardTerminalView(frame: .zero)
        view.protectsGeometry = keyboardVisible
        view.backgroundColor = .black
        view.layer.backgroundColor = UIColor.black.cgColor
        view.nativeForegroundColor = .white
        view.nativeBackgroundColor = .black
        view.allowMouseReporting = false
        view.isScrollEnabled = true
        view.changeScrollback(10_000)
        let fontSize = CGFloat(appState.config.terminalFontSize)
        view.font = UIFont(name: "Menlo-Regular", size: fontSize)
            ?? UIFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        view.inputAccessoryView = nil
        view.contentInsetAdjustmentBehavior = .never
        view.delaysContentTouches = false
        view.interactions.removeAll()

        // Tap → mouse click
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        tap.numberOfTapsRequired = 1
        tap.cancelsTouchesInView = false
        tap.delaysTouchesBegan = false
        tap.delaysTouchesEnded = false
        view.addGestureRecognizer(tap)

        context.coordinator.session = session
        context.coordinator.terminalView = view
        view.terminalDelegate = context.coordinator
        session.terminalViewRef = view

        return view
    }

    func updateUIView(_ uiView: TerminalView, context: Context) {
        context.coordinator.appState = appState
        context.coordinator.session = session
        let previousKeyboardVisible = context.coordinator.keyboardVisible
        context.coordinator.keyboardVisible = keyboardVisible
        if let view = uiView as? NoKeyboardTerminalView {
            view.protectsGeometry = keyboardVisible
            if TerminalHostKeyboardTransitionPolicy.shouldRecheckLayout(
                previousProtectsGeometry: previousKeyboardVisible,
                currentProtectsGeometry: keyboardVisible
            ) {
                view.resetReportedLayoutGrid()
                view.setNeedsLayout()
                view.layoutIfNeeded()
            }
        }
        if TerminalHostViewUpdatePolicy.forcesLayoutDuringSwiftUIUpdate {
            uiView.setNeedsLayout()
            uiView.layoutIfNeeded()
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: TerminalView, context: Context) -> CGSize? {
        TerminalHostViewSizing.resolvedSize(
            proposedWidth: proposal.width,
            proposedHeight: proposal.height,
            fallback: uiView.bounds.size
        )
    }

    static func dismantleUIView(_ uiView: TerminalView, coordinator: Coordinator) {
        if let id = coordinator.subscriberID {
            coordinator.session?.unsubscribeBytes(id)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    final class Coordinator: NSObject, TerminalViewDelegate {
        weak var session: TerminalSession?
        weak var terminalView: TerminalView?
        weak var appState: AppState?
        var subscriberID: UUID?
        var lastCols: Int = 0
        var lastRows: Int = 0
        var keyboardVisible: Bool = false

        nonisolated func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self.handleSizeChanged(newCols: newCols, newRows: newRows)
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.handleSizeChanged(newCols: newCols, newRows: newRows)
                }
            }
        }

        private func handleSizeChanged(newCols: Int, newRows: Int) {
            guard let session, let view = terminalView else { return }
            guard newCols > 0, newRows > 0 else { return }
            guard newCols != lastCols || newRows != lastRows else { return }
            guard !TerminalHostResizePolicy.shouldIgnoreSizeChange(
                newCols: newCols,
                newRows: newRows,
                lastCols: lastCols,
                lastRows: lastRows,
                keyboardVisible: keyboardVisible
            ) else { return }

            if session.isReady { session.resize(cols: newCols, rows: newRows) }
            else { session.start(cols: newCols, rows: newRows) }

            if TerminalHostReplayPolicy.shouldReplay(
                hasSubscriber: subscriberID != nil,
                newCols: newCols,
                lastCols: lastCols
            ) {
                if let oldId = subscriberID { session.unsubscribeBytes(oldId); subscriberID = nil }
                view.feed(byteArray: [UInt8(0x1b), UInt8(0x63)][...])
                let id = session.subscribeBytes { [weak view] data in
                    guard let view else { return }
                    view.feed(byteArray: [UInt8](data)[...])
                }
                subscriberID = id
            }
            lastCols = newCols; lastRows = newRows
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let view = terminalView, lastCols > 0, lastRows > 0 else { return }
            guard let click = TerminalMouseClick(
                point: gesture.location(in: view),
                bounds: view.bounds,
                cols: lastCols,
                rows: lastRows
            ) else { return }

            Task { @MainActor [weak self] in
                guard let self, let appState = self.appState else { return }
                await appState.sendBytesToTarget(click.pressBytes)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                guard let self, let appState = self.appState else { return }
                Task { @MainActor in await appState.sendBytesToTarget(click.releaseBytes) }
            }
        }

        nonisolated func send(source: TerminalView, data: ArraySlice<UInt8>) {}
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

final class NoKeyboardTerminalView: TerminalView {
    private var lastReportedLayoutGrid: (cols: Int, rows: Int)?
    var protectsGeometry: Bool = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        removeSwiftTermSelectionGestures()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        removeSwiftTermSelectionGestures()
    }

    override var canBecomeFirstResponder: Bool { false }

    override func layoutSubviews() {
        guard TerminalProtectedLayoutPolicy.shouldRunSwiftTermLayout(
            protectsGeometry: protectsGeometry,
            hasReportedStableGrid: lastReportedLayoutGrid != nil
        ) else { return }

        super.layoutSubviews()
        notifyDelegateOfCurrentGridIfNeeded()
    }

    private func removeSwiftTermSelectionGestures() {
        for recognizer in gestureRecognizers ?? [] {
            if recognizer is UITapGestureRecognizer || recognizer is UILongPressGestureRecognizer {
                removeGestureRecognizer(recognizer)
            }
        }
    }

    func resetReportedLayoutGrid() {
        lastReportedLayoutGrid = nil
    }

    private func notifyDelegateOfCurrentGridIfNeeded() {
        guard bounds.width.isFinite, bounds.width > 0,
              bounds.height.isFinite, bounds.height > 0 else { return }
        let terminal = getTerminal()
        guard let cellSize = cellSizeInPixels(source: terminal),
              cellSize.width > 0,
              cellSize.height > 0 else { return }

        let scale = window?.contentScaleFactor ?? UIScreen.main.scale
        let cols = Int((bounds.width * scale) / CGFloat(cellSize.width))
        let rows = Int((bounds.height * scale) / CGFloat(cellSize.height))
        guard cols > 0, rows > 0 else { return }
        guard lastReportedLayoutGrid?.cols != cols || lastReportedLayoutGrid?.rows != rows else { return }

        lastReportedLayoutGrid = (cols, rows)
        terminalDelegate?.sizeChanged(source: self, newCols: cols, newRows: rows)
    }
}
