import SwiftUI
import UIKit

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
    }

    enum Zone {
        case middle, send, edit, cancel
    }

    @State private var phase: Phase = .dismissed
    @State private var anchor: CGPoint? = nil
    @State private var armStartTime: Date? = nil
    @State private var currentZone: Zone = .middle
    @State private var editorText: String = ""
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
                // Translucent backdrop — terminal stays visible
                Color.clear
                    .ignoresSafeArea()
                    .background(.ultraThinMaterial)
                    .transition(.opacity)

                Group {
                    if phase == .reviewing {
                        reviewStateView
                    } else {
                        speakingStateView
                    }
                }
                .padding(.horizontal, 32)
            }
        }
        .animation(.spring(response: 0.20, dampingFraction: 0.82),
                   value: phase != .dismissed)
        .animation(.spring(response: 0.18, dampingFraction: 0.78),
                   value: currentZone)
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

    @ViewBuilder
    private var reviewStateView: some View {
        VStack(spacing: 12) {
            TextEditor(text: $editorText)
                .scrollContentBackground(.hidden)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
                .frame(minHeight: 100, maxHeight: 240)
                .padding()
                .focused($editorFocused)

            HStack {
                Button("Cancel") {
                    phase = .dismissed
                    editorText = ""
                    let h = UIImpactFeedbackGenerator(style: .soft)
                    h.impactOccurred()
                }
                .buttonStyle(.bordered)

                Spacer()

                Button("Send") {
                    commitToActiveTerminal(editorText)
                    phase = .dismissed
                    editorText = ""
                }
                .buttonStyle(.borderedProminent)
                .disabled(editorText.isEmpty)
            }
            .padding(.horizontal, 16)
        }
        .padding(.bottom, 16)
    }

    /// Type each character of `text` into the active PTY at ~60 chars/sec.
    /// No automatic trailing newline (per spec § 9 routing).
    private func commitToActiveTerminal(_ text: String) {
        guard let session = appState.targetTerminal else { return }
        Task { @MainActor in
            for char in text {
                let bytes = Array(String(char).utf8)
                session.write(ArraySlice(bytes))
                try? await Task.sleep(for: .milliseconds(17))  // ~60 chars/sec
            }
        }
        let h = UIImpactFeedbackGenerator(style: .heavy)
        h.impactOccurred()  // .commit haptic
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

        case .reviewing:
            break  // edge-drag ignored while review editor is open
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
            switch currentZone {
            case .send:
                // Direct commit — no review. Transcript types to PTY immediately.
                let text = speech.transcript
                if !text.isEmpty {
                    commitToActiveTerminal(text)
                }
                phase = .dismissed
            case .edit, .middle:
                // Open review with transcript pre-filled.
                editorText = speech.transcript
                phase = .reviewing
                editorFocused = true
                let h = UIImpactFeedbackGenerator(style: .light)
                h.impactOccurred()
            case .cancel:
                // Discard the transcript entirely.
                phase = .dismissed
                editorText = ""
                let h = UIImpactFeedbackGenerator(style: .soft)
                h.impactOccurred()
            }
        default:
            phase = .dismissed
        }
        currentZone = .middle
    }

    private func updateZone(from value: DragGesture.Value) {
        let new: Zone
        // Cancel zone: swiped back leftward past the original anchor.
        if let anchor, value.location.x < anchor.x - 20 {
            new = .cancel
        } else {
            let screenH = UIScreen.main.bounds.height
            let topBand = screenH * 0.3
            let bottomBand = screenH * 0.7
            if value.location.y < topBand {
                new = .send
            } else if value.location.y > bottomBand {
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
