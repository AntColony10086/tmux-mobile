import SwiftUI

/// Advanced settings: history tail count.
struct SettingsAdvancedView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var bindable = appState

        Form {
            Section {
                Stepper(value: Binding(
                    get: { bindable.config.historyTail },
                    set: { bindable.config.historyTail = $0 }
                ), in: 500...10_000, step: 500) {
                    HStack {
                        Text("History tail count")
                        Spacer()
                        Text("\(bindable.config.historyTail)")
                            .foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("Lines of terminal history retained for scrollback.")
            }
        }
        .navigationTitle("Advanced")
    }
}
