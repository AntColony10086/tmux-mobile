import SwiftUI

/// Top-level Settings view (spec § 10). Categorized two-level
/// navigation: each row pushes (iPhone NavigationStack) or shows in
/// the detail pane (iPad NavigationSplitView).
struct SettingsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var selectedCategory: SettingsCategory? = .server

    enum SettingsCategory: String, Hashable, CaseIterable {
        case server, display, input, shortcuts, advanced

        var title: String {
            switch self {
            case .server:    return "Server"
            case .display:   return "Display"
            case .input:     return "Input"
            case .shortcuts: return "Shortcuts"
            case .advanced:  return "Advanced"
            }
        }

        var icon: String {
            switch self {
            case .server:    return "server.rack"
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
                detail(for: selectedCategory ?? .server)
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
        case .server:
            let u = appState.config.username
            let h = appState.config.host
            if u.isEmpty || h.isEmpty { return "Not configured" }
            return "\(u)@\(h)"
        case .display:
            return "\(appState.config.gridColumns) columns"
        case .input:
            return appState.config.speechLocale
        case .shortcuts:
            return "\(appState.config.inputBarKeys.count) keys"
        case .advanced:
            return "Performance & cache"
        }
    }

    @ViewBuilder
    private func detail(for cat: SettingsCategory) -> some View {
        switch cat {
        case .server:    SettingsServerView()
        case .display:   SettingsDisplayView()
        case .input:     SettingsInputView()
        case .shortcuts: SettingsShortcutsView()
        case .advanced:  SettingsAdvancedView()
        }
    }
}
