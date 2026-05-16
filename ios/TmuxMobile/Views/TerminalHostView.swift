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
    /// Whether the soft keyboard should be open for this terminal. Decided
    /// by AppState's keyboard-state preservation across session switches.
    /// `true` = bring up the keyboard when this terminal becomes active;
    /// `false` = leave the keyboard alone (user can tap to bring it up).
    let keyboardShouldBeUp: Bool
    /// Called when a scrollback swipe fires, so the parent can surface a HUD
    /// for visual diagnosis (gesture firing? wheel events emitted?). The
    /// payload is a short human-readable string like "wheel up x3".
    var onSwipeEvent: ((String) -> Void)? = nil
    /// Called when this terminal is the active one so the InputBar can
    /// toggle Ctrl via a closure capturing the underlying TerminalView.
    var onActiveCtrlSetter: ((@escaping (Bool) -> Void) -> Void)? = nil
    /// Called when SwiftTerm auto-resets the Ctrl modifier (after the user
    /// types the next key), so AppState can mirror the disarmed state.
    var onCtrlAutoReset: (() -> Void)? = nil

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

        if isActive && keyboardShouldBeUp {
            // Defer to the next runloop so view is in the hierarchy before
            // we try to become first responder.
            DispatchQueue.main.async {
                _ = view.becomeFirstResponder()
            }
        }
        if isActive {
            installCtrlPlumbing(on: view, context: context)
        }
        return view
    }

    private func installCtrlPlumbing(on view: TerminalView, context: Context) {
        // Hand the InputBar a setter that flips the SwiftTerm view's
        // controlModifier from outside. Latest active terminal wins.
        onActiveCtrlSetter? { [weak view] armed in
            view?.controlModifier = armed
        }
        // Listen for SwiftTerm's auto-reset so AppState can mirror
        // disarm in the InputBar's highlight. Capture the closure by
        // value — TerminalHostView is a struct so we can't weak-self it.
        let resetHandler = onCtrlAutoReset
        context.coordinator.subscribeCtrlReset {
            resetHandler?()
        }
    }

    func updateUIView(_ uiView: TerminalView, context: Context) {
        // Drive first-responder ONLY on transitions, never every layout
        // pass. Otherwise tapping the text field triggers a keyboard
        // frame change → layout → updateUIView → terminal steals first
        // responder back → text field loses focus = "tap does nothing".
        let was = context.coordinator.wasActive
        if isActive && !was {
            // Just became active. Pop the keyboard only if it should be
            // up — preserving prior keyboard state across switches.
            if keyboardShouldBeUp {
                DispatchQueue.main.async {
                    _ = uiView.becomeFirstResponder()
                }
            }
            installCtrlPlumbing(on: uiView, context: context)
        } else if !isActive && was {
            uiView.resignFirstResponder()
        }
        context.coordinator.wasActive = isActive
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    @MainActor
    final class Coordinator: NSObject, TerminalViewDelegate, UIGestureRecognizerDelegate {
        weak var session: TerminalSession?
        weak var terminalView: TerminalView?
        var onSwipeEvent: ((String) -> Void)?
        /// Tracked across updateUIView calls so we only flip first-responder
        /// state on the actual `isActive` transition, not on every layout pass.
        /// Defaults to true so the initial render's makeUIView is the only
        /// first becomeFirstResponder.
        var wasActive: Bool = true
        private var didStartSession = false
        private var ctrlResetObserver: NSObjectProtocol?

        func subscribeCtrlReset(_ handler: @escaping () -> Void) {
            // Replace prior subscription so we only forward once per session.
            if let prior = ctrlResetObserver {
                NotificationCenter.default.removeObserver(prior)
            }
            ctrlResetObserver = NotificationCenter.default.addObserver(
                forName: .terminalViewControlModifierReset,
                object: nil,
                queue: .main
            ) { _ in
                handler()
            }
        }

        deinit {
            if let obs = ctrlResetObserver {
                NotificationCenter.default.removeObserver(obs)
            }
        }

        /// How many points of finger travel equal one tmux wheel tick.
        /// One tick ≈ one page of scrollback (the S-PageUp + PageUp combo).
        /// 100pt = a deliberate swipe scrolls one page; a tiny flick does
        /// nothing. Earlier values around 25pt made tiny swipes scroll many
        /// pages.
        private let scrollStep: CGFloat = 100

        /// Cumulative vertical translation already converted to wheel events
        /// during the current pan. Reset on .began / .ended.
        private var emittedScroll: CGFloat = 0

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
                NSLog("[scrollback] pan began")
                onSwipeEvent?("pan began")
            case .changed:
                let y = gesture.translation(in: view).y
                let delta = y - emittedScroll
                guard abs(delta) >= scrollStep else { return }
                let ticks = Int(delta / scrollStep)
                if ticks > 0 {
                    // Finger moved down → reveal older content (wheel up).
                    for _ in 0..<ticks { session.sendWheelUp() }
                    NSLog("[scrollback] wheel up x\(ticks) (ready=\(session.isReady))")
                    onSwipeEvent?("↑ wheel up x\(ticks) ready=\(session.isReady)")
                } else if ticks < 0 {
                    for _ in 0..<(-ticks) { session.sendWheelDown() }
                    NSLog("[scrollback] wheel down x\(-ticks) (ready=\(session.isReady))")
                    onSwipeEvent?("↓ wheel down x\(-ticks) ready=\(session.isReady)")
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
