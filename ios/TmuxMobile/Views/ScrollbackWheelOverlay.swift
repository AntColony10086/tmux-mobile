import SwiftUI
import UIKit

/// Right-edge hold-to-scroll for tmux scrollback. Finger drag distance
/// from the touch-down point maps continuously to scroll speed (lines/sec):
///
/// - |dy| < deadZone → paused (lets the user hold without scrolling)
/// - dy just past deadZone → minLinesPerSecond
/// - |dy| ≥ maxDistance → maxLinesPerSecond
/// - linear interpolation in between
///
/// Sign of dy picks direction (negative = up = older, positive = down = newer).
///
/// While dragging, a vertical ruler renders ~36pt inside the right edge,
/// centered on the touch-down point: dead-zone band, reference ticks at
/// ±100 and ±maxDistance, a thumb that tracks the finger (clamped to the
/// visible range), and a small speed badge next to the thumb.
struct ScrollbackWheelOverlay: View {
    @Environment(AppState.self) private var appState

    /// Touch must start within this many points of the right edge to engage.
    static let edgeWidth: CGFloat = 24
    /// |dy| below this is the dead zone — no scrolling.
    static let deadZone: CGFloat = 15
    /// Distance from anchor at which scroll speed reaches its maximum.
    /// Beyond this, speed is clamped to `maxLinesPerSecond`.
    static let maxDistance: CGFloat = 200
    /// Slowest scroll rate (just past the dead zone).
    static let minLinesPerSecond: Double = 3
    /// Fastest scroll rate (at or beyond `maxDistance`).
    static let maxLinesPerSecond: Double = 50
    /// Hard floor on the sleep interval — guards against runaway loops
    /// if the speed math underflows.
    static let minInterval: TimeInterval = 0.020
    /// Horizontal inset from the right edge for the ruler track.
    static let rulerInset: CGFloat = 36

    @State private var anchor: CGPoint? = nil
    @State private var fingerDy: CGFloat = 0
    @State private var scrollTask: Task<Void, Never>? = nil

    private let haptic = UIImpactFeedbackGenerator(style: .light)

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if let anchor {
                    ruler(anchor: anchor, screenWidth: geo.size.width)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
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
        .ignoresSafeArea()
    }

    @ViewBuilder
    private func ruler(anchor: CGPoint, screenWidth: CGFloat) -> some View {
        let absDy = abs(fingerDy)
        let lps = linesPerSecond(absDy: absDy)
        let inDead = absDy < Self.deadZone
        let clampedDy = max(-Self.maxDistance, min(Self.maxDistance, fingerDy))
        let rulerX = screenWidth - Self.rulerInset
        let thumbColor: Color = {
            if inDead { return .gray }
            if lps > 30 { return .red }
            if lps > 12 { return .orange }
            return .accentColor
        }()
        let direction = inDead ? "·" : (fingerDy < 0 ? "↑" : "↓")

        Group {
            RulerStaticDecorations(anchorY: anchor.y, rulerX: rulerX)
                .equatable()

            Capsule()
                .fill(thumbColor)
                .frame(width: 22, height: 6)
                .position(x: rulerX, y: anchor.y + clampedDy)

            HStack(spacing: 4) {
                Text(direction)
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                Text("\(Int(lps.rounded()))/s")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color.black.opacity(0.7))
            )
            .position(x: rulerX - 42, y: anchor.y + clampedDy)
        }
    }

    private func linesPerSecond(absDy: CGFloat) -> Double {
        guard absDy >= Self.deadZone else { return 0 }
        let span = Self.maxDistance - Self.deadZone
        let t = min(1.0, Double((absDy - Self.deadZone) / span))
        return Self.minLinesPerSecond + (Self.maxLinesPerSecond - Self.minLinesPerSecond) * t
    }

    private func handleChange(_ value: DragGesture.Value) {
        if anchor == nil {
            anchor = value.startLocation
            fingerDy = 0
            haptic.prepare()
            startScrollLoop()
        }
        guard let anchorPt = anchor else { return }
        fingerDy = value.location.y - anchorPt.y
    }

    private func handleEnd() {
        scrollTask?.cancel()
        scrollTask = nil
        anchor = nil
        fingerDy = 0
    }

}

// MARK: - Static ruler decorations

/// Track + dead-zone band + 6 reference tick marks. Inputs depend only
/// on the anchor position, which is fixed for the duration of a gesture,
/// so wrapping this in an `Equatable` View lets SwiftUI skip re-evaluating
/// it on every finger move.
private struct RulerStaticDecorations: View, Equatable {
    let anchorY: CGFloat
    let rulerX: CGFloat

    static let tickOffsets: [CGFloat] = [
        -ScrollbackWheelOverlay.maxDistance,
        -100,
        -ScrollbackWheelOverlay.deadZone,
         ScrollbackWheelOverlay.deadZone,
         100,
         ScrollbackWheelOverlay.maxDistance,
    ]

    var body: some View {
        Group {
            Capsule()
                .fill(Color.gray.opacity(0.25))
                .frame(width: 3, height: ScrollbackWheelOverlay.maxDistance * 2)
                .position(x: rulerX, y: anchorY)

            RoundedRectangle(cornerRadius: 2)
                .fill(Color.gray.opacity(0.35))
                .frame(width: 14, height: ScrollbackWheelOverlay.deadZone * 2)
                .position(x: rulerX, y: anchorY)

            ForEach(Self.tickOffsets, id: \.self) { tick in
                Rectangle()
                    .fill(Color.gray.opacity(0.55))
                    .frame(width: 12, height: 1)
                    .position(x: rulerX, y: anchorY + tick)
            }
        }
    }
}

extension ScrollbackWheelOverlay {
    private func startScrollLoop() {
        scrollTask?.cancel()
        scrollTask = Task { @MainActor in
            // One-shot sync: the cached inScrollback flag goes stale when
            // the user exits copy-mode out-of-band (typing `q`, sending
            // special keys, etc.). Verify against tmux before trusting it.
            await appState.refreshInScrollback()

            while !Task.isCancelled {
                let dy = fingerDy
                let lps = linesPerSecond(absDy: abs(dy))
                guard lps > 0 else {
                    try? await Task.sleep(for: .milliseconds(50))
                    continue
                }
                let interval = max(Self.minInterval, 1.0 / lps)
                let goingUp = dy < 0
                if !appState.inScrollback {
                    appState.activeTerminal?.sendEnterScrollback()
                    appState.inScrollback = true
                    haptic.impactOccurred()
                    if goingUp {
                        try? await Task.sleep(for: .seconds(interval))
                        continue
                    }
                }
                if goingUp {
                    appState.activeTerminal?.sendScrollLineUp()
                } else {
                    appState.activeTerminal?.sendScrollLineDown()
                }
                // Throttle haptics to ~20 Hz max so fast scrolling
                // doesn't pound the main thread with feedback calls.
                if interval >= 0.05 {
                    haptic.impactOccurred()
                }
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }
}
