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

    /// Scroll the active pane back one page. Uses keyboard sequences, not
    /// SGR mouse events — tmux mouse handling depends on `set mouse on`
    /// being effective AND on inner apps not stealing mouse, neither of
    /// which we can guarantee here. Keyboard sequences hit tmux's key
    /// tables directly.
    ///
    /// Sequence: `S-PageUp` then `PageUp`.
    ///   - `S-PageUp` is bound in the user's root table to `copy-mode -u`
    ///     (enter copy-mode + scroll up half page). In copy-mode-vi it is
    ///     unbound by default, so calling it while already in copy-mode is
    ///     a no-op.
    ///   - `PageUp` does nothing in the root table (shell ignores) but in
    ///     copy-mode-vi is `halfpage-up`. So calling it after `S-PageUp`
    ///     scrolls another half page either way.
    /// Combined effect: each call scrolls roughly one full page back,
    /// idempotent on the copy-mode entry.
    func sendWheelUp() {
        // S-PageUp:  ESC [ 5 ; 2 ~  (xterm modifier 2 = shift)
        write(ArraySlice([0x1B, 0x5B, 0x35, 0x3B, 0x32, 0x7E]))
        // PageUp:    ESC [ 5 ~
        write(ArraySlice([0x1B, 0x5B, 0x35, 0x7E]))
    }

    /// Scroll the active pane forward one half page. In copy-mode-vi
    /// (default), `PageDown` = `halfpage-down`. In the root table the
    /// shell ignores it harmlessly, so this is only effective once the
    /// user has scrolled up first (which puts them in copy-mode). That's
    /// the natural flow anyway — you only scroll forward after scrolling
    /// back.
    func sendWheelDown() {
        // PageDown:  ESC [ 6 ~
        write(ArraySlice([0x1B, 0x5B, 0x36, 0x7E]))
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
