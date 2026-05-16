import SwiftUI

/// Modal Settings sheet for connection + behaviour configuration.
struct SettingsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var draft: ConnectionConfig = .defaults
    @State private var passwordDraft: String = ""
    @State private var testResult: TestResult = .none
    @State private var testing: Bool = false
    @State private var showAddKeySheet: Bool = false
    @State private var editMode: EditMode = .inactive

    enum TestResult: Equatable {
        case none
        case success
        case failure(String)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Server") {
                    LabeledContent("Host") {
                        TextField("192.168.1.10 or example.com", text: $draft.host)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Port") {
                        TextField("22", value: $draft.port, format: .number.grouping(.never))
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Username") {
                        TextField("e.g. ant", text: $draft.username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Password") {
                        SecureField("••••••", text: $passwordDraft)
                            .multilineTextAlignment(.trailing)
                    }
                }

                Section("Behaviour") {
                    Stepper(value: $draft.historyTail, in: 500...10_000, step: 500) {
                        HStack {
                            Text("History tail count")
                            Spacer()
                            Text("\(draft.historyTail)")
                                .foregroundStyle(.secondary)
                        }
                    }
                    Picker("Speech locale", selection: $draft.speechLocale) {
                        Text("English (US)").tag("en-US")
                        Text("中文 (中国)").tag("zh-CN")
                    }
                    Toggle("Auto-append Enter on send", isOn: $draft.autoEnter)
                    Toggle("Auto-scroll to bottom", isOn: $draft.autoScrollToBottom)
                    Toggle("Tap text field shows keyboard", isOn: $draft.tapToShowKeyboard)
                }

                Section {
                    Stepper(value: $draft.maxWarmSessions, in: 1...10) {
                        HStack {
                            Text("Max background sessions")
                            Spacer()
                            Text("\(draft.maxWarmSessions)")
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("Background")
                } footer: {
                    Text("How many tmux sessions to keep warm in the background for instant switching. Includes the currently visible one. Oldest non-active warm sessions are dropped when the limit is exceeded.")
                }

                inputBarKeysSection

                Section {
                    Button(action: runTest) {
                        HStack {
                            if testing {
                                ProgressView().controlSize(.small)
                            }
                            Text(testing ? "Testing…" : "Test connection")
                            Spacer()
                            switch testResult {
                            case .none:
                                EmptyView()
                            case .success:
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                            case .failure:
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.red)
                            }
                        }
                    }
                    .disabled(!draft.isUsable || testing)
                    if case .failure(let msg) = testResult {
                        Text(msg)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
            .environment(\.editMode, $editMode)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        save()
                        dismiss()
                    }
                    .disabled(!draft.isUsable)
                }
            }
            .onAppear {
                draft = appState.config
                passwordDraft = appState.currentPassword()
            }
            .sheet(isPresented: $showAddKeySheet) {
                AddCustomKeySheet { key in
                    draft.inputBarKeys.append(key)
                }
            }
        }
    }

    @ViewBuilder
    private var inputBarKeysSection: some View {
        Section {
            ForEach($draft.inputBarKeys) { $key in
                HStack(spacing: 12) {
                    Text(key.label)
                        .font(.system(size: 14, weight: .medium, design: .monospaced))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color(.tertiarySystemFill))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                    Spacer()
                    Text(hexPreview(key.bytes))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
            }
            .onDelete { idx in
                draft.inputBarKeys.remove(atOffsets: idx)
            }
            .onMove { from, to in
                draft.inputBarKeys.move(fromOffsets: from, toOffset: to)
            }

            Button {
                showAddKeySheet = true
            } label: {
                Label("Add Key", systemImage: "plus.circle.fill")
            }

            Button {
                editMode = (editMode == .active ? .inactive : .active)
            } label: {
                Label(
                    editMode == .active ? "Done" : "Reorder / Delete",
                    systemImage: editMode == .active ? "checkmark" : "arrow.up.arrow.down"
                )
            }

            Button(role: .destructive) {
                draft.inputBarKeys = ConnectionConfig.defaultInputBarKeys
            } label: {
                Label("Reset to Defaults", systemImage: "arrow.counterclockwise")
            }
        } header: {
            Text("Input Bar Keys")
        } footer: {
            Text("Buttons shown above the text field. Each sends its raw bytes into the active terminal. Add anything from single control characters to full escape sequences (e.g. F5 = 1B 5B 31 35 7E).")
        }
    }

    private func hexPreview(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    private func save() {
        appState.config = draft
        appState.savePassword(passwordDraft)
        Task {
            await appState.disconnect()
            await appState.connect()
        }
    }

    private func runTest() {
        testing = true
        testResult = .none
        let savedConfig = appState.config
        let savedPassword = appState.currentPassword()
        appState.config = draft
        appState.savePassword(passwordDraft)
        Task {
            let result = await appState.testConnection()
            await MainActor.run {
                testing = false
                if let err = result {
                    testResult = .failure(err)
                    appState.config = savedConfig
                    appState.savePassword(savedPassword)
                } else {
                    testResult = .success
                }
            }
        }
    }
}

/// Modal sheet for adding a new key to the InputBar. User picks from a
/// catalog of common modifier+key combos for easy entry, or types raw hex
/// for anything not in the catalog.
private struct AddCustomKeySheet: View {
    let onAdd: (CustomKey) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var mode: Mode = .preset
    @State private var label: String = ""
    @State private var hexInput: String = ""
    @State private var selectedPreset: PresetKey? = nil

    enum Mode: String, CaseIterable, Identifiable {
        case preset = "Common Keys"
        case custom = "Raw Bytes"
        var id: String { rawValue }
    }

    private var parsedBytes: [UInt8]? {
        Self.parseHex(hexInput)
    }

    private var canAdd: Bool {
        switch mode {
        case .preset:
            return selectedPreset != nil
        case .custom:
            return parsedBytes != nil && !label.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("", selection: $mode) {
                    ForEach(Mode.allCases) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)

                if mode == .preset {
                    Section {
                        ForEach(PresetCategory.allCases) { cat in
                            DisclosureGroup(cat.title) {
                                ForEach(cat.keys) { p in
                                    Button {
                                        selectedPreset = p
                                    } label: {
                                        HStack {
                                            Text(p.label)
                                                .font(.system(size: 14, weight: .medium, design: .monospaced))
                                                .foregroundStyle(.primary)
                                            Spacer()
                                            Text(p.bytes.map { String(format: "%02X", $0) }.joined(separator: " "))
                                                .font(.caption.monospaced())
                                                .foregroundStyle(.secondary)
                                            if selectedPreset == p {
                                                Image(systemName: "checkmark")
                                                    .foregroundStyle(.tint)
                                            }
                                        }
                                    }
                                    .buttonStyle(.plain)
                                    .contentShape(Rectangle())
                                }
                            }
                        }
                    } footer: {
                        if let p = selectedPreset {
                            Text("Will add: \(p.label)")
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Section {
                        LabeledContent("Label") {
                            TextField("e.g. F5", text: $label)
                                .multilineTextAlignment(.trailing)
                                .autocorrectionDisabled(true)
                                .textInputAutocapitalization(.never)
                        }
                        TextField("Hex bytes (e.g. 1B 5B 31 35 7E)", text: $hexInput)
                            .font(.system(.body, design: .monospaced))
                            .autocorrectionDisabled(true)
                            .textInputAutocapitalization(.never)
                    } footer: {
                        if let bytes = parsedBytes {
                            Text("Will send \(bytes.count) byte\(bytes.count == 1 ? "" : "s")")
                                .foregroundStyle(.green)
                        } else if !hexInput.isEmpty {
                            Text("Invalid hex — use space- or comma-separated 2-digit hex")
                                .foregroundStyle(.red)
                        } else {
                            Text("Use this for sequences not in the catalog. Each byte is two hex digits, separated by spaces.")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("Add Key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { add() }
                        .disabled(!canAdd)
                }
            }
        }
    }

    private func add() {
        switch mode {
        case .preset:
            guard let p = selectedPreset else { return }
            onAdd(CustomKey(label: p.label, bytes: p.bytes, isCtrlModifier: p.isCtrlModifier))
        case .custom:
            guard let bytes = parsedBytes else { return }
            let trimmed = label.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return }
            onAdd(CustomKey(label: trimmed, bytes: bytes))
        }
        dismiss()
    }

    /// Parses "1B 5B 41" or "1b,5b,41" or "0x1B 0x5B 0x41" etc into bytes.
    /// Returns nil on any malformed input.
    static func parseHex(_ s: String) -> [UInt8]? {
        let cleaned = s
            .replacingOccurrences(of: "0x", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: ",", with: " ")
        let parts = cleaned.split(whereSeparator: { $0.isWhitespace })
        guard !parts.isEmpty else { return nil }
        var out: [UInt8] = []
        for p in parts {
            guard let v = UInt8(p, radix: 16) else { return nil }
            out.append(v)
        }
        return out
    }
}

private struct PresetKey: Identifiable, Hashable {
    var label: String
    var bytes: [UInt8]
    var isCtrlModifier: Bool = false
    var id: String { label }
}

private enum PresetCategory: CaseIterable, Identifiable {
    case basics
    case arrows
    case nav
    case ctrl
    case function

    var id: String { title }
    var title: String {
        switch self {
        case .basics: return "Basics"
        case .arrows: return "Arrows"
        case .nav: return "Navigation"
        case .ctrl: return "Ctrl + Letter"
        case .function: return "Function (F1–F12)"
        }
    }
    var keys: [PresetKey] {
        switch self {
        case .basics:
            return [
                PresetKey(label: "Esc", bytes: [0x1B]),
                PresetKey(label: "Tab", bytes: [0x09]),
                PresetKey(label: "Ctrl", bytes: [], isCtrlModifier: true),
                PresetKey(label: "Enter", bytes: [0x0D]),
                PresetKey(label: "Space", bytes: [0x20]),
                PresetKey(label: "Backspace", bytes: [0x7F]),
                PresetKey(label: "Delete", bytes: [0x1B, 0x5B, 0x33, 0x7E]),
            ]
        case .arrows:
            return [
                PresetKey(label: "←", bytes: [0x1B, 0x5B, 0x44]),
                PresetKey(label: "↓", bytes: [0x1B, 0x5B, 0x42]),
                PresetKey(label: "↑", bytes: [0x1B, 0x5B, 0x41]),
                PresetKey(label: "→", bytes: [0x1B, 0x5B, 0x43]),
            ]
        case .nav:
            return [
                PresetKey(label: "Home", bytes: [0x1B, 0x4F, 0x48]),
                PresetKey(label: "End", bytes: [0x1B, 0x4F, 0x46]),
                PresetKey(label: "PgUp", bytes: [0x1B, 0x5B, 0x35, 0x7E]),
                PresetKey(label: "PgDn", bytes: [0x1B, 0x5B, 0x36, 0x7E]),
                PresetKey(label: "S-PgUp", bytes: [0x1B, 0x5B, 0x35, 0x3B, 0x32, 0x7E]),
                PresetKey(label: "S-PgDn", bytes: [0x1B, 0x5B, 0x36, 0x3B, 0x32, 0x7E]),
                PresetKey(label: "S-Tab", bytes: [0x1B, 0x5B, 0x5A]),
            ]
        case .ctrl:
            // Ctrl-A through Ctrl-Z generate bytes 0x01 through 0x1A.
            return (0..<26).map { i in
                let letter = Character(UnicodeScalar(UInt8(0x41 + i)))
                return PresetKey(label: "⌃\(letter)", bytes: [UInt8(i + 1)])
            }
        case .function:
            return [
                PresetKey(label: "F1", bytes: [0x1B, 0x4F, 0x50]),
                PresetKey(label: "F2", bytes: [0x1B, 0x4F, 0x51]),
                PresetKey(label: "F3", bytes: [0x1B, 0x4F, 0x52]),
                PresetKey(label: "F4", bytes: [0x1B, 0x4F, 0x53]),
                PresetKey(label: "F5", bytes: [0x1B, 0x5B, 0x31, 0x35, 0x7E]),
                PresetKey(label: "F6", bytes: [0x1B, 0x5B, 0x31, 0x37, 0x7E]),
                PresetKey(label: "F7", bytes: [0x1B, 0x5B, 0x31, 0x38, 0x7E]),
                PresetKey(label: "F8", bytes: [0x1B, 0x5B, 0x31, 0x39, 0x7E]),
                PresetKey(label: "F9", bytes: [0x1B, 0x5B, 0x32, 0x30, 0x7E]),
                PresetKey(label: "F10", bytes: [0x1B, 0x5B, 0x32, 0x31, 0x7E]),
                PresetKey(label: "F11", bytes: [0x1B, 0x5B, 0x32, 0x33, 0x7E]),
                PresetKey(label: "F12", bytes: [0x1B, 0x5B, 0x32, 0x34, 0x7E]),
            ]
        }
    }
}
