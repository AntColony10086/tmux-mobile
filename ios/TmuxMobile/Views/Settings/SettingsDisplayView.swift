import SwiftUI

/// Display settings for the list-first home surface.
struct SettingsDisplayView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var bindable = appState

        Form {
            Section {
                Toggle("Auto-scroll to bottom", isOn: Binding(
                    get: { bindable.config.autoScrollToBottom },
                    set: { bindable.config.autoScrollToBottom = $0 }
                ))
            } footer: {
                Text("Automatically follow new lines as they arrive. If off, a “new lines” indicator appears when you scroll up.")
            }
        }
        .navigationTitle("Display")
    }
}
