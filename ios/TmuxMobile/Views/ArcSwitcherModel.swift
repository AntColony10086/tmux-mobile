import Foundation
import CoreGraphics

/// Pure-Swift model for the scrubbing arc session switcher.
///
/// User flow: a right-edge drag anchors at the touch-down point. The
/// first `deadZone` points of vertical movement are forgiven (the focus
/// stays on the original session) so a slight finger wiggle can't
/// accidentally switch. Past the dead zone, every `dragYPerItem` of
/// effective movement shifts the focused float index by one session.
/// The arc renders a window of (visibleHalfWindow * 2 + 1) items around
/// the focus, with smooth fractional positioning so dragging looks
/// continuous (not snap-by-snap).
///
/// No-view-code, so it's testable in isolation.
struct ArcSwitcherModel {
    // MARK: Tunables (constants)

    /// Items shown on each side of the focused item. Total visible = 2N+1.
    static let visibleHalfWindow: Int = 3
    /// Angular spacing between adjacent items, in degrees. Multiplied by
    /// `visibleHalfWindow` gives the arc's half-angle.
    static let angleStepDegrees: Double = 25
    /// Distance from the anchor inside which the focus DOES NOT shift —
    /// any |dy| ≤ this maps to zero effective movement. Lets a slight
    /// finger wiggle stay on the current session instead of immediately
    /// scrubbing to a neighbour.
    static let deadZone: CGFloat = 45
    /// Finger Y-distance per one-item focus shift, in points. Applied to
    /// the *effective* drag distance (post-dead-zone).
    static let dragYPerItem: CGFloat = 70
    /// Radius of the arc in points (distance from anchor to item centres).
    static let radius: CGFloat = 120
    /// Scale of the focused item (item at the centre of the arc).
    static let maxScale: CGFloat = 1.5
    /// Scale of items at the far edge of the visible window.
    static let minScale: CGFloat = 0.5
    /// Opacity of items at the far edge of the visible window. Focus = 1.0.
    static let edgeOpacity: Double = 0.4

    // MARK: State

    /// Activated keys, in the stable order shown by the arc. Each key
    /// corresponds to a warm TerminalSession.
    let keys: [WarmKey]
    /// Names shown next to each key, in parallel with `keys`.
    let names: [String]
    /// Index (into `keys`) of whichever key was active at drag start.
    /// The float focus offset is computed relative to this.
    let baseIndex: Int

    init(keys: [WarmKey], names: [String], currentKey: WarmKey?) {
        self.keys = keys
        self.names = names
        self.baseIndex = currentKey.flatMap { ck in keys.firstIndex(of: ck) } ?? 0
    }

    // MARK: Focus math

    /// Continuous focused-index given a vertical finger delta from the
    /// anchor. `dragDy` is positive when the finger is below the anchor
    /// (finger ↓ ⇒ focus moves to later sessions). The first `deadZone`
    /// points on either side are absorbed (no shift), so a slight finger
    /// wiggle never changes the focused session. Clamped to a valid
    /// session-index range.
    func focusedFloatIndex(dragDy: CGFloat) -> Double {
        guard !keys.isEmpty else { return 0 }
        let effective: CGFloat
        if dragDy > Self.deadZone {
            effective = dragDy - Self.deadZone
        } else if dragDy < -Self.deadZone {
            effective = dragDy + Self.deadZone
        } else {
            effective = 0
        }
        let shift = Double(effective / Self.dragYPerItem)
        let raw = Double(baseIndex) + shift
        let maxIdx = Double(keys.count - 1)
        return max(0, min(maxIdx, raw))
    }

    /// Integer focused-index = rounded float, clamped.
    func focusedIndex(dragDy: CGFloat) -> Int {
        guard !keys.isEmpty else { return 0 }
        let idx = Int(focusedFloatIndex(dragDy: dragDy).rounded())
        return max(0, min(keys.count - 1, idx))
    }

    // MARK: Visible items

    /// One renderable arc slot.
    struct VisibleItem: Equatable {
        let index: Int
        let key: WarmKey
        let name: String
        /// Distance (in slot units) from the focus centre. 0 = focused,
        /// negative = above, positive = below. Can be fractional during a
        /// continuous drag.
        let slotOffset: Double
    }

    /// All items currently within the visible window for the given finger
    /// drag. Each carries its slot offset for the overlay to translate
    /// into position / scale / opacity.
    func visibleItems(dragDy: CGFloat) -> [VisibleItem] {
        let focusFloat = focusedFloatIndex(dragDy: dragDy)
        let halfWindow = Double(Self.visibleHalfWindow) + 0.5
        var out: [VisibleItem] = []
        for (i, key) in keys.enumerated() {
            let offset = Double(i) - focusFloat
            if abs(offset) <= halfWindow {
                out.append(VisibleItem(index: i, key: key, name: names[i], slotOffset: offset))
            }
        }
        return out
    }

    // MARK: Pure helpers (used by overlay for rendering)

    /// Angle (degrees) at which an item with the given slot offset sits on
    /// the arc. 0° = horizontal-right of the anchor (the focused slot).
    /// Negative = above, positive = below.
    static func angle(forSlotOffset offset: Double) -> Double {
        offset * angleStepDegrees
    }

    /// Linear scale from `maxScale` (offset 0) down to `minScale` (offset
    /// at the visible edge). Beyond the edge, returns `minScale`.
    static func scale(forSlotOffset offset: Double) -> CGFloat {
        let t = min(1.0, abs(offset) / Double(visibleHalfWindow))
        return maxScale - (maxScale - minScale) * CGFloat(t)
    }

    /// Linear opacity from 1.0 (focus) to `edgeOpacity` (visible edge).
    static func opacity(forSlotOffset offset: Double) -> Double {
        let t = min(1.0, abs(offset) / Double(visibleHalfWindow))
        return 1.0 - (1.0 - edgeOpacity) * t
    }
}
