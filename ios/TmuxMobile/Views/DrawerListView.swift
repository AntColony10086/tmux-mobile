import SwiftUI

/// Root view that owns both the session list and the live-terminal drawer.
struct DrawerListView: View {
    @Environment(AppState.self) private var appState

    @State private var showNewTmuxSheet = false
    @State private var showNewDirectShellSheet = false
    @State private var renameTarget: DrawerEntry?
    @State private var killTarget: DrawerEntry?
    @State private var crudError: String?
    @State private var crudErrorTask: Task<Void, Never>?

    @StateObject private var keyboard = KeyboardObserver()

    @Namespace private var drawerNS

    /// The key whose terminal currently fills the drawer. `arcPreviewKey`
    /// wins during a right-edge arc drag; otherwise the committed `activeKey`.
    private var displayKey: WarmKey? {
        appState.arcPreviewKey ?? appState.activeKey
    }

    /// Unified entries: tmux first (server order), then direct (creation order).
    private var entries: [DrawerEntry] {
        appState.sessions.map(DrawerEntry.tmux) +
            appState.directShells.map(DrawerEntry.direct)
    }

    /// Display name for the capsule title bar (driven by displayKey, so it
    /// updates live during arc preview).
    private var displayName: String? {
        guard let displayKey else { return nil }
        return entries.first(where: { $0.id == displayKey })?.displayName
    }

    /// Distance to push off-screen rows when the drawer opens.
    private var offscreenDistance: CGFloat {
        UIScreen.main.bounds.height
    }

    var body: some View {
        ZStack(alignment: .top) {
            listSurface
                .background(Color(.systemBackground))

            drawerBody
                .opacity(appState.activeKey != nil ? 1 : 0)
                .allowsHitTesting(appState.activeKey != nil)
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.85),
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
            Button("取消", role: .cancel) { }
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
        .sheet(item: $renameTarget) { entry in
            renameSheet(for: entry)
        }
        .alert(item: $killTarget) { entry in
            killAlert(for: entry)
        }
    }

    // MARK: - List surface (collapsed state)

    private var listSurface: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                listHeader
                    .opacity(appState.activeKey == nil ? 1 : 0)
                    .offset(y: appState.activeKey == nil ? 0 : -offscreenDistance)
                if let crudError {
                    errorBanner(crudError)
                }
                collapsedContent
            }

            if appState.activeKey == nil {
                BottomCreateButton(enabled: appState.connection.isOnline) {
                    appState.showCreateTypeDialog = true
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    private var listHeader: some View {
        HStack(spacing: 12) {
            Spacer()
            Button {
                Haptics.tap()
                appState.showSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.title2)
            }
            .accessibilityLabel("Settings")
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }

    @ViewBuilder
    private var collapsedContent: some View {
        if entries.isEmpty {
            emptyState
        } else {
            sessionList
        }
    }

    private var sessionList: some View {
        ScrollView {
            LazyVStack(spacing: 4) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { idx, entry in
                    SessionRowView(
                        entry: entry,
                        isActivated: appState.warmTerminals[entry.id] != nil,
                        isActivating: false,
                        isCurrentlyActive: appState.activeKey == entry.id,
                        namespace: drawerNS,
                        titleHidden: appState.activeKey == entry.id,
                        onToggleActivation: {
                            toggleActivation(for: entry)
                        },
                        onTapBody: {
                            appState.enter(entry.id)
                        }
                    )
                    .padding(.horizontal, 12)
                    .contextMenu {
                        Button { renameTarget = entry } label: {
                            Label("Rename", systemImage: "pencil")
                        }
                        if appState.warmTerminals[entry.id] != nil {
                            Button { appState.deactivate(entry.id) } label: {
                                Label("Deactivate", systemImage: "powersleep")
                            }
                        }
                        Button(role: .destructive) { killTarget = entry } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                    .opacity(rowOpacity(at: idx))
                    .offset(y: rowOffset(at: idx))
                }
            }
            .padding(.bottom, 80)
        }
        .refreshable {
            await appState.refreshList()
        }
        .transition(.opacity)
    }

    private var activeIndex: Int? {
        guard let key = appState.activeKey else { return nil }
        return entries.firstIndex(where: { $0.id == key })
    }

    private func rowOpacity(at idx: Int) -> Double {
        guard activeIndex != nil else { return 1 }
        return 0
    }

    private func rowOffset(at idx: Int) -> CGFloat {
        guard let activeIdx = activeIndex else { return 0 }
        if idx < activeIdx { return -offscreenDistance }
        if idx > activeIdx { return  offscreenDistance }
        return 0
    }

    private func errorBanner(_ msg: String) -> some View {
        Text(msg)
            .font(.footnote)
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.red.opacity(0.9))
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "terminal")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
            Text(emptyMessage)
                .font(.headline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            if !appState.config.isUsable {
                Button("Open Settings") {
                    Haptics.tap()
                    appState.showSettings = true
                }
                .buttonStyle(.borderedProminent)
            }
            Spacer()
        }
    }

    private var emptyMessage: String {
        if !appState.config.isUsable {
            return "Configure your SSH connection in Settings to get started."
        }
        switch appState.connection {
        case .connected:
            return "No sessions yet — tap + below to create one."
        case .connecting:
            return "Connecting to the server…"
        case .disconnected, .error:
            return "Offline — showing cached data when available."
        }
    }

    private func flashError(_ msg: String) {
        crudError = msg
        crudErrorTask?.cancel()
        crudErrorTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if !Task.isCancelled { crudError = nil }
        }
    }

    private func toggleActivation(for entry: DrawerEntry) {
        let key = entry.id
        if appState.warmTerminals[key] != nil {
            appState.deactivate(key)
        } else {
            appState.activate(key)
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
                if let popupTerminal = appState.popupTerminal {
                    PopupTerminalView(terminal: popupTerminal)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                } else {
                    TerminalHostsZStack(
                        activationOrder: appState.activationOrder,
                        warmTerminals: appState.warmTerminals,
                        displayKey: displayKey,
                        isPreviewing: appState.arcPreviewKey != nil
                    )
                    .background(Color.black)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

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
            InputBar()
        }
        .padding(.bottom, keyboard.height)
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .animation(.easeOut(duration: 0.22), value: keyboard.height)
        .overlay(alignment: .trailing) {
            if appState.arcPreviewKey == nil && appState.popupTerminal == nil {
                ScrollWheelOverlay()
            }
        }
        .overlay(alignment: .topTrailing) {
            ArcSwitcherOverlay()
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
