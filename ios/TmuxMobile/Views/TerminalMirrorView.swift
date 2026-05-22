import SwiftUI
import SwiftTerm
import UIKit

/// A read-only SwiftTerm view that mirrors a running `TerminalSession`'s
/// content. Used by `SessionCard` so grid thumbnails look identical to
/// the expanded session (same font, same ANSI rendering, same colors —
/// just scaled). Subscribes to the session's multicast byte stream and
/// feeds incoming bytes into its own SwiftTerm buffer.
///
/// No input handling: the underlying view never becomes first responder
/// and ignores taps / pans. The active session's input still flows
/// through `TerminalHostView`.
struct TerminalMirrorView: UIViewRepresentable {
    let session: TerminalSession

    func makeUIView(context: Context) -> TerminalView {
        let view = NoFocusMirrorView()
        view.backgroundColor = .black
        view.nativeForegroundColor = .white
        view.nativeBackgroundColor = .black
        view.allowMouseReporting = false
        view.isScrollEnabled = false
        view.panGestureRecognizer.isEnabled = false
        view.font = UIFont(name: "Menlo-Regular", size: 13)
            ?? UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        view.inputAccessoryView = nil

        // Subscribe to the session's multicast byte stream. The closure
        // captures the view weakly so dismantleUIView's unsubscribe is
        // the canonical teardown signal.
        let id = session.subscribeBytes { [weak view] data in
            guard let view else { return }
            view.feed(byteArray: [UInt8](data)[...])
        }
        context.coordinator.subscriberID = id
        context.coordinator.session = session
        return view
    }

    func updateUIView(_ uiView: TerminalView, context: Context) {
        // No per-layout updates — content arrives via the byte stream.
    }

    static func dismantleUIView(_ uiView: TerminalView, coordinator: Coordinator) {
        if let id = coordinator.subscriberID {
            coordinator.session?.unsubscribeBytes(id)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    final class Coordinator {
        var subscriberID: UUID?
        weak var session: TerminalSession?
    }

    /// SwiftTerm subclass that refuses first responder. The mirror is
    /// read-only — only the active session (via TerminalHostView) ever
    /// accepts the soft keyboard.
    private final class NoFocusMirrorView: TerminalView {
        override var canBecomeFirstResponder: Bool { false }
        override func becomeFirstResponder() -> Bool { false }
    }
}
