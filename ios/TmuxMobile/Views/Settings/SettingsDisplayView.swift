import SwiftUI

/// Display settings for the terminal.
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
                Text("Automatically follow new lines as they arrive. If off, a \"new lines\" indicator appears when you scroll up.")
            }

            Section {
                Stepper(value: Binding(
                    get: { bindable.config.terminalFontSize },
                    set: { bindable.config.terminalFontSize = $0 }
                ), in: 8...24, step: 1) {
                    HStack {
                        Text("Font size")
                        Spacer()
                        Text("\(Int(bindable.config.terminalFontSize)) pt")
                            .foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("Terminal font size in points. Changes apply to new terminal sessions.")
            }
        }
        .navigationTitle("Display")
    }
}
