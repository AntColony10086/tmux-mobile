import Foundation
import Observation
import SwiftUI

/// Current top-level UI state. The terminal view itself isn't a separate
/// screen — it expands inline from a list row when `activeTerminalId` is set.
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
/// reconnect backoff, and the warm pool of TerminalSessions. The polling SSH
/// connection and each TerminalSession's PTY are independent connections.
@MainActor
@Observable
final class AppState {
    static let shared = AppState()

    // MARK: - UI state

    var screen: AppScreen = .list

    /// The session whose terminal is currently in the foreground, or nil to
    /// show the list. Switching this between two ids that are both warm is
    /// instant — the underlying SwiftTerm views stay alive in a ZStack.
    var activeTerminalId: Int? = nil

    /// All warm terminal sessions, keyed by sessionId. Each holds a live SSH
    /// PTY attached to its tmux session. Up to `config.maxWarmSessions` of
    /// these can be live; older non-active ones are evicted (closed) when
    /// the limit is exceeded.
    var warmTerminals: [Int: TerminalSession] = [:]

    /// LRU order, oldest first. Used both for eviction and as the stable
    /// iteration order when rendering the warm pool's SwiftTerm views in a
    /// ZStack.
    private(set) var warmOrder: [Int] = []

    /// Backward-compat alias for code that still reads `expandedSessionId`.
    var expandedSessionId: Int? { activeTerminalId }

    /// The currently-displayed warm terminal, if any.
    var activeTerminal: TerminalSession? {
        guard let id = activeTerminalId else { return nil }
        return warmTerminals[id]
    }

    /// Composition state for the input bar. Bound to its text field.
    var inputText: String = ""
    /// True iff the settings sheet is currently shown.
    var showSettings: Bool = false

    /// Whether the soft keyboard should be open when the next session
    /// becomes active. Captured at the moment of switch/collapse so that
    /// switching between sessions preserves the previous keyboard state
    /// instead of always popping the keyboard back up.
    /// Default true so the very first session entry pops the keyboard.
    var keyboardShouldBeUpAfterSwitch: Bool = true

    /// Mirror of the currently-active TerminalView's Ctrl sticky modifier,
    /// used to highlight the Ctrl button in InputBar. The actual modifier
    /// state lives on SwiftTerm's view; this is updated by InputBar tap and
    /// reset via the `.terminalViewControlModifierReset` notification.
    var ctrlArmed: Bool = false

    /// Closure installed by the active TerminalHostView so the input bar
    /// can flip SwiftTerm's `controlModifier` without AppState having to
    /// import SwiftTerm. Latest writer wins (ForEach iterates `warmOrder`
    /// in LRU order so the active terminal's view writes last).
    var setActiveTerminalCtrl: ((Bool) -> Void)? = nil

    // MARK: - Connection / config

    var config: ConnectionConfig {
        didSet {
            config.save()
            // If the user lowered the limit, evict now.
            evictIfNeeded()
        }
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

    /// Disconnect everything: polling client + all warm terminals.
    func disconnect() async {
        reconnectTask?.cancel()
        reconnectTask = nil
        tearDownAllWarm()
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

    /// Kill a tmux session. Drops the warm-pool entry if one exists for it.
    /// Returns nil on success, or an error message on failure.
    @discardableResult
    func killSession(id: Int) async -> String? {
        do {
            try await client.killSession(id: id)
            closeWarm(id)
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
        // Tear down all warm sessions so we're not holding open SSH channels
        // while suspended. Re-entering a session reattaches with a fresh
        // repaint. The user returns to the list view.
        tearDownAllWarm()
    }

    private func willEnterForeground() async {
        if case .connected = connection {
            await refreshList()
        } else {
            await connect()
        }
    }

    // MARK: - Terminal lifecycle (warm pool)

    /// Bring a session into the foreground. If it's already warm, switches
    /// instantly (no SSH reconnect). Otherwise creates a new TerminalSession,
    /// adds it to the pool, and evicts the oldest non-active entry if we're
    /// over `config.maxWarmSessions`.
    func expandSession(_ sessionId: Int) {
        if activeTerminalId == sessionId { return }
        // Capture the current keyboard state if we're switching between
        // sessions (not on the very first entry, where we want the default
        // true so the keyboard pops up).
        if activeTerminalId != nil {
            keyboardShouldBeUpAfterSwitch = isAnyKeyboardFirstResponderUp()
        }
        if warmTerminals[sessionId] != nil {
            activeTerminalId = sessionId
            touchLRU(sessionId)
            return
        }
        let session = TerminalSession(
            sessionId: sessionId,
            config: config,
            password: currentPassword()
        )
        session.onClose = { [weak self] _ in
            guard let self else { return }
            self.warmTerminals.removeValue(forKey: sessionId)
            self.warmOrder.removeAll { $0 == sessionId }
            if self.activeTerminalId == sessionId {
                self.activeTerminalId = nil
            }
        }
        warmTerminals[sessionId] = session
        warmOrder.append(sessionId)
        activeTerminalId = sessionId
        evictIfNeeded()
    }

    /// Hide the terminal foreground (return to list). The active session
    /// stays warm in the pool — re-entering is instant.
    func collapseSession() {
        // Snapshot keyboard state so re-entering preserves it.
        keyboardShouldBeUpAfterSwitch = isAnyKeyboardFirstResponderUp()
        activeTerminalId = nil
    }

    /// Toggle the sticky Ctrl modifier on the active terminal. UI mirrors
    /// the new armed state immediately; SwiftTerm auto-disarms after the
    /// next keystroke and posts `.terminalViewControlModifierReset`, which
    /// `markCtrlAutoDisarmed` consumes.
    func toggleCtrl() {
        ctrlArmed.toggle()
        setActiveTerminalCtrl?(ctrlArmed)
    }

    /// Called by TerminalHostView on `.terminalViewControlModifierReset`.
    func markCtrlAutoDisarmed() {
        if ctrlArmed { ctrlArmed = false }
    }

    /// True iff any view in the app currently holds first responder
    /// (i.e. the soft keyboard is up). Walks the window's view tree.
    private func isAnyKeyboardFirstResponderUp() -> Bool {
        for scene in UIApplication.shared.connectedScenes {
            guard let ws = scene as? UIWindowScene else { continue }
            for w in ws.windows {
                if Self.findFirstResponder(in: w) != nil { return true }
            }
        }
        return false
    }

    private static func findFirstResponder(in view: UIView) -> UIResponder? {
        if view.isFirstResponder { return view }
        for sub in view.subviews {
            if let r = findFirstResponder(in: sub) { return r }
        }
        return nil
    }

    /// Tear down a specific warm session. Closes the SSH PTY but does NOT
    /// kill the tmux session on the Mac — you can still re-attach later by
    /// tapping the row again.
    func closeWarm(_ sessionId: Int) {
        guard let t = warmTerminals[sessionId] else { return }
        t.close()
        warmTerminals.removeValue(forKey: sessionId)
        warmOrder.removeAll { $0 == sessionId }
        if activeTerminalId == sessionId {
            activeTerminalId = nil
        }
    }

    /// Switch the foreground to another session — instant if it's already
    /// warm, otherwise reattach.
    func switchTo(_ newId: Int) {
        expandSession(newId)
    }

    /// Returns true iff a session has a live warm PTY attached.
    func isWarm(_ sessionId: Int) -> Bool {
        warmTerminals[sessionId] != nil
    }

    private func touchLRU(_ id: Int) {
        warmOrder.removeAll { $0 == id }
        warmOrder.append(id)
    }

    private func evictIfNeeded() {
        let limit = max(1, config.maxWarmSessions)
        while warmTerminals.count > limit {
            // Drop the oldest entry that isn't currently in the foreground.
            guard let oldest = warmOrder.first(where: { $0 != activeTerminalId }) else { break }
            closeWarm(oldest)
        }
    }

    private func tearDownAllWarm() {
        for (_, t) in warmTerminals { t.close() }
        warmTerminals.removeAll()
        warmOrder.removeAll()
        activeTerminalId = nil
    }
}
