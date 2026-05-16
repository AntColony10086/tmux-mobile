import Foundation

/// Status enum corresponding to the `status` JSON field returned by `tmux-mobile get`.
enum SessionStatus: String, Codable, Sendable {
    case outputting
    case idle
    case unknown

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = SessionStatus(rawValue: raw) ?? .unknown
    }
}

/// One tmux session as reported by the daemon.
struct TmuxSession: Codable, Identifiable, Hashable, Sendable {
    let id: Int
    let name: String
    let attached: Bool
    let windows: Int
    let status: SessionStatus
    let lastChangeAt: String?
    let preview: [String]
    let logFile: String?
    let logTotalLines: Int
    let logSizeBytes: Int?

    /// Slim init used by the no-daemon `SSHTmuxClient` parser. Other fields
    /// get neutral defaults; they'll be removed entirely in Task 3.
    init(id: Int, name: String, attached: Bool, windows: Int) {
        self.id = id
        self.name = name
        self.attached = attached
        self.windows = windows
        self.status = .unknown
        self.lastChangeAt = nil
        self.preview = []
        self.logFile = nil
        self.logTotalLines = 0
        self.logSizeBytes = nil
    }

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case attached
        case windows
        case status
        case lastChangeAt = "last_change_at"
        case preview
        case logFile = "log_file"
        case logTotalLines = "log_total_lines"
        case logSizeBytes = "log_size_bytes"
    }
}

/// Top-level response from `tmux-mobile get`.
struct GetResponse: Codable, Sendable {
    let version: Int
    let scannedAt: String?
    let sessions: [TmuxSession]

    enum CodingKeys: String, CodingKey {
        case version
        case scannedAt = "scanned_at"
        case sessions
    }
}
