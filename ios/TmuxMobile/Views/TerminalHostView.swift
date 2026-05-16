import SwiftUI
import SwiftTerm
import UIKit

/// SwiftUI host for `SwiftTerm.TerminalView`, attached to a `TerminalSession`.
///
/// On first layout, the coordinator kicks off the SSH PTY at the measured
/// size. Subsequent layout changes (rotation, keyboard show/hide, Split View)
/// forward as SIGWINCH-equivalent resize messages over SSH.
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
    /// Called when a scrollback swipe fires, so the parent can surface a HUD
    /// for visual diagnosis (gesture firing? wheel events emitted?). The
    /// payload is a short human-readable string like "wheel up x3".
    var onSwipeEvent: ((String) -> Void)? = nil

    func makeUIView(context: Context) -> TerminalView {
        let view = TerminalView()
        view.terminalDelegate = context.coordinator
        view.backgroundColor = .black
        view.layer.backgroundColor = UIColor.black.cgColor
        // Brighter default text. SwiftTerm's stock foreground is a dim
        // off-white; pure white is more legible against the black bg.
        view.nativeForegroundColor = .white
        view.nativeBackgroundColor = .black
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
        // Defensively disable the built-in pan recognizer too. Belt and
        // suspenders: even with isScrollEnabled=false there have been
        // historical iOS versions where the recognizer still recognizes.
        view.panGestureRecognizer.isEnabled = false
        // Slightly larger default font than SwiftTerm's tiny default —
        // legible on iPad without being absurd on iPhone.
        view.font = UIFont(name: "Menlo-Regular", size: 13)
            ?? UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)

        // No inputAccessoryView — the special keys (Esc/Tab/arrows/⌃C…)
        // live in InputBar so they're available whether the user is typing
        // into the text field or directly into the terminal. Giving
        // TerminalView its own accessory caused the keyboard frame to
        // differ from the TextField's, which made SwiftUI's keyboard-
        // avoidance jitter on first-responder swaps.
        //
        // SwiftTerm's setupAccessoryView() installs its own default
        // `TerminalAccessory` during init — explicitly clear it so we
        // get a plain keyboard.
        view.inputAccessoryView = nil

        context.coordinator.session = session
        context.coordinator.terminalView = view
        context.coordinator.onSwipeEvent = onSwipeEvent
        context.coordinator.installScrollbackGesture(on: view)

        // Diagnostic: dump every gesture recognizer the view ends up with.
        // Lets us see in Console.app whether our pan is on the list and
        // whether SwiftTerm sneaked in anything unexpected.
        DispatchQueue.main.async {
            let names = (view.gestureRecognizers ?? []).map { gr -> String in
                "\(type(of: gr))(enabled=\(gr.isEnabled))"
            }
            NSLog("[scrollback] gestures on TerminalView: \(names.joined(separator: ", "))")
        }

        session.onBytes = { [weak view] data in
            guard let view else { return }
            let bytes = [UInt8](data)
            view.feed(byteArray: bytes[...])
        }

        // No first-responder for TerminalView — the InputBar's TextView
        // owns first responder so the user can tap to position the caret
        // even when the soft keyboard is hidden. All keyboard input
        // routes through InputBar; special keys (Esc/Ctrl/...) and the
        // scrollback gesture write to the PTY directly.
        return view
    }

    func updateUIView(_ uiView: TerminalView, context: Context) {
        // Nothing to do per layout pass — SwiftTerm manages its own
        // display, and InputBar owns first responder.
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    @MainActor
    final class Coordinator: NSObject, TerminalViewDelegate, UIGestureRecognizerDelegate {
        weak var session: TerminalSession?
        weak var terminalView: TerminalView?
        var onSwipeEvent: ((String) -> Void)?
        private var didStartSession = false

        /// How many points of finger travel equal one scroll line.
        /// 20pt feels close to one row of monospaced text on iPad / iPhone.
        private let scrollStep: CGFloat = 20

        /// Only respond to pans whose start is within this many points of
        /// the right edge. Keeps the middle of the terminal free for
        /// taps / selection / arc switcher (which lives on the left edge).
        private let rightEdgeWidth: CGFloat = 80

        /// Cumulative vertical translation already converted to scroll
        /// events during the current pan. Reset on .began / .ended.
        private var emittedScroll: CGFloat = 0

        /// Whether this gesture session has already sent the "enter
        /// copy-mode" sequence (S-PageUp). Used to scroll line-by-line
        /// with `k` / `j` thereafter instead of repeatedly half-paging.
        private var didEnterScrollback = false

        func installScrollbackGesture(on view: TerminalView) {
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handleScrollbackPan(_:)))
            pan.delegate = self
            pan.maximumNumberOfTouches = 1
            // Don't cancel SwiftTerm's own touch handling (tap / long-press
            // for selection). Just observe pan motion alongside.
            pan.cancelsTouchesInView = false
            view.addGestureRecognizer(pan)
        }

        @objc private func handleScrollbackPan(_ gesture: UIPanGestureRecognizer) {
            guard let session = session, let view = terminalView else { return }
            switch gesture.state {
            case .began:
                emittedScroll = 0
                didEnterScrollback = false
                onSwipeEvent?("pan began")
            case .changed:
                let y = gesture.translation(in: view).y
                let delta = y - emittedScroll
                guard abs(delta) >= scrollStep else { return }
                let ticks = Int(delta / scrollStep)
                if ticks > 0 {
                    // Finger moved down → reveal older content.
                    var remaining = ticks
                    if !didEnterScrollback {
                        session.sendEnterScrollback()  // enter + half page
                        didEnterScrollback = true
                        remaining -= 1
                    }
                    for _ in 0..<max(0, remaining) {
                        session.sendScrollLineUp()
                    }
                    onSwipeEvent?("↑ scroll up x\(ticks)")
                } else if ticks < 0 {
                    // Finger moved up → newer content. Only meaningful
                    // once we're in copy-mode; otherwise `j` would type
                    // into the shell.
                    if didEnterScrollback {
                        for _ in 0..<(-ticks) {
                            session.sendScrollLineDown()
                        }
                        onSwipeEvent?("↓ scroll down x\(-ticks)")
                    } else {
                        onSwipeEvent?("(not in copy-mode)")
                    }
                }
                emittedScroll += CGFloat(ticks) * scrollStep
            case .ended, .cancelled, .failed:
                emittedScroll = 0
                didEnterScrollback = false
            default:
                break
            }
        }

        // UIGestureRecognizerDelegate: only engage when the pan begins
        // near the right edge of the terminal view. Touches in the middle
        // pass through to the terminal (taps / selection).
        nonisolated func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            MainActor.assumeIsolated {
                guard let view = terminalView else { return false }
                let loc = gestureRecognizer.location(in: view)
                return loc.x >= view.bounds.width - rightEdgeWidth
            }
        }

        // Let our pan coexist with SwiftTerm's selection / long-press
        // gestures (if any). UIScrollView's built-in pan is already
        // disabled at view setup time.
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
