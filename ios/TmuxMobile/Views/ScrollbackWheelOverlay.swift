import SwiftUI
import UIKit

/// Right-edge swipe for tmux scrollback. The user drags vertically near the
/// right edge of the screen; every `pixelsPerTick` of finger movement emits
/// one scroll-line + a haptic tap.
///
/// On the first tick of either direction, we send `S-PageUp` which the
/// user's tmux binds to `copy-mode -u` (enter copy-mode + scroll up half a
/// page). This is required before `Ctrl-Y` / `Ctrl-E` can move the
/// viewport — otherwise those bytes leak to the shell. The trade-off:
/// a cold down-swipe jumps up half a page first, then scrolls down
/// line-by-line. Up-swipes feel natural since the half-page jump IS the
/// first up-tick.
///
/// No visual is rendered — haptic feedback per tick is the only signal.
struct ScrollbackWheelOverlay: View {
    @Environment(AppState.self) private var appState

    /// Touch must start within this many points of the right edge to engage.
    static let edgeWidth: CGFloat = 24
    /// Points of vertical finger movement per scroll-line tick.
    static let pixelsPerTick: CGFloat = 18

    @State private var anchor: CGPoint? = nil
    @State private var emittedDy: CGFloat = 0
    @State private var didEnterScrollback: Bool = false

    private let haptic = UIImpactFeedbackGenerator(style: .light)

    var body: some View {
        GeometryReader { _ in
            Color.clear
        }
        .overlay(alignment: .trailing) {
            Color.clear
                .frame(width: Self.edgeWidth)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .global)
                        .onChanged { value in handleChange(value) }
                        .onEnded { _ in handleEnd() }
                )
        }
    }

    private func handleChange(_ value: DragGesture.Value) {
        if anchor == nil {
            anchor = value.startLocation
            emittedDy = 0
            didEnterScrollback = false
            haptic.prepare()
        }
        guard let anchorPt = anchor else { return }
        let dy = value.location.y - anchorPt.y
        let delta = dy - emittedDy
        guard abs(delta) >= Self.pixelsPerTick else { return }
        let ticks = Int(delta / Self.pixelsPerTick)
        if ticks > 0 {
            // Finger moved DOWN since last tick → newer content.
            if !didEnterScrollback {
                appState.activeTerminal?.sendEnterScrollback()
                didEnterScrollback = true
                haptic.impactOccurred()
            }
            for _ in 0..<ticks {
                appState.activeTerminal?.sendScrollLineDown()
                haptic.impactOccurred()
            }
        } else if ticks < 0 {
            // Finger moved UP since last tick → older content.
            var remaining = -ticks
            if !didEnterScrollback {
                // S-PageUp doubles as the first up-tick (half-page jump).
                appState.activeTerminal?.sendEnterScrollback()
                didEnterScrollback = true
                haptic.impactOccurred()
                remaining -= 1
            }
            for _ in 0..<max(0, remaining) {
                appState.activeTerminal?.sendScrollLineUp()
                haptic.impactOccurred()
            }
        }
        emittedDy += CGFloat(ticks) * Self.pixelsPerTick
    }

    private func handleEnd() {
        anchor = nil
        emittedDy = 0
        didEnterScrollback = false
    }
}
