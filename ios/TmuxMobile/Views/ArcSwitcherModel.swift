import Foundation

/// Pure-Swift model for the arc session switcher. No view code; tested in
/// isolation. Holds the visible 5-session window centred on the current
/// session, exposes angle ↔ index conversion, and supports scrolling the
/// window past the visible window when the user has >5 sessions.
struct ArcSwitcherModel {
    static let visibleCapacity = 5
    /// Total angular span of the arc, in degrees.
    static let angleSpanDegrees: Double = 120
    /// Half-span; the arc goes from -halfSpan to +halfSpan.
    static var halfSpanDegrees: Double { angleSpanDegrees / 2 }

    let sessions: [TmuxSession]
    private(set) var visibleSessions: [TmuxSession]
    private var windowStart: Int  // index into `sessions` of first visible item

    init(sessions: [TmuxSession], currentId: Int) {
        self.sessions = sessions
        if sessions.isEmpty {
            self.visibleSessions = []
            self.windowStart = 0
            return
        }
        let cap = Self.visibleCapacity
        let total = sessions.count
        if total <= cap {
            self.windowStart = 0
            self.visibleSessions = sessions
            return
        }
        let currentIdx = sessions.firstIndex(where: { $0.id == currentId }) ?? 0
        // Center the window on the current session, clamped to bounds.
        var start = currentIdx - cap / 2
        if start < 0 { start = 0 }
        if start + cap > total { start = total - cap }
        self.windowStart = start
        self.visibleSessions = Array(sessions[start..<(start + cap)])
    }

    /// Slide the visible window by `delta` items. Positive = forward
    /// (skip toward end), negative = backward. Clamps at array ends.
    mutating func scroll(by delta: Int) {
        guard sessions.count > Self.visibleCapacity else { return }
        let total = sessions.count
        var s = windowStart + delta
        if s < 0 { s = 0 }
        if s + Self.visibleCapacity > total { s = total - Self.visibleCapacity }
        windowStart = s
        visibleSessions = Array(sessions[s..<(s + Self.visibleCapacity)])
    }

    /// Snap a touch angle (degrees, where 0° = horizontal-left, -90° = up,
    /// +90° = down) to the nearest visible-index. Out-of-range clamps.
    func indexForAngle(degrees: Double) -> Int {
        guard !visibleSessions.isEmpty else { return 0 }
        let half = Self.halfSpanDegrees
        let clamped = max(-half, min(half, degrees))
        let n = visibleSessions.count
        if n == 1 { return 0 }
        let normalized = (clamped + half) / Self.angleSpanDegrees
        let idx = Int(round(normalized * Double(n - 1)))
        return max(0, min(n - 1, idx))
    }

    /// Inverse of `indexForAngle`. Returns the angle (degrees) at which
    /// `index` is placed.
    func angleForIndex(_ index: Int) -> Double {
        let n = visibleSessions.count
        if n <= 1 { return 0 }
        let normalized = Double(index) / Double(n - 1)
        return normalized * Self.angleSpanDegrees - Self.halfSpanDegrees
    }
}
