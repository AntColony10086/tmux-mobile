import Foundation
import Observation
import UIKit
import Citadel
import NIOCore
import NIOSSH

enum SendResult: Equatable, Sendable {
    case success
    case notReady(String)
    case failed(String)

    var shouldClearComposedText: Bool {
        if case .success = self { return true }
        return false
    }

    var message: String? {
        switch self {
        case .success:
            return nil
        case .notReady(let message), .failed(let message):
            return message
        }
    }
}

/// Owns a live SSH PTY attached to a tmux session.
///
/// Lifecycle:
///   1. `start(cols:rows:)` — opens its own SSH connection (independent of the
///      JSON-over-exec polling client), requests a PTY of the given size,
///      runs `tmux attach -t '$N'` as the first input, and begins streaming
///      stdout/stderr bytes through `onBytes`.
///   2. Caller drives the session via `write(_:)` (key input) and
///      `resize(cols:rows:)` (view layout changes).
///   3. `close()` cancels the streaming task and tears down the connection.
///      `onClose(error)` is invoked exactly once.
///
/// The polling SSH client and this PTY connection are intentionally separate
/// so that one failing doesn't drag the other down — see the terminal-mode
/// design doc for the rationale.
@MainActor
@Observable
final class TerminalSession {
    let mode: TerminalMode

    /// Fired once when the session ends. `error` is nil on a clean close.
    var onClose: ((Error?) -> Void)?

    /// Called by the InputBar's keyboard-toggle button when it wants the
    /// terminal view to capture focus (and thus summon the soft keyboard).
    /// Wired by `TerminalHostView.makeUIView`. Default no-op so the
    /// session can be constructed before its view is attached.
    var requestFocus: () -> Void = {}

    /// Mirror of `requestFocus` for dismissing the keyboard. Calls
    /// `resignFirstResponder` on the terminal view.
    var requestUnfocus: () -> Void = {}

    /// Reference to the underlying SwiftTerm UIView so wheel-driven
    /// scrolling can drive its contentOffset programmatically. Set by
    /// TerminalHostView.makeUIView (weak so view teardown clears it).
    /// Used by ScrollWheelOverlay.
    weak var terminalViewRef: UIView?

    /// True while this session's tmux pane is in copy-mode (entered by
    /// the scrollback wheel). Per-session so switching active sessions
    /// can't desync. Read by `writeUserInput` to exit copy-mode lazily
    /// when the user types something, and by `ScrollWheelOverlay` to
    /// drive the thumb position.
    var inScrollback: Bool = false

    /// Lines scrolled back from the live tail while `inScrollback`.
    /// 0 = live tail, positive = lines back. Driven by the wheel as the
    /// user drags. @Observable propagation means the thumb redraws live
    /// without any extra refresh plumbing.
    var scrollbackLines: Int = 0

    /// Rolling tail of recent terminal output. Used for new-subscriber
    /// replay: when a TerminalHostView is created mid-session, it gets this
    /// buffer fed into it so the SwiftTerm view paints the last-known state.
    /// Capped at ~64 KB.
    private(set) var previewText: String = ""
    private static let previewTextCap: Int = 65_536


    /// Multicast PTY byte stream. Each subscriber receives every byte the
    /// session sees. New subscribers also get an immediate replay of
    /// `previewText`.
    private var byteSubscribers: [UUID: (Data) -> Void] = [:]

    /// Register a closure to receive every PTY byte. Returns a token
    /// to pass to `unsubscribeBytes`. Replays previewText immediately
    /// so the new subscriber is up-to-date.
    func subscribeBytes(_ closure: @escaping (Data) -> Void) -> UUID {
        let id = UUID()
        byteSubscribers[id] = closure
        if !previewText.isEmpty {
            closure(Data(previewText.utf8))
        }
        return id
    }

    /// Drop a subscriber. Safe to call with an unknown id (no-op).
    func unsubscribeBytes(_ id: UUID) {
        byteSubscribers.removeValue(forKey: id)
    }

    /// The SSH-tmux command client shared with `AppState`. Set by `AppState`
    /// after constructing the session for any `.tmuxAttach` session; left nil
    /// for direct-shell sessions (where `fetchOlderHistory` is a no-op).
    /// Weak so that `AppState` teardown isn't blocked by lingering sessions.
    ///
    /// `SSHTmuxClient` is an actor, so cross-actor calls from `fetchOlderHistory`
    /// are automatically serialised by Swift concurrency.
    var tmuxClient: SSHTmuxClient?

    nonisolated static func tmuxAttachBootstrapCommand(sessionId: Int) -> String {
        "exec tmux attach -t \(shellSingleQuote("$\(sessionId)"))\n"
    }

    private var attachedTmuxSessionId: Int?

    private var lastSelectedPaneId: String?
    private var lastPaneSelectAt: Date?

    private let config: ConnectionConfig
    private let password: String

    private var client: Citadel.SSHClient?
    private var outbound: TTYStdinWriter?
    private var task: Task<Void, Never>?
    private var closeContinuation: AsyncStream<Void>.Continuation?
    private var hasFiredOnClose = false
    private var pendingResumeSize: (cols: Int, rows: Int)?

    /// True once the SSH PTY is negotiated and ready to accept input. The
    /// view layer can use this to avoid prematurely consuming the user's
    /// input when the PTY hasn't been established yet.
    var isReady: Bool {
        if outbound != nil { return true }
        #if DEBUG
        if writeForTesting != nil { return true }
        #endif
        return false
    }

    #if DEBUG
    /// Test-only PTY writer override. Lets unit tests exercise write
    /// failures without opening a real SSH PTY.
    var writeForTesting: ((ArraySlice<UInt8>) async throws -> Void)?

    /// Test-only start override. Lets lifecycle tests verify pause/resume
    /// ordering without opening a real SSH PTY.
    var startForTesting: ((Int, Int) -> Void)?
    #endif

    /// Convenience for callers that just want the tmux session number when
    /// `mode == .tmuxAttach`. Returns nil for direct-shell mode.
    var tmuxSessionId: Int? {
        attachedTmuxSessionId
    }

    /// Backward-compat sessionId accessor (tmux-only). AppState's legacy
    /// expandSession still uses this; phase 3 migrates it. Returns -1
    /// for direct-shell mode (never read because AppState never asks).
    var sessionId: Int { tmuxSessionId ?? -1 }

    init(mode: TerminalMode, config: ConnectionConfig, password: String) {
        self.mode = mode
        self.config = config
        self.password = password
        if case .tmuxAttach(let sid) = mode {
            attachedTmuxSessionId = sid
        }
    }

    /// Backward-compatible convenience for the (legacy) tmux-only init
    /// site. Once AppState is migrated to WarmKey + mode-aware activate,
    /// this can be removed.
    convenience init(sessionId: Int, config: ConnectionConfig, password: String) {
        self.init(mode: .tmuxAttach(sessionId: sessionId), config: config, password: password)
    }

    /// Open the connection, request the PTY, and start `tmux attach`.
    /// Idempotent — second calls are no-ops.
    func start(cols: Int, rows: Int) {
        guard task == nil else { return }
        #if DEBUG
        if let startForTesting {
            startForTesting(cols, rows)
            return
        }
        #endif
        let modeCopy = mode
        let currentTmuxSessionId = tmuxSessionId
        let cfg = config
        let pw = password
        // `withPTY` requires non-zero col/row counts on the request, otherwise
        // many servers fall back to a 0x0 window which then upsets curses apps.
        let initialCols = max(cols, 20)
        let initialRows = max(rows, 5)

        task = Task { [weak self] in
            do {
                let client = try await Citadel.SSHClient.connect(
                    host: cfg.host,
                    port: cfg.port,
                    authenticationMethod: .passwordBased(username: cfg.username, password: pw),
                    hostKeyValidator: .acceptAnything(),
                    reconnect: .never,
                    algorithms: .all
                )
                await MainActor.run { self?.client = client }

                let (closeStream, closeCont) = AsyncStream<Void>.makeStream()
                await MainActor.run { self?.closeContinuation = closeCont }

                let req = SSHChannelRequestEvent.PseudoTerminalRequest(
                    wantReply: true,
                    term: "xterm-256color",
                    terminalCharacterWidth: initialCols,
                    terminalRowHeight: initialRows,
                    terminalPixelWidth: 0,
                    terminalPixelHeight: 0,
                    terminalModes: SSHTerminalModes([:])
                )

                try await client.withPTY(req) { inbound, outbound in
                    await MainActor.run { self?.outbound = outbound }

                    // First input depends on mode.
                    let bootstrap: String?
                    switch modeCopy {
                    case .tmuxAttach(let sid):
                        bootstrap = Self.tmuxAttachBootstrapCommand(
                            sessionId: currentTmuxSessionId ?? sid
                        )
                    case .directShell(let cwd):
                        if let cwd, !cwd.isEmpty {
                            bootstrap = "cd \(shellSingleQuote(cwd)); clear\n"
                        } else {
                            bootstrap = nil
                        }
                    }
                    if let bootstrap {
                        var buf = ByteBuffer()
                        buf.writeBytes(bootstrap.utf8)
                        try await outbound.write(buf)
                    }

                    // Two concurrent tasks:
                    //   - drain stdout/stderr → onBytes
                    //   - wait for close() signal
                    // First to finish wins; cancelAll() unwinds the other so
                    // the perform closure returns and Citadel closes the channel.
                    await withTaskGroup(of: Void.self) { group in
                        group.addTask {
                            do {
                                for try await chunk in inbound {
                                    let bytes: [UInt8]
                                    switch chunk {
                                    case .stdout(var buf):
                                        bytes = buf.readBytes(length: buf.readableBytes) ?? []
                                    case .stderr(var buf):
                                        bytes = buf.readBytes(length: buf.readableBytes) ?? []
                                    }
                                    if !bytes.isEmpty {
                                        let data = Data(bytes)
                                        await MainActor.run {
                                            guard let self else { return }
                                            self.appendPreview(data)
                                            self.notifyByteSubscribers(data)
                                        }
                                    }
                                }
                            } catch {
                                // EOF or remote error — end the stream loop
                                // and let the parent task report onClose.
                            }
                        }
                        group.addTask {
                            for await _ in closeStream { break }
                        }
                        _ = await group.next()
                        group.cancelAll()
                    }
                }

                try? await client.close()
                await MainActor.run { self?.fireClose(error: nil) }
            } catch {
                await MainActor.run { self?.fireClose(error: error) }
            }
        }
    }

    /// Forward bytes (typically from the terminal emulator delegate) into the
    /// remote PTY's stdin.
    @discardableResult
    func write(_ data: ArraySlice<UInt8>) async -> SendResult {
        #if DEBUG
        if let writeForTesting {
            do {
                try await writeForTesting(data)
                return .success
            } catch {
                return .failed(error.localizedDescription)
            }
        }
        #endif
        guard let outbound else { return .notReady("Terminal is not ready") }
        var buf = ByteBuffer()
        buf.writeBytes(data)
        do {
            try await outbound.write(buf)
            return .success
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// Completion-aware control bytes used by scrollback plumbing where
    /// there is no composed user text to retain on failure. Route through
    /// `write(_:)` and return its `SendResult` so callers mutate local
    /// copy-mode state only after the remote PTY write succeeds.
    @discardableResult
    private func writeControl(_ data: ArraySlice<UInt8>) async -> SendResult {
        await write(data)
    }

    /// Forward user-originated bytes (soft keyboard, InputBar special keys,
    /// voice transcript). If we're currently in tmux copy-mode (scrollback),
    /// prepend `q` so the keystroke reaches the live shell instead of being
    /// interpreted as a copy-mode command. Internal scroll keys (`Ctrl-Y`,
    /// `Ctrl-E`, `S-PageUp`, `q`) must go through `write` directly so they
    /// don't trigger this exit logic on themselves.
    @discardableResult
    func writeUserInput(_ data: ArraySlice<UInt8>) async -> SendResult {
        if inScrollback {
            var combined: [UInt8] = [0x71] // 'q' exits copy-mode-vi
            combined.append(contentsOf: data)
            let result = await write(ArraySlice(combined))
            if result.shouldClearComposedText {
                inScrollback = false
                scrollbackLines = 0
            }
            return result
        } else {
            return await write(data)
        }
    }

    /// Select the tmux pane under a terminal-cell coordinate.
    ///
    /// This is app-side tap focus only: `TerminalHostView` maps UIKit points
    /// to the terminal grid, `SSHTmuxClient.listPanes` reports tmux's current
    /// pane rectangles, and we issue `select-pane` for the hit pane. We keep
    /// SwiftTerm mouse reporting disabled, so taps never reach curses apps as
    /// mouse-button events.
    func selectTmuxPane(atCol col: Int, row: Int) async {
        guard let tmuxClient, let tmuxId = tmuxSessionId else { return }

        // If the scrollback wheel put tmux in copy-mode, exit it before
        // selecting. Verify remote mode first so a stale local flag does not
        // send a stray `q` to the live shell.
        if inScrollback {
            let stillInMode = (try? await tmuxClient.paneInMode(forId: tmuxId)) ?? false
            if stillInMode {
                let result = await sendExitScrollback()
                guard result.shouldClearComposedText else { return }
            }
            inScrollback = false
            scrollbackLines = 0
        }

        do {
            let panes = try await tmuxClient.listPanes(sessionId: tmuxId)
            guard let target = TmuxPaneGeometry.hitTest(col: col, row: row, panes: panes) else {
                return
            }

            let now = Date()
            guard TmuxPaneSelectionDecision.shouldIssueSelect(
                target: target,
                lastSelectedPaneId: lastSelectedPaneId,
                lastSelectAt: lastPaneSelectAt,
                now: now
            ) else {
                return
            }

            try await tmuxClient.selectPane(paneId: target.id)
            lastSelectedPaneId = target.id
            lastPaneSelectAt = now
        } catch {
            // Tap focus is best-effort; the next tap/list refresh can retry.
        }
    }

    /// Fetch `lines` older scrollback lines for this tmux session and feed
    /// them into the existing byte-subscriber stream so SwiftTerm appends
    /// them to its local buffer.
    ///
    /// `offsetFromTop` is how many lines back from the current local-buffer
    /// top the caller has already loaded; the fetch window is
    /// `[offsetFromTop + lines, offsetFromTop)` (exclusive end). Maps to
    /// `tmux capture-pane -p -S -<offsetFromTop + lines> -E -<offsetFromTop>`.
    ///
    /// No-op for direct-shell sessions (`tmuxClient` is nil).
    /// Spec § 2 (tmux older-history pill).
    func fetchOlderHistory(lines: Int, offsetFromTop: Int = 0) async {
        guard let tmuxClient, let tmuxId = tmuxSessionId else { return }
        let startOffset = offsetFromTop + lines
        let endOffset   = offsetFromTop
        do {
            let bytes = try await tmuxClient.captureOlderPane(
                sessionId: tmuxId,
                startOffset: startOffset,
                endOffset: endOffset
            )
            // `onBytes` consumers (SwiftTerm) must be called on the MainActor.
            // TerminalSession is @MainActor, so this is already on the main
            // thread; the explicit run is kept for clarity and safety in case
            // callers ever drive this from a background task.
            await MainActor.run {
                if !bytes.isEmpty {
                    let data = Data(bytes)
                    notifyByteSubscribers(data)
                }
            }
        } catch {
            // Silently bail — the pill can be re-tapped.
        }
    }

    /// Enter copy-mode and scroll up half a page. Used as the first tick
    /// of a scrollback gesture — gets the user into copy-mode without
    /// requiring a separate "enter copy-mode" affordance. Sends `S-PageUp`
    /// which the user's tmux config binds in the root table to
    /// `copy-mode -u`. If already in copy-mode-vi (default keys), `S-PageUp`
    /// is unbound so this is a harmless no-op.
    @discardableResult
    func sendEnterScrollback() async -> SendResult {
        // S-PageUp: ESC [ 5 ; 2 ~
        await writeControl(ArraySlice([0x1B, 0x5B, 0x35, 0x3B, 0x32, 0x7E]))
    }

    /// Scroll the viewport one line up in copy-mode-vi (default Ctrl-Y =
    /// vim-style `scroll-up`). Use this instead of `k` (cursor-up) so the
    /// view actually moves regardless of where the caret happens to be.
    /// Only safe to call after entering copy-mode.
    @discardableResult
    func sendScrollLineUp() async -> SendResult {
        await writeControl(ArraySlice([0x19])) // Ctrl-Y
    }

    /// Scroll the viewport one line down in copy-mode-vi (default Ctrl-E =
    /// vim-style `scroll-down`). `j` would only move the caret, not the
    /// view, so down-scrolling appeared not to work.
    @discardableResult
    func sendScrollLineDown() async -> SendResult {
        await writeControl(ArraySlice([0x05])) // Ctrl-E
    }

    /// Exit tmux copy-mode and return to the live pane. Sends `q` which
    /// is the default copy-mode-vi binding for cancel/exit.
    @discardableResult
    func sendExitScrollback() async -> SendResult {
        await writeControl(ArraySlice([0x71])) // 'q'
    }

    /// Push a window-size change to the remote PTY (SSH WINDOW_CHANGE message).
    func resize(cols: Int, rows: Int) {
        guard cols > 0, rows > 0 else { return }
        guard let outbound else { return }
        Task {
            try? await outbound.changeSize(cols: cols, rows: rows, pixelWidth: 0, pixelHeight: 0)
        }
    }

    /// Tear down the session. `onClose` will fire once the underlying task
    /// finishes unwinding (usually within milliseconds).
    func close() {
        closeContinuation?.yield()
        closeContinuation?.finish()
        closeContinuation = nil
        task?.cancel()
    }

    private func fireClose(error: Error?) {
        guard !hasFiredOnClose else { return }
        hasFiredOnClose = true
        client = nil
        outbound = nil
        closeContinuation = nil
        task = nil
        if isPausingNetwork {
            // Suppress the onClose callback so AppState doesn't tear
            // down warmTerminals[key] when we're just suspending the
            // SSH channel for the pause feature.
            let pendingResume = pendingResumeSize
            pendingResumeSize = nil
            isPausingNetwork = false
            hasFiredOnClose = false
            if let pendingResume {
                start(cols: pendingResume.cols, rows: pendingResume.rows)
            }
        } else {
            onClose?(error)
        }
    }

    /// True only while a user-initiated `pauseNetwork()` is unwinding
    /// the SSH task, so `fireClose` knows to swallow the `onClose`
    /// signal that would otherwise evict this session.
    private var isPausingNetwork: Bool = false

    /// User pressed Pause in the three-dot menu. Closes the SSH channel
    /// and keeps the `TerminalSession` struct available for a later resume.
    func pauseNetwork() {
        isPausingNetwork = true
        close()
    }

    /// Resume a previously-paused session. Re-opens SSH + re-runs the
    /// per-mode bootstrap (tmux attach / cd-clear) so the user lands
    /// back in the same tmux session or shell directory.
    func resumeNetwork(cols: Int, rows: Int) {
        if isPausingNetwork, task != nil {
            pendingResumeSize = (cols: cols, rows: rows)
            return
        }
        pendingResumeSize = nil
        isPausingNetwork = false
        hasFiredOnClose = false
        start(cols: cols, rows: rows)
    }

    #if DEBUG
    var hasFiredOnCloseForTesting: Bool { hasFiredOnClose }
    var hasPendingResumeForTesting: Bool { pendingResumeSize != nil }

    func fireCloseForTesting(pausing: Bool? = nil) {
        if let pausing {
            isPausingNetwork = pausing
        }
        fireClose(error: nil)
    }

    func beginPauseCloseForTesting() {
        isPausingNetwork = true
        hasFiredOnClose = false
        pendingResumeSize = nil
        task = Task {}
    }
    #endif

    /// Fan out bytes to every active subscriber.
    private func notifyByteSubscribers(_ data: Data) {
        for sub in byteSubscribers.values {
            sub(data)
        }
    }

    /// Append incoming PTY bytes to the rolling preview tail. Trims to
    /// `previewTextCap` bytes so unbounded output can't grow forever.
    private func appendPreview(_ data: Data) {
        guard let s = String(data: data, encoding: .utf8) else { return }
        previewText += s
        if previewText.utf8.count > Self.previewTextCap {
            previewText = String(previewText.suffix(Self.previewTextCap))
        }
    }
}
