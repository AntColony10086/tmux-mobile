import SwiftUI

/// Wraps the live terminal experience: pinned header at top, terminal body
/// filling the middle, docked input bar at the bottom. The vertical swipe-to-
/// scrollback gesture is installed inside `TerminalHostView` as a UIKit
/// recognizer because `SwiftTerm.TerminalView` is a `UIScrollView` subclass
/// and its built-in pan would swallow any SwiftUI-level gesture.
///
/// To keep "instant switch" between warm sessions, this view renders **all**
/// currently warm `TerminalSession`s in a ZStack and only varies opacity /
/// hit-testing for the active one. The non-active warm views stay alive in
/// the hierarchy, continue receiving PTY bytes, and their SwiftTerm view is
/// already up to date when the user switches to them.
///
/// The arc switcher overlay sits on top of everything.
struct TerminalScreen: View {
    @Environment(AppState.self) private var appState

    /// Diagnostic HUD: most recent swipe event from any TerminalHostView.
    /// Auto-clears 2 seconds after the last update. Lets us see in-app
    /// whether the pan gesture is firing and whether wheel events are
    /// being emitted, without needing Console.app.
    @State private var swipeHUD: String = ""
    @State private var swipeHUDClearTask: Task<Void, Never>?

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
                // Brief flash protection: if the active id was just cleared
                // (e.g. a kill or eviction) we still want a uniform header
                // so the layout doesn't jump while the parent transitions.
                Color.black.frame(height: 1)
            }
            Divider()
            ZStack {
                ForEach(appState.warmOrder, id: \.self) { id in
                    if let terminal = appState.warmTerminals[id] {
                        TerminalHostView(
                            session: terminal,
                            isActive: id == appState.activeTerminalId,
                            keyboardShouldBeUp: appState.keyboardShouldBeUpAfterSwitch,
                            onSwipeEvent: { msg in
                                updateSwipeHUD(msg)
                            },
                            onActiveCtrlSetter: { setter in
                                appState.setActiveTerminalCtrl = setter
                            },
                            onCtrlAutoReset: {
                                appState.markCtrlAutoDisarmed()
                            }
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
        .overlay(alignment: .topTrailing) {
            if !swipeHUD.isEmpty {
                Text(swipeHUD)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.black.opacity(0.75))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .padding(.top, 60)
                    .padding(.trailing, 12)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .topLeading) {
            ArcSwitcherOverlay()
        }
    }

    private func updateSwipeHUD(_ msg: String) {
        swipeHUD = msg
        swipeHUDClearTask?.cancel()
        swipeHUDClearTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if !Task.isCancelled { swipeHUD = "" }
        }
    }
}
