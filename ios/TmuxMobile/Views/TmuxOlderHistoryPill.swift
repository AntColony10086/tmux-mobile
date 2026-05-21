import SwiftUI
import UIKit

/// Top-of-terminal pill (§ 2) shown when the local scrollback buffer
/// is at its top in a tmux session. Tapping it batches-loads the next
/// 1000 lines via tmux capture-pane.
struct TmuxOlderHistoryPill: View {
    @Environment(AppState.self) private var appState

    @State private var isLoading: Bool = false
    @State private var visible: Bool = false

    private let batchSize: Int = 1000

    var body: some View {
        Button {
            Task { await loadOlder() }
        } label: {
            HStack(spacing: 6) {
                if isLoading {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 11, weight: .semibold))
                }
                Text(isLoading ? "Loading…" : "Load older history")
                    .font(.caption2)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.06), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.2), radius: 6, y: 2)
        }
        .accessibilityLabel("Load older terminal history")
        .disabled(isLoading || !shouldShow)
        .opacity(visible ? 1 : 0)
        .animation(.spring(response: 0.22, dampingFraction: 0.85), value: visible)
        .onChange(of: shouldShow) { _, newValue in
            visible = newValue
            if newValue {
                Haptics.tap()  // soft tick when pill appears
            }
        }
    }

    /// True only in a tmux session whose terminal view is scrolled to
    /// its local-buffer top.
    private var shouldShow: Bool {
        guard let session = appState.targetTerminal,
              session.tmuxSessionId != nil,
              let scrollView = session.terminalViewRef as? UIScrollView else { return false }
        return scrollView.contentOffset.y <= 0
    }

    private func loadOlder() async {
        guard !isLoading, let session = appState.targetTerminal else { return }
        isLoading = true
        await session.fetchOlderHistory(lines: batchSize)
        isLoading = false
        let n = UINotificationFeedbackGenerator()
        n.notificationOccurred(.success)
    }
}
