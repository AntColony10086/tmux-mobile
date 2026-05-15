import Foundation

/// On-disk cache of the last successful daemon state, used to render UI while offline.
///
/// Layout under `<documents>/TmuxMobileCache/`:
///   - sessions.json                 : `[TmuxSession]`
///   - history/<sessionId>.json      : `CachedHistory`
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
        let historyDir = url.appendingPathComponent("history", isDirectory: true)
        if !fileManager.fileExists(atPath: historyDir.path) {
            try? fileManager.createDirectory(at: historyDir, withIntermediateDirectories: true)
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

    // MARK: - History

    func saveHistory(_ history: CachedHistory, for sessionId: Int) {
        let url = cacheRoot
            .appendingPathComponent("history", isDirectory: true)
            .appendingPathComponent("\(sessionId).json")
        if let data = try? JSONEncoder().encode(history) {
            try? data.write(to: url, options: .atomic)
        }
    }

    func loadHistory(for sessionId: Int) -> CachedHistory? {
        let url = cacheRoot
            .appendingPathComponent("history", isDirectory: true)
            .appendingPathComponent("\(sessionId).json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(CachedHistory.self, from: data)
    }

    /// Bulk-load every cached history file into a dictionary keyed by session id.
    func loadAllHistory() -> [Int: CachedHistory] {
        let dir = cacheRoot.appendingPathComponent("history", isDirectory: true)
        guard let files = try? fileManager.contentsOfDirectory(atPath: dir.path) else {
            return [:]
        }
        var result: [Int: CachedHistory] = [:]
        for file in files where file.hasSuffix(".json") {
            let idString = String(file.dropLast(".json".count))
            guard let id = Int(idString) else { continue }
            let url = dir.appendingPathComponent(file)
            if let data = try? Data(contentsOf: url),
               let cached = try? JSONDecoder().decode(CachedHistory.self, from: data) {
                result[id] = cached
            }
        }
        return result
    }

    func clearHistory(for sessionId: Int) {
        let url = cacheRoot
            .appendingPathComponent("history", isDirectory: true)
            .appendingPathComponent("\(sessionId).json")
        try? fileManager.removeItem(at: url)
    }
}
