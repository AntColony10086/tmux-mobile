import SwiftUI
import UIKit

/// Right-edge-summoned vertical scroll wheel (§ 2). Summon → drag → release
/// with inertia; tap-to-jump; dismiss on outside tap, reverse swipe, or 4 s
/// idle.
///
/// Drives a UIScrollView's `contentOffset` directly. For tmux-attached
/// terminal sessions, also routes line-scrolls through tmux copy-mode so
/// the server-side viewport is what moves (full ANSI colors, no local
/// scrollback dependency). The mode is selected by the `tmuxAware` flag
/// and the contents of `appState.targetTerminal`.
struct ScrollWheelOverlay: View {
    @Environment(AppState.self) private var appState

    /// Closure that returns the UIScrollView to drive. Called on every
    /// gesture event so the wheel always reads the live reference (a
    /// freshly-activated session swaps in immediately, no caching).
    /// Marked `@MainActor` because the default
    /// `AppState.shared.targetTerminal` lookup touches main-actor state.
    let scrollViewProvider: @MainActor () -> UIScrollView?

    /// If true, the wheel coordinates with tmux copy-mode for the active
    /// session (S-PageUp on first up-scroll, line-scroll keys after).
    /// Off for non-terminal scroll surfaces.
    let tmuxAware: Bool

    /// If true, show the "↑ N lines / ↓ N lines / live" footer/header
    /// labels around the strip. Hidden where line counts don't map to
    /// anything user-meaningful.
    let showHeadroomLabels: Bool

    /// Minimum drag distance before the right-edge summon gesture
    /// claims the touch. `0` (default, used by the terminal view) makes
    /// the gesture active on touch-down — fine where no tap targets
    /// sit underneath.
    let edgeMinDistance: CGFloat

    /// Default initializer matches the existing terminal call sites —
    /// looks up the active session's SwiftTerm view via the shared
    /// AppState, with tmux awareness and headroom labels on.
    init(
        scrollViewProvider: @escaping @MainActor () -> UIScrollView? = {
            AppState.shared.targetTerminal?.terminalViewRef as? UIScrollView
        },
        tmuxAware: Bool = true,
        showHeadroomLabels: Bool = true,
        edgeMinDistance: CGFloat = 0
    ) {
        self.scrollViewProvider = scrollViewProvider
        self.tmuxAware = tmuxAware
        self.showHeadroomLabels = showHeadroomLabels
        self.edgeMinDistance = edgeMinDistance
    }

    /// Touch must start within this many points of the right edge to
    /// engage the summon gesture.
    static let edgeWidth: CGFloat = 24
    /// Horizontal motion needed past `edgeWidth` to commit to summon.
    static let summonThreshold: CGFloat = 40
    /// Wheel strip width — slimmed from 56 to 36 so it doesn't occlude
    /// the content column behind it. Hit area for the thumb stays the
    /// full strip width.
    static let stripWidth: CGFloat = 36
    /// Auto-dismiss timeout after the user lifts the finger.
    static let idleDismissSeconds: TimeInterval = 4
    /// Approximate tmux history-limit. Used as the denominator for the
    /// thumb fraction in tmux-aware mode — the wheel doesn't know the
    /// server's actual `history-limit`, so this is a visual estimate.
    static let tmuxMaxScrollback: Int = TmuxScrollbackPlanner.maxScrollback
    /// Lines S-PageUp scrolls when entering copy-mode (~half a page on
    /// a default-sized terminal). Seeded into `scrollbackLines` so the
    /// thumb jumps off the bottom on first up-drag.
    static let tmuxEnterSeedLines: Int = TmuxScrollbackPlanner.enterSeedLines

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
    @State private var didRefreshScrollbackForCurrentDrag: Bool = false

    /// Bumped after every scroll op to force the body to re-evaluate
    /// `thumbPosition` / `headroomLines`. Needed in direct-shell mode
    /// because UIScrollView.contentOffset isn't @Observable — without a
    /// SwiftUI state change the thumb sticks at whatever fraction was
    /// computed when the wheel was last summoned. In tmux mode the
    /// session's @Observable `scrollbackLines` drives redraws on its
    /// own, but bumping here too is harmless.
    @State private var refreshTick: Int = 0

    var body: some View {
        ZStack(alignment: .trailing) {
            if isSummoned {
                // Lighter dim than before (0.20 → 0.10) so the page
                // remains readable behind the wheel.
                Color.black.opacity(0.10)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { dismiss() }
                    .transition(.opacity)

                wheelStrip
                    .transition(.move(edge: .trailing))
            }
        }
        // Force a full-screen frame even when !isSummoned so the .overlay's
        // edge strip has real height; otherwise the ZStack collapses to
        // 0×0 and the summon gesture has no hit area. The empty ZStack
        // doesn't block taps — only the edge strip (with its contentShape)
        // intercepts hits.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                    DragGesture(minimumDistance: edgeMinDistance, coordinateSpace: .global)
                        .onChanged { value in handleEdgeDrag(value: value) }
                )
                .frame(maxHeight: .infinity)
        }
        .frame(width: Self.edgeWidth)
    }

    /// 0.0 = at top of scrollback (oldest), 1.0 = at bottom (live tail).
    private var thumbPosition: CGFloat {
        _ = refreshTick  // force re-evaluation when direct-mode ops bump it
        if tmuxAware, let session = appState.targetTerminal, session.tmuxSessionId != nil {
            // tmux's UIScrollView contentOffset doesn't move during copy-mode
            // (the server paints into the visible pane), so derive the thumb
            // from the per-session scrollback counter instead.
            let frac = 1.0 - CGFloat(session.scrollbackLines) / CGFloat(Self.tmuxMaxScrollback)
            return max(0, min(1, frac))
        }
        guard let scrollView = scrollViewProvider() else { return 1.0 }
        let maxOffset = scrollView.contentSize.height - scrollView.bounds.height
        guard maxOffset > 0 else { return 1.0 }
        return min(1.0, max(0.0, scrollView.contentOffset.y / maxOffset))
    }

    private var headroomLines: (above: Int, below: Int) {
        _ = refreshTick
        if tmuxAware, let session = appState.targetTerminal, session.tmuxSessionId != nil {
            // tmux copy-mode: `scrollbackLines` is how far back from live
            // we are, so it maps to "↓ N" (lines below to reach live tail).
            // We don't know tmux's full history depth, so leave "above" at 0.
            return (above: 0, below: session.scrollbackLines)
        }
        guard let scrollView = scrollViewProvider() else { return (0, 0) }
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
                        .fill(Color.gray.opacity(0.32))
                        .frame(width: 10, height: 1)
                        .offset(y: CGFloat(i) * 7 - h / 2 + 3.5)
                }
                // Position thumb
                let thumbY = thumbPosition * (h - 14) + 7 - h / 2
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: 18, height: 14)
                    .offset(y: thumbY)
            }
            .frame(width: Self.stripWidth, height: h)
            // Translucent backdrop: ultra-thin material with extra
            // opacity reduction so text behind the wheel stays visible.
            // The RoundedRectangle is rendered separately (not via the
            // material's `in:` shape) so we can apply opacity to the
            // material layer without dimming the thumb/ticks.
            .background(
                RoundedRectangle(cornerRadius: 18)
                    .fill(.ultraThinMaterial)
                    .opacity(0.55)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18)
                    .stroke(Color.white.opacity(0.10), lineWidth: 0.5)
            )
            .shadow(color: .black.opacity(0.18), radius: 8, x: -2)
            .overlay {
                if showHeadroomLabels {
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
        didRefreshScrollbackForCurrentDrag = false
        softImpact.impactOccurred()
        softImpact.prepare()
        // Intentionally do NOT exit tmux copy-mode here — the user wants
        // the pane to stay at the scrolled-back position even after the
        // wheel retracts. Copy-mode is exited lazily by `writeUserInput`
        // when the user actually types something into the live shell, or
        // explicitly when the wheel scrolls all the way down to live.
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
        if lastDragLocation == nil {
            refreshTmuxScrollbackStateForDragIfNeeded()
        }
        if let prev = lastDragLocation, let prevTime = lastDragTime {
            let dy = value.location.y - prev.y
            let dt = max(now.timeIntervalSince(prevTime), 0.001)
            currentVelocity = dy / CGFloat(dt)
            let lines = ScrollWheelMath.lines(forFingerDelta: dy, velocity: currentVelocity)
            Task { @MainActor in
                await scrollActiveTargetBy(lines: lines)
            }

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
            if tmuxAware,
               let session = appState.targetTerminal,
               session.tmuxSessionId != nil {
                // Tmux: contentOffset is pinned at live, so derive edges
                // from the per-session scrollback counter.
                if session.scrollbackLines >= Self.tmuxMaxScrollback && lines < 0 {
                    heavyImpact.impactOccurred()
                    heavyImpact.prepare()
                }
                if session.scrollbackLines <= 0 && lines > 0 {
                    mediumImpact.impactOccurred()
                    mediumImpact.prepare()
                }
            } else if let scrollView = scrollViewProvider() {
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
        didRefreshScrollbackForCurrentDrag = false
        // Inertia decay only if release velocity is meaningful (> 50 pt/s).
        guard abs(currentVelocity) > 50 else {
            scheduleIdleDismiss()
            return
        }
        startInertia(initial: currentVelocity)
    }

    private func refreshTmuxScrollbackStateForDragIfNeeded() {
        guard !didRefreshScrollbackForCurrentDrag else { return }
        guard tmuxAware,
              let session = appState.targetTerminal,
              session.tmuxSessionId != nil else { return }
        didRefreshScrollbackForCurrentDrag = true
        Task { @MainActor in
            await appState.refreshInScrollback()
            refreshTick &+= 1
        }
    }

    @MainActor
    private func reportScrollbackControlResult(_ result: SendResult,
                                                targetKey: WarmKey?,
                                                isPopupTarget: Bool) {
        appState.reportSendResult(
            result,
            targetKey: targetKey,
            isPopupTarget: isPopupTarget
        )
    }

    private func scrollActiveTargetBy(lines: CGFloat) async {
        // Tmux-aware route: drive server-side copy-mode rather than the
        // local UIScrollView. tmux paints the pane at the scrolled-back
        // viewport with full ANSI colors, so we don't need any local
        // scrollback buffer at all.
        if tmuxAware,
           let session = appState.targetTerminal,
           session.tmuxSessionId != nil {
            if await appState.scrollCurrentTmuxTargetBy(lines: lines) {
                refreshTick &+= 1
            }
            return
        }
        // Direct UIScrollView route — used by direct-shell terminal
        // sessions as SwiftTerm's local scrollback fills naturally from
        // shell output.
        guard let scrollView = scrollViewProvider() else { return }
        let lineHeight: CGFloat = 17
        var offset = scrollView.contentOffset
        offset.y += lines * lineHeight
        let maxOffsetY = max(0, scrollView.contentSize.height - scrollView.bounds.height)
        offset.y = max(0, min(offset.y, maxOffsetY))
        scrollView.setContentOffset(offset, animated: false)
        refreshTick &+= 1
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
                await scrollActiveTargetBy(lines: lines)
                try? await Task.sleep(for: .milliseconds(16))
            }
            scheduleIdleDismiss()
        }
    }

    private func handleTap(at location: CGPoint) {
        inertiaTask?.cancel()
        // Tmux mode: we can't interpolate a copy-mode position cheaply
        // (would require hundreds of Ctrl-Y/Ctrl-E keystrokes for a long
        // jump). Instead, treat any tap as "jump back to live" — useful
        // shortcut, especially since dismiss() no longer auto-exits.
        if tmuxAware,
           let session = appState.targetTerminal,
           session.tmuxSessionId != nil {
            if session.inScrollback {
                let targetKey = appState.currentSendTargetKey
                let isPopupTarget = appState.currentSendTargetIsPopup
                Task { @MainActor in
                    let result = await session.sendExitScrollback()
                    reportScrollbackControlResult(
                        result,
                        targetKey: targetKey,
                        isPopupTarget: isPopupTarget
                    )
                    guard result.shouldClearComposedText else { return }
                    session.inScrollback = false
                    session.scrollbackLines = 0
                    refreshTick &+= 1
                    mediumImpact.impactOccurred()
                    mediumImpact.prepare()
                }
            }
            scheduleIdleDismiss()
            return
        }
        guard let scrollView = scrollViewProvider() else { return }
        // The location is relative to the strip's local coordinate space,
        // which is h pt tall. Compute the fractional position from the
        // scrollView's bounds (the strip is sized to 70 % of its parent
        // height, matching the visible-strip height in `wheelStrip`).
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
        refreshTick &+= 1
        scheduleIdleDismiss()
    }
}

/// Hidden helper that walks up the UIView superview chain to find the
/// nearest enclosing UIScrollView (e.g. the one SwiftUI's `ScrollView`
/// is backed by). Attach inside a SwiftUI `ScrollView` via
/// `.background(UIScrollViewFinder { ... })` and capture the result in
/// `@State` so the right-edge scroll wheel can drive the same scroll
/// view that finger pans would have driven.
struct UIScrollViewFinder: UIViewRepresentable {
    let onFound: (UIScrollView) -> Void

    final class Coordinator {
        var hasFound = false
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.isUserInteractionEnabled = false
        v.isHidden = true
        return v
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        guard !context.coordinator.hasFound else { return }
        DispatchQueue.main.async {
            var current: UIView? = uiView.superview
            while let v = current {
                if let scrollView = v as? UIScrollView {
                    context.coordinator.hasFound = true
                    onFound(scrollView)
                    return
                }
                current = v.superview
            }
        }
    }
}
