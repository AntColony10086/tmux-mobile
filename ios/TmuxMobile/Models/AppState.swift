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

struct SendFailureNotice: Equatable, Identifiable {
    let id = UUID()
    let message: String
    let targetKey: WarmKey?
    let isPopupTarget: Bool

    init(message: String, targetKey: WarmKey?, isPopupTarget: Bool = false) {
        self.message = message
        self.targetKey = targetKey
        self.isPopupTarget = isPopupTarget
    }

    func matches(targetKey: WarmKey?, isPopupTarget: Bool) -> Bool {
        self.targetKey == targetKey && self.isPopupTarget == isPopupTarget
    }
}

private struct SendFailureTarget: Hashable, Sendable {
    let key: WarmKey?
    let isPopup: Bool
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
    static let fixedGridSnapshotRefreshMs = 2_500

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

    /// Legacy marker for sessions opened by the older grid refresh policy.
    /// The current grid policy does not auto-warm terminals; reconciliation
    /// only clears stale markers so older test/setup paths cannot keep policy
    /// ownership around.
    private var autoWarmedKeys: Set<WarmKey> = []

    #if DEBUG
    private var skipTerminalStartForTesting: Bool = false
    private var suppressConfigSaveForTesting: Bool = false
    #endif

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

    /// Live-measured frame of the **active TerminalHostView's** bounds.
    /// Updated by `TerminalHostView.sizeChanged` so terminal mirrors can
    /// use the exact same dimensions when needed.
    ///
    /// `nil` until the first session has been opened in a given app run.
    var measuredHostTerminalSize: CGSize? = nil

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

    /// Send failures retained per input target. Any user-originated send path
    /// records here instead of silently dropping bytes when the PTY is not
    /// ready. Per-target storage prevents delayed async results from another
    /// session/popup from hiding the currently visible failure.
    private var sendFailureNotices: [SendFailureTarget: SendFailureNotice] = [:]

    /// Backward-compatible single-notice view for tests and legacy call sites.
    /// Prefer `visibleSendFailureNotice` for UI because it resolves the current
    /// input target before displaying anything.
    var sendFailureNotice: SendFailureNotice? {
        get {
            visibleSendFailureNotice ?? sendFailureNotices.values.first
        }
        set {
            sendFailureNotices.removeAll()
            if let newValue {
                sendFailureNotices[
                    SendFailureTarget(
                        key: newValue.targetKey,
                        isPopup: newValue.isPopupTarget
                    )
                ] = newValue
            }
        }
    }

    var visibleSendFailureNotice: SendFailureNotice? {
        sendFailureNotices[currentSendFailureTarget]
    }

    /// True iff the settings sheet is currently shown.
    var showSettings: Bool = false

    /// Sticky Ctrl modifier state. When true, the next character typed in
    /// the InputBar's text field is consumed and sent as a Ctrl+letter
    /// byte to the active PTY (instead of being inserted into the text).
    /// InputBar's interceptKey path consumes the keystroke and calls
    /// `markCtrlAutoDisarmed()` to clear this back to false.
    var ctrlArmed: Bool = false

    // MARK: - Connection / config

    var config: ConnectionConfig {
        didSet {
            #if DEBUG
            if !suppressConfigSaveForTesting {
                config.save()
            }
            #else
            config.save()
            #endif
            // evictIfNeeded is a no-op now (explicit activation, spec § 3);
            // call retained in case LRU is ever restored.
            evictIfNeeded()
            reconcileGridRefreshPolicy()
            if oldValue.listRefreshMs != config.listRefreshMs {
                restartSessionListPollingIfNeeded()
            }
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
            if !connection.isOnline {
                reconcileGridRefreshPolicy()
            }
            syncSessionListPolling()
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

    /// Row-menu rename target. DrawerListView observes and presents the
    /// rename sheet.
    var pendingRename: DrawerEntry? = nil

    /// Row-menu delete-confirm target. DrawerListView observes and
    /// presents the kill alert.
    var pendingKill: DrawerEntry? = nil

    /// Drives the "新建" confirmation dialog. Hoisted from DrawerListView
    /// so the home list can trigger it without passing closures.
    var showCreateTypeDialog: Bool = false
    var showNewTmuxSheet: Bool = false
    var showNewDirectShellSheet: Bool = false
    var showNewBrowserSheet: Bool = false

    // MARK: - Tasks

    private var reconnectTask: Task<Void, Never>?
    private var sessionListRefreshTask: Task<Void, Never>?
    private var started = false

    private let client: SSHTmuxClient

    // MARK: - File transfer

    let transfers: TransferManager

    /// Legacy last polled snapshot text per tmux session id.
    var lastPreview: [Int: String] = [:]

    /// Last successful snapshot poll time per tmux id. Kept in AppState
    /// so pure planning can be tested and so the schedule survives a
    /// no-op refresh reconciliation.
    var lastPreviewPolledAt: [Int: Date] = [:]

    /// Backing store for the preview poller (nil until first access).
    /// `lazy` is incompatible with `@Observable`; use explicit optional + accessor.
    private var _previewPoller: TmuxPreviewPoller?

    /// Periodic poller for cold tmux sessions' thumbnails.
    private var previewPoller: TmuxPreviewPoller {
        if let existing = _previewPoller { return existing }
        let p = TmuxPreviewPoller(client: client)
        p.onPreview = { [weak self] sid, text in
            guard self?.shouldAcceptPreviewPollResult(sessionId: sid) == true else { return }
            self?.lastPreview[sid] = text
            self?.lastPreviewPolledAt[sid] = Date()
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
    /// sync `session.inScrollback` to it. Called by the scrollback gesture
    /// to recover from out-of-band exits (user typed `q`, sent keys via the
    /// special-keys row, external tmux command). Silent on failure.
    func refreshInScrollback() async {
        guard let id = activeTerminalId, let session = activeTerminal else { return }
        guard let actually = try? await client.paneInMode(forId: id) else { return }
        if session.inScrollback != actually {
            session.inScrollback = actually
            if !actually { session.scrollbackLines = 0 }
        }
    }

    @discardableResult
    func scrollCurrentTmuxTargetBy(lines: CGFloat) async -> Bool {
        guard let session = targetTerminal, session.tmuxSessionId != nil else { return false }

        let targetKey = currentSendTargetKey
        let isPopupTarget = currentSendTargetIsPopup
        let plan = TmuxScrollbackPlanner.plan(
            lines: lines,
            inScrollback: session.inScrollback,
            scrollbackLines: session.scrollbackLines
        )
        guard !plan.commands.isEmpty else { return false }

        var currentInScrollback = session.inScrollback
        var currentScrollbackLines = session.scrollbackLines
        for command in plan.commands {
            let result: SendResult
            switch command {
            case .enter:
                result = await session.sendEnterScrollback()
            case .lineUp:
                result = await session.sendScrollLineUp()
            case .lineDown:
                result = await session.sendScrollLineDown()
            case .exit:
                result = await session.sendExitScrollback()
            }

            reportSendResult(
                result,
                targetKey: targetKey,
                isPopupTarget: isPopupTarget
            )
            guard result.shouldClearComposedText else { return false }

            switch command {
            case .enter:
                currentInScrollback = true
                currentScrollbackLines = TmuxScrollbackPlanner.enterSeedLines
            case .lineUp:
                currentInScrollback = true
                currentScrollbackLines = min(
                    TmuxScrollbackPlanner.maxScrollback,
                    currentScrollbackLines + 1
                )
            case .lineDown:
                currentScrollbackLines = max(0, currentScrollbackLines - 1)
            case .exit:
                currentInScrollback = false
                currentScrollbackLines = 0
            }

            session.inScrollback = currentInScrollback
            session.scrollbackLines = currentScrollbackLines
        }

        return true
    }

    var currentSendTargetKey: WarmKey? {
        if popupTerminal != nil {
            return popupActiveForTmuxId.map(WarmKey.tmux) ?? activeKey
        }
        return activeKey
    }

    var currentSendTargetIsPopup: Bool {
        popupTerminal != nil
    }

    private var currentSendFailureTarget: SendFailureTarget {
        SendFailureTarget(key: currentSendTargetKey, isPopup: currentSendTargetIsPopup)
    }

    private func sendFailureTarget(targetKey: WarmKey?, isPopupTarget: Bool?) -> SendFailureTarget {
        let hasExplicitPopup = isPopupTarget != nil
        let hasExplicitKey = targetKey != nil
        let key = (hasExplicitPopup || hasExplicitKey) ? targetKey : currentSendTargetKey
        let popup = isPopupTarget ?? (hasExplicitKey ? false : currentSendTargetIsPopup)
        return SendFailureTarget(key: key, isPopup: popup)
    }

    private func resolveSendTarget(targetKey: WarmKey?,
                                   isPopupTarget: Bool?) -> (
        key: WarmKey?,
        isPopup: Bool,
        terminal: TerminalSession?,
        isExplicit: Bool
    ) {
        let hasExplicitPopup = isPopupTarget != nil
        let hasExplicitKey = targetKey != nil
        let isExplicit = hasExplicitPopup || hasExplicitKey
        let key = isExplicit ? targetKey : currentSendTargetKey
        let isPopup = isPopupTarget ?? (hasExplicitKey ? false : currentSendTargetIsPopup)
        let terminal: TerminalSession?
        if isPopup {
            if let key {
                let boundPopupKey = popupActiveForTmuxId.map(WarmKey.tmux)
                if boundPopupKey == key || (boundPopupKey == nil && activeKey == key) {
                    terminal = popupTerminal
                } else {
                    terminal = nil
                }
            } else if isExplicit {
                terminal = nil
            } else {
                terminal = popupTerminal
            }
        } else if let key {
            terminal = warmTerminals[key]
        } else {
            terminal = nil
        }
        return (key, isPopup, terminal, isExplicit)
    }

    private func clearSendFailureNotices(for key: WarmKey) {
        sendFailureNotices.removeValue(forKey: SendFailureTarget(key: key, isPopup: false))
        sendFailureNotices.removeValue(forKey: SendFailureTarget(key: key, isPopup: true))
    }

    private func shouldRecordMissingTargetFailure(key: WarmKey?,
                                                  isPopup: Bool,
                                                  isExplicit: Bool) -> Bool {
        if !isExplicit { return true }
        return SendFailureTarget(key: key, isPopup: isPopup) == currentSendFailureTarget
    }

    func reportSendResult(_ result: SendResult,
                          targetKey: WarmKey? = nil,
                          isPopupTarget: Bool? = nil) {
        let target = sendFailureTarget(targetKey: targetKey, isPopupTarget: isPopupTarget)
        if result.shouldClearComposedText {
            sendFailureNotices.removeValue(forKey: target)
            if target.key != nil, target == currentSendFailureTarget {
                sendFailureNotices.removeValue(forKey: SendFailureTarget(key: nil, isPopup: target.isPopup))
            }
        } else {
            sendFailureNotices[target] = SendFailureNotice(
                message: result.message ?? "Send failed",
                targetKey: target.key,
                isPopupTarget: target.isPopup
            )
        }
    }

    @discardableResult
    func sendBytesToTarget(_ bytes: [UInt8],
                           targetKey: WarmKey? = nil,
                           isPopupTarget: Bool? = nil) async -> SendResult {
        let resolved = resolveSendTarget(targetKey: targetKey, isPopupTarget: isPopupTarget)
        guard let terminal = resolved.terminal else {
            let result = SendResult.notReady(
                resolved.isExplicit ? "Target terminal is not ready" : "No active terminal"
            )
            if shouldRecordMissingTargetFailure(
                key: resolved.key,
                isPopup: resolved.isPopup,
                isExplicit: resolved.isExplicit
            ) {
                reportSendResult(result, targetKey: resolved.key, isPopupTarget: resolved.isPopup)
            } else {
                sendFailureNotices.removeValue(
                    forKey: SendFailureTarget(key: resolved.key, isPopup: resolved.isPopup)
                )
            }
            return result
        }
        let result = await terminal.writeUserInput(ArraySlice(bytes))
        reportSendResult(result, targetKey: resolved.key, isPopupTarget: resolved.isPopup)
        return result
    }

    @discardableResult
    func sendTextToTarget(_ text: String,
                          submit: Bool = true,
                          targetKey: WarmKey? = nil,
                          isPopupTarget: Bool? = nil) async -> SendResult {
        let resolved = resolveSendTarget(targetKey: targetKey, isPopupTarget: isPopupTarget)
        guard let terminal = resolved.terminal else {
            let result = SendResult.notReady(
                resolved.isExplicit ? "Target terminal is not ready" : "No active terminal"
            )
            if shouldRecordMissingTargetFailure(
                key: resolved.key,
                isPopup: resolved.isPopup,
                isExplicit: resolved.isExplicit
            ) {
                reportSendResult(result, targetKey: resolved.key, isPopupTarget: resolved.isPopup)
            } else {
                sendFailureNotices.removeValue(
                    forKey: SendFailureTarget(key: resolved.key, isPopup: resolved.isPopup)
                )
            }
            return result
        }
        var bytes = Array(text.utf8)
        if submit {
            // CR (0x0D) matches the InputBar Enter key and real keyboard
            // submit behavior for terminal apps.
            bytes.append(0x0D)
        }
        let result = await terminal.writeUserInput(ArraySlice(bytes))
        reportSendResult(result, targetKey: resolved.key, isPopupTarget: resolved.isPopup)
        return result
    }

    /// Grid thumbnails were removed from the home surface. Keep the pure
    /// helper as an inert compatibility shim for existing tests/call sites.
    func gridRefreshPlan(now: Date = Date()) -> GridRefreshPlan {
        return GridRefreshPlan(
            liveTmuxSessionIds: [],
            snapshotIntervalsMs: [:],
            dueSnapshotTmuxSessionIds: []
        )
    }

    /// Live-preview keys for the retired grid render pass. Always empty so
    /// the list home does not mount or refresh terminal previews.
    func liveGridPreviewKeys(now: Date = Date()) -> Set<WarmKey> {
        []
    }

    /// Legacy fingerprint retained for tests/call sites. The list home does
    /// not mount terminal previews.
    func gridLivePreviewPolicyFingerprint(now: Date = Date()) -> Int {
        let liveKeys = liveGridPreviewKeys(now: now)
        var hasher = Hasher()
        hasher.combine(config.homeLayout)
        hasher.combine(drawerExpanded)
        hasher.combine(activeKey?.encodedString ?? "")
        hasher.combine(previousActiveKey?.encodedString ?? "")
        hasher.combine(config.effectiveGridMirrorRefreshMs)
        for entry in sessions.map({ WarmKey.tmux($0.id) }) +
                     directShells.map({ WarmKey.direct($0.id) }) {
            hasher.combine(entry.encodedString)
            hasher.combine(warmTerminals[entry] != nil)
            hasher.combine(liveKeys.contains(entry))
        }
        return hasher.finalize()
    }

    /// Snapshot polling intervals for retired tmux previews. Always empty
    /// so the preview poller stops while the user stays on the list.
    func gridSnapshotIntervalsForPolling(now: Date = Date()) -> [Int: Int] {
        [:]
    }

    /// Refresh the preview poller's session schedule. Called whenever
    /// sessions or layout visibility changes. Snapshot polling is fixed for
    /// all visible tmux cards and independent of user-warmed live mirrors.
    func refreshPreviewPolling() {
        let intervals = gridSnapshotIntervalsForPolling()
        if intervals.isEmpty {
            previewPoller.stop()
        } else {
            previewPoller.start(intervalsMs: intervals)
        }
    }

    func shouldAcceptPreviewPollResult(sessionId: Int, now: Date = Date()) -> Bool {
        false
    }

    func reconcileGridRefreshPolicy(pruneVanishedTmux: Bool = false) {
        let freshKeys = Set(sessions.map { WarmKey.tmux($0.id) })
        if pruneVanishedTmux {
            for key in Array(warmTerminals.keys) {
                if case .tmux = key, !freshKeys.contains(key) {
                    removeWarmSession(key, closeSession: true, reconcileAfter: false)
                }
            }
            lastPreview = lastPreview.filter { sid, _ in freshKeys.contains(.tmux(sid)) }
            lastPreviewPolledAt = lastPreviewPolledAt.filter { sid, _ in freshKeys.contains(.tmux(sid)) }
        }
        autoWarmedKeys = autoWarmedKeys.filter { warmTerminals[$0] != nil }
        autoWarmedKeys.removeAll()

        refreshPreviewPolling()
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
        stopSessionListPolling()
        tearDownAllWarm()
        await client.disconnect()
        connection = .disconnected
        reconcileGridRefreshPolicy()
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

    static func shouldRunSessionListPolling(connection: ConnectionState, drawerExpanded: Bool) -> Bool {
        connection.isOnline && !drawerExpanded
    }

    static func shouldPollSessionListImmediately(
        oldDrawerExpanded: Bool,
        newDrawerExpanded: Bool
    ) -> Bool {
        oldDrawerExpanded && !newDrawerExpanded
    }

    /// Pull the live session list from the Mac via `tmux ls` (no daemon).
    /// Cheap enough to call on demand: pull-to-refresh, app foreground, etc.
    func refreshList() async {
        await pollListOnce()
    }

    private func syncSessionListPolling(pollImmediately: Bool = false) {
        #if DEBUG
        if skipTerminalStartForTesting {
            stopSessionListPolling()
            return
        }
        #endif

        guard Self.shouldRunSessionListPolling(
            connection: connection,
            drawerExpanded: drawerExpanded
        ) else {
            stopSessionListPolling()
            return
        }
        startSessionListPolling(pollImmediately: pollImmediately)
    }

    private func startSessionListPolling(pollImmediately: Bool = false) {
        guard sessionListRefreshTask == nil else { return }
        sessionListRefreshTask = Task { [weak self] in
            var shouldPollImmediately = pollImmediately
            while !Task.isCancelled {
                guard let self else { return }
                if shouldPollImmediately {
                    shouldPollImmediately = false
                } else {
                    let interval = self.sessionListPollingIntervalMs()
                    try? await Task.sleep(for: .milliseconds(interval))
                    guard !Task.isCancelled else { return }
                }
                guard Self.shouldRunSessionListPolling(
                    connection: self.connection,
                    drawerExpanded: self.drawerExpanded
                ) else {
                    self.sessionListRefreshTask = nil
                    return
                }
                await self.pollListOnce()
            }
        }
    }

    private func stopSessionListPolling() {
        sessionListRefreshTask?.cancel()
        sessionListRefreshTask = nil
    }

    private func restartSessionListPollingIfNeeded() {
        guard sessionListRefreshTask != nil else { return }
        stopSessionListPolling()
        syncSessionListPolling()
    }

    private func sessionListPollingIntervalMs() -> Int {
        SessionListPollingPolicy.nextIntervalMs(config: config)
    }

    private func pollListOnce() async {
        do {
            let fresh = try await client.listSessions()
            if SessionListPollingPolicy.didChange(previous: self.sessions, next: fresh) {
                self.sessions = fresh
                await StateCache.shared.saveSessions(fresh)
            }
            cleanCardOrder()
            if !connection.isOnline {
                connection = .connected
                reconnectBackoff = 5
            }
            reconcileGridRefreshPolicy(pruneVanishedTmux: true)
        } catch {
            await handleClientError(error)
        }
    }

    private func handleClientError(_ error: Error) async {
        connection = .error(error.localizedDescription)
        stopSessionListPolling()
        reconcileGridRefreshPolicy()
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
            removeKilledTmuxSessionLocally(id: id)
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
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmedName.isEmpty
            ? Self.defaultDirectShellName(existingNames: directShells.map(\.name))
            : trimmedName
        let shell = DirectShell(id: UUID(), name: resolvedName, initialCwd: cwd)
        directShells.append(shell)
        activate(.direct(shell.id))
        return shell.id
    }

    /// Create a direct SSH terminal with an automatic drawer label.
    /// Used by the main "新建 SSH 直连终端" action so the user can create
    /// and enter a shell without stopping at a naming form.
    @discardableResult
    func createDirectShell(cwd: String?) -> UUID {
        createDirectShell(name: "", cwd: cwd)
    }

    /// Create a direct SSH terminal and immediately enter its foreground
    /// drawer, avoiding the previous create-then-find/tap flow.
    @discardableResult
    func createAndEnterDirectShell(name: String, cwd: String?) -> UUID {
        let id = createDirectShell(name: name, cwd: cwd)
        enter(.direct(id))
        drawerExpanded = true
        return id
    }

    /// Create and enter a direct SSH terminal using an automatic name.
    @discardableResult
    func createAndEnterDirectShell(cwd: String?) -> UUID {
        let id = createDirectShell(cwd: cwd)
        enter(.direct(id))
        drawerExpanded = true
        return id
    }

    static func defaultDirectShellName(existingNames: [String]) -> String {
        let used = Set(existingNames)
        var index = 1
        while used.contains("ssh-\(index)") {
            index += 1
        }
        return "ssh-\(index)"
    }

    /// Remove a direct-shell row from the drawer. If it's currently
    /// active, the connection is torn down and the active foreground
    /// returns to the list.
    func removeDirectShell(id: UUID) {
        deactivate(.direct(id))
        directShells.removeAll { $0.id == id }
        cleanCardOrder()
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
        let key = WarmKey.browser(id)
        clearSendFailureNotices(for: key)
        clearPendingInputRequests(for: key)
        browserSessions.removeAll { $0.id == id }
        browserStates.removeValue(forKey: id)
        warmTerminals.removeValue(forKey: key)
        if activeKey == key {
            activeKey = nil
            drawerExpanded = false
        }
        if previousActiveKey == key { previousActiveKey = nil }
        lastEnteredAt.removeValue(forKey: key)
        cleanCardOrder()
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
        popupActiveForTmuxId = tmuxId
        popupTerminal = session
    }

    /// Tear down the popup. Idempotent.
    func closePopup() {
        let closingTargetKey = popupActiveForTmuxId.map(WarmKey.tmux) ?? activeKey
        popupTerminal?.close()
        popupTerminal = nil
        popupActiveForTmuxId = nil
        sendFailureNotices.removeValue(
            forKey: SendFailureTarget(key: closingTargetKey, isPopup: true)
        )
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
        stopSessionListPolling()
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
            syncSessionListPolling()
        } else {
            await connect()
        }
    }

    // MARK: - Terminal lifecycle (warm pool)

    private func configureTerminalLifecycle(_ session: TerminalSession, for key: WarmKey) {
        session.onClose = { [weak self, weak session] _ in
            guard let self, let session else { return }
            self.removeClosedWarmSession(session, fallbackKey: key)
        }
    }

    private func removeClosedWarmSession(_ terminal: TerminalSession, fallbackKey: WarmKey) {
        let key = warmTerminals.first { $0.value === terminal }?.key ?? fallbackKey
        removeWarmSession(key, closeSession: false, reconcileAfter: true)
    }

    /// Legacy: bring a tmux session to the foreground (auto-warming if
    /// needed). Phase 3.2 deprecates this in favour of activate/enter.
    func expandSession(_ sessionId: Int) {
        let key = WarmKey.tmux(sessionId)
        if activeKey == key { return }
        if warmTerminals[key] != nil {
            selectWarmKey(key)
            return
        }
        let session = TerminalSession(
            mode: .tmuxAttach(sessionId: sessionId),
            config: config,
            password: currentPassword()
        )
        session.tmuxClient = client   // needed by fetchOlderHistory (spec § 2)
        configureTerminalLifecycle(session, for: key)
        warmTerminals[key] = session
        activationOrder.append(key)
        selectWarmKey(key)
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
        configureTerminalLifecycle(session, for: key)
        warmTerminals[key] = session
        activationOrder.append(key)

        // Kick off the PTY immediately with a sensible default geometry.
        // When TerminalHostView later lays out at its real bounds,
        // sizeChanged sends a WINDOW_CHANGE that re-flows tmux to the
        // actual size.
        #if DEBUG
        guard !skipTerminalStartForTesting else { return }
        #endif
        let defaultSize = Self.defaultTerminalGridSize()
        session.start(cols: defaultSize.cols, rows: defaultSize.rows)
    }

    /// Approximate cols × rows for a Menlo-13 terminal at the **actual
    /// session display area** (screen minus safe areas minus InputBar
    /// allowance). Cell metrics are font-derived constants.
    private static func defaultTerminalGridSize() -> (cols: Int, rows: Int) {
        let window = UIApplication.shared
            .connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.windows.first(where: { $0.isKeyWindow }) }
            .first
        let bounds = window?.bounds ?? UIScreen.main.bounds
        let safeTop = window?.safeAreaInsets.top ?? 47
        let safeBottom = window?.safeAreaInsets.bottom ?? 34
        let inputBarHeight: CGFloat = 50
        let widthPt = bounds.width
        let heightPt = bounds.height - safeTop - safeBottom - inputBarHeight
        let cellWidth: CGFloat = 8.0
        let cellHeight: CGFloat = 17.0
        return (cols: max(20, Int(widthPt / cellWidth)),
                rows: max(5,  Int(heightPt / cellHeight)))
    }

    /// Bring an already-activated key to the foreground. If not activated,
    /// no-op (UI is expected to gate this — a tap on an unactivated row
    /// shows the "activate first" hint).
    func enter(_ key: WarmKey) {
        selectWarmKey(key)
    }

    /// Select an already-live session without opening the drawer. This is the
    /// single bookkeeping path for list taps, long-press voice entry,
    /// editor requests, and legacy foreground selection.
    @discardableResult
    func selectWarmCard(_ key: WarmKey) -> Bool {
        selectWarmKey(key)
    }

    @discardableResult
    private func selectWarmKey(_ key: WarmKey) -> Bool {
        let isWarm: Bool
        switch key {
        case .browser(let id): isWarm = browserStates[id] != nil
        default:               isWarm = warmTerminals[key] != nil
        }
        guard isWarm else { return false }
        // Auto-close popup if we're switching away from its tmux host.
        if let tmuxId = popupActiveForTmuxId, key.tmuxSessionId != tmuxId {
            closePopup()
        }
        if let current = activeKey, current != key {
            previousActiveKey = current
        }
        activeKey = key
        autoWarmedKeys.remove(key)
        lastEnteredAt[key] = Date()
        reconcileGridRefreshPolicy()
        return true
    }

    /// Whether the expanded session drawer (full-screen TerminalHostView
    /// + chrome) is shown. When false, the list is up front. Decoupled from
    /// `activeKey` so voice/editor paths can prepare a target without
    /// forcing the terminal drawer open.
    var drawerExpanded: Bool = false {
        didSet {
            if oldValue != drawerExpanded {
                reconcileGridRefreshPolicy()
                syncSessionListPolling(
                    pollImmediately: Self.shouldPollSessionListImmediately(
                        oldDrawerExpanded: oldValue,
                        newDrawerExpanded: drawerExpanded
                    )
                )
            }
        }
    }

    /// Drives the voice overlay from a list row's long-press + drag.
    /// SessionListView updates this as the gesture progresses (long-press
    /// recognition → `id` and `anchor` set; drag → `location` updated;
    /// release → `ended = true`, recognizer cancel/fail → `cancelled = true`).
    /// `VoicePushToTalkOverlay` observes each field and:
    ///   - on a fresh `id`: enters `engagedVoice` + starts speech
    ///   - on `location` change: re-computes the send/edit/middle/cancel
    ///     zone from the delta vs `anchor`
    ///   - on `ended == true`: commits per the current zone (same
    ///     decision tree as the drawer's left-edge swipe)
    ///   - on `cancelled == true`: dismisses without sending/opening review
    struct VoiceLongPress: Equatable {
        let id: UUID
        var anchor: CGPoint
        var location: CGPoint
        var ended: Bool
        var cancelled: Bool = false
    }
    var voiceLongPress: VoiceLongPress? = nil

    /// Set by InputBar / voice entry. When non-nil the VoicePushToTalkOverlay
    /// opens the review editor for the given session. The overlay clears this
    /// back to nil once it transitions.
    var textEditorRequest: WarmKey? = nil

    func cancelVoiceLongPressRequest() {
        guard voiceLongPress != nil else { return }
        voiceLongPress?.cancelled = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            if self?.voiceLongPress?.cancelled == true {
                self?.voiceLongPress = nil
            }
        }
    }

    private func clearPendingInputRequests(for key: WarmKey) {
        if textEditorRequest == key {
            textEditorRequest = nil
        }
        if activeKey == key {
            cancelVoiceLongPressRequest()
        }
    }

    /// Legacy edit-mode flag retained for reset/tests. The list home no
    /// longer exposes rearrange-card UI.
    var editMode: Bool = false

    /// Sessions whose SSH connections have been explicitly suspended by the
    /// user. The network channel is closed until the user resumes.
    var pausedSessions: Set<WarmKey> = []

    /// Groups the user has collapsed in the home view. Non-persisted —
    /// resets each app launch to all expanded. Toggled via the group
    /// tab bar above the list.
    var collapsedGroups: Set<String> = []

    /// All group names that currently have at least one session, ordered
    /// by `config.groupOrder` then alphabetically.
    var activeGroups: [String] {
        let allGroups = Set(sessions.map { config.sessionGroup[WarmKey.tmux($0.id).encodedString] ?? "" }
            + directShells.map { config.sessionGroup[WarmKey.direct($0.id).encodedString] ?? "" }
            + browserSessions.map { config.sessionGroup[WarmKey.browser($0.id).encodedString] ?? "" })
            .filter { !$0.isEmpty }
        let ordered = config.groupOrder.filter { allGroups.contains($0) }
        let rest = allGroups.subtracting(ordered).sorted()
        return ordered + rest
    }

    /// The group name for a session, or "" for ungrouped.
    func group(for key: WarmKey) -> String {
        config.sessionGroup[key.encodedString] ?? ""
    }

    /// Assign a session to a group (or remove from group by passing "").
    func assignToGroup(_ key: WarmKey, group: String) {
        var cfg = config
        if group.isEmpty {
            cfg.sessionGroup.removeValue(forKey: key.encodedString)
        } else {
            cfg.sessionGroup[key.encodedString] = group
            if !cfg.groupOrder.contains(group) {
                cfg.groupOrder.append(group)
            }
        }
        config = cfg
    }

    /// Toggle the collapsed state of a group.
    func toggleGroupCollapsed(_ group: String) {
        if collapsedGroups.contains(group) {
            collapsedGroups.remove(group)
        } else {
            collapsedGroups.insert(group)
        }
    }

    /// Clear stale per-card persisted entries that no longer map to any
    /// existing session.
    func cleanCardOrder() {
        let terminalKeys = Set(
            sessions.map { WarmKey.tmux($0.id).encodedString } +
            directShells.map { WarmKey.direct($0.id).encodedString }
        )
        let validCardKeys = terminalKeys.union(
            browserSessions.map { WarmKey.browser($0.id).encodedString }
        )
        let cleaned = config.cardOrder.filter { validCardKeys.contains($0) }
        let cleanedRefresh = config.sessionRefreshMs.filter { terminalKeys.contains($0.key) }
        let cleanedGroups = config.sessionGroup.filter { validCardKeys.contains($0.key) }
        if cleaned.count != config.cardOrder.count ||
           cleanedRefresh.count != config.sessionRefreshMs.count ||
           cleanedGroups.count != config.sessionGroup.count {
            var cfg = config
            cfg.cardOrder = cleaned
            cfg.sessionRefreshMs = cleanedRefresh
            cfg.sessionGroup = cleanedGroups
            config = cfg
        }
    }

    func refreshIntervalMs(for key: WarmKey) -> Int {
        config.refreshIntervalMs(for: key)
    }

    func setRefreshIntervalMs(_ value: Int, for key: WarmKey) {
        var cfg = config
        if key.isBrowser {
            cfg.clearRefreshInterval(for: key)
        } else {
            cfg.setRefreshIntervalMs(value, for: key)
        }
        config = cfg
    }

    func clearRefreshInterval(for key: WarmKey) {
        var cfg = config
        cfg.clearRefreshInterval(for: key)
        config = cfg
    }

    /// Tap-on-card flow (single tap, § 8 reworked):
    /// **Selects the card for InputBar input** — sets `activeKey` so
    /// targetTerminal points at it, but does NOT expand the drawer.
    /// Does NOT auto-summon the keyboard — that's the InputBar's
    /// keyboard-toggle button's job. Browser keys still go straight
    /// into the drawer since they have no InputBar-style typing path.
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
        selectWarmKey(key)
    }

    /// Double-tap-on-card flow: same as tap PLUS open the drawer.
    func enterCard(_ key: WarmKey) {
        if case .browser = key {
            if warmTerminals[key] == nil, warmTerminals.count >= config.effectiveMaxWarmSessions {
                // browser doesn't warm; skip evict
            }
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

    /// Reorder cards: move `source` to immediately precede `destination`
    /// in the persistent cardOrder. Both args are encoded WarmKey strings.
    /// Spec § 8 (drag-to-reorder).
    func moveCard(from source: String, to destination: String) {
        guard source != destination else { return }
        var order = config.cardOrder

        // Ensure both ids are present in the order list (append if new).
        let allKeys = sessions.map { WarmKey.tmux($0.id).encodedString } +
                      directShells.map { WarmKey.direct($0.id).encodedString } +
                      browserSessions.map { WarmKey.browser($0.id).encodedString }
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

    /// Pause: close the SSH channel for this session so no PTY bytes
    /// flow. The session struct + previewText remain so the card keeps
    /// showing what was on screen at pause time.
    func pauseSession(_ key: WarmKey) {
        guard let session = warmTerminals[key] else { return }
        session.pauseNetwork()
        pausedSessions.insert(key)
        if activeKey == key {
            session.requestUnfocus()
        }
    }

    /// Resume a paused session. Re-establishes SSH + tmux attach (or
    /// shell cd) using a default geometry.
    func resumeSession(_ key: WarmKey) {
        guard let session = warmTerminals[key] else { return }
        let size = Self.defaultTerminalGridSize()
        session.resumeNetwork(cols: size.cols, rows: size.rows)
        pausedSessions.remove(key)
    }

    /// Collapse the drawer back to the list. `activeKey` is intentionally
    /// preserved so voice and foreground bookkeeping still know the most
    /// recently active session.
    func collapseToList() {
        if popupTerminal != nil {
            closePopup()
        }
        drawerExpanded = false
        // Drop terminal first-responder so the soft keyboard goes away
        // when the drawer collapses.
        activeTerminal?.requestUnfocus()
        reconcileGridRefreshPolicy()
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

    private func removeKilledTmuxSessionLocally(id: Int) {
        let deletedKey = WarmKey.tmux(id)
        sessions.removeAll { $0.id == id }
        lastPreview.removeValue(forKey: id)
        lastPreviewPolledAt.removeValue(forKey: id)

        if case .tmux(let session)? = pendingKill, session.id == id {
            pendingKill = nil
        }
        if case .tmux(let session)? = pendingRename, session.id == id {
            pendingRename = nil
        }

        let keysToRemove = warmTerminals.compactMap { key, terminal in
            if key.tmuxSessionId == id || terminal.tmuxSessionId == id {
                return key
            }
            return nil
        }
        for key in keysToRemove {
            removeWarmSession(key, closeSession: true, reconcileAfter: false)
        }

        clearSendFailureNotices(for: deletedKey)
        clearPendingInputRequests(for: deletedKey)
        autoWarmedKeys.remove(deletedKey)
        pausedSessions.remove(deletedKey)
        activationOrder.removeAll { $0.tmuxSessionId == id }
        for key in Array(lastEnteredAt.keys) where key.tmuxSessionId == id {
            lastEnteredAt.removeValue(forKey: key)
        }
        if popupActiveForTmuxId == id {
            closePopup()
        }
        if activeKey?.tmuxSessionId == id {
            activeKey = nil
            drawerExpanded = false
        }
        if previousActiveKey?.tmuxSessionId == id {
            previousActiveKey = nil
        }

        cleanCardOrder()
        reconcileGridRefreshPolicy()
    }

    /// Tear down a specific warm session by WarmKey. Closes the SSH PTY
    /// but does NOT kill any tmux session on the server. If the closed
    /// key was the foreground, returns to list view.
    func deactivate(_ key: WarmKey) {
        removeWarmSession(key, closeSession: true, reconcileAfter: true)
    }

    private func removeWarmSession(_ key: WarmKey,
                                   closeSession: Bool,
                                   reconcileAfter: Bool) {
        clearSendFailureNotices(for: key)
        clearPendingInputRequests(for: key)
        let t = warmTerminals.removeValue(forKey: key)
        if closeSession {
            t?.close()
        }
        autoWarmedKeys.remove(key)
        activationOrder.removeAll { $0 == key }
        if let tmuxId = key.tmuxSessionId, popupActiveForTmuxId == tmuxId {
            closePopup()
        }
        if activeKey == key {
            activeKey = nil
            drawerExpanded = false
        }
        if previousActiveKey == key {
            previousActiveKey = nil
        }
        lastEnteredAt.removeValue(forKey: key)
        if reconcileAfter {
            reconcileGridRefreshPolicy()
        }
    }

    #if DEBUG
    var autoWarmedKeysForTesting: Set<WarmKey> { autoWarmedKeys }
    var previewPollingIntervalsForTesting: [Int: Int] {
        previewPoller.activeIntervalsForTesting
    }
    var isPreviewPollingForTesting: Bool {
        previewPoller.isRunningForTesting
    }

    func resetRuntimeForTesting() {
        skipTerminalStartForTesting = true
        reconnectTask?.cancel()
        reconnectTask = nil
        stopSessionListPolling()
        reconnectBackoff = 5

        tearDownAllWarm()
        pausedSessions.removeAll()
        popupTerminal = nil
        popupActiveForTmuxId = nil

        sessions.removeAll()
        directShells.removeAll()
        browserSessions.removeAll()
        browserStates.removeAll()
        lastPreview.removeAll()
        lastPreviewPolledAt.removeAll()
        cwdCache.removeAll()

        pendingRename = nil
        pendingKill = nil
        textEditorRequest = nil
        voiceLongPress = nil
        sendFailureNotice = nil
        ctrlArmed = false
        drawerExpanded = false
        editMode = false
        collapsedGroups.removeAll()

        suppressConfigSaveForTesting = true
        config = .defaults
        suppressConfigSaveForTesting = false

        previewPoller.stop(preserveAttemptTimestamps: false)
        connection = .disconnected
    }

    func markAutoWarmedForTesting(_ key: WarmKey) {
        autoWarmedKeys.insert(key)
    }

    func clearAutoWarmedForTesting() {
        autoWarmedKeys.removeAll()
    }

    func installWarmTerminalForTesting(_ terminal: TerminalSession, for key: WarmKey) {
        configureTerminalLifecycle(terminal, for: key)
        warmTerminals[key] = terminal
        if !activationOrder.contains(key) {
            activationOrder.append(key)
        }
    }

    func removeKilledTmuxSessionLocallyForTesting(id: Int) {
        removeKilledTmuxSessionLocally(id: id)
    }
    #endif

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
        textEditorRequest = nil
        cancelVoiceLongPressRequest()
        for (_, t) in warmTerminals { t.close() }
        warmTerminals.removeAll()
        autoWarmedKeys.removeAll()
        sendFailureNotices.removeAll()
        activationOrder.removeAll()
        activeKey = nil
        drawerExpanded = false
        previousActiveKey = nil
        lastEnteredAt.removeAll()
    }
}
