import Foundation

/// Identifies an activatable session in the app: either an SSH terminal tab
/// (addressed by the tab's UUID) or a remote file-browser session (addressed
/// by a UUID).
enum WarmKey: Hashable, Sendable {
    case direct(UUID)
    case browser(UUID)

    var directTabId: UUID? {
        if case .direct(let id) = self { return id }
        return nil
    }

    var browserSessionId: UUID? {
        if case .browser(let id) = self { return id }
        return nil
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
