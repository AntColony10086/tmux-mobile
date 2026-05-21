import SwiftUI

/// Display settings (spec § 10): grid density + minor UI toggles.
struct SettingsDisplayView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var bindable = appState

        Form {
            Section {
                Stepper(value: Binding(
                    get: { bindable.config.gridColumns },
                    set: { newValue in
                        bindable.config.gridColumns = max(2, min(6, newValue))
                    }
                ), in: 2...6) {
                    HStack {
                        Text("Grid columns")
                        Spacer()
                        Text("\(bindable.config.gridColumns)")
                            .foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("Number of columns in the home grid (2-6). Pinch on the grid to change density.")
            }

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
