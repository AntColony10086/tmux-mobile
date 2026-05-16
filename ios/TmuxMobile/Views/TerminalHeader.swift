import SwiftUI

/// Slim 44pt header pinned above the live terminal.
///
/// Layout: `← back | name + attached + windows | Done`.
/// The centre text is non-interactive — the only collapse affordances are
/// the `←` button (left) and the `Done` button (right). This removes the
/// previous "tap anywhere on the row to collapse" hazard.
struct TerminalHeader: View {
    let session: TmuxSession
    let onBack: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onBack) {
                Image(systemName: "chevron.left")
                    .font(.title3.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Back to session list")

            HStack(spacing: 6) {
                Text(session.name)
                    .font(.headline)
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
            }

            Spacer()

            Button("Done", action: onBack)
                .font(.body)
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel("Close session")
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .background(Color(.systemBackground))
    }
}
