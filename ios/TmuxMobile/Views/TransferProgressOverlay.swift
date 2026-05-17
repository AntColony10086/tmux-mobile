import SwiftUI

/// Stack of per-transfer rows. Shown by DrawerListView only when there
/// are transfers in flight. Auto-dismisses successful rows after 1.5s
/// (handled by TransferManager).
struct TransferProgressOverlay: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        VStack(spacing: 4) {
            ForEach(appState.transfers.tasks) { task in
                row(task)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color(.secondarySystemBackground))
    }

    @ViewBuilder
    private func row(_ task: TransferTask) -> some View {
        HStack(spacing: 8) {
            Image(systemName: task.direction == .up ? "arrow.up" : "arrow.down")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(task.displayName)
                .font(.footnote)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            statusOrPercent(task)
            ProgressView(value: task.fraction)
                .progressViewStyle(.linear)
                .frame(width: 80)
            Button {
                switch task.status {
                case .pending, .inProgress: appState.transfers.cancel(task.id)
                default: appState.transfers.dismiss(task.id)
                }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss transfer")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(rowBackground(task))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    @ViewBuilder
    private func statusOrPercent(_ task: TransferTask) -> some View {
        switch task.status {
        case .pending:
            Text("Queued").font(.caption2).foregroundStyle(.secondary)
        case .inProgress:
            Text("\(Int(task.fraction * 100))%")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
        case .done:
            Image(systemName: "checkmark").foregroundStyle(.green)
        case .failed(let msg):
            Text(msg).font(.caption2).foregroundStyle(.red).lineLimit(1).truncationMode(.middle)
        case .cancelled:
            Text("Cancelled").font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func rowBackground(_ task: TransferTask) -> Color {
        switch task.status {
        case .failed: return Color.red.opacity(0.08)
        case .done:   return Color.green.opacity(0.08)
        default:      return Color(.tertiarySystemBackground)
        }
    }
}
