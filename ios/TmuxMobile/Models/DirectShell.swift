import Foundation

/// One row in the drawer that represents a "direct SSH terminal":
/// an SSH PTY running a fresh shell (not tmux-attached). Identified by
/// a stable UUID. Holds only the row-level metadata — the live PTY is
/// owned by `TerminalSession` in the warm pool when activated.
///
/// Intentionally NOT `Codable` — direct shells do not persist across app
/// launches (per spec § 3 + 9).
struct DirectShell: Identifiable, Hashable, Sendable {
    let id: UUID
    var name: String
    var initialCwd: String?
}
