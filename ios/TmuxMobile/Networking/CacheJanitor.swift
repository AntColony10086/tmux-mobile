import Foundation

/// Disk-cache hygiene for the file-browser feature (spec § 5).
/// Owns a dedicated subdirectory under `temporaryDirectory/` so
/// `purge()` is safe: it can never accidentally touch unrelated tmp
/// files written by other transfers.
enum CacheJanitor {
    /// Dedicated cache directory for browser downloads.
    static let dir: URL = FileManager.default.temporaryDirectory
        .appendingPathComponent("server-browser-cache", isDirectory: true)

    /// Ensure the cache directory exists. Idempotent.
    static func ensureExists() {
        try? FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true
        )
    }

    /// Remove the entire cache directory and re-create it empty.
    /// Run on app launch, on SSH disconnect, and on app foregrounding
    /// when connection is offline.
    static func purge() {
        try? FileManager.default.removeItem(at: dir)
        ensureExists()
    }

    /// Delete one file. Safety-checks the path is inside the cache
    /// dir (paranoid).
    static func deleteOne(_ url: URL) {
        guard url.path.hasPrefix(dir.path) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
