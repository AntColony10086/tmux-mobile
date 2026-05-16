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
struct TerminalHostView: UIViewRepresentable {
    let session: TerminalSession

    func makeUIView(context: Context) -> TerminalView {
        let view = TerminalView()
        view.terminalDelegate = context.coordinator
        view.backgroundColor = .black
        view.layer.backgroundColor = UIColor.black.cgColor
        // We synthesize tmux wheel events ourselves from a SwiftUI swipe
        // (see TerminalScreen). Letting SwiftTerm forward iOS taps as mouse
        // button presses would interfere with tmux's pane focus/selection.
        view.allowMouseReporting = false
        // Slightly larger default font than SwiftTerm's tiny default —
        // legible on iPad without being absurd on iPhone.
        view.font = UIFont(name: "Menlo-Regular", size: 13)
            ?? UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)

        let bar = TerminalAccessoryBar()
        bar.terminalView = view
        view.inputAccessoryView = bar

        context.coordinator.session = session
        context.coordinator.terminalView = view

        session.onBytes = { [weak view] data in
            guard let view else { return }
            let bytes = [UInt8](data)
            view.feed(byteArray: bytes[...])
        }

        // Become first responder on the next runloop so the soft keyboard is
        // available immediately when the user enters terminal mode.
        DispatchQueue.main.async {
            _ = view.becomeFirstResponder()
        }
        return view
    }

    func updateUIView(_ uiView: TerminalView, context: Context) {
        // SwiftTerm manages its UI from the underlying terminal model; nothing
        // to do here beyond what makeUIView already wired.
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
