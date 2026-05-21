import Foundation
import Citadel
import NIOCore
import NIOSSH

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
final class TerminalSession {
    let mode: TerminalMode

    /// Bytes received from the remote PTY (stdout + stderr merged).
    var onBytes: ((Data) -> Void)?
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

    private let config: ConnectionConfig
    private let password: String

    private var client: Citadel.SSHClient?
    private var outbound: TTYStdinWriter?
    private var task: Task<Void, Never>?
    private var closeContinuation: AsyncStream<Void>.Continuation?
    private var hasFiredOnClose = false

    /// True once the SSH PTY is negotiated and ready to accept input. The
    /// view layer can use this to avoid prematurely consuming the user's
    /// input when the PTY hasn't been established yet.
    var isReady: Bool { outbound != nil }

    /// Convenience for callers that just want the tmux session number when
    /// `mode == .tmuxAttach`. Returns nil for direct-shell mode.
    var tmuxSessionId: Int? {
        if case .tmuxAttach(let sid) = mode { return sid }
        return nil
    }

    /// Backward-compat sessionId accessor (tmux-only). AppState's legacy
    /// expandSession still uses this; phase 3 migrates it. Returns -1
    /// for direct-shell mode (never read because AppState never asks).
    var sessionId: Int { tmuxSessionId ?? -1 }

    init(mode: TerminalMode, config: ConnectionConfig, password: String) {
        self.mode = mode
        self.config = config
        self.password = password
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
        let modeCopy = mode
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
                        bootstrap = "tmux attach -t \(shellSingleQuote("$\(sid)"))\n"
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
                                        await MainActor.run { self?.onBytes?(data) }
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
    func write(_ data: ArraySlice<UInt8>) {
        guard let outbound else { return }
        var buf = ByteBuffer()
        buf.writeBytes(data)
        Task { try? await outbound.write(buf) }
    }

    /// Enter copy-mode and scroll up half a page. Used as the first tick
    /// of a scrollback gesture — gets the user into copy-mode without
    /// requiring a separate "enter copy-mode" affordance. Sends `S-PageUp`
    /// which the user's tmux config binds in the root table to
    /// `copy-mode -u`. If already in copy-mode-vi (default keys), `S-PageUp`
    /// is unbound so this is a harmless no-op.
    func sendEnterScrollback() {
        // S-PageUp: ESC [ 5 ; 2 ~
        write(ArraySlice([0x1B, 0x5B, 0x35, 0x3B, 0x32, 0x7E]))
    }

    /// Scroll the viewport one line up in copy-mode-vi (default Ctrl-Y =
    /// vim-style `scroll-up`). Use this instead of `k` (cursor-up) so the
    /// view actually moves regardless of where the caret happens to be.
    /// Only safe to call after entering copy-mode.
    func sendScrollLineUp() {
        write(ArraySlice([0x19])) // Ctrl-Y
    }

    /// Scroll the viewport one line down in copy-mode-vi (default Ctrl-E =
    /// vim-style `scroll-down`). `j` would only move the caret, not the
    /// view, so down-scrolling appeared not to work.
    func sendScrollLineDown() {
        write(ArraySlice([0x05])) // Ctrl-E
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
        onClose?(error)
    }
}
