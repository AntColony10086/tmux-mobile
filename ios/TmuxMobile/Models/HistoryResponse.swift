import Foundation

/// Response from `tmux-mobile history <id> --since N` or `--tail N`.
struct HistoryResponse: Codable, Sendable {
    let lines: [String]
    let total: Int
    let truncated: Bool
}

/// Response from `tmux-mobile send` / `kill` / `rename` — same shape.
struct SendResponse: Codable, Sendable {
    let ok: Bool
    let error: String?

    init(ok: Bool, error: String? = nil) {
        self.ok = ok
        self.error = error
    }
}

/// Response from `tmux-mobile create` — also includes the new session id.
struct CreateResponse: Codable, Sendable {
    let ok: Bool
    let id: Int?
    let name: String?
    let error: String?
}
