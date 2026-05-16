import Foundation
import Observation
import SwiftUI

/// Current top-level UI state. The terminal view itself isn't a separate
/// screen — it expands inline from a list row when `expandedSessionId` is set.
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

/// The central observable application state, shared via the SwiftUI environment.
///
/// Owns the SSH polling client lifecycle (used to fetch the session list), the
/// reconnect backoff, and the currently-attached terminal session. The PTY
/// terminal runs on a separate SSH connection — see TerminalSession.
@MainActor
@Observable
final class AppState {
    static let shared = AppState()

    // MARK: - UI state

    var screen: AppScreen = .list
    /// Which session row (if any) is currently expanded into a live terminal.
    var expandedSessionId: Int? = nil
    /// The live PTY for the currently-expanded session. nil when collapsed.
    var activeTerminal: TerminalSession? = nil
    /// True iff the settings sheet is currently shown.
    var showSettings: Bool = false

    // MARK: - Connection / config

    var config: ConnectionConfig {
        didSet { config.save() }
    }
    /// Live connection state for the polling client.
    var connection: ConnectionState = .disconnected
    /// Current backoff for reconnect attempts, in seconds. Capped at 30.
    private(set) var reconnectBackoff: TimeInterval = 5

    // MARK: - Cached data

    var sessions: [TmuxSession] = []

    // MARK: - Tasks

    private var listPollTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var started = false

    private let client = TmuxMobileClient()

    private init() {
        self.config = ConnectionConfig.load()
        // Populate session cache from disk asynchronously after init so the
        // list shows something even before the first poll completes.
        Task { [weak self] in
            guard let self else { return }
            if let cached = await StateCache.shared.loadSessions() {
                self.sessions = cached
            }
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

    /// Establish (or re-establish) the SSH polling connection.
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

    /// Disconnect and stop all polling. Also tears down any active terminal.
    func disconnect() async {
        listPollTask?.cancel()
        reconnectTask?.cancel()
        listPollTask = nil
        reconnectTask = nil
        if activeTerminal != nil {
            collapseSession()
        }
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

    // MARK: - Polling: session list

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
        // re-renders the whole list every poll cycle (visible as flicker on
        // the iPad even when the underlying tmux pane is idle).
        if self.sessions != response.sessions {
            self.sessions = response.sessions
            await StateCache.shared.saveSessions(response.sessions)
        }
        if !connection.isOnline {
            connection = .connected
            reconnectBackoff = 5
        }
    }

    private func handleClientError(_ error: Error) async {
        connection = .error(error.localizedDescription)
        listPollTask?.cancel()
        listPollTask = nil
        await client.disconnect()
        scheduleReconnect()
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
        listPollTask = nil
        // Tear down the live terminal so we're not holding an open PTY in the
        // background. Re-entering the session reattaches with a fresh repaint.
        if activeTerminal != nil {
            collapseSession()
        }
    }

    private func willEnterForeground() async {
        if case .connected = connection {
            startListPolling()
        } else {
            await connect()
        }
    }

    // MARK: - Terminal lifecycle

    /// Expand a row into a live terminal. Creates a TerminalSession; the view
    /// layer calls `session.start(cols:rows:)` once it has measured the
    /// terminal's pixel size.
    func expandSession(_ sessionId: Int) {
        if expandedSessionId == sessionId { return }
        // Replace any previous expansion.
        if activeTerminal != nil {
            collapseSession()
        }
        let session = TerminalSession(
            sessionId: sessionId,
            config: config,
            password: currentPassword()
        )
        session.onClose = { [weak self] _ in
            guard let self else { return }
            // If this is still the current terminal, collapse the row.
            if self.expandedSessionId == sessionId {
                self.activeTerminal = nil
                self.expandedSessionId = nil
            }
        }
        activeTerminal = session
        expandedSessionId = sessionId
    }

    /// Tear down the active terminal and collapse back to the list.
    func collapseSession() {
        activeTerminal?.close()
        activeTerminal = nil
        expandedSessionId = nil
    }
}
