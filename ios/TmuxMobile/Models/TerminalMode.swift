import Foundation

/// How a `TerminalSession` should bootstrap once the PTY is negotiated.
///
/// - `.tmuxAttach(sessionId:)` — write `tmux attach -t '$N'\n` as the
///   first payload. Used by every row that comes from `tmux ls`.
/// - `.directShell(initialCwd:)` — let the default login shell run.
///   If `initialCwd` is non-nil, prefix it with `cd '<path>'; clear\n`
///   so the terminal lands cleanly in the requested directory.
enum TerminalMode: Equatable, Sendable {
    case tmuxAttach(sessionId: Int)
    case directShell(initialCwd: String?)
}
