import SwiftUI

/// Input settings (spec § 10): speech locale for the left-edge voice
/// push-to-talk overlay (spec § 9).
struct SettingsInputView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var bindable = appState

        Form {
            Section {
                Picker("Speech locale", selection: Binding(
                    get: { bindable.config.speechLocale },
                    set: { bindable.config.speechLocale = $0 }
                )) {
                    Text("English (US)").tag("en-US")
                    Text("中文 (中国)").tag("zh-CN")
                }
            } footer: {
                Text("Locale used by the left-edge voice push-to-talk overlay.")
            }
        }
        .navigationTitle("Input")
    }
}
