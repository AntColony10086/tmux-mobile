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
    /// Composition state for the input bar. Bound to its text field.
    var inputText: String = ""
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

    private var reconnectTask: Task<Void, Never>?
    private var started = false

    private let client = SSHTmuxClient()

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
            await refreshList()
        } catch {
            connection = .error(error.localizedDescription)
            scheduleReconnect()
        }
    }

    /// Disconnect and stop all polling. Also tears down any active terminal.
    func disconnect() async {
        reconnectTask?.cancel()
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
            let probe = SSHTmuxClient()
            try await probe.connect(config: config, password: password)
            _ = try await probe.listSessions()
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

    /// Pull the live session list from the Mac via `tmux ls` (no daemon).
    /// Cheap enough to call on demand: pull-to-refresh, app foreground, etc.
    func refreshList() async {
        await pollListOnce()
    }

    private func pollListOnce() async {
        do {
            let fresh = try await client.listSessions()
            if self.sessions != fresh {
                self.sessions = fresh
                await StateCache.shared.saveSessions(fresh)
            }
            if !connection.isOnline {
                connection = .connected
                reconnectBackoff = 5
            }
        } catch {
            await handleClientError(error)
        }
    }

    private func handleClientError(_ error: Error) async {
        connection = .error(error.localizedDescription)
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

    // MARK: - Input bar

    /// Send the composed `inputText` into the active terminal's PTY.
    /// Optionally appends a newline (per `config.autoEnter`). Clears the
    /// field after the bytes have been dispatched. No-op (and preserves the
    /// composition) if there's no active terminal, the terminal isn't ready
    /// yet, or the text is empty.
    func sendInputToActiveTerminal() {
        guard let t = activeTerminal, t.isReady, !inputText.isEmpty else { return }
        // Use CR (0x0D), not LF — CR is what the Enter key sends, and the PTY
        // line discipline maps it to "submit". LF on a raw PTY shows up as a
        // bare newline inside whatever's running (shell, vim, ssh, ...).
        let payload = config.autoEnter ? inputText + "\r" : inputText
        t.write(ArraySlice(Array(payload.utf8)))
        inputText = ""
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
        // Tear down the live PTY so we're not holding an open SSH channel
        // in the background. Re-entering the session reattaches with a
        // fresh repaint.
        if activeTerminal != nil {
            collapseSession()
        }
    }

    private func willEnterForeground() async {
        if case .connected = connection {
            await refreshList()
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

    /// Switch the live terminal to another session. Closes the current PTY
    /// and opens a new one for `newId`. The view layer relies on
    /// `expandedSessionId` being part of `TerminalHostView`'s SwiftUI identity
    /// so the underlying UIView is rebuilt for the new session.
    func switchTo(_ newId: Int) {
        guard newId != expandedSessionId else { return }
        expandSession(newId)   // expandSession already collapses any prior terminal
    }
}
