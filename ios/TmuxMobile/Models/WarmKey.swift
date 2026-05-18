import Foundation

/// Identifies an activatable session in the app: either a server-side tmux
/// session (addressed by its `$N` numeric id) or an app-local direct SSH
/// shell row (addressed by a UUID).
///
/// Replaces the bare `Int` session id that earlier code used everywhere as
/// "the active session". Letting both kinds coexist in the same dictionary
/// keys and same active-slot avoids parallel state.
enum WarmKey: Hashable, Sendable {
    case tmux(Int)
    case direct(UUID)

    var tmuxSessionId: Int? {
        if case .tmux(let id) = self { return id }
        return nil
    }

    var directShellId: UUID? {
        if case .direct(let id) = self { return id }
        return nil
    }

    var isTmux: Bool {
        if case .tmux = self { return true }
        return false
    }

    var isDirect: Bool {
        if case .direct = self { return true }
        return false
    }
}
