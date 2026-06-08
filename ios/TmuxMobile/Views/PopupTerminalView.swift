import SwiftUI

/// Temporary in-drawer overlay that shows a direct-shell PTY rooted at
/// the parent tmux session's `pane_current_path`. Replaces the regular
/// `TerminalHostsZStack` when `appState.popupTerminal` is non-nil.
/// The drawer's bottom InputBar is reused — it writes to popup when
/// open (via `AppState.targetTerminal`).
///
/// Visual differentiation: slight inset + rounded top corners + faint
/// border so the user can tell at a glance this isn't their tmux session.
///
/// Spec § 5.4 (revised: reuse InputBar, in-drawer overlay).
struct PopupTerminalView: View {
    @Environment(AppState.self) private var appState
    let terminal: TerminalSession

    var body: some View {
        TerminalHostView(
            session: terminal,
            isActive: true,
            sendTargetKey: appState.currentSendTargetKey,
            isPopupSendTarget: appState.currentSendTargetIsPopup
        )
            .background(Color(white: 0.05))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 1)
            )
            .padding(.horizontal, 8)
            .padding(.top, 48)   // leaves room for capsule
            .padding(.bottom, 4)
    }
}
