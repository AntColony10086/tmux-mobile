import SwiftUI
import UIKit

/// Right-edge swipe-in summons a visual scroll wheel, mirroring the
/// arc-shaped session switcher on the left edge. While the user drags,
/// the wheel renders a half-circle dial with tick marks plus a dot
/// tracking the finger; every `pixelsPerTick` of vertical movement emits
/// one scroll-line + a haptic tap, so the gesture has both visual and
/// tactile feedback per scroll line.
struct ScrollbackWheelOverlay: View {
    @Environment(AppState.self) private var appState

    /// Touch must start within this many points of the right edge to engage.
    static let edgeWidth: CGFloat = 24
    /// Radius of the dial.
    static let radius: CGFloat = 110
    /// Points of vertical finger movement per scroll-line tick.
    static let pixelsPerTick: CGFloat = 18

    @State private var anchor: CGPoint? = nil
    @State private var fingerLocation: CGPoint = .zero
    /// Cumulative pixels already converted into emitted scroll-line ticks
    /// during the current gesture. Reset on .began / .ended.
    @State private var emittedDy: CGFloat = 0
    /// Has this gesture session emitted the "enter copy-mode" sequence yet?
    /// Subsequent up-ticks become single-line scrolls; down-ticks are
    /// ignored entirely until copy-mode is entered.
    @State private var didEnterScrollback: Bool = false

    private let haptic = UIImpactFeedbackGenerator(style: .light)

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                if let anchor {
                    Color.black.opacity(0.2)
                        .ignoresSafeArea()
                    dial(anchor: anchor)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .onChanged { value in handleChange(value, screenSize: geo.size) }
                    .onEnded { _ in handleEnd() }
            )
            .allowsHitTesting(anchor != nil)
        }
        // Right-edge strip that only catches the gesture start; doesn't
        // overlay the terminal otherwise.
        .overlay(alignment: .trailing) {
            Color.clear
                .frame(width: Self.edgeWidth)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .global)
                        .onChanged { value in handleChange(value, screenSize: .zero) }
                        .onEnded { _ in handleEnd() }
                )
        }
    }

    @ViewBuilder
    private func dial(anchor: CGPoint) -> some View {
        // Semicircle outline (opens to the left of anchor).
        Path { path in
            path.addArc(
                center: anchor,
                radius: Self.radius,
                startAngle: .degrees(90),
                endAngle: .degrees(270),
                clockwise: false
            )
        }
        .stroke(Color.white.opacity(0.3), lineWidth: 1.5)

        // Tick marks distributed along the arc.
        let tickCount = 13
        let span = 160.0
        ForEach(0..<tickCount, id: \.self) { i in
            let frac = Double(i) / Double(tickCount - 1)        // 0...1
            let angleDeg = -span / 2 + frac * span               // -80...+80
            let isMajor = (i == 0 || i == tickCount - 1 || i == (tickCount - 1) / 2)
            tick(at: angleDeg, anchor: anchor, major: isMajor)
        }

        // Direction hints
        Image(systemName: "chevron.up")
            .font(.footnote.weight(.bold))
            .foregroundStyle(.white.opacity(0.8))
            .position(
                x: anchor.x - Self.radius - 8,
                y: anchor.y - Self.radius + 12
            )
        Image(systemName: "chevron.down")
            .font(.footnote.weight(.bold))
            .foregroundStyle(.white.opacity(0.8))
            .position(
                x: anchor.x - Self.radius - 8,
                y: anchor.y + Self.radius - 12
            )

        // Finger indicator
        Circle()
            .fill(Color.accentColor)
            .frame(width: 22, height: 22)
            .shadow(color: .black.opacity(0.5), radius: 4)
            .position(fingerLocation)
    }

    @ViewBuilder
    private func tick(at angleDeg: Double, anchor: CGPoint, major: Bool) -> some View {
        let pos = pointOnArc(anchor: anchor, angleDegrees: angleDeg, radius: Self.radius)
        Capsule()
            .fill(Color.white.opacity(major ? 0.9 : 0.45))
            .frame(width: 3, height: major ? 16 : 9)
            .rotationEffect(.degrees(angleDeg + 90))
            .position(pos)
    }

    private func handleChange(_ value: DragGesture.Value, screenSize: CGSize) {
        if anchor == nil {
            let startsAtEdge: Bool = {
                if screenSize.width > 0 {
                    return value.startLocation.x >= screenSize.width - Self.edgeWidth
                }
                return true
            }()
            guard startsAtEdge else { return }
            anchor = value.startLocation
            emittedDy = 0
            didEnterScrollback = false
            haptic.prepare()
        }
        fingerLocation = value.location

        guard let anchorPt = anchor else { return }
        // Pure vertical movement maps to scroll ticks. Up = scroll back,
        // down = scroll forward.
        let dy = value.location.y - anchorPt.y
        let delta = dy - emittedDy
        guard abs(delta) >= Self.pixelsPerTick else { return }
        let ticks = Int(delta / Self.pixelsPerTick)
        if ticks > 0 {
            // Finger moved DOWN since last tick → newer content.
            if didEnterScrollback {
                for _ in 0..<ticks {
                    appState.activeTerminal?.sendScrollLineDown()
                    haptic.impactOccurred()
                }
            }
            // else: no-op; would type to shell otherwise.
        } else if ticks < 0 {
            // Finger moved UP since last tick → older content.
            var remaining = -ticks
            if !didEnterScrollback {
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

    private func pointOnArc(anchor: CGPoint, angleDegrees: Double, radius: CGFloat) -> CGPoint {
        let rad = angleDegrees * .pi / 180
        // Dial opens LEFT of the anchor on the right edge.
        let dx = -radius * CGFloat(cos(rad))
        let dy = radius * CGFloat(sin(rad))
        return CGPoint(x: anchor.x + dx, y: anchor.y + dy)
    }
}
