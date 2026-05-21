import Foundation
import Citadel

/// Direct SSH-tmux client. No daemon required. Every method runs one remote
/// command on the user's Mac via the existing `SSHTransport`.
///
/// PATH is set explicitly so the SSH non-interactive shell can find tmux
/// regardless of the user's `.zshrc` / `.zshenv` / `.profile`. We cover both
/// Apple Silicon (`/opt/homebrew/bin`) and Intel (`/usr/local/bin`) Homebrew
/// layouts and append whatever the SSH session already has on `$PATH`.
actor SSHTmuxClient {
    /// Prepended to every remote command. Exposed `internal` for unit tests.
    static let pathPrefix = "PATH=/opt/homebrew/bin:/usr/local/bin:$PATH "

    private let transport: SSHTransport

    init(transport: SSHTransport = SSHTransport()) {
        self.transport = transport
    }

    func connect(config: ConnectionConfig, password: String) async throws {
        try await transport.connect(
            host: config.host,
            port: config.port,
            username: config.username,
            password: password
        )
    }

    func disconnect() async {
        await transport.disconnect()
    }

    var isConnected: Bool {
        get async { await transport.isConnected }
    }

    // MARK: - Session operations

    /// `tmux list-sessions -F "..."` — returns the live session list.
    func listSessions() async throws -> [TmuxSession] {
        let cmd = Self.pathPrefix
            + "tmux list-sessions -F "
            + "'#{session_id}|#{session_name}|#{session_attached}|#{session_windows}' "
            + "2>/dev/null || true"
        let raw = try await transport.run(cmd)
        return Self.parseSessions(raw)
    }

    /// `tmux new-session -d -s NAME`. Caller re-fetches list afterwards.
    func createSession(name: String) async throws {
        let quoted = shellSingleQuote(name)
        let cmd = Self.pathPrefix + "tmux new-session -d -s \(quoted)"
        _ = try await transport.run(cmd)
    }

    /// `tmux kill-session -t $N`.
    func killSession(id: Int) async throws {
        let cmd = Self.pathPrefix + "tmux kill-session -t \(shellSingleQuote("$\(id)"))"
        _ = try await transport.run(cmd)
    }

    /// `tmux rename-session -t $N NEW`.
    func renameSession(id: Int, newName: String) async throws {
        let cmd = Self.pathPrefix
            + "tmux rename-session -t \(shellSingleQuote("$\(id)")) "
            + shellSingleQuote(newName)
        _ = try await transport.run(cmd)
    }

    /// `tmux display -p -t $N '#{pane_current_path}'` — returns the cwd of
    /// the active pane of session `$id`. Throws on tmux error; returns the
    /// trimmed path on success. Caller handles nil / non-absolute response.
    ///
    /// The session id is a bare integer (e.g. `0`, `1`, `2`); tmux expects
    /// the `$N` form as the target, which `shellSingleQuote("$\(id)")` produces
    /// (e.g. `'$0'`).
    func paneCurrentPath(forId id: Int) async throws -> String {
        let cmd = Self.pathPrefix
            + "tmux display -p -t \(shellSingleQuote("$\(id)")) '#{pane_current_path}'"
        let raw = try await transport.run(cmd)
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `tmux display -p -t $N '#{pane_in_mode}'` — true if the active pane
    /// is in any tmux mode (copy-mode, choose-mode, etc.). Used by the
    /// scrollback gesture to detect when our cached `inScrollback` flag
    /// has gone stale (e.g. user typed `q` to exit copy-mode out-of-band).
    func paneInMode(forId id: Int) async throws -> Bool {
        let cmd = Self.pathPrefix
            + "tmux display -p -t \(shellSingleQuote("$\(id)")) '#{pane_in_mode}'"
        let raw = try await transport.run(cmd)
        return raw.trimmingCharacters(in: .whitespacesAndNewlines) == "1"
    }

    /// Capture older tmux pane history.
    ///
    /// Issues `tmux capture-pane -p -t $N -S -<startOffset> -E -<endOffset>`
    /// and returns the raw UTF-8 bytes of the output (may include ANSI
    /// sequences). `startOffset` is the upper line boundary (lines back from
    /// the current head of the scrollback) and `endOffset` is the lower
    /// boundary — so `startOffset > endOffset`.
    ///
    /// Mirrors the `paneCurrentPath` pattern: one `transport.run` call,
    /// trim unnecessary trailing whitespace (capture-pane ends with `\n`),
    /// convert to bytes.
    ///
    /// Spec § 2 — consumed by `TerminalSession.fetchOlderHistory`.
    func captureOlderPane(sessionId: Int, startOffset: Int, endOffset: Int) async throws -> [UInt8] {
        let cmd = Self.pathPrefix
            + "tmux capture-pane -p -t \(shellSingleQuote("$\(sessionId)")) "
            + "-S -\(startOffset) -E -\(endOffset)"
        let raw = try await transport.run(cmd)
        // capture-pane appends a trailing newline; keep all other content intact.
        let trimmed = raw.hasSuffix("\n") ? String(raw.dropLast()) : raw
        return Array(trimmed.utf8)
    }

    /// Capture the current visible content of a tmux pane (no history).
    /// Used by TmuxPreviewPoller for the home-grid thumbnails (§ 8).
    ///
    /// Mirrors `captureOlderPane`: one `transport.run` call, trims the
    /// trailing newline that `capture-pane -p` always appends.
    func capturePane(sessionId: Int) async throws -> String {
        let cmd = Self.pathPrefix
            + "tmux capture-pane -p -t \(shellSingleQuote("$\(sessionId)"))"
        let raw = try await transport.run(cmd)
        let trimmed = raw.hasSuffix("\n") ? String(raw.dropLast()) : raw
        return trimmed
    }

    /// Returns a factory closure that produces the live `Citadel.SSHClient`
    /// from this client's own transport. Used by `AppState` to wire up
    /// `SFTPTransferClient` without exposing `transport` directly.
    ///
    /// `nonisolated` because it only captures `transport` (a constant let) and
    /// constructs a closure — it performs no actor-isolated work itself, so it
    /// can be called from a synchronous context such as `AppState`'s init.
    nonisolated func makeSFTPFactory() -> @Sendable () async throws -> Citadel.SSHClient {
        return { [transport] in
            guard let c = await transport.citadelClient else {
                throw SSHError.notConnected
            }
            return c
        }
    }

    // MARK: - Parser

    /// Parse `tmux list-sessions -F` output into [TmuxSession].
    /// Format: `$N|name|attached|windows` per line. Blank and malformed lines
    /// are dropped silently.
    static func parseSessions(_ raw: String) -> [TmuxSession] {
        var out: [TmuxSession] = []
        for rawLine in raw.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            let parts = line.split(separator: "|", omittingEmptySubsequences: false)
            guard parts.count == 4 else { continue }
            guard parts[0].hasPrefix("$"),
                  let id = Int(parts[0].dropFirst())
            else { continue }
            guard let attached = Int(parts[2]),
                  let windows = Int(parts[3])
            else { continue }
            out.append(TmuxSession(
                id: id,
                name: String(parts[1]),
                attached: attached == 1,
                windows: windows
            ))
        }
        return out
    }
}
