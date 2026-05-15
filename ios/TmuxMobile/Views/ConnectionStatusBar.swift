import SwiftUI

/// Thin banner shown at the top of the app whenever we're not in the `.connected` state.
struct ConnectionStatusBar: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        Group {
            switch appState.connection {
            case .connected:
                EmptyView()
            case .connecting:
                banner(text: "Connecting…", color: .orange.opacity(0.85), showSpinner: true)
            case .disconnected:
                banner(text: "Disconnected", color: .gray.opacity(0.85))
            case .error(let msg):
                banner(text: "Offline — \(msg)", color: .red.opacity(0.85))
            }
        }
    }

    private func banner(text: String, color: Color, showSpinner: Bool = false) -> some View {
        HStack(spacing: 8) {
            if showSpinner {
                ProgressView()
                    .controlSize(.mini)
                    .tint(.white)
            } else {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
            }
            Text(text)
                .font(.caption)
                .lineLimit(1)
            Spacer()
            Button("Settings") {
                appState.showSettings = true
            }
            .font(.caption.bold())
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .background(color)
    }
}
