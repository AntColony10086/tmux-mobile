import SwiftUI

/// Root view: hosts the (always-visible) ListView, which itself accordions
/// open to show a conversation inline. Persistent input bar + connection
/// status bar live here so they stay put across expand/collapse.
struct ContentView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var bindableAppState = appState
        ZStack {
            Color(.systemBackground).ignoresSafeArea()

            VStack(spacing: 0) {
                ConnectionStatusBar()
                ListView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                InputBar(currentSessionId: appState.expandedSessionId)
            }
        }
        .sheet(isPresented: $bindableAppState.showSettings) {
            SettingsView()
        }
    }
}

#Preview {
    ContentView()
        .environment(AppState.shared)
}
