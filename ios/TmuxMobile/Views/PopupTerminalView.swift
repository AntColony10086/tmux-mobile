import SwiftUI

/// Temporary terminal sheet that floats over a tmux session. Shows a
/// direct-shell PTY rooted at the tmux pane's current path. No header /
/// no path chrome — the shell's own prompt echoes the cwd. Closes via:
///   - capsule ✕ (DrawerListView wires this)
///   - sheet drag-down (system)
///   - capsule name tap → collapseToList (cascades closePopup)
///   - app background
///
/// Spec § 5.4.
struct PopupTerminalView: View {
    @Environment(AppState.self) private var appState

    @StateObject private var keyboard = KeyboardObserver()

    var body: some View {
        VStack(spacing: 0) {
            if let terminal = appState.popupTerminal {
                TerminalHostView(session: terminal, isActive: true)
                    .background(Color.black)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Color.black
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            PopupInputBar()
        }
        .padding(.bottom, keyboard.height)
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .presentationDetents([.fraction(0.88)])
        .presentationDragIndicator(.visible)
        .presentationBackground(.regularMaterial)
        .interactiveDismissDisabled(false)
    }
}

/// Popup-scoped InputBar that writes to `popupTerminal` instead of the
/// main `activeTerminal`. Minimal: text field + send. Reusing the full
/// InputBar would conflict on `appState.inputText` with the underlying
/// tmux session.
private struct PopupInputBar: View {
    @Environment(AppState.self) private var appState
    @State private var localText: String = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            TextField("Type a command…", text: $localText, axis: .vertical)
                .lineLimit(1...4)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
                .focused($focused)
                .submitLabel(.send)
                .onSubmit(send)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)

            Button {
                send()
            } label: {
                Image(systemName: "paperplane.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(Color.accentColor, in: Circle())
            }
            .disabled(localText.isEmpty)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func send() {
        guard let t = appState.popupTerminal, !localText.isEmpty else { return }
        Haptics.commit()
        let payload = localText + "\r"
        t.write(ArraySlice(Array(payload.utf8)))
        localText = ""
    }
}
