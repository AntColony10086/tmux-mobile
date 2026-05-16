import SwiftUI
import UIKit
import Combine

/// Publishes the soft keyboard's height (0 when hidden). Used by the
/// terminal screen to manually position the input bar above the keyboard
/// instead of relying on SwiftUI's default keyboard avoidance, which has
/// trouble when the inputAccessoryView changes between first responders.
final class KeyboardObserver: ObservableObject {
    @Published var height: CGFloat = 0
    private var cancellables = Set<AnyCancellable>()

    init() {
        let willShow = NotificationCenter.default
            .publisher(for: UIResponder.keyboardWillShowNotification)
            .compactMap { note -> CGFloat? in
                guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
                else { return nil }
                return frame.height
            }
        let willChange = NotificationCenter.default
            .publisher(for: UIResponder.keyboardWillChangeFrameNotification)
            .compactMap { note -> CGFloat? in
                guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
                else { return nil }
                // Hidden keyboard reports its frame at or below the screen
                // bottom; treat that as 0.
                let screenHeight = UIScreen.main.bounds.height
                if frame.origin.y >= screenHeight - 1 { return 0 }
                return frame.height
            }
        let willHide = NotificationCenter.default
            .publisher(for: UIResponder.keyboardWillHideNotification)
            .map { _ in CGFloat(0) }

        willShow.merge(with: willChange, willHide)
            .receive(on: RunLoop.main)
            .removeDuplicates()
            .assign(to: \.height, on: self)
            .store(in: &cancellables)
    }
}

/// Persistent docked input bar for the live terminal.
///
/// Two rows:
///   - Special keys (Esc / Tab / arrows / ⌃C / ⌃D / ⌃Z) — always send raw
///     bytes to the active PTY, regardless of which field is focused. Lets
///     the user send tmux control sequences whether they're typing into
///     this text field or directly into the terminal.
///   - Text field + mic + send.
///
/// Composition state lives on `AppState.inputText` so it survives view rebuilds.
///
/// Send semantics: writes the text (with `\r` if `config.autoEnter`) into the
/// active PTY, then clears the field. Voice (hold-to-talk) APPENDS the
/// transcript to the field — never auto-sends.
struct InputBar: View {
    @Environment(AppState.self) private var appState
    @State private var speech = SpeechRecognizer()
    @FocusState private var fieldFocused: Bool
    /// Set true when the user explicitly opens the keyboard via the
    /// dedicated button so the next focus-change isn't suppressed. Cleared
    /// once consumed.
    @State private var userOpenedKeyboard: Bool = false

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
            specialKeysRow
            Divider()
            HStack(spacing: 8) {
                keyboardToggleButton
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
                    .onChange(of: fieldFocused) { _, newValue in
                        if newValue {
                            // Just gained focus. If config says taps don't
                            // pop the keyboard and the user didn't click the
                            // dedicated keyboard button, suppress.
                            if !userOpenedKeyboard && !appState.config.tapToShowKeyboard {
                                fieldFocused = false
                            }
                            userOpenedKeyboard = false
                        } else {
                            userOpenedKeyboard = false
                        }
                    }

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

    private var keyboardToggleButton: some View {
        Button {
            if fieldFocused {
                fieldFocused = false
            } else {
                userOpenedKeyboard = true
                fieldFocused = true
            }
        } label: {
            Image(systemName: fieldFocused ? "keyboard.chevron.compact.down" : "keyboard")
                .font(.system(size: 20))
                .foregroundStyle(fieldFocused ? Color.accentColor : Color.secondary)
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(appState.activeTerminal == nil)
        .accessibilityLabel(fieldFocused ? "Hide keyboard" : "Show keyboard")
    }

    private var specialKeysRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(appState.config.inputBarKeys) { key in
                    specialKey(key)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .background(Color(.systemBackground))
    }

    private func specialKey(_ key: CustomKey) -> some View {
        let armed = key.isCtrlModifier && appState.ctrlArmed
        return Button {
            if key.isCtrlModifier {
                appState.toggleCtrl()
            } else {
                sendBytes(key.bytes)
            }
        } label: {
            Text(key.label)
                .font(.system(size: 14, weight: .medium, design: .monospaced))
                .foregroundStyle(armed ? Color.white : Color.primary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(armed ? Color.accentColor : Color(.tertiarySystemFill))
                .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .disabled(appState.activeTerminal == nil)
        .accessibilityLabel(key.isCtrlModifier
            ? (armed ? "Ctrl armed — type a letter to send Ctrl+letter, tap again to disarm" : "Arm Ctrl modifier")
            : "Send \(key.label)")
    }

    private func sendBytes(_ bytes: [UInt8]) {
        guard let t = appState.activeTerminal, t.isReady else { return }
        t.write(ArraySlice(bytes))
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
