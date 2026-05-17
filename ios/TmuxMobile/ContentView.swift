import SwiftUI

/// Root view: hosts the always-visible DrawerListView, which itself
/// expands a tapped row into an inline live terminal. The InputBar is
/// part of the drawer body and only appears when a session is open.
struct ContentView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var bindableAppState = appState
        ZStack {
            Color(.systemBackground).ignoresSafeArea()

            VStack(spacing: 0) {
                ConnectionStatusBar()
                DrawerListView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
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
