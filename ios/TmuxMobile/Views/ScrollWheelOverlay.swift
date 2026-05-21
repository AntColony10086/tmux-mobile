import SwiftUI
import UIKit

/// Right-edge-summoned vertical scroll wheel (§ 2). Replaces the
/// rejected `ScrollbackWheelOverlay`. Summon → drag → release with
/// inertia; tap-to-jump; dismiss on outside tap, reverse swipe, or 4s
/// idle. Drives `contentOffset` of the active SwiftTerm view.
///
/// This task (T4) introduces the skeleton: summon detection, the
/// vertical strip visual, dismiss. Drag/inertia/labels come in T5–T7.
struct ScrollWheelOverlay: View {
    @Environment(AppState.self) private var appState

    /// Touch must start within this many points of the right edge to
    /// engage the summon gesture.
    static let edgeWidth: CGFloat = 24
    /// Horizontal motion needed past `edgeWidth` to commit to summon.
    static let summonThreshold: CGFloat = 40
    /// Wheel strip width.
    static let stripWidth: CGFloat = 56
    /// Auto-dismiss timeout after the user lifts the finger.
    static let idleDismissSeconds: TimeInterval = 4

    @State private var isSummoned: Bool = false

    /// Idle-dismiss work item. Cancelled and rescheduled on every
    /// gesture event; fires once after `idleDismissSeconds` of quiet.
    @State private var idleDismissTask: Task<Void, Never>? = nil

    var body: some View {
        ZStack(alignment: .trailing) {
            if isSummoned {
                Color.black.opacity(0.2)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { dismiss() }
                    .transition(.opacity)

                wheelStrip
                    .transition(.move(edge: .trailing))
            }
        }
        .animation(.spring(response: 0.22, dampingFraction: 0.85), value: isSummoned)
        .overlay(alignment: .trailing) {
            // Invisible right-edge strip that detects the summon
            // gesture. Always present (regardless of isSummoned) so the
            // user can re-summon after dismissing.
            edgeSummonStrip
        }
    }

    @ViewBuilder
    private var edgeSummonStrip: some View {
        GeometryReader { geo in
            Color.clear
                .frame(width: Self.edgeWidth, height: geo.size.height * 0.7)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .global)
                        .onChanged { value in handleEdgeDrag(value: value) }
                )
                .frame(maxHeight: .infinity)
        }
        .frame(width: Self.edgeWidth)
    }

    @ViewBuilder
    private var wheelStrip: some View {
        GeometryReader { geo in
            let h = geo.size.height * 0.7
            let stripY = (geo.size.height - h) / 2
            ZStack {
                // Knurled tick marks — every 7pt vertically.
                ForEach(0..<Int(h / 7), id: \.self) { i in
                    Rectangle()
                        .fill(Color.gray.opacity(0.35))
                        .frame(width: 14, height: 1)
                        .offset(y: CGFloat(i) * 7 - h / 2 + 3.5)
                }
            }
            .frame(width: Self.stripWidth, height: h)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 28))
            .overlay(
                RoundedRectangle(cornerRadius: 28)
                    .stroke(Color.white.opacity(0.06), lineWidth: 0.5)
            )
            .shadow(color: .black.opacity(0.2), radius: 10, x: -4)
            .padding(.trailing, 4)
            .position(x: geo.size.width - Self.stripWidth / 2 - 4, y: stripY + h / 2)
        }
    }

    // MARK: Gesture handling

    private func handleEdgeDrag(value: DragGesture.Value) {
        let dx = value.translation.width
        guard !isSummoned else {
            // Reverse-swipe-to-dismiss while summoned: rightward motion
            // past summonThreshold on the same edge zone.
            if dx > Self.summonThreshold { dismiss() }
            return
        }
        if dx < -Self.summonThreshold {
            isSummoned = true
            Haptics.commit()  // .medium impact (will be refined in T7)
            scheduleIdleDismiss()
        }
    }

    private func dismiss() {
        guard isSummoned else { return }
        isSummoned = false
        idleDismissTask?.cancel()
        idleDismissTask = nil
        Haptics.tap()  // .soft on dismiss (T7 will refine)
    }

    private func scheduleIdleDismiss() {
        idleDismissTask?.cancel()
        idleDismissTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(Self.idleDismissSeconds))
            if !Task.isCancelled { dismiss() }
        }
    }
}
