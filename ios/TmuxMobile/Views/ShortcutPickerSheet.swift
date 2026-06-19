import SwiftUI

/// Grid picker sheet for shortcut keys. Shown when the user taps the Shortcut
/// button. Tapping a key sends its bytes to the active terminal.
struct ShortcutPickerSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    private let columns: [GridItem] = {
        #if os(iOS)
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        #else
        let isPad = false
        #endif
        let count = isPad ? 6 : 4
        return Array(repeating: GridItem(.flexible(), spacing: 8), count: count)
    }()

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(appState.config.inputBarKeys) { key in
                        ShortcutKeyCell(key: key) {
                            Haptics.tap()
                            sendKey(key)
                        }
                    }
                }
                .padding()
            }
            .navigationTitle("Shortcuts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
    }

    private func sendKey(_ key: CustomKey) {
        guard !key.bytes.isEmpty else { return }
        Task { @MainActor in
            await appState.sendBytesToTarget(key.bytes)
        }
        dismiss()
    }
}

/// A single shortcut key cell used in both the picker sheet and grid overlay.
struct ShortcutKeyCell: View {
    let key: CustomKey
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(key.label)
                .font(.system(size: 15, weight: .medium, design: .monospaced))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(Color(.tertiarySystemFill))
                .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }
}
