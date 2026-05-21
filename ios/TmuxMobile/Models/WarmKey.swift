import Foundation

/// Identifies an activatable session in the app: either a server-side tmux
/// session (addressed by its `$N` numeric id), an app-local direct SSH
/// shell row (addressed by a UUID), or a remote file-browser session
/// (addressed by a UUID).
///
/// Replaces the bare `Int` session id that earlier code used everywhere as
/// "the active session". Letting all kinds coexist in the same dictionary
/// keys and same active-slot avoids parallel state.
enum WarmKey: Hashable, Sendable {
    case tmux(Int)
    case direct(UUID)
    case browser(UUID)

    var tmuxSessionId: Int? {
        if case .tmux(let id) = self { return id }
        return nil
    }

    var directShellId: UUID? {
        if case .direct(let id) = self { return id }
        return nil
    }

    var browserSessionId: UUID? {
        if case .browser(let id) = self { return id }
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

    var isBrowser: Bool {
        if case .browser = self { return true }
        return false
    }
}

extension WarmKey {
    /// Stable string encoding for persistence (used by cardOrder).
    var encodedString: String {
        switch self {
        case .tmux(let id):    return "tmux:\(id)"
        case .direct(let id):  return "direct:\(id.uuidString)"
        case .browser(let id): return "browser:\(id.uuidString)"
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
        case "browser":
            guard let uuid = UUID(uuidString: suffix) else { return nil }
            return .browser(uuid)
        default:
            return nil
        }
    }
}
