import SwiftUI
import SwiftTerm
import UIKit

/// SwiftTerm subclass that refuses to become first responder. Taps on the
/// terminal area otherwise hand focus to SwiftTerm (which conforms to
/// UIKeyInput) and the system summons the soft keyboard — the InputBar's
/// own text view, where the user actually types, loses focus and the
/// keyboard appears unexpectedly. Blocking responder transitions here
/// keeps focus pinned on InputBar at all times.
private final class NoFocusTerminalView: TerminalView {
    override var canBecomeFirstResponder: Bool { false }
    override func becomeFirstResponder() -> Bool { false }
}

/// SwiftUI host for `SwiftTerm.TerminalView`, attached to a `TerminalSession`.
///
/// On first layout, the coordinator kicks off the SSH PTY at the measured
/// size. Subsequent layout changes (rotation, keyboard show/hide, Split View)
/// forward as SIGWINCH-equivalent resize messages over SSH.
///
/// Scrollback gesture handling lives in ScrollbackWheelOverlay at the
/// TerminalScreen level. TerminalHostView only handles the SwiftTerm
/// view lifecycle and PTY plumbing.
struct TerminalHostView: UIViewRepresentable {
    let session: TerminalSession
    let isActive: Bool

    func makeUIView(context: Context) -> TerminalView {
        let view = NoFocusTerminalView()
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
        // SwiftTerm.TerminalView is a UIScrollView subclass. Disable its
        // built-in scrolling so the wheel overlay above can handle the
        // right-edge swipe without conflicting with the inner pan
        // recognizer. SwiftTerm doesn't use contentOffset for scrollback
        // (that lives in the terminal buffer), so this is a no-op for
        // display.
        view.isScrollEnabled = false
        view.panGestureRecognizer.isEnabled = false
        view.font = UIFont(name: "Menlo-Regular", size: 13)
            ?? UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)

        // SwiftTerm's setupAccessoryView() installs its own default
        // `TerminalAccessory` during init — explicitly clear it so we
        // get a plain keyboard. All special keys live in InputBar.
        view.inputAccessoryView = nil

        context.coordinator.session = session
        context.coordinator.terminalView = view

        session.onBytes = { [weak view] data in
            guard let view else { return }
            let bytes = [UInt8](data)
            view.feed(byteArray: bytes[...])
        }

        // No first-responder for TerminalView — the InputBar's TextView
        // owns first responder so the user can tap to position the caret
        // even when the soft keyboard is hidden.
        return view
    }

    func updateUIView(_ uiView: TerminalView, context: Context) {
        // Nothing per layout pass — SwiftTerm manages its own display.
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    @MainActor
    final class Coordinator: NSObject, TerminalViewDelegate {
        weak var session: TerminalSession?
        weak var terminalView: TerminalView?
        private var didStartSession = false

        nonisolated func send(source: TerminalView, data: ArraySlice<UInt8>) {
            MainActor.assumeIsolated {
                self.session?.write(data)
            }
        }

        nonisolated func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
            MainActor.assumeIsolated {
                guard let session = self.session else { return }
                // SwiftTerm reports (0, 0) on its first layout pass before
                // the font has been measured; opening a PTY then makes tmux
                // paint into a tiny grid and the rest of the screen stays
                // black.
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
