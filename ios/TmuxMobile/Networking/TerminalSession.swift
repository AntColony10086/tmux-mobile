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
    let sessionId: Int

    /// Bytes received from the remote PTY (stdout + stderr merged).
    var onBytes: ((Data) -> Void)?
    /// Fired once when the session ends. `error` is nil on a clean close.
    var onClose: ((Error?) -> Void)?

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

    init(sessionId: Int, config: ConnectionConfig, password: String) {
        self.sessionId = sessionId
        self.config = config
        self.password = password
    }

    /// Open the connection, request the PTY, and start `tmux attach`.
    /// Idempotent — second calls are no-ops.
    func start(cols: Int, rows: Int) {
        guard task == nil else { return }
        let sid = sessionId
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

                    // First input: attach to the requested tmux session.
                    let attachCmd = "tmux attach -t \(shellSingleQuote("$\(sid)"))\n"
                    var attachBuf = ByteBuffer()
                    attachBuf.writeBytes(attachCmd.utf8)
                    try await outbound.write(attachBuf)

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

    /// Scroll one line up in copy-mode-vi (default `k` binding =
    /// `cursor-up`, which scrolls when the caret is at the top of the
    /// visible area). Only meaningful after `sendEnterScrollback()` has
    /// put the pane in copy-mode — otherwise the byte goes to the shell
    /// as a literal `k`.
    func sendScrollLineUp() {
        write(ArraySlice([0x6B])) // 'k'
    }

    /// Scroll one line down in copy-mode-vi (default `j` = `cursor-down`).
    /// Same caveat as `sendScrollLineUp` — only safe to call while
    /// already in copy-mode.
    func sendScrollLineDown() {
        write(ArraySlice([0x6A])) // 'j'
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
