import Foundation
import Citadel

/// Geometry for one tmux pane in terminal-cell coordinates.
///
/// `tmux list-panes` reports `pane_left`, `pane_top`, `pane_width`, and
/// `pane_height` in the same cell grid used by the attached terminal. Keeping
/// this model pure makes pane hit-testing unit-testable before UIKit tap
/// plumbing maps a touch point into a terminal row/column.
struct TmuxPaneGeometry: Equatable, Sendable {
    let id: String
    let left: Int
    let top: Int
    let width: Int
    let height: Int
    let active: Bool

    func contains(col: Int, row: Int) -> Bool {
        col >= left &&
            col < left + width &&
            row >= top &&
            row < top + height
    }

    static func hitTest(col: Int, row: Int, panes: [TmuxPaneGeometry]) -> TmuxPaneGeometry? {
        panes.first { $0.contains(col: col, row: row) }
    }
}

/// Pure selection policy for app-side tmux pane taps.
///
/// Kept separate from `TerminalSession` so the guardrails are unit-testable:
/// tapping the already-active pane is a no-op, and repeated taps on the same
/// inactive pane are debounced to avoid spamming `tmux select-pane` while the
/// remote active-pane state is catching up.
enum TmuxPaneSelectionDecision {
    static let debounceInterval: TimeInterval = 0.35

    static func shouldIssueSelect(
        target: TmuxPaneGeometry,
        lastSelectedPaneId: String?,
        lastSelectAt: Date?,
        now: Date = Date()
    ) -> Bool {
        if target.active { return false }
        guard target.id == lastSelectedPaneId, let lastSelectAt else {
            return true
        }
        return now.timeIntervalSince(lastSelectAt) >= debounceInterval
    }
}

/// Direct SSH-tmux client. No daemon required. Every method runs one remote
/// command on the user's Mac via the existing `SSHTransport`.
///
/// PATH is set explicitly so the SSH non-interactive shell can find tmux
/// regardless of the user's `.zshrc` / `.zshenv` / `.profile`. We cover both
/// Apple Silicon (`/opt/homebrew/bin`) and Intel (`/usr/local/bin`) Homebrew
/// layouts and append whatever the SSH session already has on `$PATH`.
actor SSHTmuxClient {
    /// Prepended to every remote command. Exposed `internal` for unit tests.
    static let pathPrefix = "LC_ALL=C.UTF-8 LANG=C.UTF-8 PATH=/opt/homebrew/bin:/usr/local/bin:$PATH "
    static let sessionFieldSeparator = "__TMUXMOBILE_SEP__"
    private static let legacySessionFieldSeparator = "\u{1F}"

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
        let sep = Self.sessionFieldSeparator
        let format = [
            "#{session_id}",
            "#{session_name}",
            "#{session_attached}",
            "#{session_windows}",
            "#{pane_index}",
            "#{pane_title}",
            "#{pane_current_command}"
        ].joined(separator: sep)
        let cmd = Self.pathPrefix
            + "tmux list-sessions -F "
            + shellSingleQuote(format)
            + " "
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
    /// Retained for the legacy preview poller, which now stays stopped on
    /// the list home.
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

    /// `tmux list-panes -F "..."` — returns pane geometry for hit-testing.
    ///
    /// Coordinates are terminal-cell based and cover the whole attached tmux
    /// session. The caller maps an app tap to a cell coordinate, hit-tests this
    /// result, then selects the returned pane id with `selectPane`.
    func listPanes(sessionId: Int) async throws -> [TmuxPaneGeometry] {
        let cmd = Self.pathPrefix
            + "tmux list-panes -t \(shellSingleQuote("$\(sessionId)")) "
            + "-F '#{pane_id}|#{pane_left}|#{pane_top}|#{pane_width}|#{pane_height}|#{pane_active}' "
            + "2>/dev/null || true"
        let raw = try await transport.run(cmd)
        return Self.parsePanes(raw)
    }

    /// Select a tmux pane by its stable pane id, e.g. `%3`.
    func selectPane(paneId: String) async throws {
        let cmd = Self.pathPrefix + "tmux select-pane -t \(shellSingleQuote(paneId))"
        _ = try await transport.run(cmd)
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
    /// Current format uses a printable separator:
    /// `$N<sep>name<sep>attached<sep>windows<sep>pane_index<sep>pane_title<sep>pane_current_command`.
    /// The legacy ASCII unit separator and `$N|name|attached|windows` formats
    /// are still accepted so cached fixtures and older diagnostic output remain
    /// readable.
    static func parseSessions(_ raw: String) -> [TmuxSession] {
        var out: [TmuxSession] = []
        for rawLine in raw.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            let separator: String
            if line.contains(Self.sessionFieldSeparator) {
                separator = Self.sessionFieldSeparator
            } else if line.contains(Self.legacySessionFieldSeparator) {
                separator = Self.legacySessionFieldSeparator
            } else {
                separator = "|"
            }
            let parts = line.components(separatedBy: separator)
            guard parts.count == 4 || parts.count == 7 else { continue }
            guard parts[0].hasPrefix("$"),
                  let id = Int(parts[0].dropFirst())
            else { continue }
            guard let attached = Int(parts[2]),
                  let windows = Int(parts[3])
            else { continue }
            let paneIndex = parts.count >= 7 ? Int(parts[4]) : nil
            let paneTitle = parts.count >= 7 ? parts[5] : nil
            let paneCommand = parts.count >= 7 ? parts[6] : nil
            out.append(TmuxSession(
                id: id,
                name: parts[1],
                attached: attached == 1,
                windows: windows,
                activePaneIndex: paneIndex,
                activePaneTitle: paneTitle,
                activePaneCommand: paneCommand
            ))
        }
        return out
    }

    /// Parse `tmux list-panes -F` output into pane geometries.
    /// Format: `%pane|left|top|width|height|active` per line.
    static func parsePanes(_ raw: String) -> [TmuxPaneGeometry] {
        var out: [TmuxPaneGeometry] = []
        for rawLine in raw.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            let parts = line.split(separator: "|", omittingEmptySubsequences: false)
            guard parts.count == 6 else { continue }
            guard parts[0].hasPrefix("%"),
                  let left = Int(parts[1]),
                  let top = Int(parts[2]),
                  let width = Int(parts[3]),
                  let height = Int(parts[4]),
                  let active = Int(parts[5]),
                  width > 0,
                  height > 0
            else { continue }
            out.append(TmuxPaneGeometry(
                id: String(parts[0]),
                left: left,
                top: top,
                width: width,
                height: height,
                active: active == 1
            ))
        }
        return out
    }
}
