import SwiftUI

/// Root view that owns both the home grid and the live-terminal drawer.
struct DrawerListView: View {
    @Environment(AppState.self) private var appState

    @State private var showNewTmuxSheet = false
    @State private var showNewDirectShellSheet = false
    @State private var showNewBrowserSheet = false
    @State private var crudError: String?
    @State private var crudErrorTask: Task<Void, Never>?
    @State private var quickPeekPath: String? = nil

    @StateObject private var keyboard = KeyboardObserver()

    @Namespace private var drawerNS

    /// The key whose terminal currently fills the drawer.
    private var displayKey: WarmKey? {
        appState.activeKey
    }

    /// Unified entries: tmux first (server order), then direct, then browser.
    private var entries: [DrawerEntry] {
        appState.sessions.map(DrawerEntry.tmux) +
            appState.directShells.map(DrawerEntry.direct) +
            appState.browserSessions.map(DrawerEntry.browser)
    }

    private var isBrowserActive: Bool {
        if case .browser = appState.activeKey { return true }
        return false
    }

    /// Display name for the capsule title bar (driven by displayKey, so it
    /// updates live during arc preview).
    private var displayName: String? {
        guard let displayKey else { return nil }
        return entries.first(where: { $0.id == displayKey })?.displayName
    }

    var body: some View {
        ZStack {
            if appState.activeKey == nil {
                SessionGridView(namespace: drawerNS)
                    .transition(.opacity)
            } else {
                drawerBody
                    .transition(.opacity)
            }
        }
        .animation(.spring(response: 0.30, dampingFraction: 0.78),
                   value: appState.activeKey)
        .confirmationDialog(
            "新建",
            isPresented: Binding(
                get: { appState.showCreateTypeDialog },
                set: { appState.showCreateTypeDialog = $0 }
            ),
            titleVisibility: .visible
        ) {
            Button("新建 tmux 会话") { showNewTmuxSheet = true }
            Button("新建 SSH 直连终端") { showNewDirectShellSheet = true }
            Button("新建文件浏览器") { showNewBrowserSheet = true }
            Button("取消", role: .cancel) { }
        }
        .sheet(isPresented: $showNewBrowserSheet) {
            NewBrowserSheet { name, cwd in
                let id = appState.createBrowserSession(name: name, startingPath: cwd)
                appState.enter(.browser(id))
            }
        }
        .sheet(isPresented: $showNewTmuxSheet) {
            NameInputSheet(title: "New tmux session", initial: "", actionLabel: "Create") { name in
                Task {
                    if let err = await appState.createSession(name: name) {
                        flashError(err)
                    }
                }
            }
        }
        .sheet(isPresented: $showNewDirectShellSheet) {
            NewDirectShellSheet { name, cwd in
                _ = appState.createDirectShell(name: name, cwd: cwd)
            }
        }
        .sheet(item: Binding(
            get: { appState.pendingRename },
            set: { appState.pendingRename = $0 }
        )) { entry in
            renameSheet(for: entry)
        }
        .alert(
            item: Binding(
                get: { appState.pendingKill },
                set: { appState.pendingKill = $0 }
            )
        ) { entry in
            killAlert(for: entry)
        }
        .sheet(item: Binding(
            get: { quickPeekPath.map(IdentifiedPath.init) },
            set: { quickPeekPath = $0?.path }
        )) { idPath in
            QuickPeekBrowserSheet(path: idPath.path)
        }
    }

    // MARK: - Error banner

    private func errorBanner(_ msg: String) -> some View {
        Text(msg)
            .font(.footnote)
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.red.opacity(0.9))
    }

    private func openQuickPeekBrowser() async {
        guard let id = appState.activeTerminalId else { return }
        guard let cwd = await appState.paneCurrentPath(forSessionId: id) else { return }
        quickPeekPath = cwd
    }

    private func flashError(_ msg: String) {
        crudError = msg
        crudErrorTask?.cancel()
        crudErrorTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if !Task.isCancelled { crudError = nil }
        }
    }

    @ViewBuilder
    private func renameSheet(for entry: DrawerEntry) -> some View {
        switch entry {
        case .tmux(let s):
            NameInputSheet(title: "Rename \(s.name)", initial: s.name, actionLabel: "Rename") { newName in
                Task {
                    if let err = await appState.renameSession(id: s.id, newName: newName) {
                        flashError(err)
                    }
                }
            }
        case .direct(let d):
            NameInputSheet(title: "Rename \(d.name)", initial: d.name, actionLabel: "Rename") { newName in
                if let idx = appState.directShells.firstIndex(where: { $0.id == d.id }) {
                    appState.directShells[idx].name = newName
                }
            }
        case .browser(let b):
            NameInputSheet(title: "Rename \(b.name)", initial: b.name, actionLabel: "Rename") { newName in
                if let idx = appState.browserSessions.firstIndex(where: { $0.id == b.id }) {
                    appState.browserSessions[idx].name = newName
                }
            }
        }
    }

    private func killAlert(for entry: DrawerEntry) -> Alert {
        switch entry {
        case .tmux(let s):
            return Alert(
                title: Text("Kill session?"),
                message: Text("This terminates tmux session \u{201C}\(s.name)\u{201D}. Any unsaved work is lost."),
                primaryButton: .destructive(Text("Kill")) {
                    Task {
                        if let err = await appState.killSession(id: s.id) {
                            flashError(err)
                        }
                    }
                },
                secondaryButton: .cancel()
            )
        case .direct(let d):
            return Alert(
                title: Text("Remove this shell?"),
                message: Text("This deactivates and removes \u{201C}\(d.name)\u{201D} from the drawer."),
                primaryButton: .destructive(Text("Remove")) {
                    appState.removeDirectShell(id: d.id)
                },
                secondaryButton: .cancel()
            )
        case .browser(let b):
            return Alert(
                title: Text("Remove browser?"),
                message: Text("This removes the file browser \u{201C}\(b.name)\u{201D} from the drawer."),
                primaryButton: .destructive(Text("Remove")) {
                    appState.removeBrowserSession(id: b.id)
                },
                secondaryButton: .cancel()
            )
        }
    }

    // MARK: - Drawer body (active terminal)

    private var drawerBody: some View {
        VStack(spacing: 0) {
            if appState.transfers.activeCount > 0 {
                TransferProgressOverlay()
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            ZStack(alignment: .top) {
                Group {
                    if let popupTerminal = appState.popupTerminal {
                        PopupTerminalView(terminal: popupTerminal)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    } else if case .browser(let id) = appState.activeKey {
                        NavigationStack {
                            BrowserSurfaceView(sessionId: id)
                        }
                        .background(Color(.systemBackground))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        TerminalHostsZStack(
                            activationOrder: appState.activationOrder,
                            warmTerminals: appState.warmTerminals,
                            displayKey: displayKey,
                            isPreviewing: false
                        )
                        .background(Color.black)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                // Match the tapped grid card's geometry so the active
                // surface animates from the card slot to fullscreen on
                // open (and back to the card slot on dismiss).
                .matchedGeometryEffect(
                    id: appState.activeKey ?? .tmux(-1),
                    in: drawerNS,
                    properties: .frame,
                    isSource: appState.activeKey != nil
                )

                capsuleAndChrome
                    .offset(y: keyboard.height > 0 ? -120 : 0)
                    .opacity(keyboard.height > 0 ? 0 : 1)
                    .animation(.spring(response: 0.28, dampingFraction: 0.82), value: keyboard.height > 0)
            }
            .overlay(alignment: .top) {
                TmuxOlderHistoryPill()
                    .padding(.top, 56)  // sits below capsuleAndChrome
            }
            .animation(.spring(response: 0.38, dampingFraction: 0.85), value: appState.popupTerminal != nil)
            .gesture(swipeDownToDismiss)
            .gesture(pinchToDismiss)
            if !isBrowserActive {
                InputBar()
            }
        }
        .padding(.bottom, keyboard.height)
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .animation(.easeOut(duration: 0.22), value: keyboard.height)
        .overlay(alignment: .trailing) {
            if appState.popupTerminal == nil && !isBrowserActive {
                ScrollWheelOverlay()
            }
        }
        .overlay(alignment: .leading) {
            if appState.popupTerminal == nil && !isBrowserActive {
                VoicePushToTalkOverlay()
            }
        }
    }

    // MARK: - Dismiss gestures (terminal area only, not InputBar)

    private var swipeDownToDismiss: some Gesture {
        DragGesture(minimumDistance: 10, coordinateSpace: .local)
            .onEnded { value in
                let dy = value.translation.height
                let dx = value.translation.width
                // Vertical-dominant downward drag past 80pt
                guard dy > 80, dy > abs(dx) * 2.5 else { return }
                withAnimation(.spring(response: 0.24, dampingFraction: 0.78)) {
                    appState.collapseToList()
                }
                let h = UIImpactFeedbackGenerator(style: .medium)
                h.impactOccurred()
            }
    }

    private var pinchToDismiss: some Gesture {
        MagnificationGesture(minimumScaleDelta: 0.1)
            .onEnded { scale in
                guard scale < 0.7 else { return }
                withAnimation(.spring(response: 0.24, dampingFraction: 0.78)) {
                    appState.collapseToList()
                }
                let h = UIImpactFeedbackGenerator(style: .medium)
                h.impactOccurred()
            }
    }

    @ViewBuilder
    private var capsuleOverlay: some View {
        if let name = displayName {
            CapsuleTitleBar(
                displayName: name,
                isTmuxSession: displayKey?.isTmux == true,
                isPopupOpen: appState.popupTerminal != nil,
                namespaceId: displayKey,
                namespace: drawerNS,
                canSwap: {
                    guard let prev = appState.previousActiveKey else { return false }
                    return appState.warmTerminals[prev] != nil
                }(),
                onTapSwap: { appState.swapToPrevious() },
                onTapName: { appState.collapseToList() },
                onLongPressName: {
                    Task { await openQuickPeekBrowser() }
                },
                onTapToggle: {
                    if appState.popupTerminal == nil {
                        Task { await appState.openPopupFromCurrentTmux() }
                    } else {
                        appState.closePopup()
                    }
                }
            )
            .padding(.top, 8)
        }
    }

    @ViewBuilder
    private var capsuleAndChrome: some View {
        HStack(spacing: 6) {
            CapsulePaperclipButton()
            capsuleOverlay
        }
    }
}

/// Helper that renders all warm TerminalHostViews in a ZStack with
/// opacity/hit-testing keyed off `displayKey` (which can be the arc
/// preview key during a drag).
private struct TerminalHostsZStack: View {
    let activationOrder: [WarmKey]
    let warmTerminals: [WarmKey: TerminalSession]
    let displayKey: WarmKey?
    let isPreviewing: Bool

    var body: some View {
        ZStack {
            ForEach(activationOrder, id: \.self) { key in
                if let terminal = warmTerminals[key] {
                    TerminalHostView(
                        session: terminal,
                        isActive: key == displayKey
                    )
                    .id(key)
                    .opacity(key == displayKey ? 1 : 0)
                    .allowsHitTesting(key == displayKey && !isPreviewing)
                }
            }
        }
    }
}

// MARK: - Name modal (shared by create & rename)

fileprivate struct NameInputSheet: View {
    let title: String
    let initial: String
    let actionLabel: String
    let onCommit: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text: String = ""
    @FocusState private var focused: Bool

    private var trimmed: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isValid: Bool {
        !trimmed.isEmpty && !trimmed.contains(":") && !trimmed.contains(".")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Session name", text: $text)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .focused($focused)
                        .onSubmit(commitIfValid)
                }
                Section {
                    Text("Names cannot contain ':' or '.'")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(actionLabel, action: commitIfValid)
                        .disabled(!isValid)
                }
            }
            .onAppear {
                text = initial
                focused = true
            }
        }
    }

    private func commitIfValid() {
        guard isValid else { return }
        onCommit(trimmed)
        dismiss()
    }
}

// MARK: - Quick-peek support types

private struct IdentifiedPath: Identifiable {
    let path: String
    var id: String { path }
}

/// Sheet-presented ephemeral BrowserSurfaceView at the active session's
/// pane_current_path (spec § 8 of file-browser). Creates a temporary
/// BrowserSession that's removed on dismiss UNLESS the user taps
/// "📌 Keep" to promote it to the persistent drawer.
private struct QuickPeekBrowserSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    let path: String

    @State private var sessionId: UUID? = nil
    @State private var kept: Bool = false

    var body: some View {
        NavigationStack {
            Group {
                if let sessionId {
                    BrowserSurfaceView(sessionId: sessionId)
                } else {
                    ProgressView()
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("📌 Keep") {
                        kept = true
                        dismiss()
                    }
                    .disabled(sessionId == nil)
                }
            }
        }
        .onAppear {
            sessionId = appState.createBrowserSession(name: "", startingPath: path)
        }
        .onDisappear {
            // If user dismissed without tapping "📌 Keep", clean up the
            // ephemeral session. Otherwise leave it in browserSessions.
            if !kept, let sid = sessionId {
                appState.removeBrowserSession(id: sid)
            }
        }
    }
}
