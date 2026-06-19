import SwiftUI

/// Floating toolbar: edit, shortcut, backspace. Bottom-right corner of terminal.
struct FloatingToolbar: View {
    @Environment(AppState.self) private var appState

    @Binding var showShortcutGrid: Bool
    @Binding var gridHighlightedId: UUID?
    let showHosts: () -> Void
    let showTextEditor: () -> Void

    @State private var dragStartTime: Date? = nil

    var body: some View {
        VStack(spacing: 8) {
            // Hosts
            Button {
                showHosts()
            } label: {
                Image(systemName: "list.bullet")
                    .font(.system(size: 16, weight: .medium))
                    .frame(width: 40, height: 40)
            }
            .buttonStyle(.plain)
            .background(Circle().fill(.ultraThinMaterial))

            // Edit
            Button {
                Haptics.tap()
                showTextEditor()
            } label: {
                Image(systemName: "pencil")
                    .font(.system(size: 16, weight: .medium))
                    .frame(width: 40, height: 40)
            }
            .buttonStyle(.plain)
            .background(Circle().fill(.ultraThinMaterial))

            // Shortcut
            shortcutFab

            // Backspace (delete character, byte 0x7F)
            Button {
                Haptics.tap()
                Task { @MainActor in await appState.sendBytesToTarget([0x7F]) }
            } label: {
                Image(systemName: "delete.left")
                    .font(.system(size: 16, weight: .medium))
                    .frame(width: 40, height: 40)
            }
            .buttonStyle(.plain)
            .background(Circle().fill(.ultraThinMaterial))

        }
        .padding(.trailing, 10)
        .padding(.bottom, 6)
    }

    private var shortcutFab: some View {
        Circle()
            .fill(.ultraThinMaterial)
            .frame(width: 40, height: 40)
            .overlay {
                Image(systemName: "square.grid.3x3")
                    .font(.system(size: 16, weight: .medium))
            }
            .gesture(shortcutDrag)
    }

    private var shortcutDrag: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { value in
                let keys = appState.config.inputBarKeys
                let start = dragStartTime ?? value.time
                if dragStartTime == nil { dragStartTime = start }
                if value.time.timeIntervalSince(start) > 0.15 {
                    if !showShortcutGrid { Haptics.commit(); showShortcutGrid = true }
                    gridHighlightedId = hitTest(point: value.location, keys: keys)
                }
            }
            .onEnded { value in
                let keys = appState.config.inputBarKeys
                let elapsed = dragStartTime.map { value.time.timeIntervalSince($0) } ?? 0
                if showShortcutGrid {
                    // Slide-select: send highlighted key
                    if let id = gridHighlightedId,
                       let key = keys.first(where: { $0.id == id }), !key.bytes.isEmpty {
                        Haptics.commit()
                        Task { @MainActor in await appState.sendBytesToTarget(key.bytes) }
                    }
                    showShortcutGrid = false; gridHighlightedId = nil
                } else {
                    // Quick tap → show full grid overlay (same as long-press but instant)
                    Haptics.tap(); showShortcutGrid = true
                }
                dragStartTime = nil
            }
    }

    private func hitTest(point: CGPoint, keys: [CustomKey]) -> UUID? {
        guard !keys.isEmpty else { return nil }
        let cols = 4; let cw: CGFloat = 72; let ch: CGFloat = 44; let pad: CGFloat = 10; let gap: CGFloat = 5
        let rows = (keys.count + cols - 1) / cols
        let gw = CGFloat(cols) * cw + CGFloat(cols - 1) * gap + pad * 2
        let gh = CGFloat(rows) * ch + CGFloat(rows - 1) * gap + pad * 2
        let gx = (UIScreen.main.bounds.width - gw) / 2
        let gy = UIScreen.main.bounds.height - 70 - gh
        let rx = point.x - gx; let ry = point.y - gy
        guard rx >= 0, ry >= 0 else { return nil }
        let col = Int(rx / (cw + gap)); let row = Int(ry / (ch + gap))
        guard col >= 0, col < cols, row >= 0, row < rows else { return nil }
        let cx = rx - CGFloat(col) * (cw + gap); let cy = ry - CGFloat(row) * (ch + gap)
        guard cx >= 0, cx <= cw, cy >= 0, cy <= ch else { return nil }
        let i = row * cols + col
        return i < keys.count ? keys[i].id : nil
    }
}
