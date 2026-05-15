import SwiftUI

/// Root view: switches between State 1 (list) and State 2 (conversation)
/// and overlays the persistent input bar + offline banner.
struct ContentView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var bindableAppState = appState
        ZStack {
            Color(.systemBackground).ignoresSafeArea()

            VStack(spacing: 0) {
                ConnectionStatusBar()

                Group {
                    switch appState.screen {
                    case .list:
                        ListView()
                    case .conversation(let sessionId):
                        ConversationView(sessionId: sessionId)
                    case .settings:
                        ListView() // placeholder; settings is a sheet
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                InputBar(currentSessionId: currentSessionId)
            }
        }
        .sheet(isPresented: $bindableAppState.showSettings) {
            SettingsView()
        }
    }

    private var currentSessionId: Int? {
        if case .conversation(let id) = appState.screen { return id }
        return nil
    }
}

#Preview {
    ContentView()
        .environment(AppState.shared)
}
