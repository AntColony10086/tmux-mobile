import Foundation

/// How a `TerminalSession` should bootstrap once the PTY is negotiated.
///
/// - `.directShell(initialCwd:)` — let the default login shell run.
///   If `initialCwd` is non-nil, prefix it with `cd '<path>'; clear\n`
///   so the terminal lands cleanly in the requested directory.
enum TerminalMode: Equatable, Sendable {
    case directShell(initialCwd: String?)
}
