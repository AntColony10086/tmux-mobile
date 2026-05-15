import SwiftUI

/// State 1: list of tmux sessions.
struct ListView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        VStack(spacing: 0) {
            header
            if appState.sessions.isEmpty {
                emptyState
            } else {
                List {
                    ForEach(appState.sessions) { session in
                        SessionRow(session: session)
                            .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                            .contentShape(Rectangle())
                            .onTapGesture {
                                appState.openConversation(session.id)
                            }
                    }
                }
                .listStyle(.plain)
            }
        }
    }

    private var header: some View {
        HStack {
            Text("Sessions")
                .font(.largeTitle.bold())
            Spacer()
            Button {
                appState.showSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.title2)
            }
            .accessibilityLabel("Settings")
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "terminal")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
            Text(emptyMessage)
                .font(.headline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            if !appState.config.isUsable {
                Button("Open Settings") {
                    appState.showSettings = true
                }
                .buttonStyle(.borderedProminent)
            }
            Spacer()
        }
    }

    private var emptyMessage: String {
        if !appState.config.isUsable {
            return "Configure your SSH connection in Settings to get started."
        }
        switch appState.connection {
        case .connected:
            return "No tmux sessions found on the server."
        case .connecting:
            return "Connecting to the server…"
        case .disconnected, .error:
            return "Offline — showing cached data when available."
        }
    }
}

private struct SessionRow: View {
    let session: TmuxSession

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 0) {
                Circle()
                    .fill(session.status == .outputting ? Color.green : Color.gray.opacity(0.4))
                    .frame(width: 10, height: 10)
                    .padding(.top, 8)
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(session.name)
                        .font(.title3.bold())
                        .lineLimit(1)
                    if session.attached {
                        Image(systemName: "person.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text("\(session.windows)w")
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.15))
                        .clipShape(Capsule())
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                ForEach(Array(session.preview.suffix(3).enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.system(size: 13, weight: .regular, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        }
    }
}
