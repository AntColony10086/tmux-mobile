import Foundation
import Observation
import SwiftUI

/// Current top-level UI state.
///
/// Conversation is no longer a separate screen — it's an inline accordion that
/// expands one row of the list. `expandedSessionId` on AppState tracks which
/// row is open (nil = collapsed list).
enum AppScreen: Equatable {
    case list
    case settings
}

/// Connection status as reported by the SSH layer.
enum ConnectionState: Equatable {
    case disconnected
    case connecting
    case connected
    case error(String)

    var isOnline: Bool {
        if case .connected = self { return true }
        return false
    }

    var errorMessage: String? {
        if case .error(let msg) = self { return msg }
        return nil
    }
}

/// One session's locally-cached scrollback history.
struct CachedHistory: Codable, Sendable {
    var lines: [String]
    var total: Int

    static let empty = CachedHistory(lines: [], total: 0)
}

/// The central observable application state, shared via the SwiftUI environment.
///
/// Owns the SSH client lifecycle, polling loops, error/offline handling, and cached data.
@MainActor
@Observable
final class AppState {
    static let shared = AppState()

    // MARK: - UI state

    var screen: AppScreen = .list
    /// Which session row (if any) is currently expanded into a conversation.
    /// nil = collapsed list view.
    var expandedSessionId: Int? = nil
    /// True iff the settings sheet is currently shown.
    var showSettings: Bool = false

    // MARK: - Connection / config

    var config: ConnectionConfig {
        didSet { config.save() }
    }
    /// Live connection state.
    var connection: ConnectionState = .disconnected
    /// Current backoff for reconnect attempts, in seconds. Capped at 30.
    private(set) var reconnectBackoff: TimeInterval = 5

    // MARK: - Cached data

    var sessions: [TmuxSession] = []
    /// Per-session in-memory history cache: sessionId -> CachedHistory.
    var history: [Int: CachedHistory] = [:]
    /// Last error message from `send` / `history`, surfaced briefly.
    var lastSendError: String?

    // MARK: - Composition (input bar)

    /// Text currently in the input field.
    var inputText: String = ""

    // MARK: - Tasks

    private var listPollTask: Task<Void, Never>?
    private var historyPollTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var started = false

    private let client = TmuxMobileClient()

    private init() {
        self.config = ConnectionConfig.load()
        // Populate cache from disk asynchronously after init.
        Task { [weak self] in
            guard let self else { return }
            if let cached = await StateCache.shared.loadSessions() {
                self.sessions = cached
            }
            let allHistory = await StateCache.shared.loadAllHistory()
            self.history = allHistory
        }
    }

    /// Begin the app lifecycle: try to connect (if config is usable) and start the list-poll loop.
    func start() {
        guard !started else { return }
        started = true
        observeAppLifecycle()
        if config.isUsable {
            Task { await self.connect() }
        }
    }

    /// Read the saved password from the Keychain, returning empty string if none.
    func currentPassword() -> String {
        (try? KeychainManager.shared.readPassword(for: keychainAccount())) ?? ""
    }

    /// Save the password to the Keychain.
    func savePassword(_ value: String) {
        try? KeychainManager.shared.savePassword(value, for: keychainAccount())
    }

    private func keychainAccount() -> String {
        "\(config.username)@\(config.host):\(config.port)"
    }

    // MARK: - Connection lifecycle

    /// Establish (or re-establish) the SSH connection.
    func connect() async {
        guard config.isUsable else {
            connection = .error("Connection details not configured")
            return
        }
        connection = .connecting
        let password = currentPassword()
        do {
            try await client.connect(config: config, password: password)
            connection = .connected
            reconnectBackoff = 5
            reconnectTask?.cancel()
            reconnectTask = nil
            startListPolling()
        } catch {
            connection = .error(error.localizedDescription)
            scheduleReconnect()
        }
    }

    /// Disconnect and stop all polling.
    func disconnect() async {
        listPollTask?.cancel()
        historyPollTask?.cancel()
        reconnectTask?.cancel()
        listPollTask = nil
        historyPollTask = nil
        reconnectTask = nil
        await client.disconnect()
        connection = .disconnected
    }

    /// Test the connection: try once and report success/failure but do NOT keep polling.
    /// Returns nil on success or an error description on failure.
    func testConnection() async -> String? {
        guard config.isUsable else { return "Connection details not configured" }
        let password = currentPassword()
        do {
            let probe = TmuxMobileClient()
            try await probe.connect(config: config, password: password)
            _ = try await probe.getSessions()
            await probe.disconnect()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func scheduleReconnect() {
        reconnectTask?.cancel()
        let delay = reconnectBackoff
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            self.reconnectBackoff = min(self.reconnectBackoff * 2, 30)
            await self.connect()
        }
    }

    // MARK: - Polling: list (State 1)

    func startListPolling() {
        listPollTask?.cancel()
        listPollTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                await self.pollListOnce()
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
    }

    private func pollListOnce() async {
        do {
            let response = try await client.getSessions()
            await applyGetResponse(response)
        } catch {
            await handleClientError(error)
        }
    }

    private func applyGetResponse(_ response: GetResponse) async {
        // Only mutate `sessions` when it actually changed — otherwise SwiftUI
        // re-renders the whole list every poll cycle (visible as flicker/jump
        // on the iPad even when the underlying tmux pane is idle).
        if self.sessions != response.sessions {
            self.sessions = response.sessions
            await StateCache.shared.saveSessions(response.sessions)
        }
        // Check for log rotation on any session.
        for session in response.sessions {
            if let cached = history[session.id], session.logTotalLines < cached.total {
                // Log rotated: drop cached history; the conversation-poll loop will refetch with --tail.
                history[session.id] = .empty
                await StateCache.shared.saveHistory(.empty, for: session.id)
            }
        }
        if !connection.isOnline {
            connection = .connected
            reconnectBackoff = 5
        }
    }

    private func handleClientError(_ error: Error) async {
        connection = .error(error.localizedDescription)
        listPollTask?.cancel()
        historyPollTask?.cancel()
        listPollTask = nil
        historyPollTask = nil
        await client.disconnect()
        scheduleReconnect()
    }

    // MARK: - Polling: conversation (State 2)

    /// Start polling history for the given session id. Stops any previous history poll.
    func startConversationPolling(sessionId: Int) {
        historyPollTask?.cancel()
        historyPollTask = Task { [weak self] in
            guard let self else { return }
            // Initial fetch: --tail if we have no cached history, else --since cached.total.
            await self.fetchInitialHistory(sessionId: sessionId)
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { break }
                await self.pollHistoryOnce(sessionId: sessionId)
            }
        }
    }

    func stopConversationPolling() {
        historyPollTask?.cancel()
        historyPollTask = nil
    }

    private func fetchInitialHistory(sessionId: Int) async {
        let cached = history[sessionId] ?? .empty
        do {
            let resp: HistoryResponse
            if cached.total > 0 {
                resp = try await client.history(sessionId: sessionId, since: cached.total)
            } else {
                resp = try await client.history(sessionId: sessionId, tail: config.historyTail)
            }
            await applyHistory(resp, for: sessionId, replace: cached.total == 0)
        } catch {
            await handleClientError(error)
        }
    }

    private func pollHistoryOnce(sessionId: Int) async {
        let cached = history[sessionId] ?? .empty
        do {
            let resp = try await client.history(sessionId: sessionId, since: cached.total)
            await applyHistory(resp, for: sessionId, replace: false)
        } catch {
            await handleClientError(error)
        }
    }

    private func applyHistory(_ resp: HistoryResponse, for sessionId: Int, replace: Bool) async {
        let existing = history[sessionId] ?? .empty
        // No-op poll: nothing to append AND total matches. Skip the assignment
        // entirely so SwiftUI doesn't repaint the scroll view every second.
        if !replace && resp.lines.isEmpty && resp.total == existing.total {
            if !connection.isOnline {
                connection = .connected
                reconnectBackoff = 5
            }
            return
        }
        var cached = replace ? CachedHistory.empty : existing
        if replace {
            cached.lines = resp.lines
        } else {
            cached.lines.append(contentsOf: resp.lines)
        }
        cached.total = resp.total
        // Cap lines in memory.
        let maxLines = max(config.historyTail * 2, 5_000)
        if cached.lines.count > maxLines {
            cached.lines.removeFirst(cached.lines.count - maxLines)
        }
        history[sessionId] = cached
        await StateCache.shared.saveHistory(cached, for: sessionId)
        if !connection.isOnline {
            connection = .connected
            reconnectBackoff = 5
        }
    }

    // MARK: - Send

    /// Send the current `inputText` to the given session, optionally appending Enter (per config).
    /// Clears `inputText` on success.
    func sendInput(to sessionId: Int) async {
        let text = inputText
        guard !text.isEmpty else { return }
        let withEnter = config.autoEnter
        do {
            try await client.send(sessionId: sessionId, text: text, withEnter: withEnter)
            self.inputText = ""
            self.lastSendError = nil
            // Force an immediate history poll for snappier feedback.
            Task { await self.pollHistoryOnce(sessionId: sessionId) }
        } catch {
            self.lastSendError = error.localizedDescription
            // A "session not found" usually means the server pruned the
            // session since we last refreshed. Pull fresh state so the UI
            // catches up and the user can see the dead session disappear.
            Task { await self.pollListOnce() }
        }
    }

    // MARK: - Session CRUD

    /// Create a new tmux session. Triggers an immediate state refresh on success.
    /// Returns nil on success, or an error message on failure.
    @discardableResult
    func createSession(name: String) async -> String? {
        guard !name.isEmpty else { return "Name is empty" }
        do {
            _ = try await client.createSession(name: name)
            await pollListOnce()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Kill a tmux session. Triggers an immediate state refresh on success.
    /// Returns nil on success, or an error message on failure.
    @discardableResult
    func killSession(id: Int) async -> String? {
        do {
            try await client.killSession(id: id)
            // Clean up local history cache for this session.
            history.removeValue(forKey: id)
            await StateCache.shared.clearHistory(for: id)
            // If we were viewing this session, collapse back to the list.
            if expandedSessionId == id {
                collapseSession()
            }
            await pollListOnce()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Rename a tmux session. Triggers an immediate state refresh on success.
    /// Returns nil on success, or an error message on failure.
    @discardableResult
    func renameSession(id: Int, newName: String) async -> String? {
        guard !newName.isEmpty else { return "Name is empty" }
        do {
            try await client.renameSession(id: id, newName: newName)
            await pollListOnce()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: - App lifecycle

    private func observeAppLifecycle() {
        let center = NotificationCenter.default
        Task { [weak self] in
            for await _ in center.notifications(named: UIApplication.didEnterBackgroundNotification) {
                await self?.didEnterBackground()
            }
        }
        Task { [weak self] in
            for await _ in center.notifications(named: UIApplication.willEnterForegroundNotification) {
                await self?.willEnterForeground()
            }
        }
    }

    private func didEnterBackground() async {
        listPollTask?.cancel()
        historyPollTask?.cancel()
        listPollTask = nil
        historyPollTask = nil
    }

    private func willEnterForeground() async {
        // Refresh on resume.
        if case .connected = connection {
            startListPolling()
            if let sessionId = expandedSessionId {
                startConversationPolling(sessionId: sessionId)
            }
        } else {
            await connect()
        }
    }

    // MARK: - Navigation helpers

    /// Expand a session row inline into a conversation view.
    func expandSession(_ sessionId: Int) {
        expandedSessionId = sessionId
        startConversationPolling(sessionId: sessionId)
    }

    /// Collapse the currently expanded conversation back to the list.
    func collapseSession() {
        stopConversationPolling()
        expandedSessionId = nil
    }
}
