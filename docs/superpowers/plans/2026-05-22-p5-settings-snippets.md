# P5 — Settings Reorganization + Snippets Editor

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Reorganize the single-Form SettingsView into a two-level navigation (5 categories, iPhone NavigationStack / iPad NavigationSplitView per spec § 10). Extend the CustomKey editor with three new friendly templates — Snippet (string → UTF-8), Tmux Prefix combo, Ctrl combo — alongside the existing preset catalog + raw hex (spec § 5). Along the way, clean up post-P1 dead code (`inputText`, `sendInputToActiveTerminal`, `autoEnter`, orphan `InputTextView.swift`) since Settings is being rewritten anyway.

**Architecture:** Top-level `SettingsView` becomes a list of `NavigationLink` rows, one per category. Each push opens a focused detail view. iPad gets `NavigationSplitView` (sidebar + detail) automatically via `horizontalSizeClass`. Live-edit semantics (no draft/save) for everything except Server, which still requires explicit Apply & Reconnect (network-affecting changes need lifecycle).

**Tech Stack:** SwiftUI 17 (`NavigationStack`, `NavigationSplitView`, `Form`, `LabeledContent`, `Stepper`, `Picker`). No new dependencies.

**Spec:** [`docs/superpowers/specs/2026-05-21-mobile-input-and-scroll-design.md`](../specs/2026-05-21-mobile-input-and-scroll-design.md) — sections § 5 (snippets/macros), § 10 (settings reorg).

**Depends on:** P4 complete (`feature/ssh-direct-terminal` HEAD after `20644d8`).

---

## File Structure

**Created:**
- `ios/TmuxMobile/Views/Settings/SettingsServerView.swift` — host/port/user/password + Test connection + Apply & Reconnect.
- `ios/TmuxMobile/Views/Settings/SettingsDisplayView.swift` — gridColumns stepper, auto-scroll toggle.
- `ios/TmuxMobile/Views/Settings/SettingsInputView.swift` — speech locale picker.
- `ios/TmuxMobile/Views/Settings/SettingsShortcutsView.swift` — extracted CustomKey editor + extended AddCustomKeySheet with Snippet / Tmux Prefix / Ctrl combo templates.
- `ios/TmuxMobile/Views/Settings/SettingsAdvancedView.swift` — historyTail, maxWarmSessions, cache-dir size (placeholder for browser cache from P6).

**Modified:**
- `ios/TmuxMobile/Views/SettingsView.swift` — becomes the top-level category list (~80 lines). Adapts to iPad via NavigationSplitView.
- `ios/TmuxMobile/Models/AppState.swift` — remove `inputText`, `sendInputToActiveTerminal`. Dead code post-P1.
- `ios/TmuxMobile/Models/ConnectionConfig.swift` — remove `autoEnter` (also remove the test fixture reference in ModelTests).
- `ios/TmuxMobileTests/ModelTests.swift` — update existing JSON fixtures that referenced `autoEnter`.

**Deleted:**
- `ios/TmuxMobile/Views/InputTextView.swift` — orphan since P1.

**Untouched in P5**:
- All terminal/grid/voice/scroll plumbing from P1-P4.

---

## Build & Test Commands

```bash
cd /Users/ant/apple/ios && xcodegen generate

xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' build

xcodebuild test -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17'
```

---

## Tasks

### Task 1: Post-P1 dead-code cleanup

**Files:**
- Modify: `ios/TmuxMobile/Models/AppState.swift`
- Modify: `ios/TmuxMobile/Models/ConnectionConfig.swift`
- Modify: `ios/TmuxMobileTests/ModelTests.swift`
- Delete: `ios/TmuxMobile/Views/InputTextView.swift`

Clean up code that became unreferenced after P1's InputBar slim-down. Doing this first lets Settings refactor work on a clean baseline.

- [ ] **Step 1: Verify nothing references the dead symbols**

```bash
grep -rn "inputText\|sendInputToActiveTerminal\|autoEnter" ios/TmuxMobile/ ios/TmuxMobileTests/
grep -rn "InputTextView" ios/TmuxMobile/
```

`inputText` should appear only in AppState; `sendInputToActiveTerminal` only in AppState. `autoEnter` in ConnectionConfig + SettingsView toggle + ModelTests JSON fixture. `InputTextView` should appear only in its own file (orphan).

If any unexpected consumers are found (e.g. P4's voice overlay references inputText), STOP and report — leave them alone, they're not actually dead.

- [ ] **Step 2: Remove from AppState**

In `AppState.swift`, delete:

```swift
var inputText: String = ""
```

And:

```swift
func sendInputToActiveTerminal() {
    // ~10 lines
}
```

Also remove the `markCtrlAutoDisarmed` / `ctrlArmed` plumbing IF it's used only by the old InputBar text field. Grep first — Ctrl modifier is used by the special-keys row's Ctrl button to "arm" Ctrl-letter combos:

```bash
grep -rn "ctrlArmed\|markCtrlAutoDisarmed\|toggleCtrl" ios/TmuxMobile/
```

If those are referenced from InputBar (the slim version), KEEP them. If they're orphaned, delete. Likely kept — sticky-Ctrl is still a feature for the special-keys row.

- [ ] **Step 3: Remove autoEnter from ConnectionConfig**

Delete the property:

```swift
var autoEnter: Bool
```

Update `static let defaults` to drop the `autoEnter: true` argument.

Update the custom decoder — delete:

```swift
autoEnter = (try? c.decode(Bool.self, forKey: .autoEnter)) ?? d.autoEnter
```

Update the designated initializer signature — remove `autoEnter` from params.

Remove `case autoEnter` from `CodingKeys`.

- [ ] **Step 4: Update ModelTests JSON fixtures**

In `ModelTests.swift`, find any JSON literal containing `"autoEnter"` and remove that key (don't worry about asserting absence — the test just needs to remain syntactically valid JSON that successfully decodes).

- [ ] **Step 5: Remove SettingsView's autoEnter toggle**

In the existing `SettingsView.swift`, find:

```swift
Toggle("Auto-append Enter on send", isOn: $draft.autoEnter)
```

Delete that line. SettingsView gets fully replaced in Task 3, but for now don't break compilation.

- [ ] **Step 6: Delete InputTextView.swift**

```bash
cd /Users/ant/apple
git rm ios/TmuxMobile/Views/InputTextView.swift
cd ios && xcodegen generate
```

- [ ] **Step 7: Build + tests**

```bash
cd /Users/ant/apple/ios
xcodebuild test -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' 2>&1 | tail -10
```

Expected: TEST SUCCEEDED. If compile errors mention `autoEnter` somewhere unexpected, locate and remove.

- [ ] **Step 8: Commit**

```bash
cd /Users/ant/apple
git add -A ios/
git commit -m "ios: cleanup post-P1 dead code

After the P1 InputBar slim-down, these became unreferenced:
- AppState.inputText (composed text — now goes direct to PTY)
- AppState.sendInputToActiveTerminal (send button is gone)
- ConnectionConfig.autoEnter (no send buffer to append \r to)
- Views/InputTextView.swift (orphan UITextView wrapper)
- SettingsView's autoEnter toggle

Test fixtures updated to drop the autoEnter JSON key.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

### Task 2: Create the Settings/ subdirectory and split SettingsView into the top-level list

**Files:**
- Create: `ios/TmuxMobile/Views/Settings/` (directory)
- Modify: `ios/TmuxMobile/Views/SettingsView.swift`

The new top-level becomes a slim category list. Detail views come in T3-T7.

- [ ] **Step 1: Make the Settings/ directory**

```bash
mkdir -p /Users/ant/apple/ios/TmuxMobile/Views/Settings
```

- [ ] **Step 2: Replace SettingsView.swift with the top-level list**

Replace the entire content of `ios/TmuxMobile/Views/SettingsView.swift` with:

```swift
import SwiftUI

/// Top-level Settings view (spec § 10). Categorized two-level
/// navigation: each row pushes (iPhone NavigationStack) or shows in
/// the detail pane (iPad NavigationSplitView).
struct SettingsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass

    /// Which category is currently selected (iPad-only — drives the
    /// NavigationSplitView detail pane).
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
```

This won't compile yet because the detail views don't exist. T3-T7 create them.

- [ ] **Step 3: Build sanity (expect compile errors for missing detail views, that's fine)**

```bash
cd /Users/ant/apple/ios
xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' build 2>&1 | grep "SettingsView" | head -5
```

You'll see errors for `SettingsServerView` etc. — expected. Don't commit yet; fix after creating T3 view OR commit and proceed (subsequent tasks will fix).

For TDD-color and atomic commits, commit AFTER T3 unblocks the build. Skip the commit here.

- [ ] **Step 4: Skip commit** (build incomplete; bundled with T3)

---

### Task 3: SettingsServerView — host/port/user/password + Apply & Reconnect

**Files:**
- Create: `ios/TmuxMobile/Views/Settings/SettingsServerView.swift`

The Server tab. Network-affecting fields require explicit Apply & Reconnect (no live edit).

- [ ] **Step 1: Create the file**

```swift
import SwiftUI

/// Server connection settings (spec § 10). Network-affecting fields
/// require an explicit Apply & Reconnect — otherwise we'd silently
/// drop the user's PTYs mid-edit.
struct SettingsServerView: View {
    @Environment(AppState.self) private var appState

    @State private var draftHost: String = ""
    @State private var draftPort: Int = 22
    @State private var draftUsername: String = ""
    @State private var draftPassword: String = ""
    @State private var testing: Bool = false
    @State private var testResult: TestResult = .none
    @State private var initialised: Bool = false

    enum TestResult: Equatable {
        case none
        case success
        case failure(String)
    }

    private var hasUnsavedChanges: Bool {
        draftHost != appState.config.host ||
        draftPort != appState.config.port ||
        draftUsername != appState.config.username ||
        draftPassword != appState.currentPassword()
    }

    var body: some View {
        Form {
            Section("Connection") {
                LabeledContent("Host") {
                    TextField("192.168.1.10 or example.com", text: $draftHost)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .multilineTextAlignment(.trailing)
                }
                LabeledContent("Port") {
                    TextField("22", value: $draftPort, format: .number.grouping(.never))
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                }
                LabeledContent("Username") {
                    TextField("e.g. ant", text: $draftUsername)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .multilineTextAlignment(.trailing)
                }
                LabeledContent("Password") {
                    SecureField("••••••", text: $draftPassword)
                        .multilineTextAlignment(.trailing)
                }
            }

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
                .disabled(!isUsable || testing)
                if case .failure(let msg) = testResult {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            if hasUnsavedChanges {
                Section {
                    Button("Apply & Reconnect", action: applyAndReconnect)
                        .frame(maxWidth: .infinity)
                        .foregroundStyle(.tint)
                        .fontWeight(.semibold)
                        .disabled(!isUsable)
                }
            }
        }
        .navigationTitle("Server")
        .onAppear {
            if !initialised {
                draftHost = appState.config.host
                draftPort = appState.config.port
                draftUsername = appState.config.username
                draftPassword = appState.currentPassword()
                initialised = true
            }
        }
    }

    private var isUsable: Bool {
        !draftHost.trimmingCharacters(in: .whitespaces).isEmpty &&
        !draftUsername.trimmingCharacters(in: .whitespaces).isEmpty &&
        draftPort > 0 && draftPort < 65_536
    }

    private func runTest() {
        testing = true
        testResult = .none
        let savedConfig = appState.config
        let savedPassword = appState.currentPassword()
        var updated = appState.config
        updated.host = draftHost
        updated.port = draftPort
        updated.username = draftUsername
        appState.config = updated
        appState.savePassword(draftPassword)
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

    private func applyAndReconnect() {
        var updated = appState.config
        updated.host = draftHost
        updated.port = draftPort
        updated.username = draftUsername
        appState.config = updated
        appState.savePassword(draftPassword)
        Task {
            await appState.disconnect()
            await appState.connect()
        }
    }
}
```

If `appState.disconnect()` / `connect()` / `testConnection()` / `currentPassword()` / `savePassword(_:)` have different signatures, adapt. They were used by the old SettingsView — look at that for the exact API.

- [ ] **Step 2: Regenerate + build**

```bash
cd /Users/ant/apple/ios && xcodegen generate
xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' build 2>&1 | tail -10
```

Expected: still errors for the other 4 detail views (T4-T7). One of those iterations should bring the build green; if it doesn't fully green up, that's expected until T7.

- [ ] **Step 3: Commit (T2+T3 bundled)**

```bash
git add ios/TmuxMobile/Views/SettingsView.swift \
        ios/TmuxMobile/Views/Settings/SettingsServerView.swift \
        ios/TmuxMobile.xcodeproj
git commit -m "ios: settings — top-level category list + Server detail (spec § 10)

Top-level SettingsView is now a NavigationStack (iPhone) / SplitView
(iPad) with five categories. Server detail has the existing host /
port / user / password / test-connection plumbing, plus an explicit
Apply & Reconnect button that only appears when the drafts diverge
from saved state. Remaining detail views (Display / Input / Shortcuts
/ Advanced) come in T4-T7; build is intentionally red until they
land.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

### Task 4: SettingsDisplayView — grid columns + auto-scroll

**Files:**
- Create: `ios/TmuxMobile/Views/Settings/SettingsDisplayView.swift`

- [ ] **Step 1: Create the file**

```swift
import SwiftUI

/// Display settings (spec § 10): grid density + minor UI toggles.
struct SettingsDisplayView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var bindable = appState

        Form {
            Section {
                Stepper(value: Binding(
                    get: { bindable.config.gridColumns },
                    set: { newValue in
                        bindable.config.gridColumns = max(2, min(6, newValue))
                    }
                ), in: 2...6) {
                    HStack {
                        Text("Grid columns")
                        Spacer()
                        Text("\(bindable.config.gridColumns)")
                            .foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("Number of columns in the home grid (2-6). Pinch on the grid to change density.")
            }

            Section {
                Toggle("Auto-scroll to bottom", isOn: Binding(
                    get: { bindable.config.autoScrollToBottom },
                    set: { bindable.config.autoScrollToBottom = $0 }
                ))
            } footer: {
                Text("Automatically follow new lines as they arrive. If off, a \"new lines\" indicator appears when you scroll up.")
            }
        }
        .navigationTitle("Display")
    }
}
```

- [ ] **Step 2: Regenerate + build**

```bash
cd /Users/ant/apple/ios && xcodegen generate
xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' build 2>&1 | tail -5
```

Build still broken (3 more views needed).

- [ ] **Step 3: Commit**

```bash
git add ios/TmuxMobile/Views/Settings/SettingsDisplayView.swift ios/TmuxMobile.xcodeproj
git commit -m "ios: settings — Display detail (grid columns + auto-scroll)"
```

---

### Task 5: SettingsInputView — speech locale

**Files:**
- Create: `ios/TmuxMobile/Views/Settings/SettingsInputView.swift`

- [ ] **Step 1: Create the file**

```swift
import SwiftUI

/// Input settings (spec § 10): speech locale for left-edge voice
/// overlay (spec § 9).
struct SettingsInputView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var bindable = appState

        Form {
            Section {
                Picker("Speech locale", selection: Binding(
                    get: { bindable.config.speechLocale },
                    set: { bindable.config.speechLocale = $0 }
                )) {
                    Text("English (US)").tag("en-US")
                    Text("中文 (中国)").tag("zh-CN")
                }
            } footer: {
                Text("Locale used by the left-edge voice push-to-talk overlay.")
            }
        }
        .navigationTitle("Input")
    }
}
```

- [ ] **Step 2: Build + commit**

```bash
cd /Users/ant/apple/ios && xcodegen generate
xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' build 2>&1 | tail -5
git add ios/TmuxMobile/Views/Settings/SettingsInputView.swift ios/TmuxMobile.xcodeproj
git commit -m "ios: settings — Input detail (speech locale)"
```

---

### Task 6: SettingsShortcutsView — Custom keys editor + 3 new templates

**Files:**
- Create: `ios/TmuxMobile/Views/Settings/SettingsShortcutsView.swift`

Move the existing custom-keys editor from the old SettingsView into its own file. Then extend the AddCustomKeySheet's segmented picker with three new modes: **Snippet** (text → UTF-8), **Tmux Prefix combo** (Ctrl-B + letter), **Ctrl combo** (Ctrl + letter).

- [ ] **Step 1: Create the file with the migrated editor**

Write `SettingsShortcutsView.swift` based on the existing CustomKey editor (look at the old `SettingsView.swift.bak` if available — otherwise refer to the original code that lived in `inputBarKeysSection`). The new file should contain:

1. `SettingsShortcutsView` — the top-level Form with the list of keys + edit/reorder/reset buttons.
2. `AddCustomKeySheet` — the modal sheet with a segmented picker (now 5 modes).

The 5 modes:

```swift
enum Mode: String, CaseIterable, Identifiable {
    case preset    = "Common Keys"
    case snippet   = "Snippet"
    case tmuxCombo = "Tmux"
    case ctrlCombo = "Ctrl"
    case custom    = "Raw Bytes"
    var id: String { rawValue }
}
```

Add to `AddCustomKeySheet`:

**Snippet mode UI:**

```swift
if mode == .snippet {
    Section {
        LabeledContent("Label") {
            TextField("e.g. git status", text: $label)
                .multilineTextAlignment(.trailing)
        }
        LabeledContent("Text") {
            TextField("Characters sent to PTY", text: $snippetText)
                .multilineTextAlignment(.trailing)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
        }
        Toggle("Append Enter", isOn: $snippetAppendEnter)
    } footer: {
        Text("Sends the literal text bytes to the active terminal. \"Append Enter\" adds a newline after.")
    }
}
```

**Tmux combo mode UI:**

```swift
if mode == .tmuxCombo {
    Section {
        Picker("Letter", selection: $tmuxComboLetter) {
            ForEach(lettersAZ, id: \.self) { c in
                Text("Ctrl-B \(c)").tag(c)
            }
        }
    } footer: {
        Text("Tmux prefix + letter (Ctrl-B is 0x02). Label auto-generated as ⌃B \(tmuxComboLetter).")
    }
}
```

**Ctrl combo mode UI:**

```swift
if mode == .ctrlCombo {
    Section {
        Picker("Letter", selection: $ctrlComboLetter) {
            ForEach(lettersAZ, id: \.self) { c in
                Text("Ctrl-\(c)").tag(c)
            }
        }
    }
}
```

The new state variables on AddCustomKeySheet:

```swift
@State private var snippetText: String = ""
@State private var snippetAppendEnter: Bool = false
@State private var tmuxComboLetter: String = "A"
@State private var ctrlComboLetter: String = "A"

private let lettersAZ: [String] = (0..<26).map {
    String(Character(UnicodeScalar(UInt8(0x41 + $0))))
}
```

The new `add()` cases:

```swift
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
    case .snippet:
        let trimmedLabel = label.trimmingCharacters(in: .whitespaces)
        let trimmedText = snippetText  // preserve internal whitespace
        guard !trimmedLabel.isEmpty, !trimmedText.isEmpty else { return }
        var bytes = Array(trimmedText.utf8)
        if snippetAppendEnter { bytes.append(0x0D) }
        onAdd(CustomKey(label: trimmedLabel, bytes: bytes))
    case .tmuxCombo:
        let letter = tmuxComboLetter.uppercased()
        guard let asciiByte = letter.first?.asciiValue else { return }
        let bytes: [UInt8] = [0x02, asciiByte]
        onAdd(CustomKey(label: "⌃B \(letter)", bytes: bytes))
    case .ctrlCombo:
        let letter = ctrlComboLetter.uppercased()
        guard let asciiByte = letter.first?.asciiValue else { return }
        let ctrlByte = asciiByte - 0x40  // 'A' (0x41) → 0x01
        onAdd(CustomKey(label: "⌃\(letter)", bytes: [ctrlByte]))
    }
    dismiss()
}
```

The `canAdd`:

```swift
private var canAdd: Bool {
    switch mode {
    case .preset:    return selectedPreset != nil
    case .custom:    return parsedBytes != nil && !label.trimmingCharacters(in: .whitespaces).isEmpty
    case .snippet:   return !snippetText.isEmpty && !label.trimmingCharacters(in: .whitespaces).isEmpty
    case .tmuxCombo, .ctrlCombo: return true  // always have a default letter
    }
}
```

- [ ] **Step 2: Build + commit**

```bash
cd /Users/ant/apple/ios && xcodegen generate
xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' build 2>&1 | tail -5
git add ios/TmuxMobile/Views/Settings/SettingsShortcutsView.swift ios/TmuxMobile.xcodeproj
git commit -m "ios: settings — Shortcuts detail with Snippet/Tmux/Ctrl templates (§ 5)

Migrated the CustomKey editor from the old SettingsView into a focused
ShortcutsView. Extended AddCustomKeySheet's segmented picker from 2
modes to 5: Common Keys / Snippet / Tmux / Ctrl / Raw Bytes. Snippet
encodes a string as UTF-8 bytes with optional trailing newline. Tmux
mode auto-generates [0x02, letter]. Ctrl mode auto-generates the
control-letter byte. The two existing modes (preset catalog + raw hex)
are unchanged.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

### Task 7: SettingsAdvancedView — performance + cache

**Files:**
- Create: `ios/TmuxMobile/Views/Settings/SettingsAdvancedView.swift`

- [ ] **Step 1: Create the file**

```swift
import SwiftUI

/// Advanced settings (spec § 10): performance tunables + debug.
struct SettingsAdvancedView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var bindable = appState

        Form {
            Section {
                Stepper(value: Binding(
                    get: { bindable.config.historyTail },
                    set: { bindable.config.historyTail = $0 }
                ), in: 500...10_000, step: 500) {
                    HStack {
                        Text("History tail count")
                        Spacer()
                        Text("\(bindable.config.historyTail)")
                            .foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("Lines fetched from tmux when a session is first opened.")
            }

            Section {
                Stepper(value: Binding(
                    get: { bindable.config.maxWarmSessions },
                    set: { bindable.config.maxWarmSessions = $0 }
                ), in: 1...10) {
                    HStack {
                        Text("Max background sessions")
                        Spacer()
                        Text("\(bindable.config.maxWarmSessions)")
                            .foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("How many sessions to keep warm. Includes the foreground one. Oldest non-active warm session is evicted when the cap is exceeded.")
            }
        }
        .navigationTitle("Advanced")
    }
}
```

(No cache-purge button in P5 — that's part of P6 file-browser.)

- [ ] **Step 2: Build + tests**

```bash
cd /Users/ant/apple/ios && xcodegen generate
xcodebuild test -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' 2>&1 | tail -10
```

Expected: TEST SUCCEEDED. The build should now be GREEN — all five detail views exist.

- [ ] **Step 3: Commit**

```bash
git add ios/TmuxMobile/Views/Settings/SettingsAdvancedView.swift ios/TmuxMobile.xcodeproj
git commit -m "ios: settings — Advanced detail (historyTail + maxWarmSessions)"
```

---

### Task 8: End-to-end verification + README

- [ ] **Step 1: Clean build + tests**

```bash
cd /Users/ant/apple/ios
xcodebuild clean
xcodebuild test -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' 2>&1 | tail -10
```

Expected: TEST SUCCEEDED.

- [ ] **Step 2: Manual UI checklist**

1. Open Settings — see 5 category rows. ✅
2. Tap Server → host/port/user/password fields appear. Edit a field → Apply & Reconnect button appears. Tap it → reconnects. ✅
3. Display → adjust gridColumns stepper from 3 to 4 → home grid (after dismiss) shows 4 columns. ✅
4. Input → change locale → next voice push-to-talk uses the new locale. ✅
5. Shortcuts → list shows current custom keys. Tap Add → segmented picker shows 5 modes. Try each: Snippet (e.g. "git status\n"), Tmux (Ctrl-B + d), Ctrl (Ctrl-K). Each new key is added to the list. ✅
6. Advanced → bump historyTail to 5000 → next session opens with that limit. ✅
7. On iPad (or iPad simulator in Side-by-Side mode for regular size class), Settings opens as NavigationSplitView with sidebar + detail. ✅
8. All changes persist across app restart (UserDefaults). ✅

- [ ] **Step 3: Update README**

In `ios/README.md`, update the Views section:

```
│   ├── SettingsView.swift       top-level category list (NavigationStack/SplitView)
│   ├── Settings/
│   │   ├── SettingsServerView.swift     host/port/user/password + Apply & Reconnect
│   │   ├── SettingsDisplayView.swift    grid columns + auto-scroll
│   │   ├── SettingsInputView.swift      speech locale
│   │   ├── SettingsShortcutsView.swift  custom keys editor + Snippet/Tmux/Ctrl templates
│   │   └── SettingsAdvancedView.swift   historyTail + maxWarmSessions
```

Also remove the line that mentioned the deleted InputTextView.

Commit:

```bash
git add ios/README.md
git commit -m "docs: README — P5 settings reorganization"
```

---

## Done Criteria

- [ ] All 8 tasks complete.
- [ ] `xcodebuild test` is green.
- [ ] InputTextView.swift no longer exists.
- [ ] `grep -r inputText ios/TmuxMobile/Models/` returns nothing.
- [ ] `grep -r autoEnter ios/TmuxMobile/` returns nothing.
- [ ] All 5 SettingsX views exist and route from the top-level list.
- [ ] AddCustomKeySheet has 5 modes (preset, snippet, tmuxCombo, ctrlCombo, custom).

## Hand-off

After P5, the only remaining plan is **P6 — Server file browser** (separate spec at `docs/superpowers/specs/2026-05-21-server-file-browser-design.md`).
