import SwiftUI

/// Long-press-triggered grid overlay for shortcut keys. The grid appears in
/// the lower portion of the screen. The user slides their finger across the
/// grid; the key under the finger highlights. Release on a key sends its bytes.
struct ShortcutGridOverlay: View {
    @Environment(AppState.self) private var appState
    @Binding var isPresented: Bool

    @State private var highlightedIndex: Int? = nil

    private let colCount = 4

    var body: some View {
        let keys = appState.config.inputBarKeys
        let rowCount = (keys.count + colCount - 1) / colCount

        ZStack {
            // Dimmed background — tap anywhere to dismiss
            Color.black.opacity(0.45)
                .ignoresSafeArea()
                .onTapGesture {
                    isPresented = false
                }

            VStack(spacing: 0) {
                Spacer()

                // Key grid
                VStack(spacing: 4) {
                    ForEach(0..<rowCount, id: \.self) { row in
                        HStack(spacing: 4) {
                            ForEach(0..<colCount, id: \.self) { col in
                                let idx = row * colCount + col
                                if idx < keys.count {
                                    gridCell(keys[idx], index: idx)
                                } else {
                                    Color.clear.frame(width: 76, height: 46)
                                }
                            }
                        }
                    }
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 14)
                        .fill(Color(.systemBackground))
                        .shadow(radius: 16)
                )
                .padding(.horizontal, 12)
                .padding(.bottom, 110) // above toolbar
            }
        }
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { value in
                    let idx = keyIndex(at: value.location, keys: keys, rowCount: rowCount)
                    if highlightedIndex != idx {
                        highlightedIndex = idx
                        if idx != nil { Haptics.soft() }
                    }
                }
                .onEnded { value in
                    if let idx = keyIndex(at: value.location, keys: keys, rowCount: rowCount),
                       idx < keys.count {
                        let key = keys[idx]
                        if !key.bytes.isEmpty {
                            Haptics.commit()
                            Task { @MainActor in
                                await appState.sendBytesToTarget(key.bytes)
                            }
                        }
                    }
                    isPresented = false
                }
        )
    }

    @ViewBuilder
    private func gridCell(_ key: CustomKey, index: Int) -> some View {
        let highlighted = highlightedIndex == index

        Text(key.label)
            .font(.system(size: 14, weight: .medium, design: .monospaced))
            .foregroundStyle(highlighted ? .white : .primary)
            .frame(width: 76, height: 46)
            .background(
                highlighted
                    ? Color.accentColor
                    : Color(.tertiarySystemFill)
            )
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .scaleEffect(highlighted ? 1.08 : 1.0)
            .animation(.easeOut(duration: 0.08), value: highlighted)
    }

    /// Map a screen point to a key index in the grid. Returns nil if the
    /// point is outside the grid area.
    private func keyIndex(at location: CGPoint, keys: [CustomKey], rowCount: Int) -> Int? {
        let cellW: CGFloat = 76
        let cellH: CGFloat = 46
        let spacing: CGFloat = 4
        let gridPadding: CGFloat = 10
        let sidePadding: CGFloat = 12
        let bottomPad: CGFloat = 110

        let screenW = UIScreen.main.bounds.width
        let screenH = UIScreen.main.bounds.height

        let gridW = CGFloat(colCount) * cellW + CGFloat(colCount - 1) * spacing + gridPadding * 2
        let gridH = CGFloat(rowCount) * cellH + CGFloat(rowCount - 1) * spacing + gridPadding * 2

        let gridX = (screenW - gridW) / 2
        let gridY = screenH - bottomPad - gridH

        let relX = location.x - gridX
        let relY = location.y - gridY

        guard relX >= 0, relY >= 0 else { return nil }

        let col = Int(relX / (cellW + spacing))
        let row = Int(relY / (cellH + spacing))

        guard col >= 0, col < colCount, row >= 0, row < rowCount else { return nil }

        let idx = row * colCount + col
        guard idx < keys.count else { return nil }

        // Verify point is inside the actual cell (not the gap)
        let cellX = CGFloat(col) * (cellW + spacing)
        let cellY = CGFloat(row) * (cellH + spacing)
        let localX = relX - cellX
        let localY = relY - cellY

        guard localX >= 0, localX <= cellW, localY >= 0, localY <= cellH else { return nil }

        return idx
    }
}
