import SwiftUI

@main
struct TmuxMobileApp: App {
    @State private var appState = AppState.shared

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(appState)
                .onAppear {
                    appState.start()
                }
        }
    }
}
