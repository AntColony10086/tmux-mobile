import Foundation

/// A user-configurable button shown in InputBar's top key row. The label is
/// the text shown on the button; the bytes are what's written into the
/// active PTY when tapped. Stored in `ConnectionConfig` so it persists with
/// the rest of the user's settings.
struct CustomKey: Codable, Equatable, Identifiable, Hashable, Sendable {
    var id: UUID
    var label: String
    /// Bytes written to the active PTY on tap. Empty for sticky-modifier
    /// keys (those use `isCtrlModifier` instead).
    var bytes: [UInt8]
    /// When true, the key behaves like a sticky Ctrl modifier — tap it,
    /// then the next character typed on the soft keyboard is sent as
    /// Ctrl+character (e.g. tap Ctrl, type "a", sends Ctrl-A / 0x01).
    /// SwiftTerm auto-resets after the next keystroke, fires the
    /// `.terminalViewControlModifierReset` notification, and we mirror
    /// the disarm state on AppState.
    var isCtrlModifier: Bool

    init(id: UUID = UUID(), label: String, bytes: [UInt8], isCtrlModifier: Bool = false) {
        self.id = id
        self.label = label
        self.bytes = bytes
        self.isCtrlModifier = isCtrlModifier
    }

    private enum CodingKeys: String, CodingKey {
        case id, label, bytes, isCtrlModifier
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        label = try c.decode(String.self, forKey: .label)
        bytes = (try? c.decode([UInt8].self, forKey: .bytes)) ?? []
        isCtrlModifier = (try? c.decode(Bool.self, forKey: .isCtrlModifier)) ?? false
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
    /// When true, the conversation view auto-scrolls to the bottom whenever new
    /// lines arrive (only if the user is already at the bottom). When false,
    /// the user must tap the "↓ N new lines" pill to follow. Default: off.
    var autoScrollToBottom: Bool
    /// How many tmux sessions to keep "warm" (SSH PTY attached but not in the
    /// foreground) so switching among them is instant. Includes the currently
    /// active one.
    var maxWarmSessions: Int
    /// Buttons shown in InputBar's top scrollable row. Each one sends its
    /// `bytes` into the active PTY when tapped. Fully user-editable via the
    /// settings sheet — add / delete / reorder; "Reset to Defaults" restores
    /// the standard set.
    var inputBarKeys: [CustomKey]
    /// Number of columns in the home grid (§ 8). 2..6 valid range.
    /// Default 3.
    var gridColumns: Int
    /// User-defined display order of session cards in the home grid.
    /// Each string is an encoded `WarmKey` ID (e.g. "tmux:5" or
    /// "direct:UUID-..."). New sessions append on creation.
    var cardOrder: [String]
    /// Most-recently-used starting paths for the NewBrowserSheet chips.
    /// Capped at 10 entries; newest path is at index 0.
    var recentBrowserPaths: [String]

    /// The standard set of keys shown by default. Covers Esc/Tab, arrows,
    /// common Ctrl-letter combos (⌃A/E/L/R/U/W/Z), and process-control
    /// signals (⌃C/⌃D).
    static let defaultInputBarKeys: [CustomKey] = [
        CustomKey(label: "Esc", bytes: [0x1B]),
        CustomKey(label: "Tab", bytes: [0x09]),
        CustomKey(label: "Enter", bytes: [0x0D]),
        CustomKey(label: "⌫", bytes: [0x7F]),
        CustomKey(label: "Ctrl", bytes: [], isCtrlModifier: true),
        CustomKey(label: "←", bytes: [0x1B, 0x5B, 0x44]),
        CustomKey(label: "↓", bytes: [0x1B, 0x5B, 0x42]),
        CustomKey(label: "↑", bytes: [0x1B, 0x5B, 0x41]),
        CustomKey(label: "→", bytes: [0x1B, 0x5B, 0x43]),
        CustomKey(label: "⌃A", bytes: [0x01]),
        CustomKey(label: "⌃C", bytes: [0x03]),
        CustomKey(label: "⌃D", bytes: [0x04]),
        CustomKey(label: "⌃E", bytes: [0x05]),
        CustomKey(label: "⌃L", bytes: [0x0C]),
        CustomKey(label: "⌃R", bytes: [0x12]),
        CustomKey(label: "⌃U", bytes: [0x15]),
        CustomKey(label: "⌃W", bytes: [0x17]),
        CustomKey(label: "⌃Z", bytes: [0x1A]),
    ]

    static let defaults = ConnectionConfig(
        host: "",
        port: 22,
        username: "",
        historyTail: 2000,
        speechLocale: "en-US",
        autoScrollToBottom: false,
        maxWarmSessions: 3,
        inputBarKeys: defaultInputBarKeys,
        gridColumns: 0,   // 0 = auto: 2 on iPhone / 4 on iPad
        cardOrder: [],
        recentBrowserPaths: []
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
        autoScrollToBottom = (try? c.decode(Bool.self, forKey: .autoScrollToBottom)) ?? d.autoScrollToBottom
        maxWarmSessions = (try? c.decode(Int.self, forKey: .maxWarmSessions)) ?? d.maxWarmSessions
        inputBarKeys = (try? c.decode([CustomKey].self, forKey: .inputBarKeys)) ?? d.inputBarKeys
        gridColumns = (try? c.decode(Int.self, forKey: .gridColumns)) ?? d.gridColumns
        cardOrder = (try? c.decode([String].self, forKey: .cardOrder)) ?? d.cardOrder
        recentBrowserPaths = (try? c.decode([String].self, forKey: .recentBrowserPaths)) ?? d.recentBrowserPaths
    }

    init(host: String, port: Int, username: String, historyTail: Int,
         speechLocale: String, autoScrollToBottom: Bool,
         maxWarmSessions: Int, inputBarKeys: [CustomKey],
         gridColumns: Int, cardOrder: [String],
         recentBrowserPaths: [String]) {
        self.host = host
        self.port = port
        self.username = username
        self.historyTail = historyTail
        self.speechLocale = speechLocale
        self.autoScrollToBottom = autoScrollToBottom
        self.maxWarmSessions = maxWarmSessions
        self.inputBarKeys = inputBarKeys
        self.gridColumns = gridColumns
        self.cardOrder = cardOrder
        self.recentBrowserPaths = recentBrowserPaths
    }
}
