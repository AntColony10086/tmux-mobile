import Foundation

/// Manages periodic `tmux capture-pane -p` polling for cold tmux
/// sessions so the home grid (§ 8) can render thumbnails of sessions
/// that aren't in the warm pool.
///
/// Poll cadence: 2.5s per session. Stops when `activeKey` is non-nil
/// (user is in a session, grid isn't visible). Stops on app background
/// (caller invokes `stop()`).
@MainActor
final class TmuxPreviewPoller {
    private let client: SSHTmuxClient
    private var task: Task<Void, Never>? = nil
    private let pollInterval: TimeInterval = 2.5

    /// Callback invoked with (sessionId, capturedText) for every
    /// successful poll. AppState wires this to update `lastPreview`.
    var onPreview: (Int, String) -> Void = { _, _ in }

    init(client: SSHTmuxClient) {
        self.client = client
    }

    /// Start polling the supplied tmux session IDs. Stops any prior
    /// polling task. Safe to call repeatedly with updated IDs.
    func start(sessionIds: [Int]) {
        task?.cancel()
        guard !sessionIds.isEmpty else { return }
        task = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                for sid in sessionIds {
                    if Task.isCancelled { break }
                    do {
                        let text = try await self.client.capturePane(sessionId: sid)
                        self.onPreview(sid, text)
                    } catch {
                        // Silently bail; next tick retries.
                    }
                }
                try? await Task.sleep(for: .seconds(self.pollInterval))
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }
}
