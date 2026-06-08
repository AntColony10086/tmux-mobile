import SwiftUI
import UIKit
import Combine

/// Publishes the soft keyboard's height (0 when hidden). Used by the
/// terminal screen to manually position the input bar above the keyboard
/// instead of relying on SwiftUI's default keyboard avoidance.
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
                let screenHeight = UIApplication.shared
                    .connectedScenes
                    .compactMap { ($0 as? UIWindowScene)?.windows.first(where: { $0.isKeyWindow }) }
                    .first?
                    .bounds
                    .height ?? UIScreen.main.bounds.height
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
/// Single-row layout (spec § 4):
///   [⌨ keyboard toggle] [horizontal scroll of special keys: Esc Tab
///    Enter ⌫ Ctrl ← ↓ ↑ → ⌃A ⌃C ⌃D ⌃Z ...]
/// Typing goes directly to the PTY via SwiftTerm; no buffered text field.
struct InputBar: View {
    @Environment(AppState.self) private var appState
    @StateObject private var keyboardObserver = KeyboardObserver()
    private var keyboardVisible: Bool { keyboardObserver.height > 0 }

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 8) {
                keyboardToggleButton
                specialKeysScroll
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(Color(.systemBackground))
            if let notice = appState.visibleSendFailureNotice {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11, weight: .semibold))
                    Text(notice.message)
                        .font(.caption2)
                        .lineLimit(1)
                    Spacer()
                }
                .foregroundStyle(.red)
                .padding(.horizontal, 12)
                .padding(.bottom, 4)
            }
        }
        .background(
            Color(.systemBackground).ignoresSafeArea(edges: .bottom)
        )
    }

    private var specialKeysScroll: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(appState.config.inputBarKeys) { key in
                    specialKey(key)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private var keyboardToggleButton: some View {
        Button {
            Haptics.tap()
            if keyboardVisible {
                appState.targetTerminal?.requestUnfocus()
            } else {
                appState.targetTerminal?.requestFocus()
            }
        } label: {
            Image(systemName: keyboardVisible ? "keyboard.chevron.compact.down" : "keyboard")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 40, height: 40)
                .background(Color(.tertiarySystemFill), in: Circle())
        }
        .accessibilityLabel(keyboardVisible ? "Hide keyboard" : "Show keyboard")
        .disabled(appState.targetTerminal == nil)
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.4)
                .onEnded { _ in
                    Haptics.tap()
                    appState.textEditorRequest = appState.activeKey
                }
        )
    }


    private func specialKey(_ key: CustomKey) -> some View {
        let armed = key.isCtrlModifier && appState.ctrlArmed
        return Button {
            Haptics.tap()
            if key.isCtrlModifier {
                appState.toggleCtrl()
            } else {
                sendBytes(key.bytes)
            }
        } label: {
            Text(key.label)
                .font(.system(size: 15, weight: .medium, design: .monospaced))
                .foregroundStyle(armed ? Color.white : Color.primary)
                .frame(minWidth: 44)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(armed ? Color.accentColor : Color(.tertiarySystemFill))
                .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .disabled(appState.targetTerminal == nil)
        .accessibilityLabel(key.isCtrlModifier
            ? (armed ? "Ctrl armed — type a letter to send Ctrl+letter, tap again to disarm" : "Arm Ctrl modifier")
            : "Send \(key.label)")
    }

    private func sendBytes(_ bytes: [UInt8]) {
        let targetKey = appState.currentSendTargetKey
        let isPopupTarget = appState.currentSendTargetIsPopup
        Task { @MainActor in
            // The return value is intentionally not consumed here:
            // `sendBytesToTarget` records success/failure into
            // the per-target send-failure store, and this bar renders the
            // current target's visible notice below the key row. Special keys
            // have no composed text to retain locally.
            await appState.sendBytesToTarget(
                bytes,
                targetKey: targetKey,
                isPopupTarget: isPopupTarget
            )
        }
    }

}
