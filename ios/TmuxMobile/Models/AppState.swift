import Foundation
import Observation
import SwiftUI

/// Current top-level UI state. The terminal view itself isn't a separate
/// screen — it expands inline from a list row when `activeKey` is set.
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

    /// The unified active session id, either tmux or direct shell. Drives
    /// drawer foreground vs list visibility.
    var activeKey: WarmKey? = nil

    /// Backward-compat alias — returns the tmux session id if active is tmux.
    /// Returns nil for direct-shell active sessions or no active session.
    /// Existing callers that only handle tmux can keep reading this.
    var activeTerminalId: Int? {
        activeKey?.tmuxSessionId
    }

    /// All warm terminal sessions, keyed by WarmKey. Each holds a live SSH
    /// PTY (tmux-attached or direct shell). No automatic LRU eviction —
    /// the user explicitly controls activation via the drawer dot.
    var warmTerminals: [WarmKey: TerminalSession] = [:]

    /// Most-recent prior `activeKey` for the ⇆ swap button (§ 7).
    /// Updated in `enter(_:)` whenever the active key changes.
    var previousActiveKey: WarmKey? = nil

    /// Per-warm-key last-entered timestamp. Used by `evictLeastRecentlyUsed`
    /// to pick a victim when the warm pool is at capacity (spec § 8).
    var lastEnteredAt: [WarmKey: Date] = [:]

    /// Activation order, oldest first. Stable from the moment a key is
    /// activated until it's deactivated — entering does NOT reorder.
    /// Used as the ZStack iteration order so warm terminals don't
    /// re-mount on switch.
    private(set) var activationOrder: [WarmKey] = []

    /// Backward-compat alias — only the tmux ids, drop direct shells.
    var warmOrder: [Int] {
        activationOrder.compactMap { $0.tmuxSessionId }
    }

    /// Backward-compat alias for code that still reads `expandedSessionId`.
    var expandedSessionId: Int? { activeTerminalId }

    /// The currently-displayed warm terminal, if any.
    var activeTerminal: TerminalSession? {
        guard let key = activeKey else { return nil }
        return warmTerminals[key]
    }

    /// The terminal that the bottom InputBar should write to. Popup
    /// wins when open; otherwise the active session. Mic / special keys
    /// / send all route through this.
    var targetTerminal: TerminalSession? {
        popupTerminal ?? activeTerminal
    }

    /// True iff the settings sheet is currently shown.
    var showSettings: Bool = false

    /// Sticky Ctrl modifier state. When true, the next character typed in
    /// the InputBar's text field is consumed and sent as a Ctrl+letter
    /// byte to the active PTY (instead of being inserted into the text).
    /// InputBar's interceptKey path consumes the keystroke and calls
    /// `markCtrlAutoDisarmed()` to clear this back to false.
    var ctrlArmed: Bool = false

    /// True while the active pane is believed to be in tmux copy-mode,
    /// entered by the scrollback gesture. Persisted across gestures so
    /// the gesture doesn't re-send `S-PageUp` (which jumps the viewport
    /// half a page) every time the user starts a new swipe. Cleared when
    /// composed input is sent or warm sessions are torn down. The
    /// scrollback gesture also calls `refreshInScrollback()` at the start
    /// of each gesture to catch out-of-band exits (user typed `q`, sent
    /// keys via the special-keys row, external tmux command, etc.).
    var inScrollback: Bool = false

    // MARK: - Connection / config

    var config: ConnectionConfig {
        didSet {
            config.save()
            // evictIfNeeded is a no-op now (explicit activation, spec § 3);
            // call retained in case LRU is ever restored.
            evictIfNeeded()
        }
    }
    /// Live connection state for the polling client.
    var connection: ConnectionState = .disconnected {
        didSet {
            // Purge browser cache whenever the connection drops or
            // errors out — cached files are tied to the live session
            // (spec § 5 of file-browser).
            switch connection {
            case .disconnected, .error:
                if case .connected = oldValue {
                    CacheJanitor.purge()
                }
            default:
                break
            }
        }
    }
    /// Current backoff for reconnect attempts, in seconds. Capped at 30.
    private(set) var reconnectBackoff: TimeInterval = 5

    // MARK: - Cached data

    var sessions: [TmuxSession] = []

    /// User-created direct SSH terminal rows (in-memory only — not
    /// persisted across app launches, per spec § 3 + 9).
    var directShells: [DirectShell] = []

    /// User-created file-browser sessions (spec § 1 of file-browser).
    /// In-memory only — not persisted across launches, like DirectShell.
    var browserSessions: [BrowserSession] = []

    /// Per-browser-session live state (current path, listings).
    /// Lifetime = `browserSessions`'s lifetime; cleaned up on removal.
    var browserStates: [UUID: BrowserState] = [:]

    /// Currently-open temporary SSH terminal popup, if any. Always
    /// direct-shell mode. Bound to a single tmux session — closes
    /// automatically when that session is no longer active. Spec § 4.
    var popupTerminal: TerminalSession? = nil

    /// Which tmux session id the popup is currently bound to. Used by
    /// auto-close paths. Nil iff popupTerminal is nil.
    var popupActiveForTmuxId: Int? = nil

    /// Card-menu rename target. DrawerListView observes and presents the
    /// rename sheet. Spec § 8 (grid card ⋯ menu).
    var pendingRename: DrawerEntry? = nil

    /// Card-menu delete-confirm target. DrawerListView observes and
    /// presents the kill alert. Spec § 8.
    var pendingKill: DrawerEntry? = nil

    /// Drives the "新建" confirmation dialog. Hoisted from DrawerListView
    /// so SessionGridView can trigger it without passing closures. Spec § 8.
    var showCreateTypeDialog: Bool = false

    // MARK: - Tasks

    private var reconnectTask: Task<Void, Never>?
    private var started = false

    private let client: SSHTmuxClient

    // MARK: - File transfer

    let transfers: TransferManager

    /// Last polled snapshot text per tmux session id (for grid thumbnails).
    var lastPreview: [Int: String] = [:]

    /// Backing store for the preview poller (nil until first access).
    /// `lazy` is incompatible with `@Observable`; use explicit optional + accessor.
    private var _previewPoller: TmuxPreviewPoller?

    /// Periodic poller for cold tmux sessions' thumbnails.
    private var previewPoller: TmuxPreviewPoller {
        if let existing = _previewPoller { return existing }
        let p = TmuxPreviewPoller(client: client)
        p.onPreview = { [weak self] sid, text in
            self?.lastPreview[sid] = text
        }
        _previewPoller = p
        return p
    }

    /// Per-session cwd cache: id → (path, fetchedAt). 30 s TTL.
    private var cwdCache: [Int: (path: String, fetchedAt: Date)] = [:]
    private static let cwdCacheTTL: TimeInterval = 30

    /// Returns the active pane's working directory for `id`, using a 30 s
    /// per-session cache to avoid redundant tmux round-trips.
    func paneCurrentPath(forSessionId id: Int) async -> String? {
        if let cached = cwdCache[id],
           Date().timeIntervalSince(cached.fetchedAt) < Self.cwdCacheTTL {
            return cached.path
        }
        do {
            let p = try await client.paneCurrentPath(forId: id)
            guard p.hasPrefix("/") else { return nil }
            cwdCache[id] = (p, Date())
            return p
        } catch {
            return nil
        }
    }

    /// Query tmux for the actual copy-mode state of the active session and
    /// sync `inScrollback` to it. Called by the scrollback gesture at the
    /// start of each drag so a stale flag (from out-of-band copy-mode
    /// exits) gets corrected before the loop starts sending scroll keys.
    /// Silent on failure — the cached flag stays as-is.
    func refreshInScrollback() async {
        guard let id = activeTerminalId else { return }
        guard let actually = try? await client.paneInMode(forId: id) else { return }
        if inScrollback != actually {
            inScrollback = actually
        }
    }

    /// Refresh the preview poller's session list. Called when:
    ///   - The home grid appears (activeKey transitions to nil).
    ///   - Sessions list changes.
    /// Pauses (stops the poller) when activeKey is non-nil. Polls
    /// ALL tmux sessions in the grid (warm + cold) so every card has
    /// an up-to-date thumbnail — no special-case for warm.
    func refreshPreviewPolling() {
        if activeKey != nil {
            previewPoller.stop()
            return
        }
        let allTmuxIds = sessions.map { $0.id }
        if allTmuxIds.isEmpty {
            previewPoller.stop()
        } else {
            previewPoller.start(sessionIds: allTmuxIds)
        }
    }

    private init() {
        var loaded = ConnectionConfig.load()
        Self.applyOneTimeKeyMigrations(into: &loaded)
        self.config = loaded
        // Build the SSH tmux client and wire the SFTP transfer stack to it.
        // Both share the same SSHTmuxClient (and therefore the same SSHTransport)
        // so SFTP reuses the live Citadel SSHClient rather than opening a second
        // connection. The factory only fires when a transfer actually starts.
        let tmuxClient = SSHTmuxClient()
        self.client = tmuxClient
        let sftpFactory = tmuxClient.makeSFTPFactory()
        let sftpClient = SFTPTransferClient(sshFactory: sftpFactory)
        self.transfers = TransferManager(sftp: sftpClient)
        // Populate session cache from disk asynchronously after init so the
        // list shows something even before the first poll completes.
        Task { [weak self] in
            guard let self else { return }
            if let cached = await StateCache.shared.loadSessions() {
                self.sessions = cached
            }
        }
    }

    /// One-shot migrations to the `inputBarKeys` array. Each migration is
    /// guarded by a UserDefaults flag so the user's intentional edits
    /// (e.g. removing a key) aren't undone the next launch.
    private static func applyOneTimeKeyMigrations(into config: inout ConnectionConfig) {
        let ud = UserDefaults.standard
        var didMutate = false

        // Migration: ensure a Backspace (⌫, byte 0x7F) is present once, so
        // users upgrading from a version without it get it added next to Tab.
        let backspaceFlag = "migration.inputBarKeys.backspace.v1"
        if !ud.bool(forKey: backspaceFlag) {
            if !config.inputBarKeys.contains(where: { $0.bytes == [0x7F] }) {
                let insertAt = min(2, config.inputBarKeys.count)
                config.inputBarKeys.insert(
                    CustomKey(label: "⌫", bytes: [0x7F]),
                    at: insertAt
                )
                didMutate = true
            }
            ud.set(true, forKey: backspaceFlag)
        }

        if didMutate {
            config.save()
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
                refreshPreviewPolling()
                autoWarmAllSessions(fresh)
            }
            if !connection.isOnline {
                connection = .connected
                reconnectBackoff = 5
            }
        } catch {
            await handleClientError(error)
        }
    }

    /// Per user request: every tmux session in the list gets a live
    /// SSH PTY attached automatically so each grid card stays
    /// real-time and tap-to-enter is instant. Already-warm sessions
    /// are skipped (idempotent). Tmux sessions that vanished from the
    /// fresh list have their warm sessions torn down.
    private func autoWarmAllSessions(_ fresh: [TmuxSession]) {
        let freshKeys = Set(fresh.map { WarmKey.tmux($0.id) })
        // Warm new sessions
        for s in fresh {
            let key = WarmKey.tmux(s.id)
            if warmTerminals[key] == nil {
                activate(key)
            }
        }
        // Tear down sessions no longer present
        for key in Array(warmTerminals.keys) {
            if case .tmux = key, !freshKeys.contains(key) {
                deactivate(key)
            }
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

    // MARK: - Direct shell CRUD

    /// Append a new direct-shell row to the drawer and immediately
    /// warm it (per user request — no manual activation step). The
    /// card's thumbnail starts showing PTY output as soon as the
    /// shell connects.
    @discardableResult
    func createDirectShell(name: String, cwd: String?) -> UUID {
        let shell = DirectShell(id: UUID(), name: name, initialCwd: cwd)
        directShells.append(shell)
        activate(.direct(shell.id))
        return shell.id
    }

    /// Remove a direct-shell row from the drawer. If it's currently
    /// active, the connection is torn down and the active foreground
    /// returns to the list.
    func removeDirectShell(id: UUID) {
        deactivate(.direct(id))
        directShells.removeAll { $0.id == id }
    }

    // MARK: - Browser session CRUD

    /// Create a new browser session at the given starting path. Returns
    /// the new session id. Spec § 2 of file-browser.
    @discardableResult
    func createBrowserSession(name: String, startingPath: String) -> UUID {
        let trimmed = startingPath.trimmingCharacters(in: .whitespaces)
        // SFTP doesn't expand `~`; resolve here so the listing call
        // gets an absolute path (otherwise Citadel throws Error 1).
        let path = expandTilde(trimmed.isEmpty ? "~" : trimmed)
        let session = BrowserSession(
            id: UUID(),
            name: name.isEmpty ? defaultBrowserName(for: path) : name,
            startingPath: path
        )
        browserSessions.append(session)
        browserStates[session.id] = BrowserState(id: session.id, startingPath: path)
        addToRecentBrowserPaths(path)
        return session.id
    }

    /// Resolve a leading `~` (or `~/...`) into an absolute path using
    /// the configured username — `/Users/<user>` on Mac servers,
    /// caller can edit the result if the server isn't macOS.
    private func expandTilde(_ path: String) -> String {
        guard path == "~" || path.hasPrefix("~/") else { return path }
        let user = config.username.trimmingCharacters(in: .whitespaces)
        guard !user.isEmpty else { return "/" }
        let home = "/Users/\(user)"
        if path == "~" { return home }
        return home + path.dropFirst(1)   // "~/foo" → "/Users/u/foo"
    }

    /// Remove a browser session and its live state.
    func removeBrowserSession(id: UUID) {
        browserSessions.removeAll { $0.id == id }
        browserStates.removeValue(forKey: id)
        let key = WarmKey.browser(id)
        warmTerminals.removeValue(forKey: key)
        if activeKey == key { activeKey = nil }
        if previousActiveKey == key { previousActiveKey = nil }
        lastEnteredAt.removeValue(forKey: key)
    }

    private func defaultBrowserName(for path: String) -> String {
        let trimmed = path.hasSuffix("/") && path.count > 1
            ? String(path.dropLast())
            : path
        let last = (trimmed as NSString).lastPathComponent
        return last.isEmpty ? path : last
    }

    private func addToRecentBrowserPaths(_ path: String) {
        var recent = config.recentBrowserPaths
        recent.removeAll { $0 == path }
        recent.insert(path, at: 0)
        if recent.count > 10 { recent = Array(recent.prefix(10)) }
        config.recentBrowserPaths = recent
    }

    // MARK: - Popup terminal

    /// Open a temporary direct-shell popup over the current tmux
    /// session. Reads `pane_current_path` so the shell lands in the
    /// same directory. No-op if active is not a tmux session, or if
    /// a popup is already open.
    func openPopupFromCurrentTmux() async {
        guard let tmuxId = activeKey?.tmuxSessionId else { return }
        guard popupTerminal == nil else { return }

        let path = await paneCurrentPath(forSessionId: tmuxId)
        let session = TerminalSession(
            mode: .directShell(initialCwd: path),
            config: config,
            password: currentPassword()
        )
        session.onClose = { [weak self] _ in
            self?.closePopup()
        }
        popupTerminal = session
        popupActiveForTmuxId = tmuxId
    }

    /// Tear down the popup. Idempotent.
    func closePopup() {
        popupTerminal?.close()
        popupTerminal = nil
        popupActiveForTmuxId = nil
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
        // Keep warm sessions alive. iOS will eventually close their TCP
        // sockets while suspended; when that happens, each TerminalSession
        // fires its onClose handler and cleans itself out of warmTerminals.
        // If the user returns to the foreground before iOS reclaims them,
        // the PTYs are still live and re-entering is instant. Resources
        // are limited to whatever iOS allows a suspended app to hold.
    }

    private func willEnterForeground() async {
        if case .connected = connection {
            await refreshList()
        } else {
            await connect()
        }
    }

    // MARK: - Terminal lifecycle (warm pool)

    /// Legacy: bring a tmux session to the foreground (auto-warming if
    /// needed). Phase 3.2 deprecates this in favour of activate/enter.
    func expandSession(_ sessionId: Int) {
        let key = WarmKey.tmux(sessionId)
        if activeKey == key { return }
        if warmTerminals[key] != nil {
            activeKey = key
            return
        }
        let session = TerminalSession(
            mode: .tmuxAttach(sessionId: sessionId),
            config: config,
            password: currentPassword()
        )
        session.tmuxClient = client   // needed by fetchOlderHistory (spec § 2)
        session.onClose = { [weak self] _ in
            guard let self else { return }
            self.warmTerminals.removeValue(forKey: key)
            self.activationOrder.removeAll { $0 == key }
            if self.activeKey == key {
                self.activeKey = nil
            }
            if self.previousActiveKey == key {
                self.previousActiveKey = nil
            }
            self.lastEnteredAt.removeValue(forKey: key)
        }
        warmTerminals[key] = session
        activationOrder.append(key)
        activeKey = key
        evictIfNeeded()
    }

    /// Open a warm PTY for the given key. Idempotent — if already warm,
    /// does nothing. Does NOT bring the session to the foreground (use
    /// `enter` for that).
    ///
    /// For tmux: opens an SSH PTY and runs `tmux attach`.
    /// For direct: opens an SSH PTY, runs `cd <initialCwd>; clear` if set.
    func activate(_ key: WarmKey) {
        if warmTerminals[key] != nil { return }

        // Browser sessions are wired in P6-T4; no TerminalSession needed.
        guard !key.isBrowser else { return }

        let mode: TerminalMode
        switch key {
        case .tmux(let sid):
            mode = .tmuxAttach(sessionId: sid)
        case .direct(let id):
            let shell = directShells.first(where: { $0.id == id })
            mode = .directShell(initialCwd: shell?.initialCwd)
        case .browser:
            return  // unreachable — guarded above; silences exhaustiveness warning
        }

        let session = TerminalSession(mode: mode, config: config, password: currentPassword())
        if case .tmuxAttach = mode {
            session.tmuxClient = client   // needed by fetchOlderHistory (spec § 2)
        }
        session.onClose = { [weak self] _ in
            guard let self else { return }
            self.warmTerminals.removeValue(forKey: key)
            self.activationOrder.removeAll { $0 == key }
            if let tmuxId = key.tmuxSessionId, self.popupActiveForTmuxId == tmuxId {
                self.closePopup()
            }
            if self.activeKey == key {
                self.activeKey = nil
            }
            if self.previousActiveKey == key {
                self.previousActiveKey = nil
            }
            self.lastEnteredAt.removeValue(forKey: key)
        }
        warmTerminals[key] = session
        activationOrder.append(key)
    }

    /// Bring an already-activated key to the foreground. If not activated,
    /// no-op (UI is expected to gate this — a tap on an unactivated row
    /// shows the "activate first" hint).
    func enter(_ key: WarmKey) {
        let isWarm: Bool
        switch key {
        case .browser(let id): isWarm = browserStates[id] != nil
        default:               isWarm = warmTerminals[key] != nil
        }
        guard isWarm else { return }
        // Auto-close popup if we're switching away from its tmux host.
        if let tmuxId = popupActiveForTmuxId, key.tmuxSessionId != tmuxId {
            closePopup()
        }
        if let current = activeKey, current != key {
            previousActiveKey = current
        }
        activeKey = key
        lastEnteredAt[key] = Date()
        refreshPreviewPolling()
    }

    /// Tap-on-card flow (§ 8): activate-with-evict + enter. If the key is
    /// already warm, just enter. If not, LRU-evict when at the warm cap
    /// then activate. Final step is always `enter(key)`.
    /// Browser keys bypass the PTY warming path entirely — no TerminalSession
    /// is needed; entering is sufficient since browserStates already exists.
    func tapCard(_ key: WarmKey) {
        if case .browser = key {
            enter(key)
            return
        }
        if warmTerminals[key] == nil {
            if warmTerminals.count >= config.maxWarmSessions {
                evictLeastRecentlyUsed()
            }
            activate(key)
        }
        enter(key)
    }

    /// Reorder cards: move `source` to immediately precede `destination`
    /// in the persistent cardOrder. Both args are encoded WarmKey strings.
    /// Spec § 8 (drag-to-reorder).
    func moveCard(from source: String, to destination: String) {
        guard source != destination else { return }
        var order = config.cardOrder

        // Ensure both ids are present in the order list (append if new).
        let allKeys = sessions.map { WarmKey.tmux($0.id).encodedString } +
                      directShells.map { WarmKey.direct($0.id).encodedString }
        for k in allKeys where !order.contains(k) {
            order.append(k)
        }

        // Remove source, then insert before destination.
        order.removeAll { $0 == source }
        if let destIdx = order.firstIndex(of: destination) {
            order.insert(source, at: destIdx)
        } else {
            order.append(source)
        }
        config.cardOrder = order
        Haptics.commit()
    }

    /// Swap to the previous active session (⇆ button, spec § 7).
    /// No-op if `previousActiveKey` is nil or no longer warm/alive.
    func swapToPrevious() {
        guard let prev = previousActiveKey else { return }
        let isAlive: Bool
        switch prev {
        case .browser(let id): isAlive = browserStates[id] != nil
        default:               isAlive = warmTerminals[prev] != nil
        }
        guard isAlive else { return }
        enter(prev)
    }

    /// Evict the least-recently-used warm session that is neither the
    /// active nor the previous session (spec § 8).
    func evictLeastRecentlyUsed() {
        var protected: Set<WarmKey> = []
        if let active = activeKey { protected.insert(active) }
        if let previous = previousActiveKey { protected.insert(previous) }
        let candidates = warmTerminals.keys.filter { !protected.contains($0) }
        guard let victim = candidates.min(by: { (a, b) in
            let ta = lastEnteredAt[a] ?? .distantPast
            let tb = lastEnteredAt[b] ?? .distantPast
            return ta < tb
        }) else { return }
        deactivate(victim)
    }

    /// Hide the active session (return to list). Warm pool untouched.
    func collapseToList() {
        if popupTerminal != nil {
            closePopup()
        }
        activeKey = nil
        refreshPreviewPolling()
    }

    /// Toggle the sticky Ctrl modifier. Highlights the Ctrl button in the
    /// InputBar; the next character typed in the text view is intercepted
    /// and sent as Ctrl+letter.
    func toggleCtrl() {
        ctrlArmed.toggle()
    }

    /// Called after a Ctrl+letter has been emitted to disarm the modifier.
    func markCtrlAutoDisarmed() {
        if ctrlArmed { ctrlArmed = false }
    }

    /// Tear down a specific warm session by tmux id. Delegates to
    /// `deactivate(.tmux(id))`. Kept for back-compat with existing
    /// callers (e.g., killSession follow-up).
    func closeWarm(_ sessionId: Int) {
        deactivate(.tmux(sessionId))
    }

    /// Tear down a specific warm session by WarmKey. Closes the SSH PTY
    /// but does NOT kill any tmux session on the server. If the closed
    /// key was the foreground, returns to list view.
    func deactivate(_ key: WarmKey) {
        guard let t = warmTerminals[key] else { return }
        t.close()
        warmTerminals.removeValue(forKey: key)
        activationOrder.removeAll { $0 == key }
        if let tmuxId = key.tmuxSessionId, popupActiveForTmuxId == tmuxId {
            closePopup()
        }
        if activeKey == key {
            activeKey = nil
        }
        if previousActiveKey == key {
            previousActiveKey = nil
        }
        lastEnteredAt.removeValue(forKey: key)
    }

    /// True iff a tmux session has a live warm PTY attached.
    func isWarm(_ sessionId: Int) -> Bool {
        warmTerminals[.tmux(sessionId)] != nil
    }

    /// True iff any key (tmux or direct) is currently warm.
    func isWarm(_ key: WarmKey) -> Bool {
        warmTerminals[key] != nil
    }

    /// LRU eviction was used while warm-pool was implicit; with explicit
    /// activation (spec § 3) the user decides what's warm. Kept as a
    /// no-op to avoid breaking existing call sites — remove in a
    /// follow-up clean.
    private func evictIfNeeded() {
        // Intentional no-op; see spec § 3 / 9.
    }

    private func tearDownAllWarm() {
        closePopup()
        for (_, t) in warmTerminals { t.close() }
        warmTerminals.removeAll()
        activationOrder.removeAll()
        activeKey = nil
        previousActiveKey = nil
        lastEnteredAt.removeAll()
        inScrollback = false
    }
}
