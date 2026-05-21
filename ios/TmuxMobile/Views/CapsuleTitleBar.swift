import SwiftUI

/// Floating capsule title bar shown when a session is active. Replaces
/// the old 44pt horizontal title strip. Sits at the top of the safe area
/// with .ultraThinMaterial; tap name = collapse to list. For tmux
/// sessions, the right side has a toggle icon (terminal.fill ↔ xmark)
/// that opens or closes the popup.
///
/// Spec § 5.3.
struct CapsuleTitleBar: View {
    let displayName: String
    /// True iff the currently-displayed key is a tmux session (the popup
    /// icon shows). False for direct shells (icon hidden).
    let isTmuxSession: Bool
    /// True iff a popup is currently open (toggles icon to xmark).
    let isPopupOpen: Bool
    let namespaceId: WarmKey?
    let namespace: Namespace.ID
    let canSwap: Bool
    let onTapSwap: () -> Void
    let onTapName: () -> Void
    let onLongPressName: () -> Void
    let onTapToggle: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if canSwap {
                Button {
                    Haptics.commit()
                    onTapSwap()
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                        .contentTransition(.symbolEffect(.replace))
                }
                .accessibilityLabel("Switch to previous session")
                .transition(.scale.combined(with: .opacity))
            }

            Text(displayName)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 160)
                .contentShape(Rectangle())
                .onTapGesture {
                    Haptics.commit()
                    onTapName()
                }
                .onLongPressGesture(minimumDuration: 0.5) {
                    Haptics.commit()
                    onLongPressName()
                }
                .matchedGeometryEffectIfPossible(id: namespaceId, in: namespace)

            if isTmuxSession {
                Button {
                    Haptics.commit()
                    onTapToggle()
                } label: {
                    Image(systemName: isPopupOpen ? "xmark" : "terminal.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                        .contentTransition(.symbolEffect(.replace))
                }
                .accessibilityLabel(isPopupOpen ? "Close popup terminal" : "Open popup terminal")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(minHeight: 32)
        .background(
            Capsule(style: .continuous)
                .fill(.ultraThinMaterial)
        )
        .overlay(
            Capsule(style: .continuous)
                .stroke(Color.white.opacity(0.06), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
        .animation(.easeInOut(duration: 0.18), value: isPopupOpen)
        .animation(.easeInOut(duration: 0.18), value: canSwap)
    }
}

private extension View {
    /// matchedGeometryEffect is unconditional in the SwiftUI API; this
    /// helper makes it a no-op when the id is nil.
    @ViewBuilder
    func matchedGeometryEffectIfPossible(id: WarmKey?, in ns: Namespace.ID) -> some View {
        if let id {
            self.matchedGeometryEffect(id: id, in: ns)
        } else {
            self
        }
    }
}
