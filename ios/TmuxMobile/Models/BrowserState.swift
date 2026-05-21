import Foundation
import Observation

/// Live state for an open browser session (spec § 1). Holds the
/// current path, the cached listing, and loading/error flags. Persists
/// across grid ↔ session navigation so the user returns to where they
/// left off.
@Observable
@MainActor
final class BrowserState {
    let id: UUID
    var currentPath: String
    var entries: [SFTPTransferClient.Entry] = []
    var loading: Bool = false
    var error: String? = nil

    init(id: UUID, startingPath: String) {
        self.id = id
        self.currentPath = startingPath
    }
}
