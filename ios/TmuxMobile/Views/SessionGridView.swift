import SwiftUI
import UIKit

/// Home grid (§ 8) shown when no session is active. Replaces the
/// vertical-list `DrawerListView` layout. Zero gutters between cards;
/// a 0.5pt hairline divider drawn around each cell. Column count
/// is `appState.config.gridColumns` (2..6); when unset (0) defaults
/// to 2 on iPhone / 4 on iPad. Pinch in/out adjusts and persists.
struct SessionGridView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.horizontalSizeClass) private var sizeClass
    let namespace: Namespace.ID

    @State private var pinchStartColumns: Int? = nil

    private var columns: Int {
        let v = appState.config.gridColumns
        if v >= 2 && v <= 6 { return v }
        // Auto default = 2 on both iPhone and iPad (user can pinch
        // or open Settings to bump up).
        return 2
    }

    private var entries: [DrawerEntry] {
        let raw = appState.sessions.map(DrawerEntry.tmux) +
                  appState.directShells.map(DrawerEntry.direct) +
                  appState.browserSessions.map(DrawerEntry.browser)
        let order = appState.config.cardOrder
        if order.isEmpty { return raw }
        let orderMap = Dictionary(uniqueKeysWithValues:
            order.enumerated().map { ($0.element, $0.offset) }
        )
        return raw.sorted { (a, b) in
            let ai = orderMap[a.id.encodedString] ?? Int.max
            let bi = orderMap[b.id.encodedString] ?? Int.max
            return ai < bi
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header with settings button — re-added here because the
            // old list-style listHeader was removed in P3.
            HStack {
                Spacer()
                Button {
                    Haptics.tap()
                    appState.showSettings = true
                } label: {
                    Image(systemName: "gearshape")
                        .font(.title2)
                        .foregroundStyle(.primary)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Settings")
            }
            .padding(.horizontal, 12)

            ScrollView {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: columns),
                    spacing: 0
                ) {
                    ForEach(entries) { entry in
                        SessionCard(entry: entry, namespace: namespace)
                            .overlay(hairlineDivider)
                    }
                    newTile
                        .overlay(hairlineDivider)
                }
            }
            .gesture(pinchToResize)
        }
        .background(Color(.systemBackground))
    }

    private var hairlineDivider: some View {
        Rectangle()
            .stroke(Color.secondary.opacity(0.35), lineWidth: 0.5)
            .allowsHitTesting(false)
    }

    private var newTile: some View {
        Button {
            Haptics.tap()
            appState.showCreateTypeDialog = true
        } label: {
            VStack(spacing: 6) {
                Image(systemName: "plus.circle.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.tint)
                Text("New").font(.caption)
            }
            .frame(maxWidth: .infinity)
            .aspectRatio(2.0/3.0, contentMode: .fit)
            .background(Color(.secondarySystemBackground))
        }
        .buttonStyle(.plain)
    }

    // MARK: Pinch-to-resize the column count

    private var pinchToResize: some Gesture {
        MagnificationGesture()
            .onChanged { scale in
                if pinchStartColumns == nil {
                    // Seed from the resolved column count (handles
                    // the "auto" sentinel correctly).
                    pinchStartColumns = columns
                }
                guard let start = pinchStartColumns else { return }
                let target: Int
                if scale < 0.85 {
                    target = min(6, start + 1)
                } else if scale > 1.15 {
                    target = max(2, start - 1)
                } else {
                    target = start
                }
                if target != appState.config.gridColumns {
                    Haptics.tap()
                    appState.config.gridColumns = target
                }
            }
            .onEnded { _ in pinchStartColumns = nil }
    }
}
