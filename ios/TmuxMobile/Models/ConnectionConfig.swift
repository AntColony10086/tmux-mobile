import Foundation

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
    /// How many tmux sessions to keep "warm" (SSH PTY attached but not in the
    /// foreground) so switching among them is instant. Includes the currently
    /// active one. Clamped to 1...10 at the UI; values outside are treated as
    /// 3 (the default). Tearing down warm sessions happens on app background
    /// and on LRU eviction when this limit is exceeded.
    var maxWarmSessions: Int

    static let defaults = ConnectionConfig(
        host: "",
        port: 22,
        username: "",
        historyTail: 2000,
        speechLocale: "en-US",
        autoEnter: true,
        autoScrollToBottom: false,
        maxWarmSessions: 3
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
        maxWarmSessions = (try? c.decode(Int.self, forKey: .maxWarmSessions)) ?? d.maxWarmSessions
    }

    init(host: String, port: Int, username: String, historyTail: Int,
         speechLocale: String, autoEnter: Bool, autoScrollToBottom: Bool,
         maxWarmSessions: Int) {
        self.host = host
        self.port = port
        self.username = username
        self.historyTail = historyTail
        self.speechLocale = speechLocale
        self.autoEnter = autoEnter
        self.autoScrollToBottom = autoScrollToBottom
        self.maxWarmSessions = maxWarmSessions
    }
}
