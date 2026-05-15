import SwiftUI

/// State 2: scrollback history for one selected tmux session.
///
/// Features:
///   - Tap the "← name" header to return to State 1.
///   - Swipe right to also return.
///   - When new lines arrive and the user is NOT at the bottom, a floating
///     "↓ N new lines" pill appears; tap it to jump to the end.
///   - When the user IS at the bottom, the view auto-follows new content.
struct ConversationView: View {
    @Environment(AppState.self) private var appState
    let sessionId: Int

    @State private var isAtBottom: Bool = true
    @State private var newLinesCount: Int = 0
    /// Total line count from the *previous* render, used to detect deltas.
    @State private var lastSeenTotal: Int = 0
    @State private var swipeOffset: CGFloat = 0

    private var session: TmuxSession? {
        appState.sessions.first(where: { $0.id == sessionId })
    }

    private var history: CachedHistory {
        appState.history[sessionId] ?? .empty
    }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            Divider()
            ZStack(alignment: .bottomTrailing) {
                scrollContent
                if newLinesCount > 0 && !isAtBottom {
                    newLinesPill
                        .padding(.trailing, 16)
                        .padding(.bottom, 12)
                        .transition(.scale.combined(with: .opacity))
                }
            }
        }
        .offset(x: swipeOffset)
        .gesture(swipeGesture)
        .onAppear {
            lastSeenTotal = history.total
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button {
                appState.returnToList()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                    Text(session?.name ?? "session-\(sessionId)")
                        .font(.headline)
                }
                .foregroundStyle(.primary)
            }
            Spacer()
            if let s = session {
                Circle()
                    .fill(s.status == .outputting ? .green : .gray.opacity(0.4))
                    .frame(width: 8, height: 8)
                Text("\(s.windows)w")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var scrollContent: some View {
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
                    // Bottom anchor.
                    Color.clear
                        .frame(height: 1)
                        .id(scrollBottomID)
                        .background(
                            GeometryReader { proxyGeo in
                                Color.clear
                                    .onAppear { isAtBottom = true; newLinesCount = 0 }
                                    .onDisappear { isAtBottom = false }
                                    .preference(key: BottomVisibleKey.self, value: proxyGeo.frame(in: .global).maxY)
                            }
                        )
                }
                .padding(.bottom, 8)
            }
            .onChange(of: history.lines.count) { _, newCount in
                let delta = history.total - lastSeenTotal
                lastSeenTotal = history.total
                guard delta > 0 else { return }
                if isAtBottom {
                    // Auto-follow: scroll to bottom on the next runloop tick.
                    withAnimation(.easeOut(duration: 0.15)) {
                        proxy.scrollTo(scrollBottomID, anchor: .bottom)
                    }
                    newLinesCount = 0
                } else {
                    newLinesCount += delta
                }
                _ = newCount
            }
            .onAppear {
                // On entry, jump to bottom and reset counters.
                DispatchQueue.main.async {
                    proxy.scrollTo(scrollBottomID, anchor: .bottom)
                    isAtBottom = true
                    newLinesCount = 0
                }
            }
            .overlay(alignment: .bottomTrailing) {
                // The pill itself dispatches the scroll; wire it here so it captures `proxy`.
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
                    .allowsHitTesting(true)
                }
            }
        }
    }

    /// Hidden — the real pill is rendered via the overlay inside `scrollContent`
    /// so it can capture the ScrollViewProxy. Kept here as a fallback target.
    private var newLinesPill: some View {
        Color.clear.frame(width: 0, height: 0)
    }

    private var swipeGesture: some Gesture {
        DragGesture()
            .onChanged { value in
                if value.translation.width > 0 {
                    swipeOffset = min(value.translation.width, 100)
                }
            }
            .onEnded { value in
                if value.translation.width > 80 {
                    withAnimation(.easeOut(duration: 0.2)) {
                        swipeOffset = 0
                    }
                    appState.returnToList()
                } else {
                    withAnimation(.easeOut(duration: 0.2)) {
                        swipeOffset = 0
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

/// Preference key used to forward the bottom anchor's frame to the parent.
private struct BottomVisibleKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}
