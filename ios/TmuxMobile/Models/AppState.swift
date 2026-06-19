import Foundation
import Observation
import SwiftUI
import Citadel

/// Current top-level UI state.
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
}

struct SendFailureNotice: Equatable, Identifiable {
    let id = UUID()
    let message: String
    let targetKey: WarmKey?

    init(message: String, targetKey: WarmKey?) {
        self.message = message
        self.targetKey = targetKey
    }
}

private struct SendFailureTarget: Hashable, Sendable {
    let key: WarmKey?
}

/// The central observable application state, shared via the SwiftUI environment.
///
/// Owns the SSH host list, tab pool, warm terminal sessions, file transfers,
/// and browser sessions.
@MainActor
@Observable
final class AppState {
    static let shared = AppState()

    // MARK: - UI state

    var screen: AppScreen = .list

    /// The currently active tab or browser session. When nil, the home
    /// host list is visible.
    var activeKey: WarmKey? = nil

    /// All warm terminal sessions, keyed by WarmKey.
    var warmTerminals: [WarmKey: TerminalSession] = [:]

    /// Activation order, oldest first. Stable from the moment a key is
    /// activated until it's deactivated.
    private(set) var activationOrder: [WarmKey] = []

    /// Whether the full drawer (terminal + toolbar) is visible.
    var drawerExpanded: Bool = false

    /// Most-recent prior `activeKey` for fast switching.
    var previousActiveKey: WarmKey? = nil

    /// Per-warm-key last-entered timestamp for LRU eviction.
    var lastEnteredAt: [WarmKey: Date] = [:]

    /// Live-measured frame of the active terminal's bounds.
    var measuredHostTerminalSize: CGSize? = nil

    /// The currently-displayed warm terminal, if any.
    var activeTerminal: TerminalSession? {
        guard let key = activeKey else { return nil }
        return warmTerminals[key]
    }

    /// The terminal that the bottom toolbar should write to.
    var targetTerminal: TerminalSession? {
        activeTerminal
    }

    /// True iff the settings sheet is currently shown.
    var showSettings: Bool = false

    /// Sticky Ctrl modifier state.
    var ctrlArmed: Bool = false

    // MARK: - Connection / config

    var config: ConnectionConfig {
        didSet {
            #if DEBUG
            if !suppressConfigSaveForTesting { config.save() }
            #else
            config.save()
            #endif
            evictIfNeeded()
        }
    }

    // MARK: - SSH hosts

    /// Saved SSH hosts (from persisted config).
    var savedHosts: [SSHHost] {
        get { config.savedHosts }
        set {
            var cfg = config
            cfg.savedHosts = newValue
            config = cfg
        }
    }

    /// All open tabs (in-memory, not persisted).
    var tabs: [SSHTab] = []

    // MARK: - Browser sessions

    var browserSessions: [BrowserSession] = []
    var browserStates: [UUID: BrowserState] = [:]

    // MARK: - Send failure tracking

    private var sendFailureNotices: [SendFailureTarget: SendFailureNotice] = [:]

    var currentSendTargetKey: WarmKey? { activeKey }
    private var currentSendFailureTarget: SendFailureTarget {
        SendFailureTarget(key: currentSendTargetKey)
    }

    var visibleSendFailureNotice: SendFailureNotice? {
        sendFailureNotices[currentSendFailureTarget]
    }

    // MARK: - Row action state

    var pendingRename: DrawerEntry? = nil
    var pendingKill: DrawerEntry? = nil
    var showCreateTypeDialog: Bool = false
    var showNewBrowserSheet: Bool = false

    // MARK: - File transfer

    let transfers: TransferManager

    // MARK: - DEBUG

    #if DEBUG
    private var suppressConfigSaveForTesting: Bool = false
    var terminalSessionFactoryForTesting: ((TerminalMode, String, Int, String, String) -> TerminalSession)?
    #endif

    // MARK: - Init

    private init() {
        var loaded = ConnectionConfig.load()
        Self.applyOneTimeKeyMigrations(into: &loaded)
        self.config = loaded
        // Wire SFTP with a host-based factory so file transfers open their
        // own SSH connection per transfer session.
        let sftpClient = SFTPTransferClient(sshFactory: { @MainActor in
            guard let host = AppState.shared.activeHost,
                  !host.host.isEmpty,
                  !host.username.isEmpty else {
                throw SSHError.notConnected
            }
            let password = AppState.shared.password(for: host)
            return try await Citadel.SSHClient.connect(
                host: host.host,
                port: host.port,
                authenticationMethod: .passwordBased(
                    username: host.username,
                    password: password
                ),
                hostKeyValidator: .acceptAnything(),
                reconnect: .never,
                algorithms: .all
            )
        })
        self.transfers = TransferManager(sftp: sftpClient)
    }

    /// One-shot key migrations. Each guarded by a UserDefaults flag so
    /// intentional user edits aren't undone.
    private static func applyOneTimeKeyMigrations(into config: inout ConnectionConfig) {
        let ud = UserDefaults.standard
        var didMutate = false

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

        if didMutate { config.save() }
    }

    // MARK: - App lifecycle

    func start() {
        guard !started else { return }
        started = true
        observeAppLifecycle()
    }
    private var started = false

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
        // Keep warm sessions alive; iOS may reclaim sockets while suspended.
    }

    private func willEnterForeground() async {
        // Tabs retain their own PTYs; reconnection is per-tab if needed.
    }

    // MARK: - Host CRUD

    func addHost(_ host: SSHHost) {
        savedHosts.append(host)
    }

    func updateHost(_ host: SSHHost) {
        if let idx = savedHosts.firstIndex(where: { $0.id == host.id }) {
            savedHosts[idx] = host
        }
    }

    func removeHost(_ host: SSHHost) {
        // Close all tabs belonging to this host.
        let hostTabs = tabs.filter { $0.hostId == host.id }
        for tab in hostTabs {
            closeTabInternal(tab)
        }
        savedHosts.removeAll { $0.id == host.id }
    }

    func host(for id: UUID) -> SSHHost? {
        savedHosts.first { $0.id == id }
    }

    /// The host owning the currently active tab, if any.
    var activeHost: SSHHost? {
        guard let tabId = activeKey?.directTabId,
              let tab = tabs.first(where: { $0.id == tabId }),
              let host = host(for: tab.hostId) else { return nil }
        return host
    }

    // MARK: - Keychain (per-host passwords)

    func password(for host: SSHHost) -> String {
        (try? KeychainManager.shared.readPassword(for: host.keychainAccount)) ?? ""
    }

    func savePassword(_ value: String, for host: SSHHost) {
        try? KeychainManager.shared.savePassword(value, for: host.keychainAccount)
    }

    // MARK: - Tab management

    /// Open a new terminal tab for the given host and enter its foreground
    /// drawer. The PTY starts after TerminalHostView reports its real size.
    func connectToHost(_ host: SSHHost) {
        let tab = SSHTab(
            hostId: host.id,
            label: host.label,
            initialCwd: host.initialCwd
        )
        tabs.append(tab)
        let key = WarmKey.direct(tab.id)
        activateTab(key, host: host, cwd: tab.initialCwd)
        enter(key)
        drawerExpanded = true
    }

    /// Open an additional tab on the same host. Does NOT switch to it.
    @discardableResult
    func openNewTab(for host: SSHHost) -> SSHTab {
        let tab = SSHTab(hostId: host.id, label: host.label)
        tabs.append(tab)
        return tab
    }

    /// Open a new tab and immediately switch to it.
    func openAndEnterNewTab(for host: SSHHost) {
        let tab = openNewTab(for: host)
        let key = WarmKey.direct(tab.id)
        activateTab(key, host: host, cwd: nil)
        enter(key)
    }

    /// Close a tab and tear down its PTY. If it was the active tab, switch
    /// to another tab or collapse to list.
    func closeTab(_ tab: SSHTab) {
        closeTabInternal(tab)
    }

    private func closeTabInternal(_ tab: SSHTab) {
        let key = WarmKey.direct(tab.id)
        deactivate(key)
        tabs.removeAll { $0.id == tab.id }
    }

    /// Switch the foreground to another open tab.
    func switchToTab(_ tab: SSHTab) {
        let key = WarmKey.direct(tab.id)
        // Activate the PTY if not yet warm.
        if warmTerminals[key] == nil, let host = host(for: tab.hostId) {
            activateTab(key, host: host, cwd: tab.initialCwd)
        }
        enter(key)
    }

    func renameTab(_ tab: SSHTab, to newName: String) {
        if let idx = tabs.firstIndex(where: { $0.id == tab.id }) {
            tabs[idx].label = newName
        }
    }

    /// All tabs belonging to a specific host.
    func tabs(for hostId: UUID) -> [SSHTab] {
        tabs.filter { $0.hostId == hostId }
    }

    private func activateTab(_ key: WarmKey, host: SSHHost, cwd: String?) {
        guard warmTerminals[key] == nil else { return }
        if warmTerminals.count >= config.effectiveMaxWarmSessions {
            evictLeastRecentlyUsed()
        }
        let mode = TerminalMode.directShell(initialCwd: cwd)
        let password = password(for: host)
        let session: TerminalSession
        #if DEBUG
        if let factory = terminalSessionFactoryForTesting {
            session = factory(mode, host.host, host.port, host.username, password)
        } else {
            session = TerminalSession(
                mode: mode,
                host: host.host,
                port: host.port,
                username: host.username,
                password: password
            )
        }
        #else
        session = TerminalSession(
            mode: mode,
            host: host.host,
            port: host.port,
            username: host.username,
            password: password
        )
        #endif
        configureTerminalLifecycle(session, for: key)
        warmTerminals[key] = session
        activationOrder.append(key)
    }

    private static func defaultTerminalGridSize() -> (cols: Int, rows: Int) {
        let window = UIApplication.shared
            .connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.windows.first(where: { $0.isKeyWindow }) }
            .first
        let bounds = window?.bounds ?? UIScreen.main.bounds
        let safeTop = window?.safeAreaInsets.top ?? 47
        let safeBottom = window?.safeAreaInsets.bottom ?? 34
        let toolbarHeight: CGFloat = 50
        let tabBarHeight: CGFloat = 40
        let widthPt = bounds.width
        let heightPt = bounds.height - safeTop - safeBottom - toolbarHeight - tabBarHeight
        let cellWidth: CGFloat = 8.0
        let cellHeight: CGFloat = 17.0
        return (cols: max(20, Int(widthPt / cellWidth)),
                rows: max(5,  Int(heightPt / cellHeight)))
    }

    // MARK: - Terminal activation

    func activate(_ key: WarmKey) {
        if warmTerminals[key] != nil { return }
        guard !key.isBrowser else { return }
        guard let tabId = key.directTabId,
              let tab = tabs.first(where: { $0.id == tabId }),
              let host = host(for: tab.hostId) else { return }
        activateTab(key, host: host, cwd: tab.initialCwd)
    }

    /// Bring an already-activated key to the foreground.
    func enter(_ key: WarmKey) {
        let isWarm: Bool
        switch key {
        case .browser(let id): isWarm = browserStates[id] != nil
        default:               isWarm = warmTerminals[key] != nil
        }
        guard isWarm else { return }
        if let current = activeKey, current != key {
            previousActiveKey = current
        }
        activeKey = key
        lastEnteredAt[key] = Date()
    }

    /// Tap a row: activate the PTY and select the key, but don't open the drawer.
    func tapCard(_ key: WarmKey) {
        if case .browser = key {
            enterCard(key)
            return
        }
        if warmTerminals[key] == nil {
            if warmTerminals.count >= config.effectiveMaxWarmSessions {
                evictLeastRecentlyUsed()
            }
            activate(key)
        }
        activeKey = key
        if let current = activeKey, current != key {
            previousActiveKey = current
        }
        activeKey = key
        lastEnteredAt[key] = Date()
    }

    /// Tap a row and open the drawer.
    func enterCard(_ key: WarmKey) {
        if case .browser = key {
            enter(key)
            drawerExpanded = true
            return
        }
        if warmTerminals[key] == nil {
            if warmTerminals.count >= config.effectiveMaxWarmSessions {
                evictLeastRecentlyUsed()
            }
            activate(key)
        }
        enter(key)
        drawerExpanded = true
    }

    /// Swap to the previous active session.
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

    /// Collapse the drawer back to the host list.
    func collapseToList() {
        drawerExpanded = false
    }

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

    func deactivate(_ key: WarmKey) {
        clearSendFailureNotices(for: key)
        let t = warmTerminals.removeValue(forKey: key)
        t?.close()
        activationOrder.removeAll { $0 == key }
        if activeKey == key {
            activeKey = nil
            drawerExpanded = false
        }
        if previousActiveKey == key { previousActiveKey = nil }
        lastEnteredAt.removeValue(forKey: key)
    }

    private func evictIfNeeded() { /* no-op; explicit activation */ }

    private func tearDownAllWarm() {
        sendFailureNotices.removeAll()
        for (_, t) in warmTerminals { t.close() }
        warmTerminals.removeAll()
        activationOrder.removeAll()
        activeKey = nil
        drawerExpanded = false
        previousActiveKey = nil
        lastEnteredAt.removeAll()
    }

    // MARK: - Terminal lifecycle

    private func configureTerminalLifecycle(_ session: TerminalSession, for key: WarmKey) {
        session.onClose = { [weak self, weak session] _ in
            guard let self, let session else { return }
            self.removeClosedWarmSession(session, fallbackKey: key)
        }
    }

    private func removeClosedWarmSession(_ terminal: TerminalSession, fallbackKey: WarmKey) {
        let key = warmTerminals.first { $0.value === terminal }?.key ?? fallbackKey
        clearSendFailureNotices(for: key)
        warmTerminals.removeValue(forKey: key)
        activationOrder.removeAll { $0 == key }
        if activeKey == key {
            activeKey = nil
            drawerExpanded = false
        }
        if previousActiveKey == key { previousActiveKey = nil }
        lastEnteredAt.removeValue(forKey: key)
    }

    // MARK: - Sticky Ctrl

    func toggleCtrl() { ctrlArmed.toggle() }
    func markCtrlAutoDisarmed() {
        if ctrlArmed { ctrlArmed = false }
    }

    // MARK: - Send

    @discardableResult
    func sendBytesToTarget(_ bytes: [UInt8],
                           targetKey: WarmKey? = nil) async -> SendResult {
        let key = targetKey ?? currentSendTargetKey
        guard let terminal = key.flatMap({ warmTerminals[$0] }) else {
            let result = SendResult.notReady("No active terminal")
            reportSendResult(result, targetKey: key)
            return result
        }
        let result = await terminal.writeUserInput(ArraySlice(bytes))
        reportSendResult(result, targetKey: key)
        return result
    }

    @discardableResult
    func sendTextToTarget(_ text: String,
                          submit: Bool = true,
                          targetKey: WarmKey? = nil) async -> SendResult {
        let key = targetKey ?? currentSendTargetKey
        guard let terminal = key.flatMap({ warmTerminals[$0] }) else {
            let result = SendResult.notReady("No active terminal")
            reportSendResult(result, targetKey: key)
            return result
        }
        var bytes = Array(text.utf8)
        if submit { bytes.append(0x0D) } // CR
        let result = await terminal.writeUserInput(ArraySlice(bytes))
        reportSendResult(result, targetKey: key)
        return result
    }

    func reportSendResult(_ result: SendResult, targetKey: WarmKey?) {
        let target = SendFailureTarget(key: targetKey)
        if result.shouldClearComposedText {
            sendFailureNotices.removeValue(forKey: target)
        } else {
            sendFailureNotices[target] = SendFailureNotice(
                message: result.message ?? "Send failed",
                targetKey: target.key
            )
        }
    }

    private func clearSendFailureNotices(for key: WarmKey) {
        sendFailureNotices.removeValue(forKey: SendFailureTarget(key: key))
    }

    // MARK: - Browser session CRUD

    @discardableResult
    func createBrowserSession(name: String, startingPath: String) -> UUID {
        let trimmed = startingPath.trimmingCharacters(in: .whitespaces)
        let path = expandTilde(trimmed.isEmpty ? "~" : trimmed)
        let session = BrowserSession(
            id: UUID(), name: name.isEmpty ? defaultBrowserName(for: path) : name,
            startingPath: path
        )
        browserSessions.append(session)
        browserStates[session.id] = BrowserState(id: session.id, startingPath: path)
        addToRecentBrowserPaths(path)
        return session.id
    }

    func removeBrowserSession(id: UUID) {
        let key = WarmKey.browser(id)
        clearSendFailureNotices(for: key)
        browserSessions.removeAll { $0.id == id }
        browserStates.removeValue(forKey: id)
        warmTerminals.removeValue(forKey: key)
        if activeKey == key {
            activeKey = nil
            drawerExpanded = false
        }
        if previousActiveKey == key { previousActiveKey = nil }
        lastEnteredAt.removeValue(forKey: key)
    }

    private func expandTilde(_ path: String) -> String {
        guard path == "~" || path.hasPrefix("~/") else { return path }
        let home = "/Users/\(NSUserName())"
        if path == "~" { return home }
        return home + path.dropFirst(1)
    }

    private func defaultBrowserName(for path: String) -> String {
        let trimmed = path.hasSuffix("/") && path.count > 1
            ? String(path.dropLast()) : path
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

    // MARK: - Pause / Resume

    var pausedSessions: Set<WarmKey> = []

    func pauseSession(_ key: WarmKey) {
        guard let session = warmTerminals[key] else { return }
        session.pauseNetwork()
        pausedSessions.insert(key)
    }

    func resumeSession(_ key: WarmKey) {
        guard let session = warmTerminals[key] else { return }
        let size = Self.defaultTerminalGridSize()
        session.resumeNetwork(cols: size.cols, rows: size.rows)
        pausedSessions.remove(key)
    }

    // MARK: - DEBUG

    #if DEBUG
    var autoWarmedKeysForTesting: Set<WarmKey> { [] }

    func resetRuntimeForTesting() {
        terminalSessionFactoryForTesting = nil
        tearDownAllWarm()
        pausedSessions.removeAll()
        tabs.removeAll()
        browserSessions.removeAll()
        browserStates.removeAll()
        pendingRename = nil
        pendingKill = nil
        sendFailureNotice = nil
        ctrlArmed = false
        drawerExpanded = false

        suppressConfigSaveForTesting = true
        config = .defaults
        suppressConfigSaveForTesting = false
    }

    func installWarmTerminalForTesting(_ terminal: TerminalSession, for key: WarmKey) {
        configureTerminalLifecycle(terminal, for: key)
        warmTerminals[key] = terminal
        if !activationOrder.contains(key) { activationOrder.append(key) }
    }

    func markAutoWarmedForTesting(_ key: WarmKey) {}
    func clearAutoWarmedForTesting() {}
    #endif

    /// Legacy test helper — SendFailureNotice setter/getter.
    var sendFailureNotice: SendFailureNotice? {
        get { visibleSendFailureNotice ?? sendFailureNotices.values.first }
        set {
            sendFailureNotices.removeAll()
            if let newValue {
                sendFailureNotices[SendFailureTarget(key: newValue.targetKey)] = newValue
            }
        }
    }
}
