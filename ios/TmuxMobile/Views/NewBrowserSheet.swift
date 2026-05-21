import SwiftUI

/// Modal for creating a new persistent browser session (spec § 2 of
/// file-browser). Asks for a name + starting path, with recent paths
/// as chip suggestions.
struct NewBrowserSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let onCommit: (_ name: String, _ startingPath: String) -> Void

    @State private var name: String = ""
    @State private var path: String = "~"

    private var isValid: Bool {
        !path.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Browser") {
                    LabeledContent("Name") {
                        TextField("optional", text: $name)
                            .multilineTextAlignment(.trailing)
                            .autocorrectionDisabled(true)
                            .textInputAutocapitalization(.never)
                    }
                    LabeledContent("Path") {
                        TextField("~", text: $path)
                            .multilineTextAlignment(.trailing)
                            .autocorrectionDisabled(true)
                            .textInputAutocapitalization(.never)
                    }
                }

                if !appState.config.recentBrowserPaths.isEmpty {
                    Section("Recent paths") {
                        ForEach(appState.config.recentBrowserPaths, id: \.self) { p in
                            Button(p) { path = p }
                                .foregroundStyle(.tint)
                        }
                    }
                }
            }
            .navigationTitle("New Browser")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        onCommit(name, path.trimmingCharacters(in: .whitespaces))
                        dismiss()
                    }
                    .disabled(!isValid)
                }
            }
        }
    }
}
