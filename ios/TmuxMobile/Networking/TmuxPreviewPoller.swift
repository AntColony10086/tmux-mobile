import Foundation

enum GridPreviewPollSchedule {
    static func shouldPublishCompletedCapture(
        sessionId: Int,
        startedIntervalsMs: [Int: Int],
        currentIntervalsMs: [Int: Int],
        startedGeneration: Int,
        currentGeneration: Int
    ) -> Bool {
        guard startedGeneration == currentGeneration else { return false }
        return currentIntervalsMs[sessionId] == startedIntervalsMs[sessionId]
    }
}

/// Legacy periodic `tmux capture-pane -p` poller retained for tests and config
/// compatibility. The list home passes an empty schedule, so it stays stopped.
@MainActor
final class TmuxPreviewPoller {
    private let client: SSHTmuxClient
    private var task: Task<Void, Never>? = nil
    private var activeIntervalsMs: [Int: Int] = [:]
    private var scheduleGeneration: Int = 0
    private var attemptTracker = GridPreviewPollAttemptTracker()
    private let schedulerTick: Duration = .milliseconds(250)

    /// Callback invoked with (sessionId, capturedText) for every
    /// successful poll. AppState wires this to update `lastPreview`.
    var onPreview: (Int, String) -> Void = { _, _ in }

    init(client: SSHTmuxClient) {
        self.client = client
    }

    /// Start per-session snapshot polling. Safe to call repeatedly; if
    /// the schedule is unchanged the existing task keeps its timestamps
    /// instead of restarting and immediately re-polling every card.
    func start(intervalsMs: [Int: Int]) {
        let normalized = intervalsMs.reduce(into: [Int: Int]()) { result, pair in
            result[pair.key] = ConnectionConfig.normalizedSessionRefreshMs(pair.value)
        }
        guard !normalized.isEmpty else {
            stop(preserveAttemptTimestamps: true)
            return
        }
        if activeIntervalsMs == normalized, task != nil {
            return
        }
        task?.cancel()
        scheduleGeneration &+= 1
        let startedGeneration = scheduleGeneration
        activeIntervalsMs = normalized
        attemptTracker.prune(keepingSessionIds: normalized.keys.sorted())
        task = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let due = self.attemptTracker.dueSessionIds(intervalsMs: normalized, now: Date())
                for sid in due {
                    if Task.isCancelled { break }
                    self.attemptTracker.recordAttempt(sessionId: sid, at: Date())
                    do {
                        let text = try await self.client.capturePane(sessionId: sid)
                        guard GridPreviewPollSchedule.shouldPublishCompletedCapture(
                            sessionId: sid,
                            startedIntervalsMs: normalized,
                            currentIntervalsMs: self.activeIntervalsMs,
                            startedGeneration: startedGeneration,
                            currentGeneration: self.scheduleGeneration
                        ) else { continue }
                        self.onPreview(sid, text)
                    } catch {
                        // Throttled by attempt time; next interval retries.
                    }
                }
                try? await Task.sleep(for: self.schedulerTick)
            }
        }
    }

    /// Stop the worker task. By default, keep attempt timestamps so a
    /// visibility/connection stop followed by an identical restart does
    /// not burst-poll every slow card immediately. `start(intervalsMs:)`
    /// prunes retained timestamps to the next non-empty schedule; tests
    /// can pass `false` for a full runtime reset.
    func stop(preserveAttemptTimestamps: Bool = true) {
        task?.cancel()
        task = nil
        activeIntervalsMs = [:]
        scheduleGeneration &+= 1
        if !preserveAttemptTimestamps {
            attemptTracker.prune(keepingSessionIds: [])
        }
    }

    #if DEBUG
    var activeIntervalsForTesting: [Int: Int] { activeIntervalsMs }
    var isRunningForTesting: Bool { task != nil }

    func recordAttemptForTesting(sessionId: Int, at date: Date) {
        attemptTracker.recordAttempt(sessionId: sessionId, at: date)
    }

    func dueSessionIdsForTesting(intervalsMs: [Int: Int], now: Date) -> [Int] {
        attemptTracker.dueSessionIds(intervalsMs: intervalsMs, now: now)
    }
    #endif
}
