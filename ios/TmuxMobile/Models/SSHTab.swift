import Foundation

/// One open SSH terminal tab under a saved host. Owned by `AppState.tabs`.
/// Each tab has its own PTY via `TerminalSession`, keyed by `WarmKey.direct(tab.id)`.
struct SSHTab: Identifiable, Hashable, Sendable {
    var id: UUID
    /// The host this tab belongs to.
    var hostId: UUID
    /// User-facing label. Defaults to the host label; can be renamed.
    var label: String
    /// Initial working directory.
    var initialCwd: String?

    init(id: UUID = UUID(), hostId: UUID, label: String, initialCwd: String? = nil) {
        self.id = id
        self.hostId = hostId
        self.label = label
        self.initialCwd = initialCwd
    }
}
