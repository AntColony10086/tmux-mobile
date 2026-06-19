import SwiftUI

/// Sheet for adding or editing an SSH host entry.
struct HostEditorSheet: View {
    @Environment(\.dismiss) private var dismiss

    let host: SSHHost?
    let onSave: (SSHHost) -> Void

    @State private var label: String = ""
    @State private var hostname: String = ""
    @State private var port: String = "22"
    @State private var username: String = ""
    @State private var initialCwd: String = ""
    @State private var password: String = ""
    @State private var showPassword: Bool = false

    @FocusState private var focusedField: Field?

    enum Field: Hashable {
        case label, hostname, port, username, cwd, password
    }

    private var isValid: Bool {
        !label.trimmingCharacters(in: .whitespaces).isEmpty &&
        !hostname.trimmingCharacters(in: .whitespaces).isEmpty &&
        !username.trimmingCharacters(in: .whitespaces).isEmpty &&
        (Int(port) ?? 0) > 0 && (Int(port) ?? 0) < 65536
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") {
                    TextField("My Mac", text: $label)
                        .focused($focusedField, equals: .label)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled(false)
                }

                Section("Connection") {
                    HStack {
                        TextField("hostname.local", text: $hostname)
                            .focused($focusedField, equals: .hostname)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                            .keyboardType(.URL)
                        Text(":")
                            .foregroundStyle(.secondary)
                        TextField("22", text: $port)
                            .focused($focusedField, equals: .port)
                            .keyboardType(.numberPad)
                            .frame(width: 60)
                    }
                    TextField("Username", text: $username)
                        .focused($focusedField, equals: .username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                }

                Section("Authentication") {
                    HStack {
                        if showPassword {
                            TextField("Password", text: $password)
                                .focused($focusedField, equals: .password)
                                .autocorrectionDisabled(true)
                                .textInputAutocapitalization(.never)
                        } else {
                            SecureField("Password", text: $password)
                                .focused($focusedField, equals: .password)
                        }
                        Button {
                            showPassword.toggle()
                        } label: {
                            Image(systemName: showPassword ? "eye.slash" : "eye")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }

                Section("Options") {
                    TextField("Initial directory (optional)", text: $initialCwd)
                        .focused($focusedField, equals: .cwd)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                }
            }
            .navigationTitle(host == nil ? "Add Host" : "Edit Host")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(!isValid)
                        .bold()
                }
            }
            .onAppear {
                if let host {
                    label = host.label
                    hostname = host.host
                    port = String(host.port)
                    username = host.username
                    initialCwd = host.initialCwd ?? ""
                }
                focusedField = .label
            }
        }
    }

    private func save() {
        let trimmedLabel = label.trimmingCharacters(in: .whitespaces)
        let trimmedHost = hostname.trimmingCharacters(in: .whitespaces)
        let trimmedUser = username.trimmingCharacters(in: .whitespaces)
        let portNum = Int(port) ?? 22
        let cwd = initialCwd.trimmingCharacters(in: .whitespaces)

        let newHost = SSHHost(
            id: host?.id ?? UUID(),
            label: trimmedLabel.isEmpty ? trimmedHost : trimmedLabel,
            host: trimmedHost,
            port: portNum,
            username: trimmedUser,
            initialCwd: cwd.isEmpty ? nil : cwd
        )

        // Save password to Keychain if provided.
        if !password.isEmpty {
            try? KeychainManager.shared.savePassword(password, for: newHost.keychainAccount)
        }

        onSave(newHost)
        dismiss()
    }
}
