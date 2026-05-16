import SwiftUI
import UIKit
import Combine

/// Lightweight publisher of the soft keyboard's top Y in screen coords,
/// or .infinity when the keyboard is hidden.
final class KeyboardObserver: ObservableObject {
    @Published var topY: CGFloat = .infinity

    private var cancellables = Set<AnyCancellable>()

    init() {
        let willShow = NotificationCenter.default
            .publisher(for: UIResponder.keyboardWillShowNotification)
            .map { note -> CGFloat in
                guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
                else { return .infinity }
                return frame.origin.y
            }
        let willHide = NotificationCenter.default
            .publisher(for: UIResponder.keyboardWillHideNotification)
            .map { _ in CGFloat.infinity }
        willShow.merge(with: willHide)
            .receive(on: RunLoop.main)
            .assign(to: \.topY, on: self)
            .store(in: &cancellables)
    }
}

/// Persistent input bar for the live terminal.
///
/// Phase 2 ships docked-at-bottom only. Phase 3 will add a floating mode
/// driven by a drag handle. The composition state lives on `AppState.inputText`
/// so it survives view rebuilds.
///
/// Send semantics: writes the text (with `\n` if `config.autoEnter`) into the
/// active PTY, then clears the field. Voice (hold-to-talk) APPENDS the
/// transcript to the field — never auto-sends.
struct InputBar: View {
    @Environment(AppState.self) private var appState
    @State private var speech = SpeechRecognizer()
    @FocusState private var fieldFocused: Bool

    private var canSend: Bool {
        appState.activeTerminal != nil && !appState.inputText.isEmpty
    }

    var body: some View {
        @Bindable var bindableAppState = appState
        VStack(spacing: 0) {
            if speech.isRecording {
                voiceStrip
            }
            Divider()
            HStack(spacing: 8) {
                handle
                TextField("Type a command…",
                          text: $bindableAppState.inputText,
                          axis: .vertical)
                    .focused($fieldFocused)
                    .textFieldStyle(.plain)
                    .submitLabel(.send)
                    .lineLimit(1...4)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 18)
                            .fill(Color(.secondarySystemBackground))
                    )
                    .disabled(appState.activeTerminal == nil)
                    .onSubmit { send() }

                MicButton(
                    enabled: appState.activeTerminal != nil,
                    isRecording: speech.isRecording,
                    onStart: { Task { await speech.start(locale: appState.config.speechLocale) } },
                    onEnd: {
                        let final = speech.transcript
                        speech.stop()
                        if !final.isEmpty {
                            if appState.inputText.isEmpty {
                                appState.inputText = final
                            } else if appState.inputText.hasSuffix(" ") {
                                appState.inputText += final
                            } else {
                                appState.inputText += " " + final
                            }
                        }
                    },
                    onCancel: { speech.cancel() }
                )

                SendButton(enabled: canSend, action: send)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(.systemBackground))
        }
    }

    private var voiceStrip: some View {
        HStack(spacing: 6) {
            Image(systemName: "waveform").foregroundStyle(.red)
            Text(speech.transcript.isEmpty ? "Listening…" : speech.transcript)
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.head)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(Color.red.opacity(0.08))
    }

    private var handle: some View {
        Image(systemName: "line.3.horizontal")
            .font(.system(size: 18, weight: .medium))
            .foregroundStyle(.tertiary)
            .frame(width: 32, height: 32)
            .contentShape(Rectangle())
            .accessibilityLabel("Input bar handle")
            .gesture(
                // Long-press (0.3s) then drag → floating mode at finger position.
                LongPressGesture(minimumDuration: 0.3)
                    .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .global))
                    .onChanged { value in
                        if case .second(true, let drag?) = value {
                            appState.config.inputBarMode = .floating(origin: drag.location)
                        }
                    }
            )
            .simultaneousGesture(
                // Double-tap → re-dock.
                TapGesture(count: 2).onEnded {
                    if case .floating = appState.config.inputBarMode {
                        appState.config.inputBarMode = .docked
                    }
                }
            )
    }

    private func send() {
        appState.sendInputToActiveTerminal()
    }
}

private struct MicButton: View {
    let enabled: Bool
    let isRecording: Bool
    let onStart: () -> Void
    let onEnd: () -> Void
    let onCancel: () -> Void

    @State private var isPressed = false

    var body: some View {
        Image(systemName: isRecording ? "mic.fill" : "mic")
            .font(.system(size: 22))
            .foregroundStyle(buttonForeground)
            .frame(width: 44, height: 44)
            .background(Circle().fill(isRecording ? Color.red.opacity(0.15) : Color.clear))
            .contentShape(Rectangle())
            .gesture(
                LongPressGesture(minimumDuration: 0.05)
                    .sequenced(before: DragGesture(minimumDistance: 0))
                    .onChanged { state in
                        switch state {
                        case .second(true, _):
                            if !isPressed && enabled {
                                isPressed = true
                                onStart()
                            }
                        default:
                            break
                        }
                    }
                    .onEnded { _ in
                        if isPressed {
                            onEnd()
                            isPressed = false
                        }
                    }
            )
            .opacity(enabled ? 1 : 0.35)
            .allowsHitTesting(enabled)
            .accessibilityLabel(isRecording ? "Recording — release to insert transcript" : "Hold to dictate")
            .accessibilityAddTraits(.isButton)
    }

    private var buttonForeground: Color {
        if !enabled { return .gray }
        return isRecording ? .red : .primary
    }
}

private struct SendButton: View {
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "paperplane.fill")
                .font(.system(size: 20))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background(Circle().fill(enabled ? Color.accentColor : Color.gray.opacity(0.35)))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel("Send")
    }
}
