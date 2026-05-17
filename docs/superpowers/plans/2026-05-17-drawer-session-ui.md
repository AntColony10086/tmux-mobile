# Drawer-Style Session UI Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the current "tap row → push full-screen `TerminalScreen`" navigation with an in-place drawer expansion: the tapped row's name floats to a centered pinned title at the top of the screen, the live terminal expands inline, and the `InputBar` appears at the bottom. Tapping the pinned title closes the drawer.

**Architecture:** Merge `ListView` + `TerminalScreen` into a single new view `DrawerListView`, driven by `appState.activeTerminalId`. The session list becomes a `ScrollView { LazyVStack }` (instead of `List`) so we can animate per-row `offset` and `opacity` cleanly. The selected row's name `Text` morphs to a pinned top bar via `matchedGeometryEffect`. Rows above slide off-screen upward; rows below slide off-screen downward. Existing components (`InputBar`, `TerminalHostView`, `ArcSwitcherOverlay`, `ScrollbackWheelOverlay`, warm pool, `AppState`) are untouched.

**Tech Stack:** SwiftUI (iOS 17+), `matchedGeometryEffect`, `ScrollView` + `LazyVStack`, SwiftTerm, Citadel SSH. Project built with `xcodegen` (`ios/project.yml`); the `.xcodeproj` is regenerated from disk + `project.yml` whenever files are added or deleted. Build via `xcodebuild` or Xcode (⌘B).

**Spec:** `docs/superpowers/specs/2026-05-17-drawer-session-ui-design.md`

**Trade-off accepted in this plan:** Migrating from `List` to `LazyVStack` loses the built-in `.swipeActions` (SwiftUI provides them only on `List` rows). The existing `.contextMenu` (long-press) on each row already covers all the same actions (rename / kill / close warm), so functionality stays intact — only the swipe entry point goes away. If the user later wants swipe actions back, a custom drag gesture can be added; out of scope for this plan.

---

## File Structure

**New:**
- `ios/TmuxMobile/Views/DrawerListView.swift` — owns the entire screen: list, pinned title, terminal area, InputBar, overlays, drawer animation, and the `@Namespace` for `matchedGeometryEffect`. Contains `SessionRow` and `NameInputSheet` as private types.

**Modified:**
- `ios/TmuxMobile/ContentView.swift` — change `ListView()` → `DrawerListView()`. Single-line change.

**Deleted:**
- `ios/TmuxMobile/Views/TerminalHeader.swift` — subsumed (the pinned title is now a small inline view inside `DrawerListView`).
- `ios/TmuxMobile/Views/ListView.swift` — subsumed.
- `ios/TmuxMobile/Views/TerminalScreen.swift` — subsumed.

**Untouched:**
- `Models/`, `Networking/`, `Storage/`, `Voice/`.
- `Views/InputBar.swift`, `Views/InputTextView.swift`, `Views/TerminalHostView.swift`, `Views/ArcSwitcherOverlay.swift`, `Views/ArcSwitcherModel.swift`, `Views/ScrollbackWheelOverlay.swift`, `Views/ConnectionStatusBar.swift`, `Views/SettingsView.swift`.
- `AppState.expandSession`, `AppState.collapseSession`, `activeTerminalId`, warm pool (`warmOrder`, `warmTerminals`).
- `KeyboardObserver` class — stays in `InputBar.swift`; only its consumer relocates from `TerminalScreen` into `DrawerListView`.

---

### Task 1: Scaffold `DrawerListView` as a behavior-equivalent merge of `ListView` + `TerminalScreen`

This task introduces the new file with no behavior change yet — same WeChat-style swap as today, just collocated in one view. The drawer animation is added in Task 3. This lets us verify the swap mechanics are wired up before changing UX.

**Files:**
- Create: `ios/TmuxMobile/Views/DrawerListView.swift`
- Modify: `ios/TmuxMobile/ContentView.swift`
- Old files (`ListView.swift`, `TerminalScreen.swift`, `TerminalHeader.swift`) stay on disk for now — deleted in Task 4.

- [ ] **Step 1: Read the three source files to be merged**

```bash
cat ios/TmuxMobile/Views/ListView.swift
cat ios/TmuxMobile/Views/TerminalScreen.swift
cat ios/TmuxMobile/Views/TerminalHeader.swift
```

These define everything the new `DrawerListView` needs to express. Hold them in context for the merge.

- [ ] **Step 2: Create `DrawerListView.swift` with behavior equivalent to today**

Write `ios/TmuxMobile/Views/DrawerListView.swift`:

```swift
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
                    .accessibilityLabel("Warm — instant switch available")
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
```

Note: `NameInputSheet` is `fileprivate` so it doesn't clash with the still-on-disk copy in `ListView.swift` (which is internal). The two `fileprivate` `SessionRow` declarations (one in each file) similarly don't conflict because `private` at file scope is file-local. Both old declarations are deleted in Task 4 along with their host files.

- [ ] **Step 3: Swap `ContentView` to use `DrawerListView`**

Edit `ios/TmuxMobile/ContentView.swift`. Replace `ListView()` with `DrawerListView()`:

```swift
import SwiftUI

/// Root view: hosts the always-visible DrawerListView, which itself
/// expands a tapped row into an inline live terminal. The InputBar is
/// part of the drawer body and only appears when a session is open.
struct ContentView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var bindableAppState = appState
        ZStack {
            Color(.systemBackground).ignoresSafeArea()

            VStack(spacing: 0) {
                ConnectionStatusBar()
                DrawerListView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .sheet(isPresented: $bindableAppState.showSettings) {
            SettingsView()
        }
    }
}

#Preview {
    ContentView()
        .environment(AppState.shared)
}
```

- [ ] **Step 4: Regenerate the Xcode project so the new file is added to the build**

The project uses xcodegen (`ios/project.yml`). Run from the `ios/` directory:

```bash
cd ios && xcodegen generate
```

Expected: `Created project at <path>/TmuxMobile.xcodeproj`. Also expect a non-empty diff in `TmuxMobile.xcodeproj/project.pbxproj` adding the `DrawerListView.swift` reference.

- [ ] **Step 5: Build to verify the merge compiles**

```bash
cd ios && xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' -quiet build
```

Expected: `** BUILD SUCCEEDED **`. Warnings about unused `ListView` / `TerminalScreen` / `TerminalHeader` are expected — those files are no longer referenced from `ContentView` and are removed in Task 4. No `NameInputSheet` conflict because the new copy is `fileprivate`.

- [ ] **Step 6: Smoke-test in simulator**

Run the app from Xcode (⌘R) targeting any iOS 17+ simulator. Verify:
- Session list renders identical to before.
- Tapping a row enters the terminal screen (behaviorally same as before; new path is `DrawerListView.drawerBody`, but it looks identical to old `TerminalScreen`).
- Tap the centered title bar (where back-arrow used to be) → returns to list. (The old `← back` button and `Done` button are absent — this is the centered-name title from the spec; verify the tap-to-close works.)
- ArcSwitcher (left-edge swipe) and ScrollbackWheel (right-edge swipe) still work.
- InputBar at bottom behaves as before; keyboard avoidance works.

- [ ] **Step 7: Commit**

```bash
git add ios/TmuxMobile/Views/DrawerListView.swift ios/TmuxMobile/ContentView.swift ios/TmuxMobile.xcodeproj/project.pbxproj
git commit -m "$(cat <<'EOF'
ios: scaffold DrawerListView (merges ListView + TerminalScreen)

Behavior-equivalent merge with two intentional changes:
- centered-name title bar replaces ← / Done in the drawer header
- old files kept on disk; deleted in a later commit

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

### Task 2: Migrate session list from `List` to `ScrollView { LazyVStack }`

The drawer animation in Task 3 needs per-row `offset` and `opacity` modifiers, which don't animate cleanly inside SwiftUI's `List` (rows are recycled cells). `LazyVStack` gives us direct control. Drop `.swipeActions` (only the `.contextMenu` survives); pull-to-refresh moves to the surrounding `ScrollView`.

**Files:**
- Modify: `ios/TmuxMobile/Views/DrawerListView.swift` (the `sessionList` computed view)

- [ ] **Step 1: Replace `sessionList` with a `ScrollView { LazyVStack }`**

In `DrawerListView.swift`, replace the entire `sessionList` computed property with:

```swift
private var sessionList: some View {
    ScrollView {
        LazyVStack(spacing: 0) {
            ForEach(appState.sessions) { session in
                SessionRow(session: session, isWarm: appState.isWarm(session.id))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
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
                Divider()
            }
        }
    }
    .refreshable {
        await appState.refreshList()
    }
    .transition(.opacity)
}
```

Changes from the original `List` version:
- `List { ForEach }` → `ScrollView { LazyVStack(spacing: 0) { ForEach } }`.
- `.listRowInsets(...)` → explicit `.padding(.horizontal, 16)` and `.padding(.vertical, 12)` plus `.frame(maxWidth: .infinity, alignment: .leading)`. Matches the visual padding from before.
- `.swipeActions(...)` (both edges) removed — actions remain available via `.contextMenu` (long-press).
- A trailing `Divider()` per row gives the row separators that `List` provided for free.
- `.refreshable` moves from `List` to `ScrollView` (same API, same behavior).

- [ ] **Step 2: Build**

```bash
cd ios && xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' -quiet build
```

Expected: `** BUILD SUCCEEDED **`.

- [ ] **Step 3: Smoke-test in simulator (⌘R from Xcode)**

Verify:
- Session list renders with the same row spacing and dividers as before.
- Tap a row → opens the drawer (behaviorally same as Task 1).
- Long-press a row → context menu shows Rename / (Close warm if warm) / Kill — same as before.
- Swipe gestures on a row no longer reveal swipe actions (expected — this is the trade-off).
- Pull-to-refresh from the top of the list still triggers `appState.refreshList()`.

- [ ] **Step 4: Commit**

```bash
git add ios/TmuxMobile/Views/DrawerListView.swift
git commit -m "$(cat <<'EOF'
ios: migrate session list from List to ScrollView+LazyVStack

Enables per-row offset/opacity animations needed for the drawer
expansion in the next commit. Trade-off: SwiftUI .swipeActions are
List-only, so the swipe entry point is gone — same actions remain on
the long-press context menu.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

### Task 3: Drawer expansion animation

Add `matchedGeometryEffect` for the title morph, per-row offset / opacity transitions, the pinned centered title bar, and the `InputBar` slide-in / slide-out. Replace Task 1's ZStack-based show/hide with a single coordinated animation tree.

**Files:**
- Modify: `ios/TmuxMobile/Views/DrawerListView.swift`

- [ ] **Step 1: Add the `@Namespace` and helpers for row position**

At the top of `DrawerListView` (after the `@StateObject private var keyboard`), add:

```swift
    @Namespace private var drawerNS

    /// Index of the active session in `appState.sessions`, or `nil` if no
    /// session is active. Drives the above/below offset logic.
    private var activeIndex: Int? {
        guard let id = appState.activeTerminalId else { return nil }
        return appState.sessions.firstIndex(where: { $0.id == id })
    }

    /// Distance to push off-screen rows. One screen height is more than
    /// enough — anything beyond the visible area will be clipped.
    private var offscreenDistance: CGFloat {
        UIScreen.main.bounds.height
    }
```

- [ ] **Step 2: Wire `matchedGeometryEffect` on the row's name `Text`**

Update the `SessionRow` struct in `DrawerListView.swift` to accept the namespace and an "isHidden" flag (so the row's name vanishes when its geometry is being used for the morph):

```swift
private struct SessionRow: View {
    let session: TmuxSession
    let isWarm: Bool
    let namespace: Namespace.ID
    /// When true, the row's name renders as a transparent placeholder so
    /// the matched-geometry destination (the pinned title) is the only
    /// visible name. The row keeps its same metrics so geometry matching
    /// has a real source rect to read.
    let titleHidden: Bool

    var body: some View {
        HStack(spacing: 12) {
            Text(session.name)
                .font(.title3.bold())
                .lineLimit(1)
                .opacity(titleHidden ? 0 : 1)
                .matchedGeometryEffect(id: session.id, in: namespace)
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
                    .accessibilityLabel("Warm — instant switch available")
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
    }
}
```

Then update the `ForEach` callsite inside `sessionList` to pass the namespace and `titleHidden`:

```swift
ForEach(Array(appState.sessions.enumerated()), id: \.element.id) { idx, session in
    SessionRow(
        session: session,
        isWarm: appState.isWarm(session.id),
        namespace: drawerNS,
        titleHidden: appState.activeTerminalId == session.id
    )
    .padding(.horizontal, 16)
    .padding(.vertical, 12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .contentShape(Rectangle())
    .onTapGesture {
        appState.expandSession(session.id)
    }
    .contextMenu {
        Button { renameTarget = session } label: {
            Label("Rename", systemImage: "pencil")
        }
        if appState.isWarm(session.id) {
            Button { appState.closeWarm(session.id) } label: {
                Label("Close (warm)", systemImage: "powersleep")
            }
        }
        Button(role: .destructive) { killTarget = session } label: {
            Label("Kill session", systemImage: "trash")
        }
    }
    .opacity(rowOpacity(at: idx))
    .offset(y: rowOffset(at: idx))
    Divider()
        .opacity(rowOpacity(at: idx))
        .offset(y: rowOffset(at: idx))
}
```

And add the helper functions `rowOpacity` and `rowOffset` to `DrawerListView`:

```swift
    /// 1.0 when the row should be visible in its normal place; 0 when
    /// the row is sliding off-screen as part of a drawer-open transition.
    private func rowOpacity(at idx: Int) -> Double {
        guard let activeIdx = activeIndex else { return 1 }
        if idx == activeIdx { return 0 }   // selected row's residual content hides
        return 0                            // every other row also hides
    }

    /// Vertical offset for a row during the drawer-open animation. Above
    /// rows slide up by one screen-height; below rows slide down. The
    /// selected row stays in place — its name is morphed to the top via
    /// `matchedGeometryEffect`.
    private func rowOffset(at idx: Int) -> CGFloat {
        guard let activeIdx = activeIndex else { return 0 }
        if idx < activeIdx { return -offscreenDistance }
        if idx > activeIdx { return  offscreenDistance }
        return 0
    }
```

- [ ] **Step 3: Make the list header slide off-screen too**

Add an `offset + opacity` to `listHeader` (which currently always sits at top). Replace the line `listHeader` inside `listSurface` with:

```swift
            listHeader
                .opacity(appState.activeTerminalId == nil ? 1 : 0)
                .offset(y: appState.activeTerminalId == nil ? 0 : -offscreenDistance)
```

The header behaves like a row above the active one — slides up out of view.

- [ ] **Step 4: Replace the ZStack show/hide with a single coordinated overlay**

Restructure the `body` so the list and drawer co-exist (no more "ZStack with one disappearing"). Replace the existing `body` with:

```swift
    var body: some View {
        ZStack(alignment: .top) {
            // List surface — always rendered; rows animate offsets when
            // a drawer opens. When no session is active the list is the
            // only visible content.
            listSurface
                .background(Color(.systemBackground))

            // Drawer content (terminal + InputBar + overlays + pinned
            // title bar). Only takes hits / receives layout when a
            // session is active.
            if appState.activeTerminalId != nil {
                drawerBody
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
```

- [ ] **Step 5: Update `drawerBody` to use the centered pinned title with `matchedGeometryEffect`**

Replace the `drawerBody` and `drawerTitleBar` definitions with:

```swift
    private var drawerBody: some View {
        VStack(spacing: 0) {
            if let activeId = appState.activeTerminalId,
               let activeSession = appState.sessions.first(where: { $0.id == activeId }) {
                drawerTitleBar(session: activeSession)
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
                .transition(.move(edge: .bottom))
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

    /// 44pt centered-name title bar. Whole bar is the close target — tap
    /// → collapse. The name `Text` is the matched-geometry destination
    /// that the selected row's name morphs into.
    private func drawerTitleBar(session: TmuxSession) -> some View {
        ZStack {
            Color(.systemBackground)
            Text(session.name)
                .font(.headline)
                .lineLimit(1)
                .matchedGeometryEffect(id: session.id, in: drawerNS)
        }
        .frame(maxWidth: .infinity, minHeight: 44)
        .contentShape(Rectangle())
        .onTapGesture {
            appState.collapseSession()
        }
    }
```

- [ ] **Step 6: Build**

```bash
cd ios && xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' -quiet build
```

Expected: `** BUILD SUCCEEDED **`. Warnings about unused old files (`ListView`, `TerminalScreen`, `TerminalHeader`) are still expected; resolved in Task 4.

- [ ] **Step 7: Smoke-test the drawer animation in simulator**

Run via Xcode (⌘R). Verify:

1. Tap a session in the middle of the list → its name floats up to a centered position at the top of the screen; rows above slide off-screen upward; rows below slide off-screen downward; terminal appears in place; InputBar slides in from the bottom.
2. Tap the floated title → everything reverses: rows slide back into view, name returns to its row, terminal vanishes, InputBar slides out.
3. With drawer open, swipe ArcSwitcher (left edge) → switches to another warm session; the pinned title text changes to the new name (matchedGeometry destination follows the active id); drawer stays open.
4. With drawer open, swipe ScrollbackWheel (right edge) → scrolls the terminal.
5. Tap the topmost row → opens drawer with no above-rows to slide; layout still works.
6. Tap the bottom row → opens drawer with no below-rows to slide; layout still works.

If the name morph stutters or jumps, the most common cause is that the source and destination `Text` have different fonts/sizes — verify the source uses `.font(.title3.bold())` and the destination uses `.font(.headline)`. SwiftUI animates the frame; the font difference may cause a visual snap mid-animation. If that's distracting, set both to `.font(.headline)` for consistency.

- [ ] **Step 8: Commit**

```bash
git add ios/TmuxMobile/Views/DrawerListView.swift
git commit -m "$(cat <<'EOF'
ios: drawer-style session expansion

Tapping a row floats its name to a centered pinned top bar via
matchedGeometryEffect; rows above slide off-screen up, rows below
slide off-screen down; terminal fades into place; InputBar slides up.
Tapping the pinned title reverses everything. ArcSwitcher still
swaps the drawer's session content without closing the drawer.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

### Task 4: Delete obsolete files and regenerate the Xcode project

**Files:**
- Delete: `ios/TmuxMobile/Views/TerminalHeader.swift`
- Delete: `ios/TmuxMobile/Views/ListView.swift`
- Delete: `ios/TmuxMobile/Views/TerminalScreen.swift`
- Regenerate: `ios/TmuxMobile.xcodeproj/project.pbxproj` (via xcodegen)

- [ ] **Step 1: Verify nothing else references the doomed types**

```bash
cd ios && grep -rwnE "TerminalHeader|TerminalScreen|ListView" TmuxMobile/ TmuxMobileTests/ 2>/dev/null
```

The `-w` flag matches whole words, so `ListView` won't catch `DrawerListView`. Expected: matches only inside the three files about to be deleted (each may import the others). If anything else matches, inspect the hit and confirm it's safe before continuing.

- [ ] **Step 2: Delete the three files**

```bash
cd ios && rm TmuxMobile/Views/TerminalHeader.swift TmuxMobile/Views/ListView.swift TmuxMobile/Views/TerminalScreen.swift
```

- [ ] **Step 3: Regenerate Xcode project**

```bash
cd ios && xcodegen generate
```

Expected: `Created project at <path>/TmuxMobile.xcodeproj`. The diff to `project.pbxproj` should now remove the three deleted file references (the `PBXBuildFile` and `PBXFileReference` entries for `TerminalHeader.swift`, `ListView.swift`, `TerminalScreen.swift`).

- [ ] **Step 4: Build to confirm no orphan references**

```bash
cd ios && xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' -quiet build
```

Expected: `** BUILD SUCCEEDED **` with NO warnings about unused/missing files. If the build fails because of a stale reference, run `xcodegen generate` again and rebuild.

- [ ] **Step 5: Run unit tests to confirm they still pass**

```bash
cd ios && xcodebuild test -project TmuxMobile.xcodeproj -scheme TmuxMobile -sdk iphonesimulator -destination 'platform=iOS Simulator,name=iPhone 15' -quiet
```

Expected: `** TEST SUCCEEDED **`, with 29 tests passing (the View refactor doesn't touch Models / Networking / ArcSwitcherModel, which is what the tests cover). If the destination simulator name `iPhone 15` doesn't exist on the build host, substitute any available iOS 17+ simulator name from `xcrun simctl list devices`.

- [ ] **Step 6: Commit**

```bash
git add -A ios/TmuxMobile/Views/ ios/TmuxMobile.xcodeproj/project.pbxproj
git commit -m "$(cat <<'EOF'
ios: drop ListView, TerminalScreen, TerminalHeader

All three are subsumed by DrawerListView.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

### Task 5: Manual verification round

The 10-step manual test plan from the spec. Run through each on a real iOS 17+ simulator (or device if available). Note any regressions.

**Files:** None (verification only).

- [ ] **Step 1: Test 1 — open drawer**

Tap a middle-of-list session row. Expected: name floats up to top-center; rows above slide up; rows below slide down; terminal fades in; InputBar slides up from below; ArcSwitcher and ScrollbackWheel overlays are usable.

- [ ] **Step 2: Test 2 — close drawer**

Tap the floated pinned title. Expected: animation reverses; list is restored at its original scroll position; InputBar slides away.

- [ ] **Step 3: Test 3 — ArcSwitcher swap mid-drawer**

With drawer open, swipe the left-edge ArcSwitcher to a different warm session. Expected: pinned title text updates to the new session's name; terminal content swaps instantly (warm pool); drawer stays open the whole time.

- [ ] **Step 4: Test 4 — ScrollbackWheel mid-drawer**

With drawer open, swipe the right-edge ScrollbackWheel. Expected: terminal scrollback moves; drawer stays open.

- [ ] **Step 5: Test 5 — InputBar text persistence**

Open drawer; type into InputBar but don't send; close drawer; reopen the same session. Expected: typed text is still there (`AppState.inputText` is per-app, not per-session — known existing behavior).

- [ ] **Step 6: Test 6 — cold tap on never-attached session**

Find a session in the list that has no green warm-dot. Tap it. Expected: drawer opens immediately; terminal area shows whatever the warm pool's initial state is (empty / connecting); no crash.

- [ ] **Step 7: Test 7 — rename propagates to pinned title**

From the list (drawer closed), long-press a session row → Rename → enter a new name → confirm. Then tap that row to open the drawer. Expected: pinned title shows the new name. Confirms the matched-geometry destination reads from `appState.sessions` and updates correctly.

- [ ] **Step 8: Test 8 — keyboard avoidance**

Open drawer → tap the InputBar's text area → soft keyboard rises. Expected: InputBar rides up above the keyboard (KeyboardObserver wiring intact).

- [ ] **Step 9: Test 9 — top row drawer**

Tap the topmost session in the list. Expected: drawer opens normally; no rows above to slide; layout is correct.

- [ ] **Step 10: Test 10 — bottom row drawer**

Tap the bottom row. Expected: drawer opens normally; no rows below to slide; layout is correct.

- [ ] **Step 11: Commit (only if any fix-ups were needed during verification)**

If you needed to fix anything during the verification (e.g., font-size mismatch in the matchedGeometry causing a jump, or the InputBar transition feeling wrong), commit those fixes separately:

```bash
git add ios/TmuxMobile/
git commit -m "$(cat <<'EOF'
ios: drawer UI polish from manual verification

[describe what was tweaked]

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

If nothing needed changing, skip this step.

---

## Done

When all five tasks check, the drawer-style session UI is live. Visible diff to the user: tapping a row no longer pushes a new screen — it expands in place with the name floating to top-center, rows above/below sliding off, and InputBar entering from the bottom. Tap the floating title to reverse.
