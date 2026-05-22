import SwiftUI

/// SFTP directory picker. Navigates the remote file tree and returns
/// a chosen absolute path. Folders only — files are listed but
/// non-selectable. Used by NewBrowserSheet so users don't have to
/// type paths from memory.
struct DirectoryPickerSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let onPick: (String) -> Void

    @State private var currentPath: String
    @State private var entries: [SFTPTransferClient.Entry] = []
    @State private var loading: Bool = false
    @State private var error: String? = nil

    init(initialPath: String, onPick: @escaping (String) -> Void) {
        self.onPick = onPick
        self._currentPath = State(initialValue: initialPath)
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Choose folder")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Use this folder") {
                            onPick(currentPath)
                            dismiss()
                        }
                    }
                }
                .task { await load() }
        }
    }

    @ViewBuilder
    private var content: some View {
        VStack(spacing: 0) {
            // Current-path breadcrumb
            HStack {
                Image(systemName: "folder.fill")
                    .foregroundStyle(.tint)
                Text(currentPath)
                    .font(.system(size: 13, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.head)
                Spacer()
                Button {
                    Task { await load() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Color(.secondarySystemBackground))

            if loading {
                ProgressView().controlSize(.large)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle").font(.largeTitle)
                    Text(error)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                    Button("Retry") { Task { await load() } }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    if currentPath != "/" {
                        Button {
                            currentPath = parentPath(of: currentPath)
                            Task { await load() }
                        } label: {
                            Label("..", systemImage: "arrow.turn.left.up")
                        }
                    }
                    ForEach(entries) { entry in
                        if entry.isDirectory {
                            Button {
                                currentPath = entry.id
                                Task { await load() }
                            } label: {
                                HStack {
                                    Image(systemName: "folder.fill")
                                        .foregroundStyle(Color.accentColor)
                                    Text(entry.name)
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .buttonStyle(.plain)
                            .contentShape(Rectangle())
                        } else {
                            HStack {
                                Image(systemName: "doc")
                                    .foregroundStyle(.tertiary)
                                Text(entry.name)
                                    .foregroundStyle(.tertiary)
                                Spacer()
                            }
                        }
                    }
                }
            }
        }
    }

    private func load() async {
        loading = true
        error = nil
        do {
            entries = try await appState.transfers.list(remotePath: currentPath)
            loading = false
        } catch {
            self.error = error.localizedDescription
            loading = false
        }
    }

    private func parentPath(of path: String) -> String {
        let trimmed = path.hasSuffix("/") && path.count > 1
            ? String(path.dropLast())
            : path
        let nsParent = (trimmed as NSString).deletingLastPathComponent
        return nsParent.isEmpty ? "/" : nsParent
    }
}
