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
                    get: { bindable.config.effectiveListRefreshMs },
                    set: { bindable.config.listRefreshMs = $0 }
                ), in: ConnectionConfig.minListRefreshMs...ConnectionConfig.maxSessionRefreshMs, step: 100) {
                    HStack {
                        Text("List progress polling")
                        Spacer()
                        Text("\(bindable.config.effectiveListRefreshMs) ms")
                            .foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("List view reads tmux session metadata at this interval. Open a session for live terminal updates.")
            }
        }
        .navigationTitle("Advanced")
    }
}
