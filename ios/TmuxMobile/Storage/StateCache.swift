import Foundation

/// On-disk cache of the last successful session-list fetch, used to render
/// UI while offline.
///
/// Layout under `<documents>/TmuxMobileCache/`:
///   - sessions.json : `[TmuxSession]`
///
/// (Previous versions also stored per-session scrollback under `history/`.
/// Terminal mode replaced the scrollback view, so those files are no longer
/// written — any old files left over are harmless and self-cleaning since
/// nothing reads them.)
actor StateCache {
    static let shared = StateCache()

    private let fileManager = FileManager.default

    private var cacheRoot: URL {
        let docs = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let url = docs.appendingPathComponent("TmuxMobileCache", isDirectory: true)
        if !fileManager.fileExists(atPath: url.path) {
            try? fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        }
        return url
    }

    // MARK: - Sessions

    func saveSessions(_ sessions: [TmuxSession]) {
        let url = cacheRoot.appendingPathComponent("sessions.json")
        if let data = try? JSONEncoder().encode(sessions) {
            try? data.write(to: url, options: .atomic)
        }
    }

    func loadSessions() -> [TmuxSession]? {
        let url = cacheRoot.appendingPathComponent("sessions.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode([TmuxSession].self, from: data)
    }
}
