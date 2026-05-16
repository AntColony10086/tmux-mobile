import SwiftUI
import UIKit

/// Left-edge swipe-in to summon a radial session switcher.
///
/// Gesture model:
///   - DragGesture(coordinateSpace: .global). If the start point is within
///     `edgeWidth` of the left edge, the overlay enters tracking mode.
///   - During tracking, compute the angle from the start point to the current
///     finger position. Snap to the nearest visible session.
///   - If finger leaves the angular span (top/bottom), scroll the window.
///   - onEnded: if the finger is inside the arc, switch to focused session;
///     otherwise cancel.
///
/// The arc opens to the right of the anchor (mirrored from the original
/// right-edge design so the gesture can coexist with the scrollback swipe
/// on the right edge).
struct ArcSwitcherOverlay: View {
    @Environment(AppState.self) private var appState

    /// Touch must start within this many points of the left edge to engage.
    static let edgeWidth: CGFloat = 24
    /// Radius of the arc in pt.
    static let radius: CGFloat = 120
    /// Angular distance past the arc edge before scroll fires.
    static let scrollThresholdDegrees: Double = 15

    @State private var anchor: CGPoint? = nil
    @State private var fingerLocation: CGPoint = .zero
    @State private var model: ArcSwitcherModel? = nil
    @State private var lastFocusedIndex: Int? = nil
    @State private var scrollState: ScrollEdgeState = .insideArc

    private enum ScrollEdgeState {
        case insideArc
        case aboveArc
        case belowArc
    }

    private let haptic = UIImpactFeedbackGenerator(style: .light)

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                if let anchor, let model {
                    Color.black.opacity(0.3)
                        .ignoresSafeArea()
                    arcContent(anchor: anchor, model: model)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .onChanged { value in handleChange(value, screenSize: geo.size) }
                    .onEnded { value in handleEnd(value) }
            )
            .allowsHitTesting(anchor != nil ? true : false)
        }
        // Invisible left edge strip catches the gesture start without
        // covering the terminal when idle.
        .overlay(alignment: .leading) {
            Color.clear
                .frame(width: Self.edgeWidth)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .global)
                        .onChanged { value in handleChange(value, screenSize: .zero) }
                        .onEnded { value in handleEnd(value) }
                )
        }
    }

    @ViewBuilder
    private func arcContent(anchor: CGPoint, model: ArcSwitcherModel) -> some View {
        let focusedIdx = focusedIndex(anchor: anchor, finger: fingerLocation, model: model)
        ForEach(Array(model.visibleSessions.enumerated()), id: \.element.id) { idx, session in
            let angle = model.angleForIndex(idx)
            let pos = pointOnArc(anchor: anchor, angleDegrees: angle, radius: Self.radius)
            let isFocused = idx == focusedIdx
            VStack(spacing: 4) {
                Circle()
                    .fill(isFocused ? Color.accentColor : Color.gray.opacity(0.6))
                    .frame(width: isFocused ? 18 : 12, height: isFocused ? 18 : 12)
                Text(isFocused ? session.name : String(session.name.prefix(8)))
                    .font(.caption2.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule().fill(Color.black.opacity(isFocused ? 0.85 : 0.4))
                    )
            }
            .scaleEffect(isFocused ? 1.5 : 1.0)
            .position(pos)
            .animation(.easeOut(duration: 0.12), value: isFocused)
        }
    }

    private func handleChange(_ value: DragGesture.Value, screenSize: CGSize) {
        // Only engage if the gesture started near the left edge.
        if anchor == nil {
            let startsAtEdge: Bool = {
                if screenSize.width > 0 {
                    return value.startLocation.x <= Self.edgeWidth
                }
                return true   // overlay strip already pre-filtered
            }()
            guard startsAtEdge else { return }
            anchor = value.startLocation
            let sessions = appState.sessions
            let current = appState.expandedSessionId ?? sessions.first?.id ?? 0
            model = ArcSwitcherModel(sessions: sessions, currentId: current)
            haptic.prepare()
            scrollState = .insideArc
        }
        fingerLocation = value.location
        // Scroll the visible window once per threshold crossing.
        if let anchor, var m = model {
            let angle = currentAngleDegrees(anchor: anchor, finger: fingerLocation)
            let halfSpan = ArcSwitcherModel.halfSpanDegrees
            let threshold = Self.scrollThresholdDegrees
            let newState: ScrollEdgeState
            if angle < -halfSpan - threshold { newState = .aboveArc }
            else if angle > halfSpan + threshold { newState = .belowArc }
            else { newState = .insideArc }

            if newState != scrollState {
                switch newState {
                case .aboveArc: m.scroll(by: -1); model = m
                case .belowArc: m.scroll(by: 1); model = m
                case .insideArc: break
                }
                scrollState = newState
            }
        }
        if let m = model, let anchor {
            let newFocused = focusedIndex(anchor: anchor, finger: fingerLocation, model: m)
            if newFocused != lastFocusedIndex {
                haptic.impactOccurred()
                lastFocusedIndex = newFocused
            }
        }
    }

    private func handleEnd(_ value: DragGesture.Value) {
        defer {
            anchor = nil
            model = nil
            lastFocusedIndex = nil
            scrollState = .insideArc
        }
        guard let anchor, let model else { return }
        let endAngle = currentAngleDegrees(anchor: anchor, finger: value.location)
        let distance = hypot(value.location.x - anchor.x, value.location.y - anchor.y)
        let insideArc =
            abs(endAngle) <= ArcSwitcherModel.halfSpanDegrees + 10 &&
            distance >= Self.radius * 0.4   // need to actually pull in from the edge
        guard insideArc else { return }
        let idx = focusedIndex(anchor: anchor, finger: value.location, model: model)
        guard idx >= 0 && idx < model.visibleSessions.count else { return }
        let targetId = model.visibleSessions[idx].id
        if targetId != appState.expandedSessionId {
            appState.switchTo(targetId)
        }
    }

    private func focusedIndex(anchor: CGPoint, finger: CGPoint, model: ArcSwitcherModel) -> Int {
        let angle = currentAngleDegrees(anchor: anchor, finger: finger)
        return model.indexForAngle(degrees: angle)
    }

    /// Angle from anchor to finger, in degrees. 0° = horizontal-right
    /// (finger directly to the right of anchor on the left edge);
    /// negative = above, positive = below. Mirrors the original
    /// right-edge implementation across the vertical axis.
    private func currentAngleDegrees(anchor: CGPoint, finger: CGPoint) -> Double {
        let dx = finger.x - anchor.x     // positive = finger to the right of anchor
        let dy = finger.y - anchor.y     // positive = finger below anchor
        let radians = atan2(dy, dx)
        return radians * 180 / .pi
    }

    private func pointOnArc(anchor: CGPoint, angleDegrees: Double, radius: CGFloat) -> CGPoint {
        let rad = angleDegrees * .pi / 180
        // Arc opens to the RIGHT of anchor (left edge).
        let dx = radius * CGFloat(cos(rad))
        let dy = radius * CGFloat(sin(rad))
        return CGPoint(x: anchor.x + dx, y: anchor.y + dy)
    }
}
