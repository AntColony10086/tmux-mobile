import SwiftUI

/// Wraps the live terminal experience: pinned header at top, terminal body
/// filling the middle, docked input bar at the bottom. The vertical swipe-to-
/// scrollback gesture is installed inside `TerminalHostView` as a UIKit
/// recognizer because `SwiftTerm.TerminalView` is a `UIScrollView` subclass
/// and its built-in pan would swallow any SwiftUI-level gesture.
/// The arc switcher overlay sits on top of everything.
struct TerminalScreen: View {
    @Environment(AppState.self) private var appState
    let session: TmuxSession
    let terminal: TerminalSession

    var body: some View {
        VStack(spacing: 0) {
            TerminalHeader(session: session, onBack: appState.collapseSession)
            Divider()
            TerminalHostView(session: terminal)
                .id(terminal.sessionId)
                .background(Color.black)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            InputBar()
        }
        .overlay(alignment: .topLeading) {
            ArcSwitcherOverlay()
        }
    }
}
