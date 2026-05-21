import SwiftUI
import UIKit
import Combine

/// Publishes the soft keyboard's height (0 when hidden). Used by the
/// terminal screen to manually position the input bar above the keyboard
/// instead of relying on SwiftUI's default keyboard avoidance.
final class KeyboardObserver: ObservableObject {
    @Published var height: CGFloat = 0
    private var cancellables = Set<AnyCancellable>()

    init() {
        let willShow = NotificationCenter.default
            .publisher(for: UIResponder.keyboardWillShowNotification)
            .compactMap { note -> CGFloat? in
                guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
                else { return nil }
                return frame.height
            }
        let willChange = NotificationCenter.default
            .publisher(for: UIResponder.keyboardWillChangeFrameNotification)
            .compactMap { note -> CGFloat? in
                guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
                else { return nil }
                let screenHeight = UIScreen.main.bounds.height
                if frame.origin.y >= screenHeight - 1 { return 0 }
                return frame.height
            }
        let willHide = NotificationCenter.default
            .publisher(for: UIResponder.keyboardWillHideNotification)
            .map { _ in CGFloat(0) }

        willShow.merge(with: willChange, willHide)
            .receive(on: RunLoop.main)
            .removeDuplicates()
            .assign(to: \.height, on: self)
            .store(in: &cancellables)
    }
}

/// Persistent docked input bar for the live terminal.
///
/// Layout:
///   - Horizontal scroll of user-configurable special keys (Esc, Tab, Ctrl,
///     arrows, ⌃C, ⌃D, ⌃Z, etc.), sent as raw bytes to the active PTY.
///   - Bottom row: [keyboard toggle] [Attach/Send]
///     Typing goes directly to the PTY via SwiftTerm; no buffered text field.
struct InputBar: View {
    @Environment(AppState.self) private var appState
    @State private var keyboardVisible: Bool = false

    @State private var showFileImporter: Bool = false
    @State private var showTransferMenu: Bool = false
    @State private var showServerBrowser: Bool = false

    @State private var downloadedFileURL: URL? = nil
    @State private var initialBrowserPath: String? = nil

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            specialKeysRow
            Divider()
            HStack(alignment: .bottom, spacing: 8) {
                keyboardToggleButton
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(.systemBackground))
        }
        // Extend the input bar's background past the bottom safe area
        // (home indicator) so there's no dead-looking strip below it.
        // Content stays above the safe area; only the colour bleeds down.
        .background(
            Color(.systemBackground).ignoresSafeArea(edges: .bottom)
        )
        .confirmationDialog("File transfer", isPresented: $showTransferMenu, titleVisibility: .hidden) {
            Button("Upload from device") { showFileImporter = true }
            Button("Browse server") { showServerBrowser = true }
            Button("Cancel", role: .cancel) { }
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true
        ) { result in
            handleFilePick(result)
        }
        .sheet(isPresented: $showServerBrowser, onDismiss: { initialBrowserPath = nil }) {
            if let path = initialBrowserPath {
                ServerFileBrowser(initialPath: path) { url in
                    downloadedFileURL = url
                }
            } else {
                ProgressView()
                    .task { initialBrowserPath = await resolveInitialBrowserPath() }
            }
        }
        .sheet(item: Binding(
            get: { downloadedFileURL.map(IdentifiedURL.init) },
            set: { downloadedFileURL = $0?.url }
        )) { idURL in
            ShareLink(item: idURL.url) {
                Label("Save \(idURL.url.lastPathComponent)", systemImage: "square.and.arrow.up")
                    .padding()
            }
        }
        .disabled(appState.arcPreviewKey != nil)
    }

    private func handleFilePick(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result else { return }
        guard let sessionId = appState.activeTerminalId else { return }
        Task {
            guard let cwd = await appState.paneCurrentPath(forSessionId: sessionId) else {
                return  // silently bail; future enhancement: surface as toast
            }
            for url in urls {
                let remotePath = cwd.hasSuffix("/")
                    ? "\(cwd)\(url.lastPathComponent)"
                    : "\(cwd)/\(url.lastPathComponent)"
                appState.transfers.enqueueUpload(localURL: url, remotePath: remotePath)
            }
        }
    }

    private struct IdentifiedURL: Identifiable {
        let url: URL
        var id: String { url.path }
    }

    private func resolveInitialBrowserPath() async -> String {
        guard let sessionId = appState.activeTerminalId,
              let cwd = await appState.paneCurrentPath(forSessionId: sessionId)
        else {
            return "/"
        }
        return cwd
    }

    private var keyboardToggleButton: some View {
        Button {
            Haptics.tap()
            keyboardVisible.toggle()
        } label: {
            Image(systemName: keyboardVisible ? "keyboard.chevron.compact.down" : "keyboard")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 40, height: 40)
                .background(Color(.tertiarySystemFill), in: Circle())
        }
        .accessibilityLabel(keyboardVisible ? "Hide keyboard" : "Show keyboard")
        .disabled(appState.targetTerminal == nil)
    }

    private var specialKeysRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(appState.config.inputBarKeys) { key in
                    specialKey(key)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .background(Color(.systemBackground))
    }

    private func specialKey(_ key: CustomKey) -> some View {
        let armed = key.isCtrlModifier && appState.ctrlArmed
        return Button {
            Haptics.tap()
            if key.isCtrlModifier {
                appState.toggleCtrl()
            } else {
                sendBytes(key.bytes)
            }
        } label: {
            Text(key.label)
                .font(.system(size: 15, weight: .medium, design: .monospaced))
                .foregroundStyle(armed ? Color.white : Color.primary)
                .frame(minWidth: 44)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(armed ? Color.accentColor : Color(.tertiarySystemFill))
                .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .disabled(appState.targetTerminal == nil)
        .accessibilityLabel(key.isCtrlModifier
            ? (armed ? "Ctrl armed — type a letter to send Ctrl+letter, tap again to disarm" : "Arm Ctrl modifier")
            : "Send \(key.label)")
    }

    private func sendBytes(_ bytes: [UInt8]) {
        guard let t = appState.targetTerminal, t.isReady else { return }
        t.write(ArraySlice(bytes))
    }

}

