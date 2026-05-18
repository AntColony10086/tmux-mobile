import SwiftUI

/// Floating rectangular "+ 新建" button at the bottom of the drawer.
/// Replaces the old top-right "+" in `DrawerListView.listHeader`.
///
/// Spec § 5.2.
struct BottomCreateButton: View {
    let enabled: Bool
    let onTap: () -> Void

    @State private var isPressed = false

    var body: some View {
        Button {
            Haptics.tap()
            withAnimation(.spring(response: 0.18, dampingFraction: 0.6)) {
                isPressed = true
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                withAnimation(.spring(response: 0.22, dampingFraction: 0.7)) {
                    isPressed = false
                }
            }
            onTap()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "plus.circle.fill")
                    .font(.system(size: 18, weight: .semibold))
                Text("新建")
                    .font(.body.weight(.semibold))
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Color.accentColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(Color.accentColor.opacity(0.2), lineWidth: 0.5)
            )
            .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
            .scaleEffect(isPressed ? 0.96 : 1.0)
            .padding(.horizontal, max(20, UIScreen.main.bounds.width * 0.08))
            .padding(.bottom, 12)
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.55)
    }
}
