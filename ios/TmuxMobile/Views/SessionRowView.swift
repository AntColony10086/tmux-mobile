import SwiftUI

/// One row in the drawer list. Two distinct hit areas:
///   - Left circular indicator (44×44) — tap toggles activation.
///   - Right content — tap enters (if activated) or shows the "please
///     activate first" hint (if not activated).
///
/// Spec § 5.1.
struct SessionRowView: View {
    let entry: DrawerEntry
    let isActivated: Bool
    let isActivating: Bool
    let isCurrentlyActive: Bool
    let namespace: Namespace.ID
    /// Hidden when the matched-geometry destination (the capsule title bar)
    /// is showing the same name; prevents double-render during morph.
    let titleHidden: Bool

    let onToggleActivation: () -> Void
    let onTapBody: () -> Void

    @State private var inactiveShakeOffset: CGFloat = 0
    @State private var showActivateHint: Bool = false

    var body: some View {
        HStack(spacing: 12) {
            activationDot
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .onTapGesture {
                    Haptics.commit()
                    onToggleActivation()
                }

            rowContent
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    if isActivated {
                        onTapBody()
                    } else {
                        triggerNotActivatedHint()
                    }
                }
        }
        .offset(x: inactiveShakeOffset)
        .padding(.vertical, 4)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isActivated ? Color(.tertiarySystemFill) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(isCurrentlyActive ? Color.accentColor.opacity(0.5) : .clear, lineWidth: 1)
        )
        .scaleEffect(isActivated ? 1.02 : 1.0)
        .animation(.spring(response: 0.32, dampingFraction: 0.7), value: isActivated)
        .animation(.spring(response: 0.28, dampingFraction: 0.85), value: isCurrentlyActive)
    }

    @ViewBuilder
    private var activationDot: some View {
        if isActivating {
            ProgressView()
                .controlSize(.small)
        } else if isActivated {
            Circle()
                .fill(Color.accentColor)
                .frame(width: 12, height: 12)
        } else {
            Circle()
                .strokeBorder(Color.secondary, lineWidth: 1.5)
                .frame(width: 12, height: 12)
        }
    }

    @ViewBuilder
    private var rowContent: some View {
        HStack(spacing: 10) {
            Image(systemName: entry.iconName)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 16)

            if !titleHidden {
                Text(entry.displayName)
                    .font(.title3.bold())
                    .lineLimit(1)
                    .matchedGeometryEffect(id: entry.id, in: namespace)
                    .foregroundStyle(isActivated ? .primary : .secondary)
            }

            entry.trailingBadges

            if showActivateHint {
                Text("先激活")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .transition(.opacity)
            }

            Spacer()

            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
    }

    private func triggerNotActivatedHint() {
        Haptics.soft()
        withAnimation(.easeInOut(duration: 0.08).repeatCount(4, autoreverses: true)) {
            inactiveShakeOffset = 6
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) {
            inactiveShakeOffset = 0
        }
        withAnimation(.easeOut(duration: 0.12)) {
            showActivateHint = true
        }
        Task {
            try? await Task.sleep(nanoseconds: 800_000_000)
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.18)) {
                    showActivateHint = false
                }
            }
        }
    }
}

/// Unified DrawerEntry: either a tmux session (server-derived) or a direct
/// shell row (app-owned). Both render through the same row component.
enum DrawerEntry: Identifiable, Hashable {
    case tmux(TmuxSession)
    case direct(DirectShell)

    var id: WarmKey {
        switch self {
        case .tmux(let s): return .tmux(s.id)
        case .direct(let d): return .direct(d.id)
        }
    }

    var displayName: String {
        switch self {
        case .tmux(let s): return s.name
        case .direct(let d): return d.name
        }
    }

    var iconName: String {
        switch self {
        case .tmux: return "square.grid.2x2"
        case .direct: return "chevron.right.square"
        }
    }

    @ViewBuilder
    var trailingBadges: some View {
        switch self {
        case .tmux(let s):
            if s.attached {
                Image(systemName: "person.fill")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Text("\(s.windows)w")
                .font(.caption2)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.secondary.opacity(0.15))
                .clipShape(Capsule())
        case .direct:
            EmptyView()
        }
    }
}
