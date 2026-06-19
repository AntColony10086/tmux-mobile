import Foundation

/// On-disk cache directory layout. Currently holds no cached data — the
/// directory is maintained for potential future use (browser cache, etc.).
/// The old tmux session cache was removed with the tmux feature.
actor StateCache {
    static let shared = StateCache()

    private let fileManager = FileManager.default

    var cacheRoot: URL {
        let docs = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let url = docs.appendingPathComponent("TmuxMobileCache", isDirectory: true)
        if !fileManager.fileExists(atPath: url.path) {
            try? fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        }
        return url
    }
}
