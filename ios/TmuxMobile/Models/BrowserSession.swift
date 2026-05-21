import Foundation

/// One row in the drawer that represents a remote file-browser session.
/// Like DirectShell, intentionally NOT Codable — browser sessions do not
/// persist across app launches (matches the cache-cleanup discipline).
struct BrowserSession: Identifiable, Hashable, Sendable {
    let id: UUID
    var name: String
    var startingPath: String
}
