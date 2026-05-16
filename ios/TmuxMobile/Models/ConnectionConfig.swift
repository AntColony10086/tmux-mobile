import Foundation

/// Where the input bar lives inside TerminalScreen.
enum InputBarMode: Equatable, Sendable {
    case docked
    /// `origin` is the bar's centre point in screen coordinates
    /// (matches SwiftUI's `.position(x:y:)` semantics).
    case floating(origin: CGPoint)
}

// CGPoint isn't Codable out of the box, and the associated value makes
// auto-synthesis impossible anyway. Manual Codable:
extension InputBarMode: Codable {
    private enum Kind: String, Codable {
        case docked
        case floating
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case x
        case y
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(Kind.self, forKey: .kind)
        switch kind {
        case .docked:
            self = .docked
        case .floating:
            let x = try c.decode(Double.self, forKey: .x)
            let y = try c.decode(Double.self, forKey: .y)
            self = .floating(origin: CGPoint(x: x, y: y))
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .docked:
            try c.encode(Kind.docked, forKey: .kind)
        case .floating(let origin):
            try c.encode(Kind.floating, forKey: .kind)
            try c.encode(Double(origin.x), forKey: .x)
            try c.encode(Double(origin.y), forKey: .y)
        }
    }
}

/// User-configurable connection + behaviour settings.
struct ConnectionConfig: Codable, Equatable, Sendable {
    var host: String
    var port: Int
    var username: String
    /// History tail count for initial fetch (e.g. 2000).
    var historyTail: Int
    var speechLocale: String
    var autoEnter: Bool
    /// When true, the conversation view auto-scrolls to the bottom whenever new
    /// lines arrive (only if the user is already at the bottom). When false,
    /// the user must tap the "↓ N new lines" pill to follow. Default: off.
    var autoScrollToBottom: Bool
    var inputBarMode: InputBarMode

    static let defaults = ConnectionConfig(
        host: "",
        port: 22,
        username: "",
        historyTail: 2000,
        speechLocale: "en-US",
        autoEnter: true,
        autoScrollToBottom: false,
        inputBarMode: .docked
    )

    /// Validates the user-entered config to determine whether a connection attempt can even be made.
    var isUsable: Bool {
        !host.trimmingCharacters(in: .whitespaces).isEmpty &&
        !username.trimmingCharacters(in: .whitespaces).isEmpty &&
        port > 0 && port < 65_536
    }

    static func load() -> ConnectionConfig {
        let defaults = UserDefaults.standard
        guard let data = defaults.data(forKey: "connection.config"),
              let decoded = try? JSONDecoder().decode(ConnectionConfig.self, from: data)
        else {
            return .defaults
        }
        return decoded
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: "connection.config")
        }
    }

    // Custom decoder so adding new fields doesn't wipe a user's saved config.
    // Missing keys fall back to the default value for that field.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ConnectionConfig.defaults
        host = (try? c.decode(String.self, forKey: .host)) ?? d.host
        port = (try? c.decode(Int.self, forKey: .port)) ?? d.port
        username = (try? c.decode(String.self, forKey: .username)) ?? d.username
        historyTail = (try? c.decode(Int.self, forKey: .historyTail)) ?? d.historyTail
        speechLocale = (try? c.decode(String.self, forKey: .speechLocale)) ?? d.speechLocale
        autoEnter = (try? c.decode(Bool.self, forKey: .autoEnter)) ?? d.autoEnter
        autoScrollToBottom = (try? c.decode(Bool.self, forKey: .autoScrollToBottom)) ?? d.autoScrollToBottom
        inputBarMode = (try? c.decode(InputBarMode.self, forKey: .inputBarMode)) ?? d.inputBarMode
    }

    init(host: String, port: Int, username: String, historyTail: Int,
         speechLocale: String, autoEnter: Bool, autoScrollToBottom: Bool,
         inputBarMode: InputBarMode) {
        self.host = host
        self.port = port
        self.username = username
        self.historyTail = historyTail
        self.speechLocale = speechLocale
        self.autoEnter = autoEnter
        self.autoScrollToBottom = autoScrollToBottom
        self.inputBarMode = inputBarMode
    }
}
