import SwiftUI

/// Shortcuts detail (spec § 5 + § 10): edit the special-keys row
/// shown at the bottom of the active terminal. Five modes for adding
/// a new key — Common Keys preset / Snippet / Tmux Prefix combo /
/// Ctrl combo / Raw Bytes.
struct SettingsShortcutsView: View {
    @Environment(AppState.self) private var appState

    @State private var showAddKeySheet: Bool = false
    @State private var editMode: EditMode = .inactive

    var body: some View {
        @Bindable var bindable = appState

        Form {
            Section {
                ForEach($bindable.config.inputBarKeys) { $key in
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
                    bindable.config.inputBarKeys.remove(atOffsets: idx)
                }
                .onMove { from, to in
                    bindable.config.inputBarKeys.move(fromOffsets: from, toOffset: to)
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
                    bindable.config.inputBarKeys = ConnectionConfig.defaultInputBarKeys
                } label: {
                    Label("Reset to Defaults", systemImage: "arrow.counterclockwise")
                }
            } footer: {
                Text("Buttons shown above the active terminal. Each sends its raw bytes into the active terminal when tapped.")
            }
        }
        .navigationTitle("Shortcuts")
        .environment(\.editMode, $editMode)
        .sheet(isPresented: $showAddKeySheet) {
            AddCustomKeySheet { key in
                bindable.config.inputBarKeys.append(key)
            }
        }
    }

    private func hexPreview(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    }
}

// MARK: - Add custom key sheet

/// Sheet for adding a new key to the InputBar. Five modes:
/// - Common Keys: preset catalog (Esc, Tab, arrows, ⌃A–⌃Z, F1–F12…)
/// - Snippet: a string sent as UTF-8 bytes, optional trailing Enter
/// - Tmux: Ctrl-B + letter (the tmux prefix), e.g. ⌃B d (detach)
/// - Ctrl: Ctrl + letter, e.g. ⌃C, ⌃Z
/// - Raw Bytes: hex input for anything not in the catalog
struct AddCustomKeySheet: View {
    let onAdd: (CustomKey) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var mode: Mode = .preset

    // Mode-specific state
    @State private var label: String = ""
    @State private var selectedPreset: PresetKey? = nil
    @State private var snippetText: String = ""
    @State private var snippetAppendEnter: Bool = false
    @State private var tmuxComboLetter: String = "a"
    @State private var ctrlComboLetter: String = "A"
    @State private var hexInput: String = ""

    enum Mode: String, CaseIterable, Identifiable {
        case preset    = "Common"
        case snippet   = "Snippet"
        case tmuxCombo = "Tmux"
        case ctrlCombo = "Ctrl"
        case custom    = "Raw"
        var id: String { rawValue }
    }

    private let lettersAZ: [String] = (0..<26).map {
        String(Character(UnicodeScalar(UInt8(0x41 + $0))))
    }
    private let lettersaz: [String] = (0..<26).map {
        String(Character(UnicodeScalar(UInt8(0x61 + $0))))
    }

    private var parsedBytes: [UInt8]? {
        Self.parseHex(hexInput)
    }

    private var canAdd: Bool {
        switch mode {
        case .preset:
            return selectedPreset != nil
        case .snippet:
            return !snippetText.isEmpty &&
                !label.trimmingCharacters(in: .whitespaces).isEmpty
        case .tmuxCombo, .ctrlCombo:
            return true  // always have a default letter
        case .custom:
            return parsedBytes != nil &&
                !label.trimmingCharacters(in: .whitespaces).isEmpty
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

                switch mode {
                case .preset:    presetSection
                case .snippet:   snippetSection
                case .tmuxCombo: tmuxSection
                case .ctrlCombo: ctrlSection
                case .custom:    customSection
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

    @ViewBuilder
    private var presetSection: some View {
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
    }

    @ViewBuilder
    private var snippetSection: some View {
        Section {
            LabeledContent("Label") {
                TextField("e.g. git status", text: $label)
                    .multilineTextAlignment(.trailing)
                    .autocorrectionDisabled(true)
                    .textInputAutocapitalization(.never)
            }
            LabeledContent("Text") {
                TextField("Characters sent to terminal", text: $snippetText)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
            }
            Toggle("Append Enter", isOn: $snippetAppendEnter)
        } footer: {
            Text("Sends the literal text bytes when tapped. \"Append Enter\" adds a newline (0x0D) at the end.")
        }
    }

    @ViewBuilder
    private var tmuxSection: some View {
        Section {
            Picker("Letter", selection: $tmuxComboLetter) {
                Section("Lowercase") {
                    ForEach(lettersaz, id: \.self) { c in
                        Text("Ctrl-B \(c)").tag(c)
                    }
                }
                Section("Uppercase") {
                    ForEach(lettersAZ, id: \.self) { c in
                        Text("Ctrl-B \(c)").tag(c)
                    }
                }
            }
            .pickerStyle(.wheel)
        } footer: {
            Text("Tmux prefix (Ctrl-B, byte 0x02) followed by the letter. Label is auto-set to \"⌃B \(tmuxComboLetter)\". Lowercase and uppercase are distinct keys in tmux.")
        }
    }

    @ViewBuilder
    private var ctrlSection: some View {
        Section {
            Picker("Letter", selection: $ctrlComboLetter) {
                ForEach(lettersAZ, id: \.self) { c in
                    Text("Ctrl-\(c)").tag(c)
                }
            }
            .pickerStyle(.wheel)
        } footer: {
            Text("Ctrl + letter as a single byte (Ctrl-A = 0x01, Ctrl-Z = 0x1A). Label is auto-set to \"⌃\(ctrlComboLetter)\".")
        }
    }

    @ViewBuilder
    private var customSection: some View {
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
                Text("For sequences not in the catalog. Two hex digits per byte, space- or comma-separated.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func add() {
        switch mode {
        case .preset:
            guard let p = selectedPreset else { return }
            onAdd(CustomKey(label: p.label, bytes: p.bytes, isCtrlModifier: p.isCtrlModifier))
        case .snippet:
            let trimmedLabel = label.trimmingCharacters(in: .whitespaces)
            guard !trimmedLabel.isEmpty, !snippetText.isEmpty else { return }
            var bytes = Array(snippetText.utf8)
            if snippetAppendEnter { bytes.append(0x0D) }
            onAdd(CustomKey(label: trimmedLabel, bytes: bytes))
        case .tmuxCombo:
            // Preserve case: tmux distinguishes lowercase/uppercase keys.
            guard let asciiByte = tmuxComboLetter.first?.asciiValue else { return }
            onAdd(CustomKey(label: "⌃B \(tmuxComboLetter)", bytes: [0x02, asciiByte]))
        case .ctrlCombo:
            let letter = ctrlComboLetter.uppercased()
            guard let asciiByte = letter.first?.asciiValue else { return }
            let ctrlByte = asciiByte - 0x40   // 'A' (0x41) -> 0x01
            onAdd(CustomKey(label: "⌃\(letter)", bytes: [ctrlByte]))
        case .custom:
            guard let bytes = parsedBytes else { return }
            let trimmed = label.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return }
            onAdd(CustomKey(label: trimmed, bytes: bytes))
        }
        dismiss()
    }

    /// Parses "1B 5B 41" or "1b,5b,41" or "0x1B 0x5B 0x41" etc into bytes.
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

// MARK: - Preset catalog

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
        case .basics:   return "Basics"
        case .arrows:   return "Arrows"
        case .nav:      return "Navigation"
        case .ctrl:     return "Ctrl + Letter"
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
            return (0..<26).map { i in
                let letter = Character(UnicodeScalar(UInt8(0x41 + i)))
                return PresetKey(label: "⌃\(letter)", bytes: [UInt8(i + 1)])
            }
        case .function:
            return [
                PresetKey(label: "F1",  bytes: [0x1B, 0x4F, 0x50]),
                PresetKey(label: "F2",  bytes: [0x1B, 0x4F, 0x51]),
                PresetKey(label: "F3",  bytes: [0x1B, 0x4F, 0x52]),
                PresetKey(label: "F4",  bytes: [0x1B, 0x4F, 0x53]),
                PresetKey(label: "F5",  bytes: [0x1B, 0x5B, 0x31, 0x35, 0x7E]),
                PresetKey(label: "F6",  bytes: [0x1B, 0x5B, 0x31, 0x37, 0x7E]),
                PresetKey(label: "F7",  bytes: [0x1B, 0x5B, 0x31, 0x38, 0x7E]),
                PresetKey(label: "F8",  bytes: [0x1B, 0x5B, 0x31, 0x39, 0x7E]),
                PresetKey(label: "F9",  bytes: [0x1B, 0x5B, 0x32, 0x30, 0x7E]),
                PresetKey(label: "F10", bytes: [0x1B, 0x5B, 0x32, 0x31, 0x7E]),
                PresetKey(label: "F11", bytes: [0x1B, 0x5B, 0x32, 0x33, 0x7E]),
                PresetKey(label: "F12", bytes: [0x1B, 0x5B, 0x32, 0x34, 0x7E]),
            ]
        }
    }
}
