import SwiftUI

/// Collects parameters for a new SSH direct shell row. Name is required,
/// initial cwd is optional. Spec § 5.2.
struct NewDirectShellSheet: View {
    let onCommit: (_ name: String, _ cwd: String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String = ""
    @State private var cwd: String = ""
    @FocusState private var focused: Field?

    enum Field { case name, cwd }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedCwd: String? {
        let t = cwd.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") {
                    TextField("e.g. shell-1", text: $name)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .focused($focused, equals: .name)
                }
                Section {
                    TextField("e.g. /var/log (optional)", text: $cwd)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .focused($focused, equals: .cwd)
                } header: {
                    Text("Initial working directory")
                } footer: {
                    Text("Leave blank to start in your home directory.")
                }
            }
            .navigationTitle("New SSH terminal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        onCommit(trimmedName, trimmedCwd)
                        dismiss()
                    }
                    .disabled(trimmedName.isEmpty)
                }
            }
            .onAppear { focused = .name }
        }
    }
}
