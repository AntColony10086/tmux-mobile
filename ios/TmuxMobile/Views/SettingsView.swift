import SwiftUI

/// Modal Settings sheet for connection + behaviour configuration.
struct SettingsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var draft: ConnectionConfig = .defaults
    @State private var passwordDraft: String = ""
    @State private var testResult: TestResult = .none
    @State private var testing: Bool = false

    enum TestResult: Equatable {
        case none
        case success
        case failure(String)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Server") {
                    LabeledContent("Host") {
                        TextField("192.168.1.10 or example.com", text: $draft.host)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Port") {
                        TextField("22", value: $draft.port, format: .number.grouping(.never))
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Username") {
                        TextField("e.g. ant", text: $draft.username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Password") {
                        SecureField("••••••", text: $passwordDraft)
                            .multilineTextAlignment(.trailing)
                    }
                }

                Section("Behaviour") {
                    Stepper(value: $draft.historyTail, in: 500...10_000, step: 500) {
                        HStack {
                            Text("History tail count")
                            Spacer()
                            Text("\(draft.historyTail)")
                                .foregroundStyle(.secondary)
                        }
                    }
                    Picker("Speech locale", selection: $draft.speechLocale) {
                        Text("English (US)").tag("en-US")
                        Text("中文 (中国)").tag("zh-CN")
                    }
                    Toggle("Auto-append Enter on send", isOn: $draft.autoEnter)
                    Toggle("Auto-scroll to bottom", isOn: $draft.autoScrollToBottom)
                }

                Section {
                    Stepper(value: $draft.maxWarmSessions, in: 1...10) {
                        HStack {
                            Text("Max background sessions")
                            Spacer()
                            Text("\(draft.maxWarmSessions)")
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("Background")
                } footer: {
                    Text("How many tmux sessions to keep warm in the background for instant switching. Includes the currently visible one. Oldest non-active warm sessions are dropped when the limit is exceeded.")
                }

                Section {
                    Button(action: runTest) {
                        HStack {
                            if testing {
                                ProgressView().controlSize(.small)
                            }
                            Text(testing ? "Testing…" : "Test connection")
                            Spacer()
                            switch testResult {
                            case .none:
                                EmptyView()
                            case .success:
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                            case .failure:
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.red)
                            }
                        }
                    }
                    .disabled(!draft.isUsable || testing)
                    if case .failure(let msg) = testResult {
                        Text(msg)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        save()
                        dismiss()
                    }
                    .disabled(!draft.isUsable)
                }
            }
            .onAppear {
                draft = appState.config
                passwordDraft = appState.currentPassword()
            }
        }
    }

    private func save() {
        appState.config = draft
        appState.savePassword(passwordDraft)
        Task {
            await appState.disconnect()
            await appState.connect()
        }
    }

    private func runTest() {
        testing = true
        testResult = .none
        // Persist a temporary copy of the draft so testConnection sees the new credentials.
        let savedConfig = appState.config
        let savedPassword = appState.currentPassword()
        appState.config = draft
        appState.savePassword(passwordDraft)
        Task {
            let result = await appState.testConnection()
            await MainActor.run {
                testing = false
                if let err = result {
                    testResult = .failure(err)
                    // Roll back so we don't leave the app pointing somewhere broken
                    // until the user explicitly Save.
                    appState.config = savedConfig
                    appState.savePassword(savedPassword)
                } else {
                    testResult = .success
                }
            }
        }
    }
}
