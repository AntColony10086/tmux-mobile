import SwiftUI

/// Advanced settings (spec § 10): performance tunables.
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
                Text("Lines fetched from tmux when a session is first opened.")
            }

            Section {
                Stepper(value: Binding(
                    get: { bindable.config.maxWarmSessions },
                    set: { bindable.config.maxWarmSessions = $0 }
                ), in: 1...10) {
                    HStack {
                        Text("Max background sessions")
                        Spacer()
                        Text("\(bindable.config.maxWarmSessions)")
                            .foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("How many sessions to keep warm. Includes the foreground one. Oldest non-active warm session is evicted when the cap is exceeded.")
            }
        }
        .navigationTitle("Advanced")
    }
}
