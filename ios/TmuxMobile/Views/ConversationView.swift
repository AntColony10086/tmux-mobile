import SwiftUI

/// Embedded scrollback view for the currently expanded session.
///
/// Used by ListView as the body that appears under the pinned session row
/// after the user taps to expand. No header / no back arrow — the row above
/// it serves as the title and the tap-to-collapse affordance.
struct ConversationView: View {
    @Environment(AppState.self) private var appState
    let sessionId: Int

    @State private var isAtBottom: Bool = true
    @State private var newLinesCount: Int = 0
    /// Total line count from the *previous* render, used to detect deltas.
    @State private var lastSeenTotal: Int = 0

    private var history: CachedHistory {
        appState.history[sessionId] ?? .empty
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(history.lines.enumerated()), id: \.offset) { idx, line in
                        Text(line.isEmpty ? " " : line)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 1)
                            .id(idx)
                    }
                    Color.clear
                        .frame(height: 1)
                        .id(scrollBottomID)
                        .background(
                            GeometryReader { _ in
                                Color.clear
                                    .onAppear { isAtBottom = true; newLinesCount = 0 }
                                    .onDisappear { isAtBottom = false }
                            }
                        )
                }
                .padding(.bottom, 8)
            }
            .onChange(of: history.lines.count) { _, _ in
                let delta = history.total - lastSeenTotal
                lastSeenTotal = history.total
                guard delta > 0 else { return }
                if isAtBottom && appState.config.autoScrollToBottom {
                    withAnimation(.easeOut(duration: 0.15)) {
                        proxy.scrollTo(scrollBottomID, anchor: .bottom)
                    }
                    newLinesCount = 0
                } else {
                    newLinesCount += delta
                }
            }
            .onAppear {
                lastSeenTotal = history.total
                DispatchQueue.main.async {
                    proxy.scrollTo(scrollBottomID, anchor: .bottom)
                    isAtBottom = true
                    newLinesCount = 0
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if newLinesCount > 0 && !isAtBottom {
                    PillButton(text: "↓ \(newLinesCount) new line\(newLinesCount == 1 ? "" : "s")") {
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo(scrollBottomID, anchor: .bottom)
                        }
                        newLinesCount = 0
                        isAtBottom = true
                    }
                    .padding(.trailing, 16)
                    .padding(.bottom, 12)
                    .transition(.scale.combined(with: .opacity))
                }
            }
        }
    }

    private let scrollBottomID = "scroll-bottom-anchor"
}

private struct PillButton: View {
    let text: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(text)
                .font(.caption.bold())
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(
                    Capsule().fill(Color.accentColor)
                )
                .shadow(radius: 4, y: 2)
        }
        .buttonStyle(.plain)
    }
}
