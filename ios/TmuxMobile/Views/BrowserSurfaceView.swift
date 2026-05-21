import SwiftUI
import QuickLook
import UIKit

/// File-browser surface (spec § 3, 4, 7, 8 of file-browser).
/// Drives a `BrowserState` from `appState.browserStates`. Long-press
/// a file for the action menu; tap a file to download + preview; tap
/// a folder to navigate in.
struct BrowserSurfaceView: View {
    @Environment(AppState.self) private var appState
    let sessionId: UUID

    @State private var previewURL: PreviewItem? = nil
    @State private var pendingShareURL: IdentifiedURL? = nil
    @State private var pendingLargeFile: SFTPTransferClient.Entry? = nil

    private var state: BrowserState? {
        appState.browserStates[sessionId]
    }

    var body: some View {
        Group {
            if let state {
                content(state: state)
            } else {
                Text("Browser session not found")
                    .foregroundStyle(.secondary)
            }
        }
        .task { await initialLoadIfNeeded() }
        .fullScreenCover(item: $previewURL) { item in
            QuickLookPreview(url: item.url) {
                CacheJanitor.deleteOne(item.url)
                previewURL = nil
            }
            .ignoresSafeArea()
        }
        .sheet(item: $pendingShareURL) { idURL in
            ShareLink(item: idURL.url) {
                Label("Save \(idURL.url.lastPathComponent)", systemImage: "square.and.arrow.up")
                    .padding()
            }
        }
        .confirmationDialog(
            "Download \(pendingLargeFile.map { formatSize($0.size) } ?? "")?",
            isPresented: Binding(
                get: { pendingLargeFile != nil },
                set: { if !$0 { pendingLargeFile = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Download") {
                if let entry = pendingLargeFile {
                    download(entry, then: .preview)
                }
                pendingLargeFile = nil
            }
            Button("Cancel", role: .cancel) {
                pendingLargeFile = nil
            }
        }
    }

    private struct PreviewItem: Identifiable {
        let url: URL
        var id: String { url.path }
    }
    private struct IdentifiedURL: Identifiable {
        let url: URL
        var id: String { url.path }
    }

    @ViewBuilder
    private func content(state: BrowserState) -> some View {
        if state.loading && state.entries.isEmpty {
            ProgressView().controlSize(.large)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = state.error {
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle").font(.largeTitle)
                Text(error).multilineTextAlignment(.center).padding(.horizontal)
                Button("Retry") { Task { await load() } }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                if state.currentPath != "/" {
                    Button {
                        navigate(up: state)
                    } label: {
                        Label("..", systemImage: "arrow.turn.left.up")
                    }
                }
                ForEach(state.entries) { entry in
                    row(for: entry)
                        .contextMenu { fileMenu(for: entry) }
                }
            }
            .refreshable { await load() }
            .navigationTitle(state.currentPath)
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    @ViewBuilder
    private func row(for entry: SFTPTransferClient.Entry) -> some View {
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

    @ViewBuilder
    private func fileMenu(for entry: SFTPTransferClient.Entry) -> some View {
        if !entry.isDirectory {
            Button {
                tap(entry)
            } label: {
                Label("Preview", systemImage: "eye")
            }
            Button {
                download(entry, then: .share)
            } label: {
                Label("Open in\u{2026}", systemImage: "square.and.arrow.up")
            }
            Button {
                UIPasteboard.general.string = entry.id
            } label: {
                Label("Copy path", systemImage: "doc.on.doc")
            }
        }
    }

    private enum DownloadAction {
        case preview, share
    }

    private func tap(_ entry: SFTPTransferClient.Entry) {
        if entry.isDirectory {
            navigate(into: entry)
        } else {
            let threshold: UInt64 = 50 * 1024 * 1024
            if entry.size > threshold {
                pendingLargeFile = entry
            } else {
                download(entry, then: .preview)
            }
        }
    }

    private func navigate(into entry: SFTPTransferClient.Entry) {
        guard let state else { return }
        state.currentPath = entry.id
        Task { await load() }
    }

    private func navigate(up state: BrowserState) {
        state.currentPath = parentPath(of: state.currentPath)
        Task { await load() }
    }

    private func parentPath(of path: String) -> String {
        let trimmed = path.hasSuffix("/") && path.count > 1
            ? String(path.dropLast())
            : path
        let nsParent = (trimmed as NSString).deletingLastPathComponent
        return nsParent.isEmpty ? "/" : nsParent
    }

    private func download(_ entry: SFTPTransferClient.Entry, then action: DownloadAction) {
        CacheJanitor.ensureExists()
        let dst = CacheJanitor.dir
            .appendingPathComponent("\(UUID().uuidString)-\(entry.name)")
        appState.transfers.enqueueDownload(remotePath: entry.id, localURL: dst)

        Task { @MainActor in
            while let task = appState.transfers.tasks.first(where: { $0.localURL == dst }) {
                if case .done = task.status {
                    handleDownloaded(dst, action: action)
                    return
                }
                if case .failed = task.status { return }
                if case .cancelled = task.status { return }
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
    }

    private func handleDownloaded(_ url: URL, action: DownloadAction) {
        switch action {
        case .preview:
            if QLPreviewController.canPreview(url as QLPreviewItem) {
                previewURL = PreviewItem(url: url)
            } else {
                pendingShareURL = IdentifiedURL(url: url)
            }
        case .share:
            pendingShareURL = IdentifiedURL(url: url)
        }
    }

    private func initialLoadIfNeeded() async {
        guard let state, state.entries.isEmpty, state.error == nil else { return }
        await load()
    }

    private func load() async {
        guard let state else { return }
        state.loading = true
        state.error = nil
        do {
            state.entries = try await appState.transfers.list(remotePath: state.currentPath)
            state.loading = false
        } catch {
            state.error = error.localizedDescription
            state.loading = false
        }
    }

    private func formatSize(_ bytes: UInt64) -> String {
        let bcf = ByteCountFormatter()
        bcf.allowedUnits = [.useKB, .useMB, .useGB]
        bcf.countStyle = .file
        return bcf.string(fromByteCount: Int64(bytes))
    }
}
