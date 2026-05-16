import SwiftUI

/// Wraps the live terminal experience: pinned header at top, terminal body
/// filling the rest. Future tasks add the input bar (Phase 2) and the arc
/// switcher overlay (Phase 4) inside this view's ZStack.
struct TerminalScreen: View {
    @Environment(AppState.self) private var appState
    let session: TmuxSession
    let terminal: TerminalSession

    var body: some View {
        ZStack(alignment: .topLeading) {
            VStack(spacing: 0) {
                TerminalHeader(session: session, onBack: appState.collapseSession)
                Divider()
                TerminalHostView(session: terminal)
                    .background(Color.black)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if case .docked = appState.config.inputBarMode {
                    InputBar()
                }
            }
            if case .floating(let origin) = appState.config.inputBarMode {
                InputBar()
                    .frame(maxWidth: 320)
                    .background(
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Color(.systemBackground))
                            .shadow(radius: 6, y: 2)
                    )
                    .position(x: origin.x, y: origin.y)
            }
        }
    }
}
