import SwiftUI

/// Root view: hosts the always-visible ListView, which itself accordions
/// open to show a live terminal inline. The InputBar is gone — keyboard
/// input now goes straight into the terminal.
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
