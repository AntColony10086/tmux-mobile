import SwiftUI

/// Root view that owns both the session list and the live-terminal drawer.
///
/// Task 3: drawer expansion animation via matchedGeometryEffect, per-row
/// offset/opacity transitions, and InputBar slide-in/out.
struct DrawerListView: View {
    @Environment(AppState.self) private var appState

    @State private var showCreateSheet = false
    @State private var renameTarget: TmuxSession?
    @State private var killTarget: TmuxSession?
    @State private var crudError: String?
    @State private var crudErrorTask: Task<Void, Never>?

    @StateObject private var keyboard = KeyboardObserver()

    @Namespace private var drawerNS

    /// Index of the active session in `appState.sessions`, or `nil` if no
    /// session is active. Drives the above/below offset logic.
    private var activeIndex: Int? {
        guard let id = appState.activeTerminalId else { return nil }
        return appState.sessions.firstIndex(where: { $0.id == id })
    }

    /// Distance to push off-screen rows. One screen height is more than
    /// enough — anything beyond the visible area will be clipped.
    private var offscreenDistance: CGFloat {
        UIScreen.main.bounds.height
    }

    var body: some View {
        ZStack(alignment: .top) {
            // List surface — always rendered; rows animate offsets when
            // a drawer opens. When no session is active the list is the
            // only visible content.
            listSurface
                .background(Color(.systemBackground))

            // Drawer content (terminal + InputBar + overlays + pinned
            // title bar). Always rendered with opacity-controlled
            // visibility so the warm-pool SwiftTerm views stay alive
            // across collapse / re-expand and the user doesn't see a
            // blank terminal until the next byte / interaction arrives.
            drawerBody
                .opacity(appState.activeTerminalId != nil ? 1 : 0)
                .allowsHitTesting(appState.activeTerminalId != nil)
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.85),
                   value: appState.activeTerminalId)
        .sheet(isPresented: $showCreateSheet) {
            NameInputSheet(
                title: "New session",
                initial: "",
                actionLabel: "Create"
            ) { newName in
                Task {
                    if let err = await appState.createSession(name: newName) {
                        flashError(err)
                    }
                }
            }
        }
        .sheet(item: $renameTarget) { session in
            NameInputSheet(
                title: "Rename \(session.name)",
                initial: session.name,
                actionLabel: "Rename"
            ) { newName in
                Task {
                    if let err = await appState.renameSession(id: session.id, newName: newName) {
                        flashError(err)
                    }
                }
            }
        }
        .alert(item: $killTarget) { session in
            Alert(
                title: Text("Kill session?"),
                message: Text("This terminates tmux session \u{201C}\(session.name)\u{201D}. Any unsaved work in the session is lost."),
                primaryButton: .destructive(Text("Kill")) {
                    Task {
                        if let err = await appState.killSession(id: session.id) {
                            flashError(err)
                        }
                    }
                },
                secondaryButton: .cancel()
            )
        }
    }

    // MARK: - List surface (collapsed state)

    private var listSurface: some View {
        VStack(spacing: 0) {
            listHeader
                .opacity(appState.activeTerminalId == nil ? 1 : 0)
                .offset(y: appState.activeTerminalId == nil ? 0 : -offscreenDistance)
            if let crudError {
                errorBanner(crudError)
            }
            collapsedContent
        }
    }

    private var listHeader: some View {
        HStack(spacing: 12) {
            Text("Sessions")
                .font(.largeTitle.bold())
            Spacer()
            Button {
                Haptics.tap()
                showCreateSheet = true
            } label: {
                Image(systemName: "plus.circle.fill")
                    .font(.title2)
            }
            .accessibilityLabel("New session")
            .disabled(!appState.connection.isOnline)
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
        if appState.sessions.isEmpty {
            emptyState
        } else {
            sessionList
        }
    }

    private var sessionList: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(Array(appState.sessions.enumerated()), id: \.element.id) { idx, session in
                    SessionRow(
                        session: session,
                        isWarm: appState.isWarm(session.id),
                        namespace: drawerNS,
                        titleHidden: appState.activeTerminalId == session.id
                    )
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        Haptics.commit()
                        appState.expandSession(session.id)
                    }
                    .contextMenu {
                        Button { renameTarget = session } label: {
                            Label("Rename", systemImage: "pencil")
                        }
                        if appState.isWarm(session.id) {
                            Button { appState.closeWarm(session.id) } label: {
                                Label("Close (warm)", systemImage: "powersleep")
                            }
                        }
                        Button(role: .destructive) { killTarget = session } label: {
                            Label("Kill session", systemImage: "trash")
                        }
                    }
                    .opacity(rowOpacity(at: idx))
                    .offset(y: rowOffset(at: idx))
                    Divider()
                        .opacity(rowOpacity(at: idx))
                        .offset(y: rowOffset(at: idx))
                }
            }
        }
        .refreshable {
            await appState.refreshList()
        }
        .transition(.opacity)
    }

    /// 1.0 when no drawer is open; 0 when any drawer is open (rows fade
    /// out as they slide off-screen; the selected row hides its residual
    /// content while its name morphs to the top via matchedGeometry).
    private func rowOpacity(at idx: Int) -> Double {
        guard let activeIdx = activeIndex else { return 1 }
        if idx == activeIdx { return 0 }   // selected row's residual content hides
        return 0                            // every other row also hides
    }

    /// Vertical offset for a row during the drawer-open animation. Above
    /// rows slide up by one screen-height; below rows slide down. The
    /// selected row stays in place — its name is morphed to the top via
    /// `matchedGeometryEffect`.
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
            } else if case .connected = appState.connection {
                Button {
                    Haptics.tap()
                    showCreateSheet = true
                } label: {
                    Label("Create your first session", systemImage: "plus.circle")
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
            return "No tmux sessions found on the server."
        case .connecting:
            return "Connecting to the server\u{2026}"
        case .disconnected, .error:
            return "Offline \u{2014} showing cached data when available."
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

    // MARK: - Drawer body (active terminal)

    private var drawerBody: some View {
        VStack(spacing: 0) {
            if let activeId = appState.activeTerminalId,
               let activeSession = appState.sessions.first(where: { $0.id == activeId }) {
                drawerTitleBar(session: activeSession)
            }
            if appState.transfers.activeCount > 0 {
                TransferProgressOverlay()
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            Divider()
            ZStack {
                ForEach(appState.warmOrder, id: \.self) { id in
                    if let terminal = appState.warmTerminals[id] {
                        TerminalHostView(
                            session: terminal,
                            isActive: id == appState.activeTerminalId
                        )
                        .id(id)
                        .opacity(id == appState.activeTerminalId ? 1 : 0)
                        .allowsHitTesting(id == appState.activeTerminalId)
                    }
                }
            }
            .background(Color.black)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            InputBar()
        }
        .padding(.bottom, keyboard.height)
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .animation(.easeOut(duration: 0.22), value: keyboard.height)
        .overlay(alignment: .topLeading) {
            ArcSwitcherOverlay()
        }
        .overlay(alignment: .topTrailing) {
            ScrollbackWheelOverlay()
        }
    }

    /// 44pt centered-name title bar. Whole bar is the close target — tap
    /// → collapse. The name `Text` is the matched-geometry destination
    /// that the selected row's name morphs into.
    private func drawerTitleBar(session: TmuxSession) -> some View {
        Text(session.name)
            .font(.headline)
            .lineLimit(1)
            .matchedGeometryEffect(id: session.id, in: drawerNS)
            .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 44)
            .background(Color(.systemBackground))
            .contentShape(Rectangle())
            .onTapGesture {
                Haptics.commit()
                appState.collapseSession()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(session.name), tap to close session")
            .accessibilityAddTraits(.isButton)
    }
}

// MARK: - Row

private struct SessionRow: View {
    let session: TmuxSession
    let isWarm: Bool
    let namespace: Namespace.ID
    /// When true, the row omits its name `Text` entirely so the pinned
    /// title bar's `Text` (the matched-geometry counterpart) can take over.
    /// matchedGeometryEffect needs the two views to NOT coexist — it
    /// animates the morph between view-tree states. The whole row is at
    /// opacity 0 when titleHidden is true, so the reflow is invisible.
    let titleHidden: Bool

    var body: some View {
        HStack(spacing: 12) {
            if !titleHidden {
                Text(session.name)
                    .font(.title3.bold())
                    .lineLimit(1)
                    .matchedGeometryEffect(id: session.id, in: namespace)
            }
            if session.attached {
                Image(systemName: "person.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text("\(session.windows)w")
                .font(.caption2)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.secondary.opacity(0.15))
                .clipShape(Capsule())
            if isWarm {
                Circle()
                    .fill(Color.green)
                    .frame(width: 8, height: 8)
                    .accessibilityLabel("Warm \u{2014} instant switch available")
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(.tertiary)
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
