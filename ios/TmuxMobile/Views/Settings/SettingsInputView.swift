import SwiftUI

/// Input settings: shortcut key customisation.
struct SettingsInputView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        Form {
            Section {
                NavigationLink("Edit Shortcut Keys") {
                    SettingsShortcutsView()
                }
            } header: {
                Text("Shortcut Keys")
            } footer: {
                Text("Customise the keys shown in the shortcut picker and grid overlay.")
            }
        }
        .navigationTitle("Input")
        .navigationBarTitleDisplayMode(.inline)
    }
}
