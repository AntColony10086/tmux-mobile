import SwiftUI
import UIKit

enum VoiceLongPressCancellationPolicy {
    static func shouldDismissWithoutCommit(ended: Bool, cancelled: Bool) -> Bool {
        cancelled && !ended
    }
}

enum TextEditorRequestPolicy {
    static func shouldOpenTerminalEditor(for key: WarmKey) -> Bool {
        !key.isBrowser
    }
}

struct VoiceCommitTargetSnapshot: Equatable {
    let key: WarmKey?
    let isPopupArgument: Bool
}

enum VoiceCommitTargetSnapshotPolicy {
    static func snapshot(currentKey: WarmKey?, isPopup: Bool) -> VoiceCommitTargetSnapshot {
        VoiceCommitTargetSnapshot(key: currentKey, isPopupArgument: isPopup)
    }
}

/// Left-edge push-to-talk voice + edit overlay (spec § 9). Two entry
/// paths: (a) swipe-right-and-hold ≥ 200ms → voice; (b) swipe-right +
/// immediate downward flick → empty edit field (no voice). Both end
/// at the review state, where the transcript is editable, or commit
/// directly if released in the ↑ "send" zone.
///
/// This is the skeleton (T2): edge gesture detection, speaking-state
/// UI with waveform + transcript + zone hints. Zone preview animations
/// come in T4, review state in T5, directional routing in T6.
struct VoicePushToTalkOverlay: View {
    @Environment(AppState.self) private var appState

    @State private var speech = SpeechRecognizer()

    enum Phase {
        case dismissed
        case armed         // touch on edge, no commitment yet
        case engagedVoice  // held long enough; recognizer running
        case reviewing     // transcript editable before commit
        case sending       // brief "paperplane fly-out" before dismissal
    }

    enum Zone {
        case middle, send, edit, cancel
    }

    @State private var phase: Phase = .dismissed
    @State private var anchor: CGPoint? = nil
    @State private var armStartTime: Date? = nil
    @State private var currentZone: Zone = .middle
    @State private var editorText: String = ""
    @State private var sendErrorMessage: String? = nil
    @State private var commitTargetKey: WarmKey? = nil
    @State private var commitIsPopupTarget: Bool? = nil
    @FocusState private var editorFocused: Bool

    /// Edge zone width — touches here arm the gesture.
    static let edgeWidth: CGFloat = 24
    /// Horizontal motion past this engages voice.
    static let engageThreshold: CGFloat = 40
    /// Hold-still time before transitioning armed → voice.
    static let voiceArmDelay: TimeInterval = 0.2

    var body: some View {
        ZStack {
            if phase != .dismissed {
                // Very light scrim — terminal must stay legible behind it.
                // ultraThinMaterial was too opaque (user couldn't read the
                // session underneath). 20% black gives just enough contrast
                // for the voice UI on top while keeping the terminal visible.
                Color.black.opacity(0.20)
                    .ignoresSafeArea()
                    .transition(.opacity)
                    // Tap-outside-to-dismiss while reviewing — mirrors the
                    // Cancel button so the user can back out without
                    // hunting for it. Only fires in .reviewing; tapping
                    // the scrim during .engagedVoice / .sending is a no-op
                    // (voice mode is finger-held; .sending is transient).
                    .onTapGesture {
                        guard phase == .reviewing else { return }
                        editorFocused = false
                        phase = .dismissed
                        editorText = ""
                        sendErrorMessage = nil
                        clearCommitTarget()
                        let h = UIImpactFeedbackGenerator(style: .soft)
                        h.impactOccurred()
                    }

                Group {
                    switch phase {
                    case .reviewing:
                        reviewStateView
                    case .sending:
                        sendingStateView
                    default:
                        speakingStateView
                    }
                }
                .padding(.horizontal, 32)
            }
        }
        // Force a full-screen frame even when phase == .dismissed so the
        // .overlay's edge strip has real height; otherwise the ZStack
        // collapses to 0x0 and the summon gesture has no hit area. The
        // empty ZStack itself doesn't block underlying taps — only the
        // edge strip (with its contentShape) intercepts hits.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.spring(response: 0.20, dampingFraction: 0.82),
                   value: phase != .dismissed)
        .animation(.spring(response: 0.18, dampingFraction: 0.78),
                   value: currentZone)
        // Long-press-from-row → voice. SessionListView updates
        // appState.voiceLongPress as the gesture progresses.
        // Card ✎ button → open empty text editor (no voice).
        .onChange(of: appState.textEditorRequest) { _, request in
            guard let key = request else { return }
            guard TextEditorRequestPolicy.shouldOpenTerminalEditor(for: key) else {
                appState.textEditorRequest = nil
                return
            }
            // Activate / select the target session (same as tapCard).
            if appState.warmTerminals[key] == nil {
                appState.tapCard(key)
            } else {
                appState.selectWarmCard(key)
            }
            captureCommitTarget()
            editorText = ""
            sendErrorMessage = nil
            editorFocused = true
            phase = .reviewing
            // Clear the request so a subsequent tap re-triggers.
            appState.textEditorRequest = nil
        }
        // Long-press-from-row → voice. SessionListView updates
        // appState.voiceLongPress as the gesture progresses.
        .onChange(of: appState.voiceLongPress?.id) { _, newId in
            guard newId != nil, let lp = appState.voiceLongPress else { return }
            anchor = lp.anchor
            armStartTime = Date()
            captureCommitTarget()
            phase = .engagedVoice
            currentZone = .middle
            Task { @MainActor in
                await speech.start(locale: appState.config.speechLocale)
            }
            let h = UIImpactFeedbackGenerator(style: .medium)
            h.impactOccurred()
        }
        .onChange(of: appState.voiceLongPress?.location) { _, _ in
            // Track finger drag while held: re-evaluate zone via the
            // same delta logic as the edge-swipe path.
            guard phase == .engagedVoice,
                  let lp = appState.voiceLongPress,
                  !lp.ended,
                  !lp.cancelled else { return }
            let dx = lp.location.x - lp.anchor.x
            let dy = lp.location.y - lp.anchor.y
            let leftward = -dx
            let isHorizontallyDominant = abs(dx) > abs(dy) * 1.2
            let new: Zone
            if leftward > 40, isHorizontallyDominant {
                new = .cancel
            } else if dy < -120 {
                new = .send
            } else if dy > 120 {
                new = .edit
            } else {
                new = .middle
            }
            if new != currentZone {
                currentZone = new
                let h = UIImpactFeedbackGenerator(style: .light)
                h.impactOccurred()
            }
        }
        .onChange(of: appState.voiceLongPress?.ended) { _, ended in
            guard ended == true,
                  phase == .engagedVoice,
                  appState.voiceLongPress?.cancelled != true else { return }
            speech.stop()
            var t = Transaction(animation: nil)
            t.disablesAnimations = true
            switch currentZone {
            case .send:
                let text = speech.transcript
                if text.isEmpty {
                    withTransaction(t) { phase = .dismissed }
                    clearCommitTarget()
                    let h = UIImpactFeedbackGenerator(style: .soft)
                    h.impactOccurred()
                } else {
                    Task { @MainActor in
                        let result = await commitToActiveTerminal(text)
                        if result.shouldClearComposedText {
                            beginSendingThenDismiss()
                        } else {
                            showSendFailure(result, retaining: text)
                        }
                    }
                }
            case .middle, .edit:
                editorText = speech.transcript
                sendErrorMessage = nil
                phase = .reviewing
                editorFocused = true
                let h = UIImpactFeedbackGenerator(style: .light)
                h.impactOccurred()
            case .cancel:
                withTransaction(t) {
                    phase = .dismissed
                    editorText = ""
                }
                clearCommitTarget()
                let h = UIImpactFeedbackGenerator(style: .soft)
                h.impactOccurred()
            }
            currentZone = .middle
        }
        .onChange(of: appState.voiceLongPress?.cancelled) { _, cancelled in
            guard let lp = appState.voiceLongPress,
                  VoiceLongPressCancellationPolicy.shouldDismissWithoutCommit(
                    ended: lp.ended,
                    cancelled: cancelled == true
                  )
            else { return }
            cancelCardVoiceLongPressIfNeeded()
        }
        .overlay(alignment: .leading) {
            // Always-present left-edge strip catches the summon gesture
            edgeStrip
        }
    }

    @ViewBuilder
    private var edgeStrip: some View {
        GeometryReader { geo in
            Color.clear
                .frame(width: Self.edgeWidth, height: geo.size.height * 0.7)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .global)
                        .onChanged { value in handleEdgeDrag(value) }
                        .onEnded { value in handleEdgeEnd(value) }
                )
                .frame(maxHeight: .infinity)
        }
        .frame(width: Self.edgeWidth)
    }

    @ViewBuilder
    private var speakingStateView: some View {
        switch currentZone {
        case .send:    sendZonePreview
        case .edit:    editZonePreview
        case .cancel:  cancelZonePreview
        case .middle:  middleStateView
        }
    }

    @ViewBuilder
    private var middleStateView: some View {
        VStack(spacing: 24) {
            waveformBars

            Text(speech.transcript.isEmpty ? "Listening…" : speech.transcript)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 24)

            HStack {
                Text("↑ 发送")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary.opacity(0.4))
                Spacer()
                Text("↓ 编辑")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary.opacity(0.4))
            }
            .padding(.top, 12)
        }
    }

    @ViewBuilder
    private var sendZonePreview: some View {
        VStack(spacing: 16) {
            Image(systemName: "paperplane.fill")
                .font(.system(size: 60, weight: .heavy))
                .foregroundStyle(.tint)
                .symbolEffect(.bounce, value: currentZone)
            Text("发送")
                .font(.system(size: 44, weight: .heavy))
                .foregroundStyle(.primary)
            if !speech.transcript.isEmpty {
                Text(speech.transcript)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .padding(.horizontal, 32)
            }
        }
        .padding(40)
        .background(Color.green.opacity(0.18))
    }

    @ViewBuilder
    private var editZonePreview: some View {
        VStack(spacing: 16) {
            Image(systemName: "pencil.and.outline")
                .font(.system(size: 60, weight: .heavy))
                .foregroundStyle(.tint)
                .symbolEffect(.bounce, value: currentZone)
            Text("编辑")
                .font(.system(size: 44, weight: .heavy))
                .foregroundStyle(.primary)
        }
        .padding(40)
        .background(Color.blue.opacity(0.18))
    }

    @ViewBuilder
    private var cancelZonePreview: some View {
        VStack(spacing: 16) {
            Image(systemName: "xmark.circle")
                .font(.system(size: 50, weight: .semibold))
                .foregroundStyle(.red)
            Text("取消")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(.secondary)
        }
        .padding(40)
        .background(Color.red.opacity(0.12))
    }

    /// Animated "sending" feedback — paperplane lifts up + fades; the
    /// transcript fades in below as a "this is what I sent" confirmation.
    /// Lives in a `.sending` phase for ~0.55s before the overlay dismisses.
    @ViewBuilder
    private var sendingStateView: some View {
        VStack(spacing: 18) {
            Image(systemName: "paperplane.fill")
                .font(.system(size: 64, weight: .heavy))
                .foregroundStyle(.tint)
                .rotationEffect(.degrees(-30))
                .modifier(SendingPlaneAnimation())
            Text("已发送")
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(.primary)
            if !speech.transcript.isEmpty {
                Text(speech.transcript)
                    .font(.system(size: 14, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .padding(.horizontal, 24)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(32)
        .background(Color.green.opacity(0.18),
                    in: RoundedRectangle(cornerRadius: 20))
    }

    @ViewBuilder
    private var reviewStateView: some View {
        VStack(spacing: 12) {
            TextEditor(text: $editorText)
                .scrollContentBackground(.hidden)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
                .frame(minHeight: 100, maxHeight: 240)
                .padding()
                .focused($editorFocused)

            if let sendErrorMessage {
                Text(sendErrorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
            }

            HStack {
                Button("Cancel") {
                    phase = .dismissed
                    editorText = ""
                    sendErrorMessage = nil
                    clearCommitTarget()
                    let h = UIImpactFeedbackGenerator(style: .soft)
                    h.impactOccurred()
                }
                .buttonStyle(.bordered)

                Spacer()

                Button("Send") {
                    let text = editorText
                    editorFocused = false
                    Task { @MainActor in
                        let result = await commitToActiveTerminal(text)
                        if result.shouldClearComposedText {
                            var t = Transaction(animation: nil)
                            t.disablesAnimations = true
                            withTransaction(t) {
                                phase = .dismissed
                                editorText = ""
                                sendErrorMessage = nil
                            }
                            clearCommitTarget()
                        } else {
                            showSendFailure(result, retaining: text)
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(editorText.isEmpty)
            }
            .padding(.horizontal, 16)
        }
        .padding(.bottom, 16)
    }

    /// Send `text` into the active PTY and append a trailing newline so the
    /// line is submitted without the
    /// user needing to tap Enter. Applies to both the direct up-swipe
    /// commit and the review-editor Send button (per user spec: voice
    /// results — original or edited — auto-execute).
    @discardableResult
    private func commitToActiveTerminal(_ text: String) async -> SendResult {
        let result = await appState.sendTextToTarget(
            text,
            submit: true,
            targetKey: commitTargetKey,
            isPopupTarget: commitIsPopupTarget
        )
        if result.shouldClearComposedText {
            let h = UIImpactFeedbackGenerator(style: .heavy)
            h.impactOccurred()  // .commit haptic
        }
        return result
    }

    private func showSendFailure(_ result: SendResult, retaining text: String) {
        editorText = text
        sendErrorMessage = result.message
        phase = .reviewing
        editorFocused = true
    }

    private func beginSendingThenDismiss() {
        var t = Transaction(animation: nil)
        t.disablesAnimations = true
        withTransaction(t) { phase = .sending }
        clearCommitTarget()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(550))
            var t2 = Transaction(animation: nil)
            t2.disablesAnimations = true
            withTransaction(t2) { phase = .dismissed }
        }
    }

    private func cancelCardVoiceLongPressIfNeeded() {
        guard phase == .engagedVoice else { return }
        speech.stop()
        var t = Transaction(animation: nil)
        t.disablesAnimations = true
        withTransaction(t) {
            phase = .dismissed
            editorText = ""
            sendErrorMessage = nil
        }
        clearCommitTarget()
        currentZone = .middle
        anchor = nil
        armStartTime = nil
    }

    private func captureCommitTarget() {
        let snapshot = VoiceCommitTargetSnapshotPolicy.snapshot(
            currentKey: appState.currentSendTargetKey,
            isPopup: appState.currentSendTargetIsPopup
        )
        commitTargetKey = snapshot.key
        commitIsPopupTarget = snapshot.isPopupArgument
    }

    private func clearCommitTarget() {
        commitTargetKey = nil
        commitIsPopupTarget = nil
    }

    @ViewBuilder
    private var waveformBars: some View {
        HStack(spacing: 4) {
            ForEach(0..<10, id: \.self) { i in
                Capsule()
                    .fill(Color.accentColor.opacity(0.85))
                    .frame(width: 6, height: barHeight(index: i))
            }
        }
        .frame(height: 60)
        .animation(.linear(duration: 0.05), value: speech.audioLevel)
    }

    private func barHeight(index: Int) -> CGFloat {
        let level = CGFloat(speech.audioLevel)
        let base: CGFloat = 8
        let jitterTable: [CGFloat] = [0.6, 0.9, 0.7, 1.0, 0.85, 0.95, 0.75, 1.0, 0.7, 0.8]
        let jitter = jitterTable[index]
        return base + level * 50 * jitter
    }

    // MARK: Gesture state machine

    private func handleEdgeDrag(_ value: DragGesture.Value) {
        let dx = value.translation.width
        switch phase {
        case .dismissed, .armed:
            if anchor == nil {
                anchor = value.startLocation
                armStartTime = Date()
                captureCommitTarget()
                phase = .armed
            }

            // Type-path: > 60pt downward motion within the arm delay window,
            // before voice engages. Opens an empty editor.
            let dy = value.location.y - (anchor?.y ?? value.location.y)
            if phase == .armed,
               let startTime = armStartTime,
               Date().timeIntervalSince(startTime) < Self.voiceArmDelay,
                dy > 60 {
                editorText = ""
                sendErrorMessage = nil
                phase = .reviewing
                editorFocused = true
                let h = UIImpactFeedbackGenerator(style: .medium)
                h.impactOccurred()
                return
            }

            if phase == .armed,
               dx > Self.engageThreshold,
               let startTime = armStartTime,
               Date().timeIntervalSince(startTime) >= Self.voiceArmDelay {
                phase = .engagedVoice
                Task { @MainActor in
                    await speech.start(locale: appState.config.speechLocale)
                }
                let h = UIImpactFeedbackGenerator(style: .medium)
                h.impactOccurred()
            }

        case .engagedVoice:
            updateZone(from: value)

        case .reviewing, .sending:
            break  // edge-drag ignored while review editor / send animation is on screen
        }
    }

    private func handleEdgeEnd(_ value: DragGesture.Value) {
        defer {
            anchor = nil
            armStartTime = nil
        }
        switch phase {
        case .engagedVoice:
            speech.stop()
            var t = Transaction(animation: nil)
            t.disablesAnimations = true
            switch currentZone {
            case .send:
                let text = speech.transcript
                if !text.isEmpty {
                    Task { @MainActor in
                        let result = await commitToActiveTerminal(text)
                        if result.shouldClearComposedText {
                            beginSendingThenDismiss()
                        } else {
                            showSendFailure(result, retaining: text)
                        }
                    }
                    currentZone = .middle
                    return
                }
                beginSendingThenDismiss()
            case .edit:
                editorText = speech.transcript
                sendErrorMessage = nil
                phase = .reviewing
                editorFocused = true
                let h = UIImpactFeedbackGenerator(style: .light)
                h.impactOccurred()
            case .middle:
                if speech.transcript.isEmpty {
                    withTransaction(t) { phase = .dismissed }
                    clearCommitTarget()
                    let h = UIImpactFeedbackGenerator(style: .soft)
                    h.impactOccurred()
                } else {
                    editorText = speech.transcript
                    sendErrorMessage = nil
                    phase = .reviewing
                    editorFocused = true
                    let h = UIImpactFeedbackGenerator(style: .light)
                    h.impactOccurred()
                }
            case .cancel:
                withTransaction(t) {
                    phase = .dismissed
                    editorText = ""
                }
                clearCommitTarget()
                let h = UIImpactFeedbackGenerator(style: .soft)
                h.impactOccurred()
            }
            default:
                var td = Transaction(animation: nil)
                td.disablesAnimations = true
                withTransaction(td) { phase = .dismissed }
                clearCommitTarget()
        }
        currentZone = .middle
    }

    private func updateZone(from value: DragGesture.Value) {
        let new: Zone
        // Cancel requires a deliberate horizontally-dominant pull BACK
        // toward / past the left anchor. A pure downswipe from the left
        // edge would previously catch this rule (because location.x stays
        // near the edge anchor, which is itself near x=0) and be
        // misclassified as cancel — what the user actually wanted there
        // was edit. New rule: only treat as cancel when |dx leftward| is
        // both substantial and bigger than |dy|.
        let dx = (anchor.map { value.location.x - $0.x }) ?? 0
        let dy = (anchor.map { value.location.y - $0.y }) ?? 0
        let leftward = -dx
        let isHorizontallyDominant = abs(dx) > abs(dy) * 1.2
        if leftward > 40, isHorizontallyDominant {
            new = .cancel
        } else {
            // Delta-from-anchor send/edit instead of absolute-y bands.
            // Previously, send required reaching `screenH * 0.3` (~280pt
            // from the top on iPhone 14 PM), so from a bottom-edge start
            // the user had to drag ~600pt up — far too long. With
            // delta-based zones, send fires as soon as the finger lifts
            // 120pt from where it engaged.
            let commitThreshold: CGFloat = 120
            if dy < -commitThreshold {
                new = .send
            } else if dy > commitThreshold {
                new = .edit
            } else {
                new = .middle
            }
        }
        if new != currentZone {
            currentZone = new
            let h = UIImpactFeedbackGenerator(style: .light)
            h.impactOccurred()
        }
    }
}

/// Plays once when the sending state appears: paperplane slides upward
/// and to the right while fading. Decoupled into a modifier so the view
/// stays declarative.
private struct SendingPlaneAnimation: ViewModifier {
    @State private var lifted = false
    func body(content: Content) -> some View {
        content
            .offset(x: lifted ? 40 : 0, y: lifted ? -60 : 0)
            .opacity(lifted ? 0.0 : 1.0)
            .scaleEffect(lifted ? 0.8 : 1.0)
            .onAppear {
                withAnimation(.easeOut(duration: 0.55)) {
                    lifted = true
                }
            }
    }
}
