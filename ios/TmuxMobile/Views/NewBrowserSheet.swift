import SwiftUI

/// Modal for creating a new persistent browser session (spec § 2 of
/// file-browser). Asks for a name + starting path, with recent paths
/// as chip suggestions.
struct NewBrowserSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let onCommit: (_ name: String, _ startingPath: String) -> Void

    @State private var name: String = ""
    /// Default to an absolute home path — SFTP doesn't expand `~`.
    /// Derive from the configured username; fall back to "/" if no
    /// username is set yet.
    @State private var path: String = ""
    @State private var showDirectoryPicker: Bool = false

    private var isValid: Bool {
        !path.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Best-effort default starting path. Uses /Users/<username> on
    /// macOS servers, /home/<username> elsewhere — both are checked
    /// at first display. Falls back to "/" if username is empty.
    private var defaultPath: String {
        let user = appState.config.username.trimmingCharacters(in: .whitespaces)
        guard !user.isEmpty else { return "/" }
        // Try /Users first (macOS); if user's Mac is Linux, they can
        // edit the field. We can't probe the server here.
        return "/Users/\(user)"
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
                        HStack(spacing: 6) {
                            TextField("/Users/you", text: $path)
                                .multilineTextAlignment(.trailing)
                                .autocorrectionDisabled(true)
                                .textInputAutocapitalization(.never)
                            Button {
                                Haptics.tap()
                                showDirectoryPicker = true
                            } label: {
                                Image(systemName: "folder.badge.questionmark")
                                    .foregroundStyle(.tint)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Browse remote folders")
                        }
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
            .onAppear {
                if path.isEmpty {
                    path = defaultPath
                }
            }
            .sheet(isPresented: $showDirectoryPicker) {
                DirectoryPickerSheet(
                    initialPath: path.isEmpty || path == "~" ? "/" : path
                ) { picked in
                    path = picked
                }
            }
        }
    }
}
