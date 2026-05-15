import SwiftUI

/// WeChat-style persistent input bar at the bottom of the screen.
///
/// Components:
///   - Text field (placeholder differs depending on whether a session is selected).
///   - Mic button: long-press to record. While the finger is held down,
///     `SpeechRecognizer` streams a transcript. On release the transcript is
///     appended to the text field's current contents.
///   - Send button: dispatches `appState.sendInput(to:)` for the current
///     session. Disabled when no session is selected or input is empty.
struct InputBar: View {
    @Environment(AppState.self) private var appState
    @State private var speech = SpeechRecognizer()
    @FocusState private var inputFocused: Bool

    /// Currently selected session id (nil in State 1).
    let currentSessionId: Int?

    private var isSessionSelected: Bool { currentSessionId != nil }
    private var canSend: Bool { isSessionSelected && !appState.inputText.isEmpty }

    var body: some View {
        @Bindable var bindableAppState = appState
        VStack(spacing: 0) {
            if let err = appState.lastSendError {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.red)
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                    Spacer()
                    Button("Dismiss") {
                        appState.lastSendError = nil
                    }
                    .font(.caption)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .background(Color.red.opacity(0.08))
            }
            if speech.isRecording {
                HStack(spacing: 6) {
                    Image(systemName: "waveform")
                        .foregroundStyle(.red)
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
            Divider()
            HStack(spacing: 8) {
                TextField(
                    placeholder,
                    text: $bindableAppState.inputText,
                    axis: .vertical
                )
                .focused($inputFocused)
                .textFieldStyle(.plain)
                .submitLabel(.send)
                .lineLimit(1...4)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 18)
                        .fill(Color(.secondarySystemBackground))
                )
                .disabled(!isSessionSelected)
                .onSubmit {
                    sendIfPossible()
                }

                MicButton(
                    enabled: isSessionSelected,
                    isRecording: speech.isRecording,
                    onStart: {
                        Task {
                            await speech.start(locale: appState.config.speechLocale)
                        }
                    },
                    onEnd: {
                        let finalText = speech.transcript
                        speech.stop()
                        if !finalText.isEmpty {
                            // Append to existing input (so the user can dictate fragments).
                            if appState.inputText.isEmpty {
                                appState.inputText = finalText
                            } else if appState.inputText.hasSuffix(" ") {
                                appState.inputText += finalText
                            } else {
                                appState.inputText += " " + finalText
                            }
                        }
                    },
                    onCancel: {
                        speech.cancel()
                    }
                )

                SendButton(enabled: canSend) {
                    sendIfPossible()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(.systemBackground))
        }
    }

    private var placeholder: String {
        isSessionSelected ? "Type a command…" : "选一个会话来对话"
    }

    private func sendIfPossible() {
        guard let id = currentSessionId, !appState.inputText.isEmpty else { return }
        let sid = id
        Task {
            await appState.sendInput(to: sid)
        }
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
            .background(
                Circle().fill(isRecording ? Color.red.opacity(0.15) : Color.clear)
            )
            .contentShape(Rectangle())
            .gesture(
                LongPressGesture(minimumDuration: 0.05)
                    .sequenced(before: DragGesture(minimumDistance: 0))
                    .onChanged { state in
                        switch state {
                        case .first:
                            break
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
                .background(
                    Circle().fill(enabled ? Color.accentColor : Color.gray.opacity(0.35))
                )
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}
