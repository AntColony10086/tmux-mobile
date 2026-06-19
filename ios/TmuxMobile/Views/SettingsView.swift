import SwiftUI

/// Top-level Settings view. Categorized navigation: each row pushes a detail view.
struct SettingsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var selectedCategory: SettingsCategory? = .hosts

    enum SettingsCategory: String, Hashable, CaseIterable {
        case hosts, display, input, shortcuts, advanced

        var title: String {
            switch self {
            case .hosts:     return "Hosts"
            case .display:   return "Display"
            case .input:     return "Input"
            case .shortcuts: return "Shortcuts"
            case .advanced:  return "Advanced"
            }
        }

        var icon: String {
            switch self {
            case .hosts:     return "server.rack"
            case .display:   return "square.grid.3x3.fill"
            case .input:     return "keyboard"
            case .shortcuts: return "command.square.fill"
            case .advanced:  return "slider.horizontal.3"
            }
        }
    }

    var body: some View {
        if sizeClass == .regular {
            NavigationSplitView {
                sidebar
            } detail: {
                detail(for: selectedCategory ?? .hosts)
            }
            .navigationSplitViewStyle(.balanced)
        } else {
            NavigationStack {
                List {
                    ForEach(SettingsCategory.allCases, id: \.self) { cat in
                        NavigationLink(value: cat) {
                            row(for: cat)
                        }
                    }
                }
                .navigationTitle("Settings")
                .navigationDestination(for: SettingsCategory.self) { cat in
                    detail(for: cat)
                }
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var sidebar: some View {
        List(SettingsCategory.allCases, id: \.self, selection: $selectedCategory) { cat in
            row(for: cat)
        }
        .navigationTitle("Settings")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
    }

    private func row(for cat: SettingsCategory) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(cat.title).font(.body)
                Text(summary(for: cat))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: cat.icon)
                .frame(width: 24)
        }
    }

    private func summary(for cat: SettingsCategory) -> String {
        switch cat {
        case .hosts:
            let count = appState.savedHosts.count
            return count == 0 ? "No hosts" : "\(count) host\(count == 1 ? "" : "s")"
        case .display:
            return "Auto-scroll"
        case .input:
            return "Shortcut keys"
        case .shortcuts:
            return "\(appState.config.inputBarKeys.count) keys"
        case .advanced:
            return "History & cache"
        }
    }

    @ViewBuilder
    private func detail(for cat: SettingsCategory) -> some View {
        switch cat {
        case .hosts:     HostsSettingsView()
        case .display:   SettingsDisplayView()
        case .input:     SettingsInputView()
        case .shortcuts: SettingsShortcutsView()
        case .advanced:  SettingsAdvancedView()
        }
    }
}

/// Simple host list settings (view-only; editing is in HostEditorSheet).
private struct HostsSettingsView: View {
    @Environment(AppState.self) private var appState
    @State private var editingHost: SSHHost? = nil
    @State private var showEditor = false
    @State private var showAddEditor = false

    var body: some View {
        List {
            ForEach(appState.savedHosts) { host in
                Button {
                    editingHost = host
                    showEditor = true
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(host.label)
                            .foregroundStyle(.primary)
                        Text("\(host.username)@\(host.displayHost)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .onDelete { offsets in
                for idx in offsets {
                    appState.removeHost(appState.savedHosts[idx])
                }
            }

            Button {
                editingHost = nil
                showAddEditor = true
            } label: {
                Label("Add Host", systemImage: "plus")
            }
        }
        .navigationTitle("Hosts")
        .sheet(isPresented: $showEditor) {
            HostEditorSheet(host: editingHost) { host in
                if editingHost != nil {
                    appState.updateHost(host)
                } else {
                    appState.addHost(host)
                }
            }
        }
        .sheet(isPresented: $showAddEditor) {
            HostEditorSheet(host: nil) { host in
                appState.addHost(host)
            }
        }
    }
}
