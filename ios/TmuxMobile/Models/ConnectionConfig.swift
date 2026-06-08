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
    /// Maximum number of live terminal sessions retained for quick switching.
    /// Kept as a compatibility field for existing saved configs.
    var maxWarmSessions: Int
    /// Buttons shown in InputBar's top scrollable row. Each one sends its
    /// `bytes` into the active PTY when tapped. Fully user-editable via the
    /// settings sheet — add / delete / reorder; "Reset to Defaults" restores
    /// the standard set.
    var inputBarKeys: [CustomKey]
    /// Legacy grid column preference retained only for decoding old configs.
    var gridColumns: Int
    /// User-defined display order of session rows.
    /// Each string is an encoded `WarmKey` ID (e.g. "tmux:5" or
    /// "direct:UUID-..."). New sessions append on creation.
    var cardOrder: [String]
    /// Most-recently-used starting paths for the NewBrowserSheet chips.
    /// Capped at 10 entries; newest path is at index 0.
    var recentBrowserPaths: [String]
    /// Legacy mirror refresh preference retained for old configs/tests.
    /// Range 500..60000, default 500.
    var gridMirrorRefreshMs: Int
    /// Legacy per-conversation refresh overrides, keyed by `WarmKey.encodedString`.
    /// Missing key = fall back to `gridMirrorRefreshMs`; selecting "Default"
    /// removes the override. Values are normalized so corrupt/legacy
    /// UserDefaults cannot create pathological timers.
    var sessionRefreshMs: [String: Int]
    /// Metadata polling interval for the list surface. This only reads tmux
    /// session metadata; expanded terminal sessions keep their own lifecycle.
    var listRefreshMs: Int
    /// Home layout mode. Grid values are kept for legacy config decode, but
    /// the home surface now always renders the lightweight list.
    var homeLayout: String
    /// Maps encoded WarmKey → group name. Empty string or nil = ungrouped.
    /// Persisted so groups survive app restarts.
    var sessionGroup: [String: String]
    /// User-defined group display order. Groups not in this list appear
    /// at the end sorted alphabetically.
    var groupOrder: [String]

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

    static let minSessionRefreshMs = 500
    static let maxSessionRefreshMs = 60_000
    static let minListRefreshMs = 100
    static let autoGridColumns = 0
    static let minGridColumns = 2
    static let maxGridColumns = 6
    static let gridHomeLayout = "grid"
    static let listHomeLayout = "list"
    static let minWarmSessionCount = 0
    static let maxWarmSessionCount = 10

    static let defaults = ConnectionConfig(
        host: "",
        port: 22,
        username: "",
        historyTail: 2000,
        speechLocale: "en-US",
        autoScrollToBottom: false,
        maxWarmSessions: 3,
        inputBarKeys: defaultInputBarKeys,
        gridColumns: autoGridColumns,   // auto: 2 compact portrait, 3 compact landscape, 4 regular
        cardOrder: [],
        sessionGroup: [:],
        groupOrder: [],
        recentBrowserPaths: [],
        gridMirrorRefreshMs: 500,
        sessionRefreshMs: [:],
        listRefreshMs: 1_000,
        homeLayout: listHomeLayout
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

    static func normalizedSessionRefreshMs(_ value: Int) -> Int {
        min(max(value, minSessionRefreshMs), maxSessionRefreshMs)
    }

    static func normalizedListRefreshMs(_ value: Int) -> Int {
        min(max(value, minListRefreshMs), maxSessionRefreshMs)
    }

    static func normalizedWarmSessionCount(_ value: Int) -> Int {
        min(max(value, minWarmSessionCount), maxWarmSessionCount)
    }

    var effectiveMaxWarmSessions: Int {
        Self.normalizedWarmSessionCount(maxWarmSessions)
    }

    /// Keep the existing adaptive grid look by treating corrupt/out-of-range
    /// values as Auto instead of clamping them to a pinned density.
    static func normalizedGridColumns(_ value: Int) -> Int {
        guard value != autoGridColumns else { return autoGridColumns }
        guard value >= minGridColumns, value <= maxGridColumns else {
            return autoGridColumns
        }
        return value
    }

    var normalizedGridColumns: Int {
        Self.normalizedGridColumns(gridColumns)
    }

    var gridColumnsDisplayValue: String {
        normalizedGridColumns == Self.autoGridColumns ? "Auto" : "\(normalizedGridColumns)"
    }

    var gridColumnsSummary: String {
        normalizedGridColumns == Self.autoGridColumns ? "Auto columns" : "\(normalizedGridColumns) columns"
    }

    static func normalizedHomeLayout(_ value: String) -> String {
        let token = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch token {
        case gridHomeLayout, listHomeLayout:
            return listHomeLayout
        default:
            return listHomeLayout
        }
    }

    var effectiveGridMirrorRefreshMs: Int {
        Self.normalizedSessionRefreshMs(gridMirrorRefreshMs)
    }

    var effectiveListRefreshMs: Int {
        Self.normalizedListRefreshMs(listRefreshMs)
    }

    private static func normalizedSessionRefreshMap(_ values: [String: Int]) -> [String: Int] {
        values.reduce(into: [:]) { result, pair in
            result[pair.key] = normalizedSessionRefreshMs(pair.value)
        }
    }

    func refreshIntervalMs(for key: WarmKey) -> Int {
        Self.normalizedSessionRefreshMs(
            sessionRefreshMs[key.encodedString] ?? effectiveGridMirrorRefreshMs
        )
    }

    mutating func setRefreshIntervalMs(_ value: Int, for key: WarmKey) {
        sessionRefreshMs[key.encodedString] = Self.normalizedSessionRefreshMs(value)
    }

    mutating func clearRefreshInterval(for key: WarmKey) {
        sessionRefreshMs.removeValue(forKey: key.encodedString)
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
        maxWarmSessions = Self.normalizedWarmSessionCount(
            (try? c.decode(Int.self, forKey: .maxWarmSessions)) ?? d.maxWarmSessions
        )
        inputBarKeys = (try? c.decode([CustomKey].self, forKey: .inputBarKeys)) ?? d.inputBarKeys
        gridColumns = Self.normalizedGridColumns(
            (try? c.decode(Int.self, forKey: .gridColumns)) ?? d.gridColumns
        )
        cardOrder = (try? c.decode([String].self, forKey: .cardOrder)) ?? d.cardOrder
        recentBrowserPaths = (try? c.decode([String].self, forKey: .recentBrowserPaths)) ?? d.recentBrowserPaths
        gridMirrorRefreshMs = Self.normalizedSessionRefreshMs(
            (try? c.decode(Int.self, forKey: .gridMirrorRefreshMs)) ?? d.gridMirrorRefreshMs
        )
        sessionRefreshMs = Self.normalizedSessionRefreshMap(
            (try? c.decode([String: Int].self, forKey: .sessionRefreshMs)) ?? d.sessionRefreshMs
        )
        listRefreshMs = Self.normalizedListRefreshMs(
            (try? c.decode(Int.self, forKey: .listRefreshMs)) ?? d.listRefreshMs
        )
        homeLayout = Self.normalizedHomeLayout(
            (try? c.decode(String.self, forKey: .homeLayout)) ?? d.homeLayout
        )
        sessionGroup = (try? c.decode([String: String].self, forKey: .sessionGroup)) ?? d.sessionGroup
        groupOrder = (try? c.decode([String].self, forKey: .groupOrder)) ?? d.groupOrder
    }

    init(host: String, port: Int, username: String, historyTail: Int,
         speechLocale: String, autoScrollToBottom: Bool,
         maxWarmSessions: Int, inputBarKeys: [CustomKey],
         gridColumns: Int, cardOrder: [String],
         sessionGroup: [String: String] = [:],
         groupOrder: [String] = [],
         recentBrowserPaths: [String],
         gridMirrorRefreshMs: Int,
         sessionRefreshMs: [String: Int] = [:],
         listRefreshMs: Int = 1_000,
         homeLayout: String) {
        self.host = host
        self.port = port
        self.username = username
        self.historyTail = historyTail
        self.speechLocale = speechLocale
        self.autoScrollToBottom = autoScrollToBottom
        self.maxWarmSessions = Self.normalizedWarmSessionCount(maxWarmSessions)
        self.inputBarKeys = inputBarKeys
        self.gridColumns = Self.normalizedGridColumns(gridColumns)
        self.cardOrder = cardOrder
        self.sessionGroup = sessionGroup
        self.groupOrder = groupOrder
        self.recentBrowserPaths = recentBrowserPaths
        self.gridMirrorRefreshMs = Self.normalizedSessionRefreshMs(gridMirrorRefreshMs)
        self.sessionRefreshMs = Self.normalizedSessionRefreshMap(sessionRefreshMs)
        self.listRefreshMs = Self.normalizedListRefreshMs(listRefreshMs)
        self.homeLayout = Self.normalizedHomeLayout(homeLayout)
    }
}

enum SessionListPollingPolicy {
    static func didChange(previous: [TmuxSession], next: [TmuxSession]) -> Bool {
        previous != next
    }

    static func nextIntervalMs(config: ConnectionConfig) -> Int {
        config.effectiveListRefreshMs
    }
}

enum GridPreviewMode: Equatable, Sendable {
    case live
    case snapshot
    case notApplicable
}

enum GridWarmPriority: Equatable, Sendable {
    case active
    case previousActive
    case highPriority
}

struct GridRefreshIntervalPreset: Equatable, Identifiable, Sendable {
    var id: String { label }
    let label: String
    let valueMs: Int?

    static let cardMenuPresets: [GridRefreshIntervalPreset] = [
        GridRefreshIntervalPreset(label: "默认", valueMs: nil),
        GridRefreshIntervalPreset(label: "0.5 秒", valueMs: 500),
        GridRefreshIntervalPreset(label: "2 秒", valueMs: 2_000),
        GridRefreshIntervalPreset(label: "5 秒", valueMs: 5_000),
        GridRefreshIntervalPreset(label: "15 秒", valueMs: 15_000),
        GridRefreshIntervalPreset(label: "60 秒", valueMs: 60_000),
    ]
}

struct GridRefreshDecision: Equatable, Sendable {
    var previewMode: GridPreviewMode
    var warmPriority: GridWarmPriority?
    var shouldSnapshotPoll: Bool
}

struct GridRefreshPlan: Equatable, Sendable {
    var liveTmuxSessionIds: [Int]
    var snapshotIntervalsMs: [Int: Int]
    var dueSnapshotTmuxSessionIds: [Int]
}

struct GridPreviewPollAttemptTracker: Equatable, Sendable {
    private var lastAttemptAt: [Int: Date] = [:]

    func dueSessionIds(intervalsMs: [Int: Int], now: Date) -> [Int] {
        let sessionIds = intervalsMs.keys.sorted()
        return GridRefreshPolicy.dueTmuxSessionIds(
            sessionIds: sessionIds,
            intervalsMs: intervalsMs,
            lastPolledAt: lastAttemptAt,
            now: now,
            liveSessionIds: []
        )
    }

    mutating func recordAttempt(sessionId: Int, at date: Date) {
        lastAttemptAt[sessionId] = date
    }

    mutating func prune(keepingSessionIds ids: [Int]) {
        let keep = Set(ids)
        lastAttemptAt = lastAttemptAt.filter { keep.contains($0.key) }
    }
}

enum GridRefreshPolicy {
    static let liveCandidateThresholdMs = 2_000
    static let snapshotThresholdMs = 5_000

    static func decision(
        for key: WarmKey,
        effectiveIntervalMs: Int,
        activeKey: WarmKey?,
        previousActiveKey: WarmKey?,
        warmBudgetAllowsLive: Bool = true
    ) -> GridRefreshDecision {
        if key.isBrowser {
            return GridRefreshDecision(
                previewMode: .notApplicable,
                warmPriority: nil,
                shouldSnapshotPoll: false
            )
        }

        if key == activeKey {
            return GridRefreshDecision(
                previewMode: .live,
                warmPriority: .active,
                shouldSnapshotPoll: false
            )
        }

        if key == previousActiveKey {
            let live = warmBudgetAllowsLive
            return GridRefreshDecision(
                previewMode: live ? .live : .snapshot,
                warmPriority: .previousActive,
                shouldSnapshotPoll: !live
            )
        }

        if effectiveIntervalMs <= liveCandidateThresholdMs {
            let live = warmBudgetAllowsLive
            return GridRefreshDecision(
                previewMode: live ? .live : .snapshot,
                warmPriority: .highPriority,
                shouldSnapshotPoll: !live
            )
        }

        return GridRefreshDecision(
            previewMode: .snapshot,
            warmPriority: nil,
            shouldSnapshotPoll: true
        )
    }

    static func dueTmuxSessionIds(
        sessionIds: [Int],
        intervalsMs: [Int: Int],
        lastPolledAt: [Int: Date],
        now: Date,
        liveSessionIds: Set<Int>
    ) -> [Int] {
        sessionIds.filter { id in
            guard !liveSessionIds.contains(id) else { return false }
            guard let last = lastPolledAt[id] else { return true }
            let intervalMs = ConnectionConfig.normalizedSessionRefreshMs(
                intervalsMs[id] ?? ConnectionConfig.defaults.gridMirrorRefreshMs
            )
            let elapsedMs = now.timeIntervalSince(last) * 1_000
            return elapsedMs >= Double(intervalMs)
        }
    }

    static func liveWarmTmuxSessionIds(
        sessionIds: [Int],
        effectiveIntervalsMs: [Int: Int],
        activeKey: WarmKey?,
        previousActiveKey: WarmKey?,
        maxWarmSessions: Int
    ) -> [Int] {
        struct Candidate {
            let id: Int
            let rank: Int
            let intervalMs: Int
        }

        var candidates: [Candidate] = []
        for id in sessionIds {
            let key = WarmKey.tmux(id)
            let interval = ConnectionConfig.normalizedSessionRefreshMs(
                effectiveIntervalsMs[id] ?? ConnectionConfig.defaults.gridMirrorRefreshMs
            )
            if key == activeKey {
                candidates.append(Candidate(id: id, rank: 0, intervalMs: interval))
            } else if key == previousActiveKey {
                candidates.append(Candidate(id: id, rank: 1, intervalMs: interval))
            } else if interval <= liveCandidateThresholdMs {
                candidates.append(Candidate(id: id, rank: 2, intervalMs: interval))
            }
        }

        return candidates
            .sorted {
                if $0.rank != $1.rank { return $0.rank < $1.rank }
                if $0.intervalMs != $1.intervalMs { return $0.intervalMs < $1.intervalMs }
                return $0.id < $1.id
            }
            .prefix(max(maxWarmSessions, candidates.filter { $0.rank == 0 }.count))
            .map(\.id)
    }

    static func plan(
        tmuxSessionIds: [Int],
        effectiveIntervalsMs: [Int: Int],
        activeKey: WarmKey?,
        previousActiveKey: WarmKey?,
        maxWarmSessions: Int,
        lastPolledAt: [Int: Date],
        now: Date
    ) -> GridRefreshPlan {
        let liveIds = liveWarmTmuxSessionIds(
            sessionIds: tmuxSessionIds,
            effectiveIntervalsMs: effectiveIntervalsMs,
            activeKey: activeKey,
            previousActiveKey: previousActiveKey,
            maxWarmSessions: maxWarmSessions
        )
        let liveSet = Set(liveIds)

        let snapshotIntervals = tmuxSessionIds.reduce(into: [Int: Int]()) { result, id in
            guard !liveSet.contains(id) else { return }
            let interval = ConnectionConfig.normalizedSessionRefreshMs(
                effectiveIntervalsMs[id] ?? ConnectionConfig.defaults.gridMirrorRefreshMs
            )
            let decision = decision(
                for: .tmux(id),
                effectiveIntervalMs: interval,
                activeKey: activeKey,
                previousActiveKey: previousActiveKey,
                warmBudgetAllowsLive: false
            )
            if decision.shouldSnapshotPoll {
                result[id] = interval
            }
        }

        let due = dueTmuxSessionIds(
            sessionIds: tmuxSessionIds,
            intervalsMs: snapshotIntervals,
            lastPolledAt: lastPolledAt,
            now: now,
            liveSessionIds: liveSet
        ).filter { snapshotIntervals[$0] != nil }

        return GridRefreshPlan(
            liveTmuxSessionIds: liveIds,
            snapshotIntervalsMs: snapshotIntervals,
            dueSnapshotTmuxSessionIds: due
        )
    }
}
