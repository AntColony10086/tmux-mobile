import SwiftUI

/// Wraps the live terminal experience: pinned header at top, terminal body
/// filling the middle, docked input bar at the bottom.
///
/// Two edge-swipe overlays sit on top:
///   - left edge → `ArcSwitcherOverlay` for instant session switching
///   - right edge → `ScrollbackWheelOverlay` for scrolling the pane
///
/// They cover only the screen edges, so the middle of the terminal is
/// free for taps / text selection.
///
/// To keep "instant switch" between warm sessions, this view renders all
/// currently warm `TerminalSession`s in a ZStack and only varies opacity /
/// hit-testing for the active one. The non-active warm views stay alive in
/// the hierarchy, continue receiving PTY bytes, and their SwiftTerm view is
/// already up to date when the user switches to them.
struct TerminalScreen: View {
    @Environment(AppState.self) private var appState

    /// Manually track the keyboard so we can position InputBar above it
    /// without relying on SwiftUI's default keyboard-avoidance — which
    /// glitches when the inputAccessoryView changes between first
    /// responders.
    @StateObject private var keyboard = KeyboardObserver()

    var body: some View {
        VStack(spacing: 0) {
            if let activeId = appState.activeTerminalId,
               let activeSession = appState.sessions.first(where: { $0.id == activeId }) {
                TerminalHeader(session: activeSession, onBack: appState.collapseSession)
            } else {
                Color.black.frame(height: 1)
            }
            Divider()
            ZStack {
                ForEach(appState.warmOrder, id: \.self) { id in
                    if let terminal = appState.warmTerminals[id] {
                        TerminalHostView(
                            session: terminal,
                            isActive: id == appState.activeTerminalId
                        )
                        .id(id)
                        .opacity(id == appState.activeTerminalId ? 1 : 0)
                        .allowsHitTesting(id == appState.activeTerminalId)
                    }
                }
            }
            .background(Color.black)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            InputBar()
        }
        .padding(.bottom, keyboard.height)
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .animation(.easeOut(duration: 0.22), value: keyboard.height)
        .overlay(alignment: .topLeading) {
            ArcSwitcherOverlay()
        }
        .overlay(alignment: .topTrailing) {
            ScrollbackWheelOverlay()
        }
    }
}
