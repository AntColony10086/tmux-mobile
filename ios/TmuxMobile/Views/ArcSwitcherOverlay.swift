import SwiftUI
import UIKit

/// Right-edge swipe-in to summon a scrubbing arc session switcher.
///
/// Visual: anchor point on the right edge; a semicircle to the left
/// shows up to (visibleHalfWindow * 2 + 1 = 7) sessions at once,
/// scaled and faded by distance from the focus slot at the centre
/// (angle 0°, directly left of the anchor — the arc is mirrored from
/// the left-edge layout by negating the x-component of pointOnArc).
///
/// Gesture: a single vertical drag scrubs through ALL sessions —
/// every `dragYPerItem` (30pt) of finger movement shifts focus by one
/// session. Finger UP = earlier sessions; finger DOWN = later. The
/// arc visuals slide continuously with the finger (no snap until the
/// user releases). Haptic per integer-focus change.
///
/// onEnded: switch to the rounded focus index if it differs from the
/// session that was active at touch-down.
struct ArcSwitcherOverlay: View {
    @Environment(AppState.self) private var appState

    /// Touch must start within this many points of the right edge to engage.
    static let edgeWidth: CGFloat = 24

    @State private var anchor: CGPoint? = nil
    @State private var fingerY: CGFloat = 0
    @State private var model: ArcSwitcherModel? = nil
    @State private var lastFocusedIndex: Int? = nil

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
                    .onEnded { _ in handleEnd() }
            )
            .allowsHitTesting(anchor != nil)
        }
        .overlay(alignment: .trailing) {
            // Invisible right-edge strip that catches the gesture start.
            // Limited to the middle 50% of the screen height — the top
            // and bottom 25% are reserved as safe zones so common
            // grip / status-bar / home-indicator touches don't accidentally
            // summon the arc.
            GeometryReader { geo in
                Color.clear
                    .frame(width: Self.edgeWidth, height: geo.size.height * 0.5)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .global)
                            .onChanged { value in handleChange(value, screenSize: .zero) }
                            .onEnded { _ in handleEnd() }
                    )
                    .frame(maxHeight: .infinity)
            }
            .frame(width: Self.edgeWidth)
        }
    }

    // MARK: - Rendering

    @ViewBuilder
    private func arcContent(anchor: CGPoint, model: ArcSwitcherModel) -> some View {
        let dy = fingerY - anchor.y
        let items = model.visibleItems(dragDy: dy)
        ForEach(items, id: \.index) { item in
            let angle = ArcSwitcherModel.angle(forSlotOffset: item.slotOffset)
            let pos = pointOnArc(anchor: anchor, angleDegrees: angle,
                                 radius: ArcSwitcherModel.radius)
            let scale = ArcSwitcherModel.scale(forSlotOffset: item.slotOffset)
            let alpha = ArcSwitcherModel.opacity(forSlotOffset: item.slotOffset)
            let isFocused = abs(item.slotOffset) < 0.5
            VStack(spacing: 4) {
                Circle()
                    .fill(isFocused ? Color.accentColor : Color.gray.opacity(0.7))
                    .frame(width: 14, height: 14)
                Text(isFocused
                     ? item.name
                     : String(item.name.prefix(10)))
                    .font(.caption2.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule().fill(Color.black.opacity(isFocused ? 0.85 : 0.5))
                    )
            }
            .scaleEffect(scale)
            .opacity(alpha)
            .position(pos)
        }
    }

    private func pointOnArc(anchor: CGPoint, angleDegrees: Double,
                            radius: CGFloat) -> CGPoint {
        // Anchor is on the right edge, so the arc extends LEFTWARD —
        // negate the cosine to mirror the original right-facing layout.
        let rad = angleDegrees * .pi / 180
        let dx = -radius * CGFloat(cos(rad))
        let dy = radius * CGFloat(sin(rad))
        return CGPoint(x: anchor.x + dx, y: anchor.y + dy)
    }

    // MARK: - Gesture handlers

    private func handleChange(_ value: DragGesture.Value, screenSize: CGSize) {
        if anchor == nil {
            let startsAtEdge: Bool = {
                if screenSize.width > 0 {
                    return value.startLocation.x >= screenSize.width - Self.edgeWidth
                }
                return true   // overlay-strip path is already edge-filtered
            }()
            guard startsAtEdge else { return }
            anchor = value.startLocation
            fingerY = value.location.y
            let keys = appState.activationOrder
            let names: [String] = keys.map { key in
                switch key {
                case .tmux(let id):
                    return appState.sessions.first(where: { $0.id == id })?.name ?? "?"
                case .direct(let id):
                    return appState.directShells.first(where: { $0.id == id })?.name ?? "?"
                }
            }
            model = ArcSwitcherModel(keys: keys, names: names, currentKey: appState.activeKey)
            lastFocusedIndex = model?.baseIndex
            appState.arcPreviewKey = appState.activeKey
            haptic.prepare()
            return
        }
        fingerY = value.location.y
        if let model, let anchor {
            let focusedIdx = model.focusedIndex(dragDy: fingerY - anchor.y)
            if focusedIdx != lastFocusedIndex {
                haptic.impactOccurred()
                lastFocusedIndex = focusedIdx
            }
            if focusedIdx < model.keys.count {
                appState.arcPreviewKey = model.keys[focusedIdx]
            }
        }
    }

    private func handleEnd() {
        defer {
            anchor = nil
            fingerY = 0
            model = nil
            lastFocusedIndex = nil
            appState.arcPreviewKey = nil
        }
        guard let model, let anchor else { return }
        let target = model.focusedIndex(dragDy: fingerY - anchor.y)
        guard target < model.keys.count else { return }
        let targetKey = model.keys[target]
        if targetKey != appState.activeKey {
            appState.enter(targetKey)
            Haptics.commit()
        }
    }
}
