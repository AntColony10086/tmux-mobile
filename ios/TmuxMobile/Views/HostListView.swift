import SwiftUI

/// Home screen listing saved SSH hosts. Tapping a host connects to it.
/// Long-press to edit, swipe left to delete.
struct HostListView: View {
    @Environment(AppState.self) private var appState

    @State private var showHostEditor = false
    @State private var editingHost: SSHHost? = nil
    @State private var deleteConfirmHost: SSHHost? = nil

    var body: some View {
        VStack(spacing: 0) {
            if appState.savedHosts.isEmpty {
                emptyState
            } else {
                hostList
            }
        }
        .sheet(isPresented: $showHostEditor) {
            HostEditorSheet(host: editingHost) { host in
                if let existing = editingHost {
                    appState.updateHost(host)
                } else {
                    appState.addHost(host)
                }
            }
        }
        .alert("Delete Host?", isPresented: Binding(
            get: { deleteConfirmHost != nil },
            set: { if !$0 { deleteConfirmHost = nil } }
        )) {
            Button("Delete", role: .destructive) {
                if let host = deleteConfirmHost {
                    appState.removeHost(host)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let host = deleteConfirmHost {
                Text("Remove \"\(host.label)\" and all its open tabs?")
            }
        }
    }

    // MARK: - Empty state

    private var emptyState: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "rectangle.connected.to.line.below")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
            Text("No Saved Hosts")
                .font(.title3.weight(.semibold))
            Text("Add an SSH host to get started.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button {
                editingHost = nil
                showHostEditor = true
            } label: {
                Label("Add Host", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            Spacer()
        }
    }

    // MARK: - Host list

    private var hostList: some View {
        List {
            ForEach(appState.savedHosts) { host in
                HostRow(host: host)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        Haptics.tap()
                        appState.connectToHost(host)
                    }
                    .contextMenu {
                        Button {
                            editingHost = host
                            showHostEditor = true
                        } label: {
                            Label("Edit", systemImage: "pencil")
                        }
                        Button(role: .destructive) {
                            deleteConfirmHost = host
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            deleteConfirmHost = host
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
            }
        }
        .listStyle(.plain)
    }
}

/// A single host row in the home list.
private struct HostRow: View {
    let host: SSHHost

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "rectangle.connected.to.line.below")
                .font(.title3)
                .foregroundStyle(.blue)
                .frame(width: 32)

            VStack(alignment: .leading, spacing: 2) {
                Text(host.label)
                    .font(.body.weight(.medium))
                Text("\(host.username)@\(host.displayHost)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 4)
    }
}
