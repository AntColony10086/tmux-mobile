import SwiftUI

/// Unified DrawerEntry: either a tmux session (server-derived) or a direct
/// shell row (app-owned). Both render through the same card component.
enum DrawerEntry: Identifiable, Hashable {
    case tmux(TmuxSession)
    case direct(DirectShell)

    var id: WarmKey {
        switch self {
        case .tmux(let s): return .tmux(s.id)
        case .direct(let d): return .direct(d.id)
        }
    }

    var displayName: String {
        switch self {
        case .tmux(let s): return s.name
        case .direct(let d): return d.name
        }
    }

    var iconName: String {
        switch self {
        case .tmux: return "square.grid.2x2"
        case .direct: return "chevron.right.square"
        }
    }

    @ViewBuilder
    var trailingBadges: some View {
        switch self {
        case .tmux(let s):
            if s.attached {
                Image(systemName: "person.fill")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Text("\(s.windows)w")
                .font(.caption2)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.secondary.opacity(0.15))
                .clipShape(Capsule())
        case .direct:
            EmptyView()
        }
    }
}
