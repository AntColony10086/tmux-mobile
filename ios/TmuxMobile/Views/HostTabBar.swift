import SwiftUI

/// Horizontal tab bar shown between capsule title and terminal when a host
/// has multiple open tabs. Similar to Safari tabs on iPhone.
struct HostTabBar: View {
    @Environment(AppState.self) private var appState

    let hostId: UUID

    @State private var renameTab: SSHTab? = nil
    @State private var deleteConfirmTab: SSHTab? = nil

    private var hostTabs: [SSHTab] {
        appState.tabs(for: hostId)
    }

    private var activeTabId: UUID? {
        appState.activeKey?.directTabId
    }

    var body: some View {
        if hostTabs.isEmpty { EmptyView() }

        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(hostTabs) { tab in
                    tabCapsule(tab)
                }

                // New tab button
                Button {
                    Haptics.tap()
                    if let host = appState.host(for: hostId) {
                        appState.openAndEnterNewTab(for: host)
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 32, height: 32)
                        .background(Color(.tertiarySystemFill))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
        }
        .background(Color(.systemBackground))
        .sheet(item: $renameTab) { tab in
            TabRenameSheet(tab: tab) { newName in
                appState.renameTab(tab, to: newName)
            }
        }
        .alert("Close Tab?", isPresented: Binding(
            get: { deleteConfirmTab != nil },
            set: { if !$0 { deleteConfirmTab = nil } }
        )) {
            Button("Close", role: .destructive) {
                if let tab = deleteConfirmTab {
                    appState.closeTab(tab)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let tab = deleteConfirmTab {
                Text("Close tab \"\(tab.label)\"?")
            }
        }
        .overlay(alignment: .bottom) {
            Divider()
        }
    }

    private func tabCapsule(_ tab: SSHTab) -> some View {
        let isActive = tab.id == activeTabId

        return Button {
            Haptics.tap()
            appState.switchToTab(tab)
        } label: {
            Text(tab.label)
                .font(.system(size: 13, weight: isActive ? .semibold : .regular))
                .lineLimit(1)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(isActive ? Color.accentColor : Color(.tertiarySystemFill))
                .foregroundStyle(isActive ? .white : .primary)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                renameTab = tab
            } label: {
                Label("Rename", systemImage: "pencil")
            }
            Button(role: .destructive) {
                deleteConfirmTab = tab
            } label: {
                Label("Close", systemImage: "xmark")
            }
        }
    }
}

/// Small rename sheet for a tab.
private struct TabRenameSheet: View {
    @Environment(\.dismiss) private var dismiss
    let tab: SSHTab
    let onRename: (String) -> Void

    @State private var name: String = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                TextField("Tab name", text: $name)
                    .focused($focused)
                    .onSubmit { commit() }
            }
            .navigationTitle("Rename Tab")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { commit() }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                name = tab.label
                focused = true
            }
        }
    }

    private func commit() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty {
            onRename(trimmed)
        }
        dismiss()
    }
}
