import SwiftUI

enum TerminalTextInputPresentationStyle: Equatable {
    case overlay
    case sheet
}

enum TerminalTextInputPresentationPolicy {
    static let preferredStyle: TerminalTextInputPresentationStyle = .overlay
}

enum TerminalTextInputOverlayLayout {
    static let defaultComposerHeight: CGFloat = 160
    static let defaultBottomMargin: CGFloat = 10
    static let defaultTopMargin: CGFloat = 12

    static func lift(
        keyboardHeight: CGFloat,
        viewportHeight: CGFloat,
        composerHeight: CGFloat = defaultComposerHeight,
        bottomMargin: CGFloat = defaultBottomMargin,
        topMargin: CGFloat = defaultTopMargin,
        isPresented: Bool
    ) -> CGFloat {
        guard isPresented else { return 0 }
        let requestedLift = max(0, keyboardHeight)
        let visibleLift = max(0, viewportHeight - composerHeight - bottomMargin - topMargin)
        return min(requestedLift, visibleLift)
    }
}

/// Inline text composer for sending typed text to the active terminal.
/// It stays in the terminal page overlay so the PTY viewport is unchanged.
struct TerminalTextComposer: View {
    @Environment(AppState.self) private var appState
    @Binding var isPresented: Bool

    @State private var text: String = ""
    @State private var sendNewline: Bool = true
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 10) {
            TextEditor(text: $text)
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(Color.primary)
                .focused($focused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .scrollContentBackground(.hidden)
                .frame(height: 80)
                .padding(8)
                .background(Color(.secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 8))

            HStack(spacing: 10) {
                Toggle(isOn: $sendNewline) {
                    Image(systemName: "return")
                }
                .toggleStyle(.button)
                .tint(sendNewline ? .accentColor : .secondary)
                .accessibilityLabel("Send newline")

                Spacer(minLength: 0)

                Button(role: .cancel) {
                    close()
                } label: {
                    Image(systemName: "xmark")
                        .frame(width: 36, height: 32)
                }
                .buttonStyle(.bordered)

                Button {
                    send()
                } label: {
                    Image(systemName: "paperplane.fill")
                        .frame(width: 44, height: 32)
                }
                .buttonStyle(.borderedProminent)
                .disabled(text.isEmpty)
            }
        }
        .padding(10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
        .onAppear {
            DispatchQueue.main.async {
                focused = true
            }
        }
        .onSubmit {
            if !text.isEmpty { send() }
        }
    }

    private func send() {
        guard !text.isEmpty else { return }
        let payload = text
        Task { @MainActor in
            await appState.sendTextToTarget(payload, submit: sendNewline)
            text = ""
            close()
        }
    }

    private func close() {
        focused = false
        isPresented = false
    }
}
