import SwiftUI

/// Unified entry for rename/kill sheets in the drawer. Covers SSH tabs and
/// browser sessions.
enum DrawerEntry: Identifiable, Hashable {
    case tab(SSHTab)
    case browser(BrowserSession)

    var id: WarmKey {
        switch self {
        case .tab(let t):    return .direct(t.id)
        case .browser(let b): return .browser(b.id)
        }
    }

    var displayName: String {
        switch self {
        case .tab(let t):    return t.label
        case .browser(let b): return b.name
        }
    }

    var iconName: String {
        switch self {
        case .tab:     return "terminal"
        case .browser: return "folder.fill"
        }
    }

    @ViewBuilder
    var trailingBadges: some View {
        EmptyView()
    }
}
