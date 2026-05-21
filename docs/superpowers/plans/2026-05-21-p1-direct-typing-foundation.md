# P1 — Direct-Typing Foundation Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Restore SwiftTerm's native iOS path so the user types directly into the PTY (shell autocomplete works), slim the InputBar to keyboard-toggle + special keys, and float a paperclip chrome circle next to the capsule for file upload.

**Architecture:** Three structural changes:
1. Delete the `NoFocusTerminalView` subclass — `SwiftTerm.TerminalView` is now the real view, can become first responder when the user taps the terminal area.
2. Slim `InputBar.swift` from ~528 lines down to ~80 — keep keyboard toggle + special keys row, delete text field / mic / send / expand / voice strip / all related state and modifiers.
3. Add a 36pt floating "Dynamic Island"-style paperclip circle next to `CapsuleTitleBar` as the new home for file-upload entry. Plus capsule auto-collapse when soft keyboard is up.

**Tech Stack:** SwiftUI (iOS 17+), UIKit `UIResponder` first-responder API, `KeyboardObserver` (already in `InputBar.swift`), `SwiftTerm.TerminalView` (UIScrollView subclass + `UIKeyInput`). Project built via `xcodegen` → `xcodebuild` (`ios/project.yml` → `ios/TmuxMobile.xcodeproj`). Tests via `xcodebuild test`.

**Spec:** [`docs/superpowers/specs/2026-05-21-mobile-input-and-scroll-design.md`](../specs/2026-05-21-mobile-input-and-scroll-design.md) — sections § 1, § 3, § 4, § 4b.

**Note on parallelism:** The user is OK with Codex MCP (`mcp__codex__codex`) handling some of these edits in parallel — particularly the InputBar slim-down (Tasks 4-8) which are mechanical deletions. The implementing agent should verify Codex's output against this plan's expected diffs before committing.

---

## File Structure

**Modified:**
- `ios/TmuxMobile/Models/ConnectionConfig.swift` — add `Enter` to `defaultInputBarKeys`
- `ios/TmuxMobile/Models/AppState.swift` — add `focusKeyboardRequested` / `dismissKeyboardRequested` closure plumbing per active session
- `ios/TmuxMobile/Networking/TerminalSession.swift` — expose `requestFocus()` / `requestUnfocus()` callbacks
- `ios/TmuxMobile/Views/TerminalHostView.swift` — delete `NoFocusTerminalView` subclass; wire focus-request callbacks
- `ios/TmuxMobile/Views/InputBar.swift` — major slim-down (~528 lines → ~80 lines)
- `ios/TmuxMobile/Views/DrawerListView.swift` — capsule auto-collapse on keyboard; mount the new paperclip chrome
- `ios/TmuxMobile/Views/CapsuleTitleBar.swift` — leave untouched (chrome lives outside it)
- `ios/TmuxMobileTests/ModelTests.swift` — add test asserting `Enter` is in default keys

**Created:**
- `ios/TmuxMobile/Views/CapsulePaperclipButton.swift` — the 36pt floating circle + tap handler that resolves cwd and presents file importer

**Untouched in P1** (changes deferred to later plans):
- `Views/InputTextView.swift` — still on disk, no consumers after this plan; deletion deferred to P3 cleanup
- `Voice/SpeechRecognizer.swift` — used by the bottom mic (gone in P1), but the file stays for P4 left-edge voice
- `Views/ArcSwitcherOverlay.swift`, `ArcSwitcherModel.swift`, `ScrollbackWheelOverlay.swift` — all deleted in later plans
- `disabled(appState.arcPreviewKey != nil)` modifier on InputBar — kept for P1 since `arcPreviewKey` still exists; removed in P3 when ArcSwitcher dies

---

## Build & Test Commands

Run from `/Users/ant/apple/ios/` unless otherwise noted.

**Regenerate Xcode project after adding/removing files:**
```bash
xcodegen generate
```

**Compile-only quick check (uses bundled Swift toolchain, avoids the broken Metal symlink issue noted in `ios/README.md`):**
```bash
/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift build \
  --triple arm64-apple-ios17.0-simulator
```

**Full build via xcodebuild:**
```bash
xcodebuild \
  -project TmuxMobile.xcodeproj \
  -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 15' \
  build
```

**Tests:**
```bash
xcodebuild test \
  -project TmuxMobile.xcodeproj \
  -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 15'
```

If `xcodebuild` fails at "Could not initialize build system / Metal.xctoolchain", run the fix from `ios/README.md`:
```bash
sudo xcodebuild -runFirstLaunch
```

Then re-run the build.

---

## Tasks

### Task 1: Add Enter to default special keys

**Files:**
- Modify: `ios/TmuxMobile/Models/ConnectionConfig.swift`
- Modify: `ios/TmuxMobileTests/ModelTests.swift`

`Enter` is the most common send action in shells, and in direct-typing mode users often hide the keyboard while watching output but still want to confirm a prompt. Bake it into the default special keys so new installs get it for free.

- [ ] **Step 1: Write the failing test**

Add to the end of `ios/TmuxMobileTests/ModelTests.swift`:

```swift
func testDefaultInputBarKeysIncludesEnter() {
    let defaults = ConnectionConfig.defaultInputBarKeys
    let enterKey = defaults.first(where: { $0.label == "Enter" })
    XCTAssertNotNil(enterKey, "Enter should be in default special keys")
    XCTAssertEqual(enterKey?.bytes, [0x0D], "Enter byte should be 0x0D (CR)")
}
```

- [ ] **Step 2: Run test to verify it fails**

```bash
xcodebuild test \
  -project TmuxMobile.xcodeproj \
  -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 15' \
  -only-testing:TmuxMobileTests/ModelTests/testDefaultInputBarKeysIncludesEnter
```

Expected: FAIL with `XCTAssertNotNil failed: Enter should be in default special keys`.

- [ ] **Step 3: Add Enter to the defaults**

In `ios/TmuxMobile/Models/ConnectionConfig.swift`, find:

```swift
static let defaultInputBarKeys: [CustomKey] = [
    CustomKey(label: "Esc", bytes: [0x1B]),
    CustomKey(label: "Tab", bytes: [0x09]),
    CustomKey(label: "⌫", bytes: [0x7F]),
    CustomKey(label: "Ctrl", bytes: [], isCtrlModifier: true),
```

Insert one line after `Tab`:

```swift
static let defaultInputBarKeys: [CustomKey] = [
    CustomKey(label: "Esc", bytes: [0x1B]),
    CustomKey(label: "Tab", bytes: [0x09]),
    CustomKey(label: "Enter", bytes: [0x0D]),
    CustomKey(label: "⌫", bytes: [0x7F]),
    CustomKey(label: "Ctrl", bytes: [], isCtrlModifier: true),
```

- [ ] **Step 4: Run test to verify it passes**

```bash
xcodebuild test \
  -project TmuxMobile.xcodeproj \
  -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 15' \
  -only-testing:TmuxMobileTests/ModelTests/testDefaultInputBarKeysIncludesEnter
```

Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add ios/TmuxMobile/Models/ConnectionConfig.swift ios/TmuxMobileTests/ModelTests.swift
git commit -m "ios: add Enter to default special keys

Direct-typing mode (per spec § 4) often has the soft keyboard hidden
while the user watches output. Enter as a special-key tap lets them
confirm prompts without summoning the keyboard.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

### Task 2: Expose focus-request callbacks on TerminalSession

**Files:**
- Modify: `ios/TmuxMobile/Networking/TerminalSession.swift`

`TerminalHostView` will register a callback so the rest of the app (specifically the InputBar's keyboard-toggle button in Task 8) can ask "this session's terminal view, please become / resign first responder." We add the callback now so it's in place when the host view's wiring catches up.

- [ ] **Step 1: Read the current TerminalSession to know where to add fields**

```bash
grep -n "class TerminalSession\|var onBytes" ios/TmuxMobile/Networking/TerminalSession.swift
```

Locate the class declaration (likely near the top) and the existing `onBytes` callback property — the new fields belong right next to `onBytes`.

- [ ] **Step 2: Add the two callback properties**

Just below the existing `var onBytes: ((Data) -> Void)?` line (or equivalent — adjust the location if the property naming differs), add:

```swift
/// Called by the InputBar's keyboard-toggle button when it wants the
/// terminal view to capture focus (and thus summon the soft keyboard).
/// Wired by `TerminalHostView.makeUIView`. Default no-op so the
/// session can be constructed before its view is attached.
var requestFocus: () -> Void = {}

/// Mirror of `requestFocus` for dismissing the keyboard. Calls
/// `resignFirstResponder` on the terminal view.
var requestUnfocus: () -> Void = {}
```

- [ ] **Step 3: Compile-check**

```bash
/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift build \
  --triple arm64-apple-ios17.0-simulator
```

Expected: clean build (no warnings, no errors).

- [ ] **Step 4: Commit**

```bash
git add ios/TmuxMobile/Networking/TerminalSession.swift
git commit -m "ios: TerminalSession — add requestFocus / requestUnfocus closures

The keyboard toggle button needs a way to drive first-responder on the
active session's terminal view. Wired in TerminalHostView in the next
task.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

### Task 3: Delete NoFocusTerminalView; wire focus-request callbacks

**Files:**
- Modify: `ios/TmuxMobile/Views/TerminalHostView.swift`

The current `NoFocusTerminalView` subclass overrides `canBecomeFirstResponder` to `false` so SwiftTerm never grabs focus from InputBar's text view. With the new spec (§ 1), SwiftTerm IS the input target — direct typing. Delete the subclass, use `TerminalView` directly, and connect the session's focus callbacks to the view.

- [ ] **Step 1: Read the current TerminalHostView**

```bash
cat ios/TmuxMobile/Views/TerminalHostView.swift
```

Anchor the changes against the existing 119-line content (`NoFocusTerminalView` subclass at the top, `makeUIView` returning it, etc.).

- [ ] **Step 2: Remove the NoFocusTerminalView subclass**

In `ios/TmuxMobile/Views/TerminalHostView.swift`, find and delete:

```swift
/// SwiftTerm subclass that refuses to become first responder. Taps on the
/// terminal area otherwise hand focus to SwiftTerm (which conforms to
/// UIKeyInput) and the system summons the soft keyboard — the InputBar's
/// own text view, where the user actually types, loses focus and the
/// keyboard appears unexpectedly. Blocking responder transitions here
/// keeps focus pinned on InputBar at all times.
private final class NoFocusTerminalView: TerminalView {
    override var canBecomeFirstResponder: Bool { false }
    override func becomeFirstResponder() -> Bool { false }
}
```

The whole subclass block goes — replaced by direct use of `SwiftTerm.TerminalView` below.

- [ ] **Step 3: Switch makeUIView to use TerminalView directly + wire focus callbacks**

In the same file, find:

```swift
func makeUIView(context: Context) -> TerminalView {
    let view = NoFocusTerminalView()
    view.terminalDelegate = context.coordinator
```

Change `NoFocusTerminalView()` to `TerminalView()` and add the callback wiring right after the existing PTY plumbing (after `session.onBytes = …` block, before `return view`):

```swift
func makeUIView(context: Context) -> TerminalView {
    let view = TerminalView()
    view.terminalDelegate = context.coordinator
    view.backgroundColor = .black
    view.layer.backgroundColor = UIColor.black.cgColor
    view.nativeForegroundColor = .white
    view.nativeBackgroundColor = .black
    view.allowMouseReporting = false
    // Native scrollback comes in P2 — P1 keeps it disabled to avoid
    // colliding with the soon-to-be-removed ScrollbackWheelOverlay.
    view.isScrollEnabled = false
    view.panGestureRecognizer.isEnabled = false
    view.font = UIFont(name: "Menlo-Regular", size: 13)
        ?? UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    view.inputAccessoryView = nil

    context.coordinator.session = session
    context.coordinator.terminalView = view

    session.onBytes = { [weak view] data in
        guard let view else { return }
        let bytes = [UInt8](data)
        view.feed(byteArray: bytes[...])
    }

    // Wire focus-request callbacks so the InputBar keyboard button can
    // drive first-responder on this terminal view (Task 8).
    session.requestFocus = { [weak view] in
        _ = view?.becomeFirstResponder()
    }
    session.requestUnfocus = { [weak view] in
        _ = view?.resignFirstResponder()
    }

    return view
}
```

- [ ] **Step 4: Remove the trailing comment that referenced NoFocusTerminalView**

If the file ends with a comment like `// No first-responder for TerminalView — the InputBar's TextView owns first responder...`, delete it — the new direct-typing model makes it obsolete.

- [ ] **Step 5: Compile-check**

```bash
/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift build \
  --triple arm64-apple-ios17.0-simulator
```

Expected: clean build. If there are warnings about unused captures, fix them inline.

- [ ] **Step 6: Smoke test — does typing reach the terminal?**

Open Xcode, run on iPhone 15 Simulator, navigate to any session. Tap the terminal area. The soft keyboard should pop up; typing on it should produce characters in the shell. (At this point InputBar is still the bulky old version — its text field will try to take focus first; SwiftTerm picks it up via its tap handler.)

If typing reaches the shell: ✅ proceed.

If not: SwiftTerm's tap-to-focus may need an explicit gesture wiring. Check `TerminalView`'s `singleTap` implementation in SwiftTerm — it should call `becomeFirstResponder()` already. If it doesn't, add an empty `TapGesture` to the SwiftUI wrapper as a fallback.

- [ ] **Step 7: Commit**

```bash
git add ios/TmuxMobile/Views/TerminalHostView.swift
git commit -m "ios: TerminalHostView — drop NoFocusTerminalView, wire focus callbacks

Per spec § 1: SwiftTerm is the direct input target now. Subclass is
deleted; the view becomes first responder when tapped. focusRequest /
unfocusRequest closures bridge the InputBar's keyboard-toggle button
to the underlying UIView.becomeFirstResponder/resignFirstResponder.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

### Task 4: Slim InputBar — delete voice strip + MicButton

**Files:**
- Modify: `ios/TmuxMobile/Views/InputBar.swift`

First of five slim-down tasks. Each removes a chunk of code that's already orphaned by the new design. Voice input moves to the left-edge gesture in P4; the bottom mic button goes.

- [ ] **Step 1: Delete the voiceStrip view and its conditional**

In `InputBar.swift`'s `body`, find:

```swift
VStack(spacing: 0) {
    if speech.isRecording {
        voiceStrip
    }
    Divider()
    specialKeysRow
```

Remove the `if speech.isRecording { voiceStrip }` lines so it becomes:

```swift
VStack(spacing: 0) {
    Divider()
    specialKeysRow
```

- [ ] **Step 2: Delete the voiceStrip computed property**

Find and delete the entire `private var voiceStrip: some View { ... }` block (~13 lines, including the `HStack`, `Image`, `Text`, `.padding`, `.background`).

- [ ] **Step 3: Delete the MicButton invocation in the bottom HStack**

In the bottom row HStack (currently `[keyboardToggleButton] [textFieldArea] [MicButton(...)] [TrailingActionButton(...)]`), remove the entire `MicButton(...)` block (~12 lines from `MicButton(` through the closing `)`).

- [ ] **Step 4: Delete the MicButton private struct**

At the bottom of `InputBar.swift`, find:

```swift
private struct MicButton: View {
    let enabled: Bool
    let isRecording: Bool
    // ... ~45 lines ...
    private var buttonForeground: Color {
        if !enabled { return .gray }
        return isRecording ? .red : .primary
    }
}
```

Delete the whole struct.

- [ ] **Step 5: Delete the speech-related state and the onChange modifier**

At the top of `InputBar`'s state declarations, find and delete:

```swift
@State private var speech = SpeechRecognizer()
```

and:

```swift
@State private var lastTranscriptCount: Int = 0
```

Then find and delete the `.onChange(of: speech.transcript)` modifier (~13 lines) on the outer `VStack`.

- [ ] **Step 6: Remove the speech import if it was alone**

Check the top of the file for `import Speech`. If it's there and `SpeechRecognizer` is the only user of the Speech framework in this file, delete that import too. (It may not exist — `SpeechRecognizer` lives in `Voice/SpeechRecognizer.swift`; this file just imports `SwiftUI`, `UIKit`, `Combine`.)

- [ ] **Step 7: Compile-check**

```bash
/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift build \
  --triple arm64-apple-ios17.0-simulator
```

Expected: clean build (a few "unused" warnings may appear for `cursorPosition` and other state that's about to be removed in later tasks — that's fine).

- [ ] **Step 8: Commit**

```bash
git add ios/TmuxMobile/Views/InputBar.swift
git commit -m "ios: InputBar slim (1/5) — remove voiceStrip and MicButton

Voice moves to the left-edge gesture in P4. Bottom mic button is gone.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

### Task 5: Slim InputBar — delete textFieldArea + InputTextView usage + insert helpers

**Files:**
- Modify: `ios/TmuxMobile/Views/InputBar.swift`

The buffered text field is gone. All typing goes directly to the PTY via SwiftTerm (Task 3 enabled this). Remove the text-field area entirely.

- [ ] **Step 1: Delete textFieldArea from the body HStack**

In the bottom HStack, find:

```swift
HStack(alignment: .bottom, spacing: 8) {
    keyboardToggleButton
    textFieldArea(bindable: $bindableAppState.inputText)

    TrailingActionButton(...)
}
```

Remove `textFieldArea(bindable: $bindableAppState.inputText)` so it becomes:

```swift
HStack(alignment: .bottom, spacing: 8) {
    keyboardToggleButton

    TrailingActionButton(...)
}
```

(The `TrailingActionButton` is removed in the next task; ignore it for now.)

- [ ] **Step 2: Delete the textFieldArea function**

Find and delete the entire `private func textFieldArea(bindable: Binding<String>) -> some View { ... }` function (~85 lines starting at `ZStack(alignment: .topLeading)`).

- [ ] **Step 3: Delete the @Bindable wrapper line if unused**

At the top of `var body: some View`, the line:

```swift
@Bindable var bindableAppState = appState
```

…was the binding source for `bindableAppState.inputText`. With the text field gone, check if any remaining code references `bindableAppState`. If not, remove the `@Bindable` declaration.

(There likely IS another reference — keep an eye out. If unsure, leave the line; the compiler will warn about unused `@Bindable` and you can clean up afterwards.)

- [ ] **Step 4: Delete cursorPosition state**

Find and delete:

```swift
@State private var cursorPosition: Int = 0
```

- [ ] **Step 5: Delete the insertAtCursor and backspaceInputText helper functions**

Find and delete:

```swift
private func insertAtCursor(_ inserted: String) { ... }
```

and:

```swift
private func backspaceInputText() { ... }
```

- [ ] **Step 6: Compile-check**

```bash
/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift build \
  --triple arm64-apple-ios17.0-simulator
```

Expected: errors. Now the body references `TrailingActionButton` which uses `onSend` calling `send()` — that's still defined and uses `appState.sendInputToActiveTerminal()`. Compile error count should be 0-2 at this point. If `TrailingActionButton` errors out: that's removed in the next task — temporarily comment out the entire `HStack` body except `keyboardToggleButton` if you need a green compile.

- [ ] **Step 7: Commit**

```bash
git add ios/TmuxMobile/Views/InputBar.swift
git commit -m "ios: InputBar slim (2/5) — remove text field and InputTextView usage

Typing goes directly to PTY via SwiftTerm (per spec § 1). The buffered
text-field area, cursorPosition state, insertAtCursor and backspace
helpers are gone.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

### Task 6: Slim InputBar — delete TrailingActionButton + expand button + send()

**Files:**
- Modify: `ios/TmuxMobile/Views/InputBar.swift`

The trailing send/paperclip button has no purpose now (no buffered text to send). Paperclip moves to capsule chrome in Task 9. The expand button (`▶◀` to switch the text field between compact and expanded heights) is moot without a text field.

- [ ] **Step 1: Delete the TrailingActionButton invocation**

In the bottom HStack, find and remove the entire `TrailingActionButton(...)` block. The bottom row HStack now contains only `keyboardToggleButton`:

```swift
HStack(alignment: .bottom, spacing: 8) {
    keyboardToggleButton
}
.padding(.horizontal, 12)
.padding(.vertical, 8)
.background(Color(.systemBackground))
```

This will look odd (one tiny button on a wide bar) but it's a transient state — Task 8 will replace the HStack with the final layout.

- [ ] **Step 2: Delete the TrailingActionButton struct**

At the bottom of `InputBar.swift`, find:

```swift
private struct TrailingActionButton: View {
    enum Mode { case send, file }
    // ... ~45 lines ...
}
```

Delete the whole struct.

- [ ] **Step 3: Delete the expandToggleButton view and isExpanded state**

Find and delete:

```swift
@State private var isExpanded: Bool = false
private static let compactMaxHeight: CGFloat = 62
private static let expandedHeight: CGFloat = 220
private var fieldMinHeight: CGFloat { isExpanded ? Self.expandedHeight : 40 }
private var fieldMaxHeight: CGFloat { isExpanded ? Self.expandedHeight : Self.compactMaxHeight }
```

Then find and delete the `expandToggleButton` view:

```swift
private var expandToggleButton: some View {
    Button {
        Haptics.tap()
        withAnimation(.spring(response: 0.32, dampingFraction: 0.75)) {
            isExpanded.toggle()
        }
    } label: {
        // ...
    }
    .accessibilityLabel(isExpanded ? "Collapse input" : "Expand input")
    .disabled(appState.targetTerminal == nil)
}
```

- [ ] **Step 4: Delete the send() helper**

Find and delete:

```swift
private func send() {
    Haptics.commit()
    appState.sendInputToActiveTerminal()
    cursorPosition = 0
}
```

- [ ] **Step 5: Compile-check**

```bash
/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift build \
  --triple arm64-apple-ios17.0-simulator
```

Expected: clean build. The body is now bare:

```swift
VStack(spacing: 0) {
    Divider()
    specialKeysRow
    Divider()
    HStack(alignment: .bottom, spacing: 8) {
        keyboardToggleButton
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
    .background(Color(.systemBackground))
}
```

- [ ] **Step 6: Commit**

```bash
git add ios/TmuxMobile/Views/InputBar.swift
git commit -m "ios: InputBar slim (3/5) — remove send/paperclip button and expand toggle

Send is obsolete (no buffer to flush). Paperclip moves to capsule
chrome in Task 9. Expand toggle was for the now-removed text field.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

### Task 7: Slim InputBar — delete file/sheet/dialog modifiers and helpers

**Files:**
- Modify: `ios/TmuxMobile/Views/InputBar.swift`

The file importer, transfer menu, and server browser invocations belong on the new paperclip chrome (Task 9-10), not on InputBar.

- [ ] **Step 1: Delete the import/menu/sheet state**

Find and delete:

```swift
@State private var showFileImporter: Bool = false
@State private var showTransferMenu: Bool = false
@State private var showServerBrowser: Bool = false
@State private var downloadedFileURL: URL? = nil
@State private var initialBrowserPath: String? = nil
```

- [ ] **Step 2: Delete the modifier chain (confirmationDialog, fileImporter, two sheets)**

Find the modifier block on the outer VStack (after `.background(Color(.systemBackground).ignoresSafeArea(edges: .bottom))`):

```swift
.confirmationDialog("File transfer", isPresented: $showTransferMenu, titleVisibility: .hidden) {
    Button("Upload from device") { showFileImporter = true }
    Button("Browse server") { showServerBrowser = true }
    Button("Cancel", role: .cancel) { }
}
.fileImporter(
    isPresented: $showFileImporter,
    allowedContentTypes: [.item],
    allowsMultipleSelection: true
) { result in
    handleFilePick(result)
}
.sheet(isPresented: $showServerBrowser, onDismiss: { initialBrowserPath = nil }) {
    // ...
}
.sheet(item: Binding(
    get: { downloadedFileURL.map(IdentifiedURL.init) },
    set: { downloadedFileURL = $0?.url }
)) { idURL in
    ShareLink(item: idURL.url) {
        Label("Save \(idURL.url.lastPathComponent)", systemImage: "square.and.arrow.up")
            .padding()
    }
}
```

Delete all four modifiers.

- [ ] **Step 3: Delete the helper functions**

Find and delete:

```swift
private func handleFilePick(_ result: Result<[URL], Error>) { ... }

private struct IdentifiedURL: Identifiable { ... }

private func resolveInitialBrowserPath() async -> String { ... }
```

- [ ] **Step 4: Compile-check**

```bash
/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift build \
  --triple arm64-apple-ios17.0-simulator
```

Expected: clean build.

- [ ] **Step 5: Commit**

```bash
git add ios/TmuxMobile/Views/InputBar.swift
git commit -m "ios: InputBar slim (4/5) — remove file importer / sheet modifiers

File-upload entry moves to the capsule chrome paperclip (Task 9-10).
InputBar is now genuinely minimal — keyboard toggle + special keys.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

### Task 8: Wire keyboard toggle to TerminalSession focus callbacks

**Files:**
- Modify: `ios/TmuxMobile/Views/InputBar.swift`

The keyboard toggle button currently just flips a local `@State` flag (`keyboardVisible`). That flag drove the old InputTextView's first-responder. With InputTextView gone, the button needs to drive SwiftTerm's first responder instead — using `requestFocus` / `requestUnfocus` from Task 2.

- [ ] **Step 1: Reduce keyboardVisible to a derived value from the keyboard height observer**

Replace:

```swift
@State private var keyboardVisible: Bool = false
```

with:

```swift
@StateObject private var keyboardObserver = KeyboardObserver()
private var keyboardVisible: Bool { keyboardObserver.height > 0 }
```

(`KeyboardObserver` is already declared at the top of this file.)

- [ ] **Step 2: Rewrite the keyboardToggleButton action**

Find:

```swift
private var keyboardToggleButton: some View {
    Button {
        Haptics.tap()
        keyboardVisible.toggle()
    } label: {
        Image(systemName: keyboardVisible ? "keyboard.chevron.compact.down" : "keyboard")
            .font(.system(size: 22, weight: .semibold))
            .foregroundStyle(.primary)
            .frame(width: 40, height: 40)
            .background(Color(.tertiarySystemFill), in: Circle())
    }
    .accessibilityLabel(keyboardVisible ? "Hide keyboard" : "Show keyboard")
    .disabled(appState.targetTerminal == nil)
}
```

Replace with:

```swift
private var keyboardToggleButton: some View {
    Button {
        Haptics.tap()
        if keyboardVisible {
            appState.targetTerminal?.requestUnfocus()
        } else {
            appState.targetTerminal?.requestFocus()
        }
    } label: {
        Image(systemName: keyboardVisible ? "keyboard.chevron.compact.down" : "keyboard")
            .font(.system(size: 22, weight: .semibold))
            .foregroundStyle(.primary)
            .frame(width: 40, height: 40)
            .background(Color(.tertiarySystemFill), in: Circle())
    }
    .accessibilityLabel(keyboardVisible ? "Hide keyboard" : "Show keyboard")
    .disabled(appState.targetTerminal == nil)
}
```

- [ ] **Step 3: Compile-check**

```bash
/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift build \
  --triple arm64-apple-ios17.0-simulator
```

Expected: clean build.

- [ ] **Step 4: Verify in the simulator**

Launch on iPhone 15 Simulator. Open a session, then:

1. Tap the terminal area → soft keyboard appears, the keyboard toggle icon shows the `keyboard.chevron.compact.down` glyph (already-open state).
2. Tap the keyboard toggle button → soft keyboard dismisses, icon flips to `keyboard`. Cursor in terminal stays visible (first responder is still released).
3. Tap the keyboard toggle button again → soft keyboard reappears.
4. Type a character on the soft keyboard → it appears in the shell directly.

If all four pass: ✅. If step 3 fails (keyboard doesn't come back), check that `requestFocus` is being called and that `becomeFirstResponder` returns true — log inside the closure to debug.

- [ ] **Step 5: Commit**

```bash
git add ios/TmuxMobile/Views/InputBar.swift
git commit -m "ios: InputBar slim (5/5) — wire keyboard toggle to SwiftTerm first responder

Toggle button now calls TerminalSession.requestFocus / requestUnfocus,
which TerminalHostView wired to becomeFirstResponder / resignFirstResponder
on the SwiftTerm view. Direct typing into PTY is live.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

### Task 9: Add CapsulePaperclipButton chrome view

**Files:**
- Create: `ios/TmuxMobile/Views/CapsulePaperclipButton.swift`

The 36pt floating circle that replaces the old paperclip slot in InputBar's trailing button. Lives in its own file so future similar chrome (Dynamic-Island-style affordances) has a pattern to follow.

- [ ] **Step 1: Create the file**

Write `ios/TmuxMobile/Views/CapsulePaperclipButton.swift`:

```swift
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 36pt floating circle that sits to the left of `CapsuleTitleBar`
/// when a session is active. Single-purpose: tap = upload from device
/// to the active session's pane_current_path.
///
/// Spec § 4b.
struct CapsulePaperclipButton: View {
    @Environment(AppState.self) private var appState

    @State private var showFileImporter: Bool = false

    var body: some View {
        Button {
            Haptics.tap()
            showFileImporter = true
        } label: {
            Image(systemName: "paperclip")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 36, height: 36)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().stroke(Color.white.opacity(0.06), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
        }
        .accessibilityLabel("Upload file to current path")
        // tmux-only for P1: `paneCurrentPath` only resolves for tmux session IDs.
        // Direct-shell cwd resolution (via `pwd` over the active PTY) is a
        // separate concern, deferred. Matches the existing InputBar behavior.
        .disabled(appState.activeTerminalId == nil)
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true
        ) { result in
            handleFilePick(result)
        }
    }

    private func handleFilePick(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result else { return }
        guard let sessionId = appState.activeTerminalId else { return }
        Task {
            guard let cwd = await appState.paneCurrentPath(forSessionId: sessionId) else {
                return  // silently bail; toast-on-failure can come later
            }
            for url in urls {
                let remotePath = cwd.hasSuffix("/")
                    ? "\(cwd)\(url.lastPathComponent)"
                    : "\(cwd)/\(url.lastPathComponent)"
                appState.transfers.enqueueUpload(localURL: url, remotePath: remotePath)
            }
        }
    }
}
```

- [ ] **Step 2: Regenerate the Xcode project so the new file is included**

```bash
cd /Users/ant/apple/ios
xcodegen generate
```

- [ ] **Step 3: Compile-check**

```bash
/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift build \
  --triple arm64-apple-ios17.0-simulator
```

Expected: clean build.

- [ ] **Step 4: Commit**

```bash
git add ios/TmuxMobile/Views/CapsulePaperclipButton.swift ios/TmuxMobile.xcodeproj
git commit -m "ios: add CapsulePaperclipButton — Dynamic-Island-style upload chrome

Per spec § 4b: 36pt floating circle that lives next to the capsule
title bar. Tap presents the system file importer; on selection,
files are queued for upload to the active session's pane_current_path.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

### Task 10: Mount CapsulePaperclipButton next to CapsuleTitleBar; auto-collapse capsule on keyboard

**Files:**
- Modify: `ios/TmuxMobile/Views/DrawerListView.swift`

The chrome lives in `DrawerListView.drawerBody`'s top region, next to the existing `capsuleOverlay`. Same auto-collapse condition as the title bar — when soft keyboard is up, both slide off-screen with a spring.

- [ ] **Step 1: Find the existing capsuleOverlay block**

```bash
grep -n "capsuleOverlay\|CapsuleTitleBar" ios/TmuxMobile/Views/DrawerListView.swift
```

You should see a private `@ViewBuilder private var capsuleOverlay: some View` (around lines 343-363 in the version from the spec). The drawerBody mounts it via `.padding(.top, 8)`.

- [ ] **Step 2: Add a `keyboard` observer wherever DrawerListView already creates one**

Check whether `DrawerListView` already holds a `@StateObject private var keyboard = KeyboardObserver()` (it does, from the existing drawer-slide animation). If yes, reuse it. If not, add:

```swift
@StateObject private var keyboard = KeyboardObserver()
```

- [ ] **Step 3: Wrap the capsuleOverlay in a conditional + offset**

Find the line in `drawerBody` that mounts `capsuleOverlay`:

```swift
capsuleOverlay
```

Replace with:

```swift
capsuleAndChrome
    .offset(y: keyboard.height > 0 ? -120 : 0)
    .opacity(keyboard.height > 0 ? 0 : 1)
    .animation(.spring(response: 0.28, dampingFraction: 0.82), value: keyboard.height > 0)
```

Where `capsuleAndChrome` is a new computed property combining the two:

```swift
@ViewBuilder
private var capsuleAndChrome: some View {
    HStack(spacing: 6) {
        CapsulePaperclipButton()
        capsuleOverlay
    }
    .padding(.horizontal, 14)
}
```

(Adjust `padding(.horizontal, 14)` to match the existing capsule's horizontal positioning — if `capsuleOverlay` was previously aligned differently, preserve that visual.)

- [ ] **Step 4: Regenerate (no new files, but harmless), then build**

```bash
xcodegen generate
/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift build \
  --triple arm64-apple-ios17.0-simulator
```

Expected: clean build.

- [ ] **Step 5: Verify in simulator**

1. Launch the app, enter a session — both the capsule (with display name) AND the paperclip circle to its left should be visible at the top.
2. Tap the terminal — soft keyboard appears. Both the capsule and the paperclip animate up-and-off-screen with a single spring (~0.28s).
3. Tap the keyboard-toggle button → keyboard dismisses → both reappear.
4. Tap the paperclip → file importer modal sheet appears.
5. Pick a small text file → it should queue for upload (visible via TransferProgressOverlay if the spec's queue UI is wired).

- [ ] **Step 6: Commit**

```bash
git add ios/TmuxMobile/Views/DrawerListView.swift
git commit -m "ios: mount paperclip chrome next to capsule; auto-collapse on keyboard

Per spec § 3 and § 4b: the paperclip floats to the left of the capsule
title bar as a single visual group, both slide off when the soft
keyboard is up, both return on dismiss.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

### Task 11: End-to-end manual verification

**Files:** None (verification only)

The plan is implementation-complete. Verify the whole flow before declaring P1 done.

- [ ] **Step 1: Clean build via xcodebuild**

```bash
cd /Users/ant/apple/ios
xcodebuild clean
xcodebuild \
  -project TmuxMobile.xcodeproj \
  -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 15' \
  build
```

Expected: BUILD SUCCEEDED.

(If you hit the `Metal.xctoolchain` symlink error, run `sudo xcodebuild -runFirstLaunch` and retry — see `ios/README.md`.)

- [ ] **Step 2: Run unit tests**

```bash
xcodebuild test \
  -project TmuxMobile.xcodeproj \
  -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 15'
```

Expected: all tests pass, including the new `testDefaultInputBarKeysIncludesEnter`. No regressions in `ModelTests`, `AppStateActivationTests`, `AppStatePopupTests`, `DirectShellTests`, `WarmKeyTests`, or `ArcSwitcherModelTests` (the last one stays for now; it's deleted in P3).

- [ ] **Step 3: Manual UI checklist on iPhone 15 Simulator**

Run the app, open Settings, point at a Mac with `tmux` running, save, then:

1. **Direct typing reaches the PTY.** Open any tmux session. Type `ls` on the soft keyboard. Characters appear in the shell as you type. Press the Enter special-key. Listing prints. ✅
2. **Shell autocomplete is alive.** Type `git st` then Tab (special key). The shell autocompletes to `git status`. ✅
3. **Keyboard toggle works both ways.** Soft keyboard up → tap `keyboard.chevron.compact.down` → keyboard dismisses, cursor still visible. Tap `keyboard` → keyboard reappears. ✅
4. **Special keys still send.** With keyboard down, tap `⌃C` from the special-keys row. Any running process gets SIGINT. ✅
5. **Paperclip uploads.** Tap the 36pt 📎 circle next to the capsule. File importer appears. Pick a small file. Watch it transfer (TransferProgressOverlay shows progress). Verify on the Mac side that the file landed at `pane_current_path`. ✅
6. **Capsule + paperclip auto-collapse.** Tap the terminal → keyboard appears → both the capsule title bar and the paperclip circle slide up-and-off-screen. Dismiss keyboard → both return with a single spring animation. ✅
7. **No regressions in the drawer / list flow.** Tap the capsule name → returns to list. Tap a different session row → enters it. The ArcSwitcher right-edge swipe still works (will be replaced in P3). The ScrollbackWheelOverlay left-edge swipe still works (will be replaced in P2). ✅

- [ ] **Step 4: Final commit (no code changes, just a manifest)**

If any tiny touch-ups were made during manual verification (e.g. adjusting padding, fixing an off-by-1 in capsule offset), commit them now. Otherwise, this step is a no-op.

```bash
git status   # should be clean
```

- [ ] **Step 5: Update README to reflect new InputBar**

`ios/README.md` has a comment about InputBar's old behavior:

```
│   ├── InputBar.swift           text field + special-keys row + hold-to-talk mic + send
```

Update to:

```
│   ├── InputBar.swift           keyboard toggle + special-keys row (direct typing into PTY per spec § 4)
│   ├── CapsulePaperclipButton.swift  floating 📎 chrome for file upload (spec § 4b)
```

Commit:

```bash
git add ios/README.md
git commit -m "docs: README — note slim InputBar + new paperclip chrome"
```

---

## Done Criteria

P1 is complete when:

- [ ] All 11 tasks above are checked.
- [ ] `xcodebuild test` is green.
- [ ] Manual checklist (Task 11 Step 3) is all ✅.
- [ ] `InputBar.swift` is ≤ ~120 lines (was ~528).
- [ ] `NoFocusTerminalView` class no longer exists in the repo (`grep -r NoFocusTerminalView ios/` returns nothing).
- [ ] `CapsulePaperclipButton.swift` exists and is included in the Xcode project.
- [ ] Keyboard toggle button in InputBar drives SwiftTerm first responder via `requestFocus` / `requestUnfocus`.

## Hand-off

Once P1 is verified green, the next plan is **P2 — Right-edge scroll wheel** (or **P5 — Settings reorganization**, which is independent and can run in parallel). The grid home view in **P3** is the biggest visual change and depends on the cleanups from P1.
