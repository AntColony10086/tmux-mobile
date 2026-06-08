/// One tmux session as reported by `tmux list-sessions`.
///
/// Slim model — id, name, attached, windows. The daemon-derived fields
/// (preview/status/last_change_at/log_*) are gone along with the daemon.
struct TmuxSession: Codable, Identifiable, Hashable, Sendable {
    let id: Int
    let name: String
    let attached: Bool
    let windows: Int
    let activePaneIndex: Int?
    let activePaneTitle: String?
    let activePaneCommand: String?

    init(id: Int,
         name: String,
         attached: Bool,
         windows: Int,
         activePaneIndex: Int? = nil,
         activePaneTitle: String? = nil,
         activePaneCommand: String? = nil) {
        self.id = id
        self.name = name
        self.attached = attached
        self.windows = windows
        self.activePaneIndex = activePaneIndex
        self.activePaneTitle = activePaneTitle
        self.activePaneCommand = activePaneCommand
    }

    var paneBorderTitle: String {
        let title = activePaneTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let command = activePaneCommand?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let label = title.isEmpty ? (command.isEmpty ? name : command) : title
        guard let activePaneIndex else { return label }
        return "[\(activePaneIndex)] \(label)"
    }

    var activePaneShowsActivity: Bool {
        guard let first = activePaneTitle?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .first
        else { return false }
        return Self.activitySpinnerFrames.contains(first)
    }

    private static let activitySpinnerFrames: Set<Character> = [
        "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"
    ]
}
