import Foundation

/// One tmux session as reported by `tmux list-sessions`.
///
/// Slim model — id, name, attached, windows. The daemon-derived fields
/// (preview/status/last_change_at/log_*) are gone along with the daemon.
struct TmuxSession: Codable, Identifiable, Hashable, Sendable {
    let id: Int
    let name: String
    let attached: Bool
    let windows: Int
}
