import Foundation
import Observation

/// Queue + concurrency limit + progress publishing for SFTP transfers.
///
/// At most `maxConcurrent` tasks run at once; the rest sit in `.pending`.
/// All state mutations happen on the main actor so SwiftUI views can bind
/// directly to `tasks`.
@MainActor
@Observable
final class TransferManager {
    static let maxConcurrent = 2

    private(set) var tasks: [TransferTask] = []
    private var runningCount: Int = 0
    private var taskHandles: [UUID: Task<Void, Never>] = [:]
    private let sftp: SFTPTransferClient

    init(sftp: SFTPTransferClient) {
        self.sftp = sftp
    }

    var activeCount: Int {
        tasks.filter {
            if case .pending = $0.status { return true }
            if case .inProgress = $0.status { return true }
            return false
        }.count
    }

    /// Enqueue an upload. `bytesTotal` is read from the local file via
    /// `attributesOfItem(atPath:)`. URLs from `.fileImporter` are
    /// security-scoped, so we briefly acquire access for the stat call
    /// (the upload itself re-acquires the scope when it runs).
    func enqueueUpload(localURL: URL, remotePath: String) {
        let didStart = localURL.startAccessingSecurityScopedResource()
        defer { if didStart { localURL.stopAccessingSecurityScopedResource() } }
        let total = (try? FileManager.default.attributesOfItem(atPath: localURL.path)[.size] as? NSNumber)?.uint64Value ?? 0
        var task = TransferTask(direction: .up, localURL: localURL, remotePath: remotePath, bytesTotal: total)
        task.status = .pending
        tasks.append(task)
        pump()
    }

    /// Enqueue a download. `bytesTotal` will be filled in by the worker
    /// once the remote attributes are fetched.
    func enqueueDownload(remotePath: String, localURL: URL) {
        var task = TransferTask(direction: .down, localURL: localURL, remotePath: remotePath, bytesTotal: 0)
        task.status = .pending
        tasks.append(task)
        pump()
    }

    func cancel(_ id: UUID) {
        taskHandles[id]?.cancel()
    }

    /// Remove a finished / failed / cancelled task from the visible list.
    func dismiss(_ id: UUID) {
        tasks.removeAll { $0.id == id }
    }

    /// Pass-through for `ServerFileBrowser` to list a remote directory
    /// without enqueuing a transfer task.
    func list(remotePath: String) async throws -> [SFTPTransferClient.Entry] {
        try await sftp.list(remotePath: remotePath)
    }

    /// Look for pending tasks to start, up to `maxConcurrent`.
    private func pump() {
        while runningCount < Self.maxConcurrent,
              let idx = tasks.firstIndex(where: { if case .pending = $0.status { return true } else { return false } }) {
            startTask(at: idx)
        }
    }

    private func startTask(at index: Int) {
        let id = tasks[index].id
        let direction = tasks[index].direction
        let localURL = tasks[index].localURL
        let remotePath = tasks[index].remotePath
        tasks[index].status = .inProgress
        runningCount += 1
        let handle = Task { [weak self] in
            guard let self else { return }
            await self.run(id: id, direction: direction, localURL: localURL, remotePath: remotePath)
        }
        taskHandles[id] = handle
    }

    private func run(id: UUID, direction: TransferDirection, localURL: URL, remotePath: String) async {
        do {
            switch direction {
            case .up:
                // Security-scoped resource access for files picked via fileImporter.
                let didStart = localURL.startAccessingSecurityScopedResource()
                defer { if didStart { localURL.stopAccessingSecurityScopedResource() } }
                try await sftp.upload(localURL: localURL, remotePath: remotePath) { sent in
                    Task { @MainActor [weak self] in self?.updateBytes(id: id, sent: sent) }
                }
            case .down:
                try await sftp.download(remotePath: remotePath, localURL: localURL) { sent in
                    Task { @MainActor [weak self] in self?.updateBytes(id: id, sent: sent) }
                }
            }
            finish(id: id, status: .done)
            // Auto-fade success rows after 1.5 s.
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(1.5))
                self?.dismiss(id)
            }
        } catch is CancellationError {
            finish(id: id, status: .cancelled)
        } catch {
            finish(id: id, status: .failed(error.localizedDescription))
        }
    }

    private func updateBytes(id: UUID, sent: UInt64) {
        guard let idx = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[idx].bytesSent = sent
        // For downloads where total wasn't known up front, keep stretching
        // bytesTotal to whatever we've seen so far. Using `< sent` (not
        // `== 0`) prevents the progress bar from pegging at 100% after
        // the second chunk once the first chunk set bytesTotal.
        if tasks[idx].bytesTotal < sent {
            tasks[idx].bytesTotal = sent
        }
    }

    private func finish(id: UUID, status: TransferStatus) {
        guard let idx = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[idx].status = status
        runningCount = max(0, runningCount - 1)
        taskHandles[id] = nil
        pump()
    }
}
