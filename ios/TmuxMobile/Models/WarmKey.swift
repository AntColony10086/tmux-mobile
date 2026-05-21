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

extension WarmKey {
    /// Stable string encoding for persistence (used by cardOrder).
    var encodedString: String {
        switch self {
        case .tmux(let id):   return "tmux:\(id)"
        case .direct(let id): return "direct:\(id.uuidString)"
        }
    }

    static func fromEncodedString(_ s: String) -> WarmKey? {
        let parts = s.split(separator: ":", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        let prefix = parts[0]
        let suffix = String(parts[1])
        switch prefix {
        case "tmux":
            guard let id = Int(suffix) else { return nil }
            return .tmux(id)
        case "direct":
            guard let uuid = UUID(uuidString: suffix) else { return nil }
            return .direct(uuid)
        default:
            return nil
        }
    }
}
