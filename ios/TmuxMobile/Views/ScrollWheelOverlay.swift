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

    @State private var lastDragLocation: CGPoint? = nil
    @State private var lastDragTime: Date? = nil
    @State private var currentVelocity: CGFloat = 0
    @State private var inertiaTask: Task<Void, Never>? = nil

    @State private var selectionFeedback = UISelectionFeedbackGenerator()
    @State private var lightImpact = UIImpactFeedbackGenerator(style: .light)
    @State private var mediumImpact = UIImpactFeedbackGenerator(style: .medium)
    @State private var heavyImpact = UIImpactFeedbackGenerator(style: .heavy)
    @State private var softImpact = UIImpactFeedbackGenerator(style: .soft)
    @State private var notification = UINotificationFeedbackGenerator()

    @State private var linesScrolledSinceLastTick: CGFloat = 0
    @State private var lastTierForHaptic: ScrollWheelMath.VelocityTier = .slow
    @State private var lastTickTime: Date = .distantPast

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

    /// 0.0 = at top of scrollback (oldest), 1.0 = at bottom (live tail).
    private var thumbPosition: CGFloat {
        guard let session = appState.targetTerminal,
              let scrollView = session.terminalViewRef as? UIScrollView else { return 1.0 }
        let maxOffset = scrollView.contentSize.height - scrollView.bounds.height
        guard maxOffset > 0 else { return 1.0 }
        return min(1.0, max(0.0, scrollView.contentOffset.y / maxOffset))
    }

    private var headroomLines: (above: Int, below: Int) {
        guard let session = appState.targetTerminal,
              let scrollView = session.terminalViewRef as? UIScrollView else { return (0, 0) }
        let lineHeight: CGFloat = 17
        let above = Int(scrollView.contentOffset.y / lineHeight)
        let total = Int(scrollView.contentSize.height / lineHeight)
        let visible = Int(scrollView.bounds.height / lineHeight)
        let below = max(0, total - above - visible)
        return (above, below)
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
                // Position thumb
                let thumbY = thumbPosition * (h - 16) + 8 - h / 2
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: 22, height: 16)
                    .offset(y: thumbY)
                    .shadow(color: Color.accentColor.opacity(0.4), radius: 4)
            }
            .frame(width: Self.stripWidth, height: h)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 28))
            .overlay(
                RoundedRectangle(cornerRadius: 28)
                    .stroke(Color.white.opacity(0.06), lineWidth: 0.5)
            )
            .shadow(color: .black.opacity(0.2), radius: 10, x: -4)
            .overlay {
                // Headroom labels above and below the strip
                VStack {
                    let head = headroomLines
                    if head.above > 0 {
                        Text("↑ \(head.above)")
                            .font(.system(size: 9, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .padding(.bottom, 4)
                    }
                    Spacer()
                    Text(head.below == 0 ? "live" : "↓ \(head.below)")
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                }
                .frame(height: h + 32)
                .allowsHitTesting(false)
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in handleStripDrag(value: value) }
                    .onEnded { value in handleStripDragEnd(value: value) }
            )
            .simultaneousGesture(
                SpatialTapGesture()
                    .onEnded { value in handleTap(at: value.location) }
            )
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
            selectionFeedback.prepare()
            lightImpact.prepare()
            mediumImpact.prepare()
            heavyImpact.prepare()
            softImpact.prepare()
            notification.prepare()
            mediumImpact.impactOccurred()
            scheduleIdleDismiss()
        }
    }

    private func dismiss() {
        guard isSummoned else { return }
        isSummoned = false
        idleDismissTask?.cancel()
        idleDismissTask = nil
        softImpact.impactOccurred()
        softImpact.prepare()
    }

    private func scheduleIdleDismiss() {
        idleDismissTask?.cancel()
        idleDismissTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(Self.idleDismissSeconds))
            if !Task.isCancelled { dismiss() }
        }
    }

    private func handleStripDrag(value: DragGesture.Value) {
        inertiaTask?.cancel()
        inertiaTask = nil
        let now = Date()
        if let prev = lastDragLocation, let prevTime = lastDragTime {
            let dy = value.location.y - prev.y
            let dt = max(now.timeIntervalSince(prevTime), 0.001)
            currentVelocity = dy / CGFloat(dt)
            let lines = ScrollWheelMath.lines(forFingerDelta: dy, velocity: currentVelocity)
            scrollActiveTerminalBy(lines: lines)

            // Row-crossing tick (≤ 25 Hz throttle)
            linesScrolledSinceLastTick += abs(lines)
            let throttleDt: TimeInterval = 1.0 / 25.0
            if linesScrolledSinceLastTick >= 1.0,
               now.timeIntervalSince(lastTickTime) >= throttleDt {
                selectionFeedback.selectionChanged()
                selectionFeedback.prepare()
                linesScrolledSinceLastTick = 0
                lastTickTime = now
            }

            // Velocity-tier crossing
            let tier = ScrollWheelMath.velocityTier(absVelocity: abs(currentVelocity))
            if tier != lastTierForHaptic {
                lightImpact.impactOccurred()
                lightImpact.prepare()
                lastTierForHaptic = tier
            }

            // Edge bumps
            if let session = appState.targetTerminal,
               let scrollView = session.terminalViewRef as? UIScrollView {
                let bottom = max(0, scrollView.contentSize.height - scrollView.bounds.height)
                if scrollView.contentOffset.y <= 0 && lines < 0 {
                    heavyImpact.impactOccurred()
                    heavyImpact.prepare()
                }
                if scrollView.contentOffset.y >= bottom && lines > 0 {
                    mediumImpact.impactOccurred()
                    mediumImpact.prepare()
                }
            }
        }
        lastDragLocation = value.location
        lastDragTime = now
        scheduleIdleDismiss()
    }

    private func handleStripDragEnd(value: DragGesture.Value) {
        lastDragLocation = nil
        lastDragTime = nil
        // Inertia decay only if release velocity is meaningful (> 50 pt/s).
        guard abs(currentVelocity) > 50 else {
            scheduleIdleDismiss()
            return
        }
        startInertia(initial: currentVelocity)
    }

    private func scrollActiveTerminalBy(lines: CGFloat) {
        guard let session = appState.targetTerminal,
              let scrollView = session.terminalViewRef as? UIScrollView else { return }
        // 1 line ≈ font line height. SwiftTerm Menlo 13pt → ~17pt line height.
        let lineHeight: CGFloat = 17
        var offset = scrollView.contentOffset
        offset.y += lines * lineHeight
        // Clamp to valid range.
        let maxOffsetY = max(0, scrollView.contentSize.height - scrollView.bounds.height)
        offset.y = max(0, min(offset.y, maxOffsetY))
        scrollView.setContentOffset(offset, animated: false)
    }

    private func startInertia(initial: CGFloat) {
        inertiaTask?.cancel()
        let startTime = Date()
        let v0 = initial
        inertiaTask = Task { @MainActor in
            while !Task.isCancelled {
                let elapsed = Date().timeIntervalSince(startTime)
                let v = ScrollWheelMath.inertiaVelocity(initial: v0, elapsed: elapsed)
                if abs(v) < 5 { break }
                // Apply at ~60fps cadence.
                let dt: CGFloat = 1.0 / 60.0
                let dy = v * dt
                let lines = ScrollWheelMath.lines(forFingerDelta: dy, velocity: v)
                scrollActiveTerminalBy(lines: lines)
                try? await Task.sleep(for: .milliseconds(16))
            }
            scheduleIdleDismiss()
        }
    }

    private func handleTap(at location: CGPoint) {
        inertiaTask?.cancel()
        guard let session = appState.targetTerminal,
              let scrollView = session.terminalViewRef as? UIScrollView else { return }
        // The location is relative to the strip's local coordinate space,
        // which is h pt tall. Compute the fractional position.
        // h is the visible-strip height computed in wheelStrip's GeometryReader.
        // We don't have direct access to it here, so compute conservatively
        // from the scrollView's bounds.
        let stripHeight = scrollView.bounds.height * 0.7
        let fraction = max(0, min(1, location.y / stripHeight))
        let maxOffset = scrollView.contentSize.height - scrollView.bounds.height
        let target = CGPoint(x: 0, y: fraction * maxOffset)
        UIView.animate(withDuration: 0.32,
                       delay: 0,
                       usingSpringWithDamping: 0.78,
                       initialSpringVelocity: 0,
                       options: []) {
            scrollView.contentOffset = target
        }
        scheduleIdleDismiss()
    }
}
