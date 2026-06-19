import Foundation

/// A user-configurable button shown in the shortcut picker and grid overlay.
/// The label is the text shown on the button; the bytes are what's written
/// into the active PTY when tapped.
struct CustomKey: Codable, Equatable, Identifiable, Hashable, Sendable {
    var id: UUID
    var label: String
    /// Bytes written to the active PTY on tap. Empty for sticky-modifier keys.
    var bytes: [UInt8]
    /// When true, the key behaves like a sticky Ctrl modifier.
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

/// Persisted user settings: saved SSH hosts, shortcut keys, and display/behaviour
/// preferences. Stored in UserDefaults as JSON under `"connection.config"`.
struct ConnectionConfig: Codable, Equatable, Sendable {
    /// Saved SSH host entries.
    var savedHosts: [SSHHost]

    /// History tail count for initial fetch (e.g. 2000).
    var historyTail: Int

    /// When true, the terminal auto-scrolls to the bottom when new lines arrive.
    var autoScrollToBottom: Bool

    /// Maximum number of live terminal sessions retained for quick switching.
    var maxWarmSessions: Int

    /// Terminal font size in points. Default 13.
    var terminalFontSize: Double

    /// Shortcut keys shown in the picker / grid overlay.
    var inputBarKeys: [CustomKey]

    /// Most-recently-used starting paths for the file browser.
    /// Capped at 10 entries; newest path is at index 0.
    var recentBrowserPaths: [String]

    /// Per-host keychain passwords stored on first connect, surfaced so
    /// old identity fields are migrated. Keyed by keychain account string.
    var keychainAccounts: [String]

    // MARK: - Defaults

    static let defaultInputBarKeys: [CustomKey] = [
        CustomKey(label: "Esc", bytes: [0x1B]),
        CustomKey(label: "Tab", bytes: [0x09]),
        CustomKey(label: "Enter", bytes: [0x0D]),
        CustomKey(label: "⌫", bytes: [0x7F]),
        CustomKey(label: "Del", bytes: [0x1B, 0x5B, 0x33, 0x7E]),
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

    static let minWarmSessionCount = 0
    static let maxWarmSessionCount = 10

    static let defaults = ConnectionConfig(
        savedHosts: [],
        historyTail: 2000,
        autoScrollToBottom: false,
        maxWarmSessions: 5,
        terminalFontSize: 13,
        inputBarKeys: defaultInputBarKeys,
        recentBrowserPaths: [],
        keychainAccounts: []
    )

    static func normalizedWarmSessionCount(_ value: Int) -> Int {
        min(max(value, minWarmSessionCount), maxWarmSessionCount)
    }

    var effectiveMaxWarmSessions: Int {
        Self.normalizedWarmSessionCount(maxWarmSessions)
    }

    // MARK: - Persistence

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

    // MARK: - Codable (resilient decoder — missing fields fall back to defaults)

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ConnectionConfig.defaults
        savedHosts = (try? c.decode([SSHHost].self, forKey: .savedHosts)) ?? d.savedHosts
        historyTail = (try? c.decode(Int.self, forKey: .historyTail)) ?? d.historyTail
        autoScrollToBottom = (try? c.decode(Bool.self, forKey: .autoScrollToBottom)) ?? d.autoScrollToBottom
        maxWarmSessions = Self.normalizedWarmSessionCount(
            (try? c.decode(Int.self, forKey: .maxWarmSessions)) ?? d.maxWarmSessions
        )
        terminalFontSize = (try? c.decode(Double.self, forKey: .terminalFontSize)) ?? d.terminalFontSize
        inputBarKeys = (try? c.decode([CustomKey].self, forKey: .inputBarKeys)) ?? d.inputBarKeys
        recentBrowserPaths = (try? c.decode([String].self, forKey: .recentBrowserPaths)) ?? d.recentBrowserPaths
        keychainAccounts = (try? c.decode([String].self, forKey: .keychainAccounts)) ?? d.keychainAccounts
    }

    init(savedHosts: [SSHHost], historyTail: Int, autoScrollToBottom: Bool,
         maxWarmSessions: Int, terminalFontSize: Double, inputBarKeys: [CustomKey],
         recentBrowserPaths: [String], keychainAccounts: [String]) {
        self.savedHosts = savedHosts
        self.historyTail = historyTail
        self.autoScrollToBottom = autoScrollToBottom
        self.maxWarmSessions = Self.normalizedWarmSessionCount(maxWarmSessions)
        self.terminalFontSize = max(8, min(terminalFontSize, 24))
        self.inputBarKeys = inputBarKeys
        self.recentBrowserPaths = recentBrowserPaths
        self.keychainAccounts = keychainAccounts
    }
}
