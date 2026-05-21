import SwiftUI

@main
struct TmuxMobileApp: App {
    @State private var appState = AppState.shared

    init() {
        // Wipe browser cache on cold launch (spec § 5 of file-browser).
        CacheJanitor.purge()
    }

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
