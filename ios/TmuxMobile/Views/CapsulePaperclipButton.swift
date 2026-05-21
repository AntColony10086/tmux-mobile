import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 36pt floating circle that sits to the left of `CapsuleTitleBar`
/// when a session is active. Single-purpose: tap = upload from device
/// to the active session's pane_current_path.
///
/// Spec § 4b.
struct CapsulePaperclipButton: View {
    @Environment(AppState.self) private var appState

    @State private var showFileImporter: Bool = false

    var body: some View {
        Button {
            Haptics.tap()
            showFileImporter = true
        } label: {
            Image(systemName: "paperclip")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 36, height: 36)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().stroke(Color.white.opacity(0.06), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
        }
        .accessibilityLabel("Upload file to current path")
        // tmux-only for P1: `paneCurrentPath` only resolves for tmux session IDs.
        // Direct-shell cwd resolution (via `pwd` over the active PTY) is a
        // separate concern, deferred. Matches the existing InputBar behavior.
        .disabled(appState.activeTerminalId == nil)
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true
        ) { result in
            handleFilePick(result)
        }
    }

    private func handleFilePick(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result else { return }
        guard let sessionId = appState.activeTerminalId else { return }
        Task {
            guard let cwd = await appState.paneCurrentPath(forSessionId: sessionId) else {
                return  // silently bail; toast-on-failure can come later
            }
            for url in urls {
                let remotePath = cwd.hasSuffix("/")
                    ? "\(cwd)\(url.lastPathComponent)"
                    : "\(cwd)/\(url.lastPathComponent)"
                appState.transfers.enqueueUpload(localURL: url, remotePath: remotePath)
            }
        }
    }
}
