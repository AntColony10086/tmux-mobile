import SwiftUI

/// Unified DrawerEntry: either a tmux session (server-derived), a direct
/// shell row (app-owned), or a remote file-browser session.
/// All three render through the same card component.
enum DrawerEntry: Identifiable, Hashable {
    case tmux(TmuxSession)
    case direct(DirectShell)
    case browser(BrowserSession)

    var id: WarmKey {
        switch self {
        case .tmux(let s):    return .tmux(s.id)
        case .direct(let d):  return .direct(d.id)
        case .browser(let b): return .browser(b.id)
        }
    }

    var displayName: String {
        switch self {
        case .tmux(let s):    return s.name
        case .direct(let d):  return d.name
        case .browser(let b): return b.name
        }
    }

    var iconName: String {
        switch self {
        case .tmux:    return "square.grid.2x2"
        case .direct:  return "chevron.right.square"
        case .browser: return "folder.fill"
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
        case .browser:
            EmptyView()
        }
    }
}
