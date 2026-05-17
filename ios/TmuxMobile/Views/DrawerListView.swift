import SwiftUI

/// Root view that owns both the session list and the live-terminal drawer.
///
/// Current shape (Task 1): behavior-equivalent to the old `ListView`
/// + `TerminalScreen` pair — ZStack with the collapsed list overlaid
/// when no session is active. Drawer animation arrives in Task 3.
struct DrawerListView: View {
    @Environment(AppState.self) private var appState

    @State private var showCreateSheet = false
    @State private var renameTarget: TmuxSession?
    @State private var killTarget: TmuxSession?
    @State private var crudError: String?
    @State private var crudErrorTask: Task<Void, Never>?

    @StateObject private var keyboard = KeyboardObserver()

    var body: some View {
        ZStack {
            // Drawer body — terminal stack, InputBar, overlays. Always
            // rendered so warm terminals stay alive across collapse / expand.
            drawerBody
                .opacity(appState.activeTerminalId == nil ? 0 : 1)
                .allowsHitTesting(appState.activeTerminalId != nil)

            if appState.activeTerminalId == nil {
                listSurface
                    .background(Color(.systemBackground))
                    .transition(.opacity)
            }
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
                showCreateSheet = true
            } label: {
                Image(systemName: "plus.circle.fill")
                    .font(.title2)
            }
            .accessibilityLabel("New session")
            .disabled(!appState.connection.isOnline)
            Button {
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
        List {
            ForEach(appState.sessions) { session in
                SessionRow(session: session, isWarm: appState.isWarm(session.id))
                    .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                    .contentShape(Rectangle())
                    .onTapGesture {
                        appState.expandSession(session.id)
                    }
                    .contextMenu {
                        Button {
                            renameTarget = session
                        } label: {
                            Label("Rename", systemImage: "pencil")
                        }
                        if appState.isWarm(session.id) {
                            Button {
                                appState.closeWarm(session.id)
                            } label: {
                                Label("Close (warm)", systemImage: "powersleep")
                            }
                        }
                        Button(role: .destructive) {
                            killTarget = session
                        } label: {
                            Label("Kill session", systemImage: "trash")
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            killTarget = session
                        } label: {
                            Label("Kill", systemImage: "trash")
                        }
                        Button {
                            renameTarget = session
                        } label: {
                            Label("Rename", systemImage: "pencil")
                        }
                        .tint(.blue)
                    }
                    .swipeActions(edge: .leading, allowsFullSwipe: false) {
                        if appState.isWarm(session.id) {
                            Button {
                                appState.closeWarm(session.id)
                            } label: {
                                Label("Close warm", systemImage: "powersleep")
                            }
                            .tint(.orange)
                        }
                    }
            }
        }
        .listStyle(.plain)
        .refreshable {
            await appState.refreshList()
        }
        .transition(.opacity)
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
                    appState.showSettings = true
                }
                .buttonStyle(.borderedProminent)
            } else if case .connected = appState.connection {
                Button {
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
                drawerTitleBar(name: activeSession.name)
            } else {
                Color.black.frame(height: 1)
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

    /// 44pt centered-name bar. Tap → collapse. Drawer animation comes in Task 3.
    /// For now this is a faithful stand-in for the old `TerminalHeader`
    /// minus the back-arrow and Done button.
    private func drawerTitleBar(name: String) -> some View {
        Text(name)
            .font(.headline)
            .lineLimit(1)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
            .onTapGesture {
                appState.collapseSession()
            }
            .background(Color(.systemBackground))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(name), tap to close session")
            .accessibilityAddTraits(.isButton)
    }
}

// MARK: - Row

private struct SessionRow: View {
    let session: TmuxSession
    let isWarm: Bool

    var body: some View {
        HStack(spacing: 12) {
            Text(session.name)
                .font(.title3.bold())
                .lineLimit(1)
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
