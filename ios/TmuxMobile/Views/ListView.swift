import SwiftUI

/// State 1: list of tmux sessions.
struct ListView: View {
    @Environment(AppState.self) private var appState

    /// Drives the "create new session" sheet.
    @State private var showCreateSheet = false
    /// Drives the rename sheet — non-nil id means "rename this session".
    @State private var renameTarget: TmuxSession?
    /// Confirmation alert before kill.
    @State private var killTarget: TmuxSession?
    /// Transient error banner (3-second flash).
    @State private var crudError: String?
    @State private var crudErrorTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 0) {
            header
            if let crudError {
                errorBanner(crudError)
            }
            if appState.sessions.isEmpty {
                emptyState
            } else {
                List {
                    ForEach(appState.sessions) { session in
                        SessionRow(session: session)
                            .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                            .contentShape(Rectangle())
                            .onTapGesture {
                                appState.openConversation(session.id)
                            }
                            .contextMenu {
                                Button {
                                    renameTarget = session
                                } label: {
                                    Label("Rename", systemImage: "pencil")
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
                    }
                }
                .listStyle(.plain)
            }
        }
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
                message: Text("This terminates tmux session “\(session.name)”. Any unsaved work in the session is lost."),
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

    private var header: some View {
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
}

private struct SessionRow: View {
    let session: TmuxSession

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 0) {
                Circle()
                    .fill(session.status == .outputting ? Color.green : Color.gray.opacity(0.4))
                    .frame(width: 10, height: 10)
                    .padding(.top, 8)
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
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
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                ForEach(Array(session.preview.suffix(3).enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.system(size: 13, weight: .regular, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        }
    }
}

/// Modal sheet for entering a session name (used by both create and rename).
struct NameInputSheet: View {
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
