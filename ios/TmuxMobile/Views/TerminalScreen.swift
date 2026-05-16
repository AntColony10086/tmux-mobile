import SwiftUI

/// Wraps the live terminal experience: pinned header at top, terminal body
/// filling the middle, docked input bar at the bottom. Vertical swipes over
/// the terminal body are translated into tmux wheel events for scrollback.
/// The arc switcher overlay sits on top of everything.
struct TerminalScreen: View {
    @Environment(AppState.self) private var appState
    let session: TmuxSession
    let terminal: TerminalSession

    /// Cumulative vertical translation we've already converted to wheel events
    /// during the current drag. Reset to 0 on .onEnded.
    @State private var scrollAccumulator: CGFloat = 0

    /// How many points of finger travel equal one tmux wheel tick. The user's
    /// tmux config throttles wheel events to 1 page per 350ms anyway, so a
    /// larger step here keeps us comfortably under that.
    private let scrollStep: CGFloat = 40

    var body: some View {
        VStack(spacing: 0) {
            TerminalHeader(session: session, onBack: appState.collapseSession)
            Divider()
            TerminalHostView(session: terminal)
                .id(terminal.sessionId)
                .background(Color.black)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .simultaneousGesture(scrollbackSwipe)
            InputBar()
        }
        .overlay(alignment: .topLeading) {
            ArcSwitcherOverlay()
        }
    }

    /// Vertical pan gesture that emits tmux wheel events as the user drags.
    /// `minimumDistance: 15` keeps it from competing with taps or short
    /// horizontal motions (e.g. the arc switcher's right-edge swipe).
    /// Direction follows iOS natural scrolling: finger moves DOWN → reveal
    /// older content (wheel up); finger moves UP → return to present (wheel
    /// down).
    private var scrollbackSwipe: some Gesture {
        DragGesture(minimumDistance: 15)
            .onChanged { value in
                let delta = value.translation.height - scrollAccumulator
                guard abs(delta) >= scrollStep else { return }
                let ticks = Int(delta / scrollStep)
                if ticks > 0 {
                    for _ in 0..<ticks { terminal.sendWheelUp() }
                } else if ticks < 0 {
                    for _ in 0..<(-ticks) { terminal.sendWheelDown() }
                }
                scrollAccumulator += CGFloat(ticks) * scrollStep
            }
            .onEnded { _ in
                scrollAccumulator = 0
            }
    }
}
