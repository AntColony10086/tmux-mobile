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
///   - Optional voice strip (only while recording)
///   - Horizontal scroll of user-configurable special keys (Esc, Tab, Ctrl,
///     arrows, ⌃C, ⌃D, ⌃Z, etc.), sent as raw bytes to the active PTY.
///   - Bottom row: [keyboard toggle] [InputTextView] [Mic] [Attach/Send]
///     where the trailing button morphs between 📎 (when inputText is empty,
///     tap = file picker, long-press = transfer menu) and ✈️ (send text).
///
/// The text view is always first responder when a terminal is active, so
/// the caret stays visible and the user can tap to position it. The
/// keyboard button alone controls whether the soft keyboard appears.
struct InputBar: View {
    @Environment(AppState.self) private var appState
    @State private var speech = SpeechRecognizer()
    @State private var cursorPosition: Int = 0
    @State private var keyboardVisible: Bool = false
    /// Length of the last seen speech transcript. Used to fire a light
    /// haptic exactly when the transcript GROWS (i.e. a new character /
    /// word was recognised) — not on shrinkage (mid-recognition revisions
    /// or the `""` reset that `speech.start()` does at the top of a new
    /// session).
    @State private var lastTranscriptCount: Int = 0

    @State private var showFileImporter: Bool = false
    @State private var showTransferMenu: Bool = false
    @State private var showServerBrowser: Bool = false

    /// Expanded input mode — WeChat-style. When false (default) the
    /// field caps at 2 lines (~62pt). When true the field jumps to a
    /// fixed 220pt editor area so the user can compose long input
    /// without word-wrap pushing everything off-screen.
    @State private var isExpanded: Bool = false

    private static let compactMaxHeight: CGFloat = 62  // 1 line = 40, 2 lines ≈ 62
    private static let expandedHeight: CGFloat = 220

    private var fieldMinHeight: CGFloat { isExpanded ? Self.expandedHeight : 40 }
    private var fieldMaxHeight: CGFloat { isExpanded ? Self.expandedHeight : Self.compactMaxHeight }
    @State private var downloadedFileURL: URL? = nil
    @State private var initialBrowserPath: String? = nil

    var body: some View {
        @Bindable var bindableAppState = appState
        VStack(spacing: 0) {
            if speech.isRecording {
                voiceStrip
            }
            Divider()
            specialKeysRow
            Divider()
            HStack(alignment: .bottom, spacing: 8) {
                keyboardControlStack
                textFieldArea(bindable: $bindableAppState.inputText)

                MicButton(
                    enabled: appState.activeTerminal != nil,
                    isRecording: speech.isRecording,
                    onStart: { Task { await speech.start(locale: appState.config.speechLocale) } },
                    onEnd: {
                        let final = speech.transcript
                        speech.stop()
                        if !final.isEmpty {
                            insertAtCursor(final)
                        }
                    },
                    onCancel: { speech.cancel() }
                )

                TrailingActionButton(
                    mode: appState.inputText.isEmpty ? .file : .send,
                    enabled: appState.activeTerminal != nil,
                    onSend: send,
                    onUploadTap: {
                        Haptics.tap()
                        showFileImporter = true
                    },
                    onShowMenu: {
                        Haptics.commit()
                        showTransferMenu = true
                    }
                )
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
        .onChange(of: speech.transcript) { _, newValue in
            let newCount = newValue.count
            if newCount > lastTranscriptCount {
                // Recognised a new character (or more). Fire a light
                // tactile tick so the user feels the recognition catching
                // up with their voice in real time. Tap (not soft) so it's
                // actually noticeable on iPhone over the surrounding hand
                // tension of holding the mic button.
                Haptics.tap()
            }
            lastTranscriptCount = newCount
        }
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

    @ViewBuilder
    private func textFieldArea(bindable: Binding<String>) -> some View {
        ZStack(alignment: .topLeading) {
            if appState.inputText.isEmpty {
                Text("Type a command…")
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .allowsHitTesting(false)
            }
            InputTextView(
                text: bindable,
                cursorPosition: $cursorPosition,
                isActive: appState.activeTerminal != nil,
                keyboardVisible: keyboardVisible,
                maxHeight: fieldMaxHeight,
                onSubmit: send,
                interceptKey: { typed in
                    // Sticky Ctrl: if armed and a single ASCII letter is
                    // typed, send Ctrl+letter byte to the PTY and consume
                    // the keystroke (don't insert into the text field).
                    guard appState.ctrlArmed,
                          typed.count == 1,
                          let scalar = typed.unicodeScalars.first,
                          scalar.isASCII else { return false }
                    let code = UInt8(scalar.value)
                    var ctrlByte: UInt8? = nil
                    if code >= 0x41 && code <= 0x5A {
                        ctrlByte = code - 0x40   // A=1 ... Z=26
                    } else if code >= 0x61 && code <= 0x7A {
                        ctrlByte = code - 0x60   // a=1 ... z=26
                    }
                    if let b = ctrlByte {
                        sendBytes([b])
                        appState.markCtrlAutoDisarmed()
                        return true
                    }
                    return false
                }
            )
        }
        // Compact mode: 40-62pt (1-2 lines, content-driven via
        // AutoResizingTextView's 40pt-floored intrinsic).
        // Expanded mode: fixed 220pt (min == max → no growth, just a
        // big editor area regardless of content).
        // .animation on inputText matches the trailing button's icon
        // morph curve (0.15s ease) so wrap-induced height changes move
        // the buttons in lockstep with the 📎↔︎✈️ swap; .animation on
        // isExpanded uses a slightly slower 0.22s ease for the big
        // mode-toggle jump.
        .frame(
            maxWidth: .infinity,
            minHeight: fieldMinHeight,
            maxHeight: fieldMaxHeight,
            alignment: .leading
        )
        .animation(.easeInOut(duration: 0.15), value: appState.inputText)
        .animation(.easeInOut(duration: 0.22), value: isExpanded)
        .background(
            RoundedRectangle(cornerRadius: 18)
                .fill(Color(.secondarySystemBackground))
        )
        .overlay(alignment: .topTrailing) {
            if !appState.inputText.isEmpty {
                Button {
                    backspaceInputText()
                } label: {
                    Image(systemName: "delete.left.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                        .padding(8)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Delete previous character")
            }
        }
        .disabled(appState.activeTerminal == nil)
    }

    /// Delete one character to the left of the caret in the input text
    /// (does not write anything to the PTY). Operates on Character
    /// (grapheme cluster) units so emoji are removed as a unit.
    private func backspaceInputText() {
        let pos = max(0, min(cursorPosition, (appState.inputText as NSString).length))
        guard pos > 0 else { return }
        Haptics.soft()
        let ns = appState.inputText as NSString
        let before = ns.substring(to: pos)
        let after = ns.substring(from: pos)
        let trimmed = String(before.dropLast())
        appState.inputText = trimmed + after
        cursorPosition = (trimmed as NSString).length
    }

    /// Two stacked half-height controls occupying the column where the
    /// keyboard toggle used to sit alone. Expand-toggle on top (less
    /// frequent, mode-switching action); keyboard toggle on the bottom
    /// (more frequent, closer to the thumb when gripping the device).
    /// Combined footprint matches the original single 40×40 button so
    /// the row layout stays compact.
    private var keyboardControlStack: some View {
        // Shrink each tap target to 16pt so the two icons can share
        // an 8pt breathing gap in the middle. Reclaims the slack that
        // used to sit above the expand icon and pushes it between the
        // two so they stop visually colliding. Total still 40pt so
        // the input bar height is unchanged.
        VStack(spacing: 8) {
            expandToggleButton
            keyboardToggleButton
        }
        .frame(width: 40, height: 40)
    }

    private var keyboardToggleButton: some View {
        Button {
            Haptics.tap()
            keyboardVisible.toggle()
        } label: {
            Image(systemName: keyboardVisible ? "keyboard.chevron.compact.down" : "keyboard")
                .font(.system(size: 14))
                .foregroundStyle(keyboardVisible ? Color.accentColor : Color.secondary)
                .frame(width: 40, height: 16)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(appState.activeTerminal == nil)
        .accessibilityLabel(keyboardVisible ? "Hide keyboard" : "Show keyboard")
    }

    /// WeChat-style expand toggle. Compact (default): input field caps
    /// at 2 lines. Expanded: jumps to a fixed 220pt editor area so the
    /// user can compose a long command without word-wrap pushing
    /// everything off-screen. Tapping again collapses.
    private var expandToggleButton: some View {
        Button {
            Haptics.tap()
            isExpanded.toggle()
        } label: {
            Image(systemName: isExpanded
                ? "arrow.down.right.and.arrow.up.left"
                : "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 13))
                .foregroundStyle(isExpanded ? Color.accentColor : Color.secondary)
                .frame(width: 40, height: 16)
                .contentShape(Rectangle())
                .contentTransition(.symbolEffect(.replace))
                .animation(.easeInOut(duration: 0.15), value: isExpanded)
        }
        .buttonStyle(.plain)
        .disabled(appState.activeTerminal == nil)
        .accessibilityLabel(isExpanded ? "Collapse input" : "Expand input")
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
        .disabled(appState.activeTerminal == nil)
        .accessibilityLabel(key.isCtrlModifier
            ? (armed ? "Ctrl armed — type a letter to send Ctrl+letter, tap again to disarm" : "Arm Ctrl modifier")
            : "Send \(key.label)")
    }

    private func sendBytes(_ bytes: [UInt8]) {
        guard let t = appState.activeTerminal, t.isReady else { return }
        t.write(ArraySlice(bytes))
    }

    /// Insert text at the current caret position (or append if cursor is
    /// past end). Maintains a sensible word separator: if the preceding
    /// character isn't a space, a leading space is added before the
    /// inserted text.
    private func insertAtCursor(_ inserted: String) {
        let ns = appState.inputText as NSString
        let pos = min(max(cursorPosition, 0), ns.length)
        let before = ns.substring(to: pos)
        let after = ns.substring(from: pos)
        let separator = (before.isEmpty || before.hasSuffix(" ")) ? "" : " "
        let toInsert = separator + inserted
        appState.inputText = before + toInsert + after
        cursorPosition = pos + (toInsert as NSString).length
    }

    private var voiceStrip: some View {
        HStack(spacing: 6) {
            Image(systemName: "waveform").foregroundStyle(.red)
            Text(speech.transcript.isEmpty ? "Listening…" : speech.transcript)
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.head)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(Color.red.opacity(0.08))
    }

    private func send() {
        Haptics.commit()
        appState.sendInputToActiveTerminal()
        cursorPosition = 0
    }
}

private struct MicButton: View {
    let enabled: Bool
    let isRecording: Bool
    let onStart: () -> Void
    let onEnd: () -> Void
    let onCancel: () -> Void

    @State private var isPressed = false

    var body: some View {
        Image(systemName: isRecording ? "mic.fill" : "mic")
            .font(.system(size: 22))
            .foregroundStyle(buttonForeground)
            .frame(width: 40, height: 40)
            .background(Circle().fill(isRecording ? Color.red.opacity(0.15) : Color.clear))
            .contentShape(Rectangle())
            .gesture(
                LongPressGesture(minimumDuration: 0.05)
                    .sequenced(before: DragGesture(minimumDistance: 0))
                    .onChanged { state in
                        switch state {
                        case .second(true, _):
                            if !isPressed && enabled {
                                isPressed = true
                                Haptics.commit()
                                onStart()
                            }
                        default:
                            break
                        }
                    }
                    .onEnded { _ in
                        if isPressed {
                            Haptics.commit()
                            onEnd()
                            isPressed = false
                        }
                    }
            )
            .opacity(enabled ? 1 : 0.35)
            .allowsHitTesting(enabled)
            .accessibilityLabel(isRecording ? "Recording — release to insert transcript" : "Hold to dictate")
            .accessibilityAddTraits(.isButton)
    }

    private var buttonForeground: Color {
        if !enabled { return .gray }
        return isRecording ? .red : .primary
    }
}

/// Trailing action button. Two visual modes driven by whether the
/// input field has any text:
/// - Empty: paperclip icon. Tap → file picker (upload). Long-press →
///   menu with upload + server-browse options.
/// - Non-empty: paperplane.fill icon. Tap → send the typed text.
private struct TrailingActionButton: View {
    enum Mode { case send, file }

    let mode: Mode
    let enabled: Bool
    let onSend: () -> Void
    let onUploadTap: () -> Void
    let onShowMenu: () -> Void

    /// Set when a long-press has fired; the subsequent touch-up's tap
    /// action checks this and bails so the menu and the file picker
    /// don't both open from one long hold.
    @State private var longPressFired: Bool = false

    var body: some View {
        Button {
            if longPressFired {
                longPressFired = false
                return
            }
            switch mode {
            case .send: onSend()
            case .file: onUploadTap()
            }
        } label: {
            Image(systemName: mode == .send ? "paperplane.fill" : "paperclip")
                .font(.system(size: 20))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background(Circle().fill(enabled ? Color.accentColor : Color.gray.opacity(0.35)))
                .contentTransition(.symbolEffect(.replace))
                .animation(.easeInOut(duration: 0.15), value: mode)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(mode == .send ? "Send" : "Attach file")
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.4)
                .onEnded { _ in
                    if mode == .file, enabled {
                        longPressFired = true
                        onShowMenu()
                    }
                }
        )
    }
}
