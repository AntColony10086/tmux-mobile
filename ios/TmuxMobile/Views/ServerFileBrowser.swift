import SwiftUI

/// Browse remote directories via SFTP and pick a file to download.
/// Downloads stream into a temp URL; on completion the sheet dismisses
/// and the caller shows a ShareLink so the user picks where to save.
struct ServerFileBrowser: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    /// Initial directory — resolved by caller from pane_current_path.
    let initialPath: String

    /// Invoked once a download finishes; caller presents a share sheet
    /// for the returned local file URL.
    let onDownloaded: (URL) -> Void

    @State private var currentPath: String
    @State private var entries: [SFTPTransferClient.Entry] = []
    @State private var loading: Bool = true
    @State private var error: String? = nil

    init(initialPath: String, onDownloaded: @escaping (URL) -> Void) {
        self.initialPath = initialPath
        self.onDownloaded = onDownloaded
        self._currentPath = State(initialValue: initialPath)
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(currentPath)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { dismiss() }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button { Task { await load() } } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                }
                .task { await load() }
        }
    }

    @ViewBuilder
    private var content: some View {
        if loading {
            ProgressView().controlSize(.large)
        } else if let error {
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle").font(.largeTitle)
                Text(error).multilineTextAlignment(.center).padding(.horizontal)
                Button("Retry") { Task { await load() } }
            }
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
                    Button { tap(entry) } label: {
                        HStack {
                            Image(systemName: entry.isDirectory ? "folder.fill" : "doc")
                                .foregroundStyle(entry.isDirectory ? Color.accentColor : Color.secondary)
                            Text(entry.name)
                            Spacer()
                            if !entry.isDirectory {
                                Text(formatSize(entry.size))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .contentShape(Rectangle())
                }
            }
        }
    }

    private func tap(_ entry: SFTPTransferClient.Entry) {
        if entry.isDirectory {
            currentPath = entry.id
            Task { await load() }
        } else {
            // Stream to a temp file, then surface to the caller.
            let tmpDir = FileManager.default.temporaryDirectory
            let tmpURL = tmpDir.appendingPathComponent(UUID().uuidString + "-" + entry.name)
            appState.transfers.enqueueDownload(remotePath: entry.id, localURL: tmpURL)
            // Watch the transfer; when done, dismiss and hand the URL up.
            Task { @MainActor in
                while let task = appState.transfers.tasks.first(where: { $0.localURL == tmpURL }) {
                    if case .done = task.status {
                        onDownloaded(tmpURL)
                        dismiss()
                        return
                    }
                    if case .failed = task.status { return }
                    if case .cancelled = task.status { return }
                    try? await Task.sleep(for: .milliseconds(150))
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
        let trimmed = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
        let nsParent = (trimmed as NSString).deletingLastPathComponent
        return nsParent.isEmpty ? "/" : nsParent
    }

    private func formatSize(_ bytes: UInt64) -> String {
        let bcf = ByteCountFormatter()
        bcf.allowedUnits = [.useKB, .useMB, .useGB]
        bcf.countStyle = .file
        return bcf.string(fromByteCount: Int64(bytes))
    }
}
