import SwiftUI

/// Server connection settings (spec § 10). Network-affecting fields
/// require an explicit Apply & Reconnect — otherwise we'd silently
/// drop the user's PTYs mid-edit.
struct SettingsServerView: View {
    @Environment(AppState.self) private var appState

    @State private var draftHost: String = ""
    @State private var draftPort: Int = 22
    @State private var draftUsername: String = ""
    @State private var draftPassword: String = ""
    @State private var testing: Bool = false
    @State private var testResult: TestResult = .none
    @State private var initialised: Bool = false

    enum TestResult: Equatable {
        case none
        case success
        case failure(String)
    }

    private var hasUnsavedChanges: Bool {
        draftHost != appState.config.host ||
        draftPort != appState.config.port ||
        draftUsername != appState.config.username ||
        draftPassword != appState.currentPassword()
    }

    var body: some View {
        Form {
            Section("Connection") {
                LabeledContent("Host") {
                    TextField("192.168.1.10 or example.com", text: $draftHost)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .multilineTextAlignment(.trailing)
                }
                LabeledContent("Port") {
                    TextField("22", value: $draftPort, format: .number.grouping(.never))
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                }
                LabeledContent("Username") {
                    TextField("e.g. ant", text: $draftUsername)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .multilineTextAlignment(.trailing)
                }
                LabeledContent("Password") {
                    SecureField("••••••", text: $draftPassword)
                        .multilineTextAlignment(.trailing)
                }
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
                .disabled(!isUsable || testing)
                if case .failure(let msg) = testResult {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            if hasUnsavedChanges {
                Section {
                    Button("Apply & Reconnect", action: applyAndReconnect)
                        .frame(maxWidth: .infinity)
                        .foregroundStyle(.tint)
                        .fontWeight(.semibold)
                        .disabled(!isUsable)
                }
            }
        }
        .navigationTitle("Server")
        .onAppear {
            if !initialised {
                draftHost = appState.config.host
                draftPort = appState.config.port
                draftUsername = appState.config.username
                draftPassword = appState.currentPassword()
                initialised = true
            }
        }
    }

    private var isUsable: Bool {
        !draftHost.trimmingCharacters(in: .whitespaces).isEmpty &&
        !draftUsername.trimmingCharacters(in: .whitespaces).isEmpty &&
        draftPort > 0 && draftPort < 65_536
    }

    private func runTest() {
        testing = true
        testResult = .none
        let savedConfig = appState.config
        let savedPassword = appState.currentPassword()
        var updated = appState.config
        updated.host = draftHost
        updated.port = draftPort
        updated.username = draftUsername
        appState.config = updated
        appState.savePassword(draftPassword)
        Task {
            let result = await appState.testConnection()
            await MainActor.run {
                testing = false
                if let err = result {
                    testResult = .failure(err)
                    appState.config = savedConfig
                    appState.savePassword(savedPassword)
                } else {
                    testResult = .success
                }
            }
        }
    }

    private func applyAndReconnect() {
        var updated = appState.config
        updated.host = draftHost
        updated.port = draftPort
        updated.username = draftUsername
        appState.config = updated
        appState.savePassword(draftPassword)
        Task {
            await appState.disconnect()
            await appState.connect()
        }
    }
}
