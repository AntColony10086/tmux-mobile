import SwiftUI
import UIKit

/// One card in the home grid (§ 8). Every session renders a
/// thumbnail — same visual, different data sources picked for
/// freshness:
/// - tmux warm: the session's rolling `previewText` tail
///   (real-time, updated as PTY bytes arrive)
/// - tmux cold: `appState.lastPreview[id]` (TmuxPreviewPoller polls
///   every 2.5s)
/// - direct shell warm: `previewText` (real-time)
/// - direct shell cold: "Tap to start" placeholder
/// - browser: folder icon + starting path
/// Floating name chip top-left, ⋯ menu top-right.
struct SessionCard: View {
    @Environment(AppState.self) private var appState

    let entry: DrawerEntry
    let namespace: Namespace.ID

    var body: some View {
        ZStack(alignment: .topLeading) {
            thumbnailContent
                .aspectRatio(2.0/3.0, contentMode: .fit)
                .background(Color.black)
                .matchedGeometryEffect(id: entry.id,
                                       in: namespace,
                                       properties: .frame,
                                       isSource: appState.activeKey != entry.id)

            // Floating name chip top-left
            HStack(spacing: 4) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 6, height: 6)
                Text(entry.displayName)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(.ultraThinMaterial, in: Capsule())
            .shadow(color: .black.opacity(0.3), radius: 4)
            .padding(6)
        }
        .overlay(alignment: .topTrailing) {
            Menu {
                Button("Rename") { appState.pendingRename = entry }
                if appState.warmTerminals[entry.id] != nil {
                    Button("Deactivate") { appState.deactivate(entry.id) }
                }
                Button("Delete", role: .destructive) {
                    appState.pendingKill = entry
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .padding(6)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            Haptics.tap()
            appState.tapCard(entry.id)
        }
        .draggable(entry.id.encodedString) {
            Text(entry.displayName)
                .font(.caption.monospaced())
                .padding(8)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 6))
        }
        .dropDestination(for: String.self) { items, _ in
            guard let dragged = items.first else { return false }
            appState.moveCard(from: dragged, to: entry.id.encodedString)
            return true
        }
    }

    @ViewBuilder
    private var thumbnailContent: some View {
        switch entry {
        case .tmux(let session):
            // Warm: real-time from the session's onBytes-driven
            // previewText. Cold: 2.5s polled snapshot from
            // TmuxPreviewPoller. Either way, same render path.
            if let warm = appState.warmTerminals[entry.id], !warm.previewText.isEmpty {
                TerminalThumbnailView(text: warm.previewText)
            } else if let snapshot = appState.lastPreview[session.id], !snapshot.isEmpty {
                TerminalThumbnailView(text: snapshot)
            } else {
                Text("…")
                    .font(.system(size: 8))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        case .direct:
            // Warm direct shell: rolling preview from the live PTY's
            // TerminalSession (real-time). Cold (no warm session yet):
            // "Tap to start" — no remote content exists.
            if let session = appState.warmTerminals[entry.id], !session.previewText.isEmpty {
                TerminalThumbnailView(text: session.previewText)
            } else {
                VStack(spacing: 4) {
                    Image(systemName: "terminal")
                        .font(.system(size: 18))
                        .foregroundStyle(.secondary)
                    Text("Tap to start")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        case .browser(let session):
            VStack(spacing: 6) {
                Image(systemName: "folder.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.tint)
                Text(session.startingPath)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var statusColor: Color {
        if case .browser = entry {
            return .blue  // browser sessions are always "active" (folder-blue dot)
        }
        if appState.warmTerminals[entry.id] != nil {
            return .yellow  // warm/active terminal
        }
        return .gray  // cold
    }
}
