# P6 — Server File Browser Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Promote remote file browsing from a one-off sheet to a first-class session type — a `BrowserSession` that lives in the home grid alongside tmux and direct shells. Tap a previewable file (image, PDF, etc.) → in-app `QLPreviewController` rendering. Non-previewable → system share sheet. Tap a folder → navigate in. Multi-browser supported. Aggressive cache hygiene: dedicated `temporaryDirectory/server-browser-cache/`, purged on app launch + SSH disconnect + post-QuickLook dismissal.

**Architecture:** A `BrowserSession` peer to `DirectShell`, stored in `appState.browserSessions`. Per-session state (current path, listings) lives in `BrowserState`. `WarmKey` gains a `.browser(UUID)` case. `SessionGridView` renders browser cards alongside tmux/direct cards. Tapping a card enters a `BrowserSurfaceView` (the file list UI, adapted from the existing `ServerFileBrowser`). Long-pressing the capsule title in a terminal session offers "Browse current path" (ephemeral, sheet-presented). All downloads stage to a dedicated cache directory and are deleted by `CacheJanitor` on lifecycle events.

**Tech Stack:** SwiftUI (NavigationStack), `QLPreviewController` (QuickLook framework, wrapped in `UIViewControllerRepresentable`), Citadel SFTP via existing `SFTPTransferClient`, existing `TransferManager` queue.

**Spec:** [`docs/superpowers/specs/2026-05-21-server-file-browser-design.md`](../specs/2026-05-21-server-file-browser-design.md).

**Depends on:** P5 complete (`feature/ssh-direct-terminal` HEAD after `519102d`).

---

## File Structure

**Created:**
- `ios/TmuxMobile/Models/BrowserSession.swift` — UUID + name + startingPath. Hashable, Sendable, NOT Codable (ephemeral across launches).
- `ios/TmuxMobile/Models/BrowserState.swift` — `@Observable` per-session state (currentPath, entries, loading, error).
- `ios/TmuxMobile/Networking/CacheJanitor.swift` — purge / deleteOne / ensureExists.
- `ios/TmuxMobile/Views/QuickLookPreview.swift` — UIViewControllerRepresentable around QLPreviewController.
- `ios/TmuxMobile/Views/BrowserSurfaceView.swift` — the in-grid (or in-sheet) file list view.
- `ios/TmuxMobile/Views/NewBrowserSheet.swift` — name + starting path + recent paths.

**Modified:**
- `ios/TmuxMobile/Models/WarmKey.swift` — add `.browser(UUID)` case + encoded/decoded helpers.
- `ios/TmuxMobile/Models/AppState.swift` — `browserSessions: [BrowserSession]`, `browserStates: [UUID: BrowserState]`, CRUD methods, integration into existing activate/enter/deactivate, lifecycle wiring for CacheJanitor.
- `ios/TmuxMobile/TmuxMobileApp.swift` — call `CacheJanitor.purge()` at startup.
- `ios/TmuxMobile/Views/DrawerListView.swift` — replace `TerminalHostsZStack` with a polymorphic dispatch that shows `BrowserSurfaceView` for browser keys; add long-press on capsule for quick-peek.
- `ios/TmuxMobile/Views/SessionCard.swift` — add browser case rendering (icon-only card, since no terminal content).
- `ios/TmuxMobile/Views/SessionGridView.swift` — emit browser entries in the grid.
- `ios/TmuxMobile/Views/BottomCreateButton.swift` — extend the new-session dialog with a third "新建文件浏览器" option.
- `ios/TmuxMobile/Models/ConnectionConfig.swift` — add `recentBrowserPaths: [String]` (capped at 10) for the new-browser sheet's chip suggestions.

**Untouched:**
- All other P1-P5 work.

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

### Task 1: Model layer — BrowserSession + BrowserState + WarmKey.browser

**Files:**
- Create: `ios/TmuxMobile/Models/BrowserSession.swift`
- Create: `ios/TmuxMobile/Models/BrowserState.swift`
- Modify: `ios/TmuxMobile/Models/WarmKey.swift` (add `.browser(UUID)` case + encoded/decoded)

- [ ] **Step 1: Create BrowserSession**

```swift
import Foundation

/// One row in the drawer that represents a remote file-browser session.
/// Like DirectShell, intentionally NOT Codable — browser sessions do not
/// persist across app launches (matches the cache-cleanup discipline).
struct BrowserSession: Identifiable, Hashable, Sendable {
    let id: UUID
    var name: String
    var startingPath: String
}
```

- [ ] **Step 2: Create BrowserState**

```swift
import Foundation
import Observation

/// Live state for an open browser session (spec § 1). Holds the
/// current path, the cached listing, and loading/error flags. Persists
/// across grid ↔ session navigation so the user returns to where they
/// left off.
@Observable
@MainActor
final class BrowserState {
    let id: UUID
    var currentPath: String
    var entries: [SFTPTransferClient.Entry] = []
    var loading: Bool = false
    var error: String? = nil

    init(id: UUID, startingPath: String) {
        self.id = id
        self.currentPath = startingPath
    }
}
```

- [ ] **Step 3: Extend WarmKey**

Look at the current WarmKey:

```bash
cat ios/TmuxMobile/Models/WarmKey.swift
```

It has `.tmux(Int)` and `.direct(UUID)` cases plus the encoded/decoded helpers from P3-T10. Add `.browser(UUID)`:

```swift
enum WarmKey: Hashable, Sendable {
    case tmux(Int)
    case direct(UUID)
    case browser(UUID)

    var tmuxSessionId: Int? {
        if case .tmux(let id) = self { return id }
        return nil
    }

    var isTmux: Bool {
        if case .tmux = self { return true }
        return false
    }
}
```

Update the encoded/decoded helpers:

```swift
extension WarmKey {
    var encodedString: String {
        switch self {
        case .tmux(let id):    return "tmux:\(id)"
        case .direct(let id):  return "direct:\(id.uuidString)"
        case .browser(let id): return "browser:\(id.uuidString)"
        }
    }

    static func fromEncodedString(_ s: String) -> WarmKey? {
        let parts = s.split(separator: ":", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        let prefix = parts[0]
        let suffix = String(parts[1])
        switch prefix {
        case "tmux":
            guard let id = Int(suffix) else { return nil }
            return .tmux(id)
        case "direct":
            guard let uuid = UUID(uuidString: suffix) else { return nil }
            return .direct(uuid)
        case "browser":
            guard let uuid = UUID(uuidString: suffix) else { return nil }
            return .browser(uuid)
        default:
            return nil
        }
    }
}
```

- [ ] **Step 4: Build**

```bash
cd /Users/ant/apple/ios && xcodegen generate
xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' build 2>&1 | tail -10
```

Expected: BUILD SUCCEEDED. Any compile error about exhaustive switch missing `.browser` case → that's the next callsite to update. Add a `.browser:` fallback case (e.g. `return nil` or `return ""`) at switch sites that should ignore browser keys for now. We'll wire actual behavior in T4.

- [ ] **Step 5: Commit**

```bash
git add ios/TmuxMobile/Models/BrowserSession.swift \
        ios/TmuxMobile/Models/BrowserState.swift \
        ios/TmuxMobile/Models/WarmKey.swift \
        ios/TmuxMobile.xcodeproj
git commit -m "ios: model layer — BrowserSession + BrowserState + WarmKey.browser

Per spec § 1: BrowserSession is the drawer-row metadata (id + name
+ startingPath, NOT Codable). BrowserState is the @Observable live
state (currentPath, entries, loading, error). WarmKey gets a third
.browser(UUID) case + encoded helper for cardOrder persistence.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

### Task 2: CacheJanitor + app-launch purge

**Files:**
- Create: `ios/TmuxMobile/Networking/CacheJanitor.swift`
- Modify: `ios/TmuxMobile/TmuxMobileApp.swift` (call purge at init)

- [ ] **Step 1: Create CacheJanitor**

```swift
import Foundation

/// Disk-cache hygiene for the file-browser feature (spec § 5).
/// Owns a dedicated subdirectory under `temporaryDirectory/` so
/// `purge()` is safe: it can never accidentally touch unrelated tmp
/// files written by other transfers.
enum CacheJanitor {
    /// Dedicated cache directory for browser downloads.
    static let dir: URL = FileManager.default.temporaryDirectory
        .appendingPathComponent("server-browser-cache", isDirectory: true)

    /// Ensure the cache directory exists. Idempotent.
    static func ensureExists() {
        try? FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true
        )
    }

    /// Remove the entire cache directory and re-create it empty. Run
    /// on app launch, on SSH disconnect, and on app foregrounding when
    /// connection is offline.
    static func purge() {
        try? FileManager.default.removeItem(at: dir)
        ensureExists()
    }

    /// Delete one file. Safety-checks the path is inside the cache dir
    /// (paranoid).
    static func deleteOne(_ url: URL) {
        guard url.path.hasPrefix(dir.path) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
```

- [ ] **Step 2: Wire app-launch purge**

In `ios/TmuxMobile/TmuxMobileApp.swift`, find the `@main App` struct. Add an `init`:

```swift
init() {
    CacheJanitor.purge()
}
```

If TmuxMobileApp already has an `init`, add the call inside it.

- [ ] **Step 3: Build + commit**

```bash
cd /Users/ant/apple/ios && xcodegen generate
xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' build 2>&1 | tail -5

git add ios/TmuxMobile/Networking/CacheJanitor.swift \
        ios/TmuxMobile/TmuxMobileApp.swift \
        ios/TmuxMobile.xcodeproj
git commit -m "ios: CacheJanitor — dedicated browser-cache dir + app-launch purge

Per spec § 5: temporaryDirectory/server-browser-cache/ is the only
path the browser feature writes to. CacheJanitor.purge() nukes and
re-creates it; safe because deleteOne() refuses to touch paths
outside that subdir. Called from TmuxMobileApp.init() so every cold
launch starts with an empty cache.

SSH-disconnect purge wiring comes in T9.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

### Task 3: QuickLookPreview wrapper

**Files:**
- Create: `ios/TmuxMobile/Views/QuickLookPreview.swift`

UIViewControllerRepresentable around QLPreviewController for in-app file preview.

- [ ] **Step 1: Create the file**

```swift
import SwiftUI
import QuickLook
import UIKit

/// SwiftUI wrapper around `QLPreviewController` (spec § 7). Shows the
/// supplied file URL with native iOS preview UI (zoom, page nav,
/// share, etc.). On dismiss, the caller is notified via `onDismiss`
/// so it can delete the temp file from the browser cache.
struct QuickLookPreview: UIViewControllerRepresentable {
    let url: URL
    let onDismiss: () -> Void

    func makeUIViewController(context: Context) -> QLPreviewController {
        let vc = QLPreviewController()
        vc.dataSource = context.coordinator
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ vc: QLPreviewController, context: Context) {
        // No update — single static file URL per preview instance.
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(url: url, onDismiss: onDismiss)
    }

    final class Coordinator: NSObject, QLPreviewControllerDataSource, QLPreviewControllerDelegate {
        let url: URL
        let onDismiss: () -> Void

        init(url: URL, onDismiss: @escaping () -> Void) {
            self.url = url
            self.onDismiss = onDismiss
        }

        func numberOfPreviewItems(in c: QLPreviewController) -> Int { 1 }

        func previewController(_ c: QLPreviewController,
                                previewItemAt index: Int) -> QLPreviewItem {
            url as NSURL
        }

        func previewControllerWillDismiss(_ c: QLPreviewController) {
            onDismiss()
        }
    }
}
```

- [ ] **Step 2: Build + commit**

```bash
cd /Users/ant/apple/ios && xcodegen generate
xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' build 2>&1 | tail -5

git add ios/TmuxMobile/Views/QuickLookPreview.swift ios/TmuxMobile.xcodeproj
git commit -m "ios: QuickLookPreview — UIViewControllerRepresentable around QLPreviewController

Per spec § 7: in-app preview for images / PDFs / Office / video /
audio / archives — the same QuickLook engine iOS Files uses. On
dismiss, fires onDismiss so the caller (BrowserSurfaceView) can
delete the temp file from the browser cache (spec § 5).

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

### Task 4: AppState — browserSessions + state + CRUD

**Files:**
- Modify: `ios/TmuxMobile/Models/AppState.swift`

Add the storage and CRUD for browser sessions. Integrate with the existing warm-pool / activeKey plumbing so a browser key can be activeKey just like a tmux key.

- [ ] **Step 1: Add browser storage**

In AppState (group near `directShells`):

```swift
/// User-created file-browser sessions (spec § 1). In-memory only —
/// not persisted across launches, matching DirectShell semantics.
var browserSessions: [BrowserSession] = []

/// Per-browser-session live state (current path, listings).
/// Lifetime = `browserSessions`'s lifetime; cleaned up on removal.
var browserStates: [UUID: BrowserState] = [:]
```

- [ ] **Step 2: Add CRUD methods**

```swift
/// Create a new browser session at the given starting path. Returns
/// the new session id. Spec § 2.
@discardableResult
func createBrowserSession(name: String, startingPath: String) -> UUID {
    let session = BrowserSession(
        id: UUID(),
        name: name.isEmpty ? defaultBrowserName(for: startingPath) : name,
        startingPath: startingPath
    )
    browserSessions.append(session)
    browserStates[session.id] = BrowserState(id: session.id,
                                              startingPath: startingPath)
    addToRecentPaths(startingPath)
    return session.id
}

/// Remove a browser session and its state.
func removeBrowserSession(id: UUID) {
    browserSessions.removeAll { $0.id == id }
    browserStates.removeValue(forKey: id)
    let key = WarmKey.browser(id)
    warmTerminals.removeValue(forKey: key)
    if activeKey == key { activeKey = nil }
    if previousActiveKey == key { previousActiveKey = nil }
    lastEnteredAt.removeValue(forKey: key)
}

/// Default name when the user didn't supply one — last path
/// component, falling back to the full path.
private func defaultBrowserName(for path: String) -> String {
    let trimmed = path.hasSuffix("/") && path.count > 1
        ? String(path.dropLast())
        : path
    let last = (trimmed as NSString).lastPathComponent
    return last.isEmpty ? path : last
}

/// Recent paths used for the new-browser sheet's chip suggestions.
/// Capped at 10, deduped, most-recent first.
private func addToRecentPaths(_ path: String) {
    var recent = config.recentBrowserPaths
    recent.removeAll { $0 == path }
    recent.insert(path, at: 0)
    if recent.count > 10 { recent = Array(recent.prefix(10)) }
    config.recentBrowserPaths = recent
}
```

- [ ] **Step 3: Make `activate(_:)` recognise browser keys**

Look at the existing `activate(_ key: WarmKey)` method. It currently handles `.tmux` and `.direct`. Add a `.browser` branch:

```swift
case .browser(let id):
    guard browserSessions.contains(where: { $0.id == id }) else { return }
    // Browser sessions don't need a PTY — their "warm" state is just
    // the BrowserState being present. Mark warm by putting a sentinel
    // in warmTerminals? No — TerminalSession isn't applicable.
    // Instead, browser sessions are considered "always warm" once
    // created. Just set activeKey.
    // (Browser keys don't enter warmTerminals; consumers should check
    // browserStates[id] instead.)
    break
```

This is the subtle part — browser sessions don't have PTYs, so `warmTerminals[browserKey]` is always nil. The grid card / `BrowserSurfaceView` should check `browserStates[id]` instead.

For the LRU / max-warm-sessions logic, exclude browser keys: they're free (just a JSON listing). Don't count them against the cap. Don't include them in eviction candidates.

In `evictLeastRecentlyUsed()`, filter:

```swift
let candidates = warmTerminals.keys.filter { ... }
```

`warmTerminals` already excludes browser keys (since we don't insert them), so the existing filter is fine.

In `tapCard(_:)`, browser keys don't trigger warming:

```swift
func tapCard(_ key: WarmKey) {
    if case .browser = key {
        // Browser session is always "warm"; just enter.
        enter(key)
        return
    }
    // ... existing logic ...
}
```

In `enter(_ key:)`, the guard `warmTerminals[key] != nil` excludes browser keys. Adjust:

```swift
func enter(_ key: WarmKey) {
    let isWarm: Bool
    switch key {
    case .browser(let id): isWarm = browserStates[id] != nil
    default:               isWarm = warmTerminals[key] != nil
    }
    guard isWarm else { return }
    // ... existing code ...
}
```

- [ ] **Step 4: Add recentBrowserPaths to ConnectionConfig**

In `ConnectionConfig.swift`, add:

```swift
var recentBrowserPaths: [String]
```

Update `static let defaults` to include `recentBrowserPaths: []`.

Update the decoder fallback:

```swift
recentBrowserPaths = (try? c.decode([String].self, forKey: .recentBrowserPaths)) ?? d.recentBrowserPaths
```

Update designated initializer + signature.

- [ ] **Step 5: Build + commit**

```bash
cd /Users/ant/apple/ios
xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' build 2>&1 | tail -10

git add ios/TmuxMobile/Models/AppState.swift ios/TmuxMobile/Models/ConnectionConfig.swift
git commit -m "ios: AppState — browser sessions + state + CRUD; recentBrowserPaths

Per spec § 1-2: browserSessions stores user-created file-browser rows
(in-memory only — like DirectShell). browserStates holds the live
current-path + entries per session. activate/enter/tapCard branch
specially for .browser keys: no PTY warming, just toggle activeKey.
LRU eviction excludes browser keys (they're free).

ConnectionConfig.recentBrowserPaths: a capped-at-10 MRU list used by
the new-browser sheet's chip suggestions.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

### Task 5: BrowserSurfaceView — file list UI

**Files:**
- Create: `ios/TmuxMobile/Views/BrowserSurfaceView.swift`

The actual file browsing UI. Adapt the existing `ServerFileBrowser` logic to be driven by a stable `BrowserState` (passed in or looked up from AppState).

- [ ] **Step 1: Create BrowserSurfaceView**

```swift
import SwiftUI
import UIKit

/// File-browser surface (spec § 8 of file-browser spec). Drives a
/// `BrowserState` from `appState.browserStates`. Long-press a file
/// for the action menu; tap a file to download + preview; tap a
/// folder to navigate in.
struct BrowserSurfaceView: View {
    @Environment(AppState.self) private var appState
    let sessionId: UUID

    @State private var previewURL: PreviewItem? = nil
    @State private var pendingShareURL: URL? = nil
    @State private var pendingLargeFile: SFTPTransferClient.Entry? = nil

    private var state: BrowserState? {
        appState.browserStates[sessionId]
    }

    var body: some View {
        Group {
            if let state {
                content(state: state)
            } else {
                Text("Browser session not found")
                    .foregroundStyle(.secondary)
            }
        }
        .task { await initialLoadIfNeeded() }
        .fullScreenCover(item: $previewURL) { item in
            QuickLookPreview(url: item.url) {
                CacheJanitor.deleteOne(item.url)
                previewURL = nil
            }
            .ignoresSafeArea()
        }
        .sheet(item: Binding(
            get: { pendingShareURL.map(IdentifiedURL.init) },
            set: { pendingShareURL = $0?.url }
        )) { idURL in
            ShareLink(item: idURL.url) {
                Label("Save \(idURL.url.lastPathComponent)", systemImage: "square.and.arrow.up")
                    .padding()
            }
        }
        .confirmationDialog(
            "Download \(pendingLargeFile.map { formatSize($0.size) } ?? "")?",
            isPresented: Binding(
                get: { pendingLargeFile != nil },
                set: { if !$0 { pendingLargeFile = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Download") {
                if let entry = pendingLargeFile {
                    download(entry, then: .preview)
                }
                pendingLargeFile = nil
            }
            Button("Cancel", role: .cancel) {
                pendingLargeFile = nil
            }
        }
    }

    private struct PreviewItem: Identifiable {
        let url: URL
        var id: String { url.path }
    }
    private struct IdentifiedURL: Identifiable {
        let url: URL
        var id: String { url.path }
    }

    @ViewBuilder
    private func content(state: BrowserState) -> some View {
        if state.loading {
            ProgressView().controlSize(.large)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = state.error {
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle").font(.largeTitle)
                Text(error).multilineTextAlignment(.center).padding(.horizontal)
                Button("Retry") { Task { await load() } }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                if state.currentPath != "/" {
                    Button {
                        navigate(up: state)
                    } label: {
                        Label("..", systemImage: "arrow.turn.left.up")
                    }
                }
                ForEach(state.entries) { entry in
                    row(for: entry)
                        .contextMenu {
                            fileMenu(for: entry)
                        }
                }
            }
            .refreshable { await load() }
            .navigationTitle(state.currentPath)
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    @ViewBuilder
    private func row(for entry: SFTPTransferClient.Entry) -> some View {
        Button { tap(entry) } label: {
            HStack {
                Image(systemName: entry.isDirectory ? "folder.fill" : "doc")
                    .foregroundStyle(entry.isDirectory ? Color.accentColor : Color.secondary)
                Text(entry.name)
                Spacer()
                if !entry.isDirectory {
                    Text(formatSize(entry.size))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func fileMenu(for entry: SFTPTransferClient.Entry) -> some View {
        if !entry.isDirectory {
            Button {
                tap(entry)
            } label: {
                Label("Preview", systemImage: "eye")
            }
            Button {
                download(entry, then: .share)
            } label: {
                Label("Open in…", systemImage: "square.and.arrow.up")
            }
            Button {
                UIPasteboard.general.string = entry.id
            } label: {
                Label("Copy path", systemImage: "doc.on.doc")
            }
        }
    }

    // MARK: Actions

    private enum DownloadAction {
        case preview, share
    }

    private func tap(_ entry: SFTPTransferClient.Entry) {
        if entry.isDirectory {
            navigate(into: entry)
        } else {
            let threshold: UInt64 = 50 * 1024 * 1024
            if entry.size > threshold {
                pendingLargeFile = entry
            } else {
                download(entry, then: .preview)
            }
        }
    }

    private func navigate(into entry: SFTPTransferClient.Entry) {
        guard let state else { return }
        state.currentPath = entry.id
        Task { await load() }
    }

    private func navigate(up state: BrowserState) {
        state.currentPath = parentPath(of: state.currentPath)
        Task { await load() }
    }

    private func parentPath(of path: String) -> String {
        let trimmed = path.hasSuffix("/") && path.count > 1
            ? String(path.dropLast())
            : path
        let nsParent = (trimmed as NSString).deletingLastPathComponent
        return nsParent.isEmpty ? "/" : nsParent
    }

    private func download(_ entry: SFTPTransferClient.Entry, then action: DownloadAction) {
        CacheJanitor.ensureExists()
        let dst = CacheJanitor.dir
            .appendingPathComponent("\(UUID().uuidString)-\(entry.name)")
        appState.transfers.enqueueDownload(remotePath: entry.id, localURL: dst)

        // Poll the transfer queue and act on completion.
        Task { @MainActor in
            while let task = appState.transfers.tasks.first(where: { $0.localURL == dst }) {
                if case .done = task.status {
                    handleDownloaded(dst, action: action)
                    return
                }
                if case .failed = task.status { return }
                if case .cancelled = task.status { return }
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
    }

    private func handleDownloaded(_ url: URL, action: DownloadAction) {
        switch action {
        case .preview:
            if QLPreviewController.canPreview(url as QLPreviewItem) {
                previewURL = PreviewItem(url: url)
            } else {
                pendingShareURL = url
            }
        case .share:
            pendingShareURL = url
        }
    }

    private func initialLoadIfNeeded() async {
        guard let state, state.entries.isEmpty, state.error == nil else { return }
        await load()
    }

    private func load() async {
        guard let state else { return }
        state.loading = true
        state.error = nil
        do {
            state.entries = try await appState.transfers.list(remotePath: state.currentPath)
            state.loading = false
        } catch {
            state.error = error.localizedDescription
            state.loading = false
        }
    }

    private func formatSize(_ bytes: UInt64) -> String {
        let bcf = ByteCountFormatter()
        bcf.allowedUnits = [.useKB, .useMB, .useGB]
        bcf.countStyle = .file
        return bcf.string(fromByteCount: Int64(bytes))
    }
}
```

(`QLPreviewController.canPreview(_:)` needs `import QuickLook` at top of file.)

- [ ] **Step 2: Build + commit**

```bash
cd /Users/ant/apple/ios && xcodegen generate
xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' build 2>&1 | tail -5

git add ios/TmuxMobile/Views/BrowserSurfaceView.swift ios/TmuxMobile.xcodeproj
git commit -m "ios: BrowserSurfaceView — file list UI with QuickLook preview

Per spec § 3, 4, 7, 8: list remote dir; tap folder = navigate in;
tap file = download to cache + QuickLook (if previewable) or share
sheet; long-press file = context menu (Preview / Open in… / Copy
path); 50MB threshold prompts before downloading; refreshable.

Cache files deleted post-QuickLook dismissal via CacheJanitor.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

### Task 6: NewBrowserSheet — create persistent browser sessions

**Files:**
- Create: `ios/TmuxMobile/Views/NewBrowserSheet.swift`

- [ ] **Step 1: Create the sheet**

```swift
import SwiftUI

/// Modal for creating a new persistent browser session (spec § 2).
/// Asks for a name + starting path, with recent paths as chip suggestions.
struct NewBrowserSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let onCommit: (_ name: String, _ startingPath: String) -> Void

    @State private var name: String = ""
    @State private var path: String = "~"

    private var isValid: Bool {
        !path.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Browser") {
                    LabeledContent("Name") {
                        TextField("optional", text: $name)
                            .multilineTextAlignment(.trailing)
                            .autocorrectionDisabled(true)
                            .textInputAutocapitalization(.never)
                    }
                    LabeledContent("Path") {
                        TextField("~", text: $path)
                            .multilineTextAlignment(.trailing)
                            .autocorrectionDisabled(true)
                            .textInputAutocapitalization(.never)
                    }
                }

                if !appState.config.recentBrowserPaths.isEmpty {
                    Section("Recent paths") {
                        ForEach(appState.config.recentBrowserPaths, id: \.self) { p in
                            Button(p) { path = p }
                                .foregroundStyle(.tint)
                        }
                    }
                }
            }
            .navigationTitle("New Browser")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        onCommit(name, path.trimmingCharacters(in: .whitespaces))
                        dismiss()
                    }
                    .disabled(!isValid)
                }
            }
        }
    }
}
```

- [ ] **Step 2: Wire into the create-session dialog**

In `BottomCreateButton.swift` (or wherever the "新建" dialog is — look at DrawerListView's existing confirmationDialog), add a third button:

```swift
Button("新建文件浏览器") { showNewBrowserSheet = true }
```

Add the sheet binding to DrawerListView:

```swift
@State private var showNewBrowserSheet = false
```

And the sheet modifier on the top-level ZStack:

```swift
.sheet(isPresented: $showNewBrowserSheet) {
    NewBrowserSheet { name, cwd in
        let id = appState.createBrowserSession(name: name, startingPath: cwd)
        appState.enter(.browser(id))
    }
}
```

- [ ] **Step 3: Build + commit**

```bash
cd /Users/ant/apple/ios && xcodegen generate
xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' build 2>&1 | tail -5

git add ios/TmuxMobile/Views/NewBrowserSheet.swift \
        ios/TmuxMobile/Views/DrawerListView.swift \
        ios/TmuxMobile.xcodeproj
git commit -m "ios: NewBrowserSheet — create persistent browser sessions

Per spec § 2: name + starting path + chip suggestions from
ConnectionConfig.recentBrowserPaths. Wired into DrawerListView's
existing \"新建\" confirmation dialog as the third option.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

### Task 7: SessionCard + DrawerListView — browser case routing

**Files:**
- Modify: `ios/TmuxMobile/Views/SessionCard.swift`
- Modify: `ios/TmuxMobile/Views/SessionGridView.swift`
- Modify: `ios/TmuxMobile/Views/DrawerListView.swift`

Render browser entries in the grid; route to BrowserSurfaceView when activeKey is a browser.

- [ ] **Step 1: Extend DrawerEntry**

In `Models/DrawerEntry.swift`, add a browser case:

```swift
enum DrawerEntry: Identifiable, Hashable {
    case tmux(TmuxSession)
    case direct(DirectShell)
    case browser(BrowserSession)

    var id: WarmKey {
        switch self {
        case .tmux(let s):    return .tmux(s.id)
        case .direct(let d):  return .direct(d.id)
        case .browser(let b): return .browser(b.id)
        }
    }

    var displayName: String {
        switch self {
        case .tmux(let s):    return s.name
        case .direct(let d):  return d.name
        case .browser(let b): return b.name
        }
    }
}
```

- [ ] **Step 2: Include browsers in SessionGridView entries**

In `SessionGridView.swift`, update `entries`:

```swift
private var entries: [DrawerEntry] {
    let raw = appState.sessions.map(DrawerEntry.tmux) +
              appState.directShells.map(DrawerEntry.direct) +
              appState.browserSessions.map(DrawerEntry.browser)
    // ... existing cardOrder sorting ...
}
```

- [ ] **Step 3: Update SessionCard thumbnail for browser case**

In `SessionCard.swift`'s `thumbnailContent`, add a browser branch:

```swift
case .browser(let session):
    VStack(spacing: 6) {
        Image(systemName: "folder.fill")
            .font(.system(size: 28))
            .foregroundStyle(.tint)
        Text(session.startingPath)
            .font(.system(size: 9, design: .monospaced))
            .foregroundStyle(.secondary)
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 8)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
```

- [ ] **Step 4: Route activeKey == .browser to BrowserSurfaceView**

In `DrawerListView.swift`, in the `drawerBody` ZStack, update the terminal-area dispatch:

```swift
if let popupTerminal = appState.popupTerminal {
    PopupTerminalView(terminal: popupTerminal)
} else if case .browser(let id) = appState.activeKey {
    NavigationStack {
        BrowserSurfaceView(sessionId: id)
    }
    .background(Color(.systemBackground))
} else {
    TerminalHostsZStack(...)  // existing
}
```

The InputBar / ScrollWheelOverlay / VoicePushToTalkOverlay should probably NOT mount when browsing — they're terminal-specific. Wrap them in a condition:

```swift
if case .browser = appState.activeKey {
    // No InputBar / scroll wheel / voice overlay for browser sessions
} else {
    InputBar()
}
```

And conditional `.overlay(...)` for the scroll wheel + voice overlays.

- [ ] **Step 5: Build + commit**

```bash
cd /Users/ant/apple/ios
xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' build 2>&1 | tail -10

git add ios/TmuxMobile/Models/DrawerEntry.swift \
        ios/TmuxMobile/Views/SessionGridView.swift \
        ios/TmuxMobile/Views/SessionCard.swift \
        ios/TmuxMobile/Views/DrawerListView.swift
git commit -m "ios: grid + drawer — browser session rendering

Per spec § 8 (file-browser): grid shows browser cards (folder icon +
starting path label); tapping enters BrowserSurfaceView. InputBar,
ScrollWheelOverlay and VoicePushToTalkOverlay are suppressed for
browser sessions (terminal-only chrome).

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

### Task 8: Long-press capsule — quick-peek at current pane path

**Files:**
- Modify: `ios/TmuxMobile/Views/CapsuleTitleBar.swift`
- Modify: `ios/TmuxMobile/Views/DrawerListView.swift`

Per spec § 8 of file-browser spec: long-press the capsule name in a terminal session → ephemeral browser sheet at the resolved `pane_current_path`.

- [ ] **Step 1: Add a long-press handler on the capsule**

In `CapsuleTitleBar.swift`, add an `onLongPressName: () -> Void` parameter. On the Text name area:

```swift
.onLongPressGesture {
    Haptics.commit()
    onLongPressName()
}
```

Keep the existing `.onTapGesture` for collapse-to-list.

- [ ] **Step 2: Wire from DrawerListView**

In DrawerListView, pass:

```swift
onLongPressName: {
    Task { await openQuickPeekBrowser() }
}
```

Add the handler:

```swift
@State private var quickPeekPath: String? = nil

private func openQuickPeekBrowser() async {
    guard let id = appState.activeTerminalId else { return }
    guard let cwd = await appState.paneCurrentPath(forSessionId: id) else { return }
    quickPeekPath = cwd
}
```

Add a `.sheet(item:)` mounting a one-shot BrowserSurfaceView. Since BrowserSurfaceView needs a sessionId, create an ephemeral one for the sheet:

```swift
.sheet(item: Binding(
    get: { quickPeekPath.map(IdentifiedPath.init) },
    set: { quickPeekPath = $0?.path }
)) { idPath in
    QuickPeekBrowserSheet(path: idPath.path)
}

private struct IdentifiedPath: Identifiable {
    let path: String
    var id: String { path }
}
```

And add the QuickPeekBrowserSheet view (in the same file or a small companion):

```swift
struct QuickPeekBrowserSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    let path: String

    @State private var sessionId: UUID? = nil

    var body: some View {
        NavigationStack {
            Group {
                if let sessionId {
                    BrowserSurfaceView(sessionId: sessionId)
                } else {
                    ProgressView()
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("📌 Keep") {
                        // Quick-peek → persistent. Already created;
                        // just leave it in appState.browserSessions.
                        sessionId = nil  // detach from sheet's cleanup
                        dismiss()
                    }
                    .disabled(sessionId == nil)
                }
            }
        }
        .onAppear {
            sessionId = appState.createBrowserSession(name: "", startingPath: path)
        }
        .onDisappear {
            // If user dismissed without "📌 Keep", clean up the
            // ephemeral session. The Keep button nils sessionId
            // before dismiss so we don't tear it down.
            if let sid = sessionId {
                appState.removeBrowserSession(id: sid)
            }
        }
    }
}
```

- [ ] **Step 3: Build + commit**

```bash
cd /Users/ant/apple/ios
xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' build 2>&1 | tail -5

git add ios/TmuxMobile/Views/CapsuleTitleBar.swift \
        ios/TmuxMobile/Views/DrawerListView.swift
git commit -m "ios: long-press capsule — quick-peek at pane_current_path

Per spec § 8 of file-browser spec: long-press the capsule name in a
terminal session resolves pane_current_path via SSH and pops a
sheet-presented BrowserSurfaceView at that path. The sheet creates
an ephemeral BrowserSession that's removed on dismissal, UNLESS the
user taps \"📌 Keep\" to promote it to the persistent drawer.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

### Task 9: Cache purge on SSH disconnect

**Files:**
- Modify: `ios/TmuxMobile/Models/AppState.swift`

Cache should be purged whenever the SSH connection fails / disconnects so we don't keep secrets around if the user moves to a different server.

- [ ] **Step 1: Add purge on connection state transitions**

In `AppState.swift`, find where `connection` is set to `.disconnected` or `.error`. Add a `CacheJanitor.purge()` call after the assignment.

Likely sites: error handler in the reconnect loop, `disconnect()` method, error paths in SSH connection setup.

If `connection` has a `didSet` observer, that's the cleanest hook:

```swift
var connection: ConnectionState = .disconnected {
    didSet {
        if case .error = connection { CacheJanitor.purge() }
        if case .disconnected = connection { CacheJanitor.purge() }
    }
}
```

If `connection` is not currently `didSet`-observable, add a property observer.

- [ ] **Step 2: Build + commit**

```bash
cd /Users/ant/apple/ios
xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' build 2>&1 | tail -5

git add ios/TmuxMobile/Models/AppState.swift
git commit -m "ios: purge browser cache on SSH disconnect / error

Per spec § 5: cached files are tied to the current connection's
session. When connection drops to disconnected or error, nuke the
browser cache directory immediately.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

### Task 10: End-to-end verification + README

- [ ] **Step 1: Tests + build**

```bash
cd /Users/ant/apple/ios
xcodebuild test -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' 2>&1 | tail -5
```

Expected: TEST SUCCEEDED.

- [ ] **Step 2: Manual UI checklist**

1. From the home grid, tap "+" → see three options (tmux / direct shell / file browser). Tap "新建文件浏览器" → see NewBrowserSheet with name + path + (empty) recents. ✅
2. Create a browser at `~`. It appears as a card in the grid with folder icon + path label. ✅
3. Tap the browser card → enters BrowserSurfaceView, lists the home directory. ✅
4. Tap a folder → navigates in. ✅
5. Tap a small PNG / JPG → QuickLook opens with the image. ✅
6. Dismiss QuickLook → the temp file is gone from `/tmp/server-browser-cache/` (verify via shell on simulator: `ls $TMPDIR/server-browser-cache/`). ✅
7. Tap a > 50MB file → confirmation dialog "Download X MB?" appears. ✅
8. Long-press a file → context menu with Preview / Open in… / Copy path. Try Copy path — pasteboard has the path. ✅
9. From a tmux session, long-press the capsule name → quick-peek sheet opens at the pane's cwd. Browse, dismiss. ✅
10. Open the quick-peek again, browse, tap "📌 Keep" → sheet dismisses, a new browser card appears in the grid at that path. ✅
11. Quit the app, relaunch → browser sessions are GONE (ephemeral) but `recentBrowserPaths` survives. ✅
12. Disconnect SSH (e.g. toggle Mac SSH off briefly) → cache dir is empty on inspection. ✅

- [ ] **Step 3: Update README**

In `ios/README.md`, add to the Views/Models/Networking sections:

```
Views/
  BrowserSurfaceView.swift     remote file list with QuickLook preview (spec § 8 of fb)
  NewBrowserSheet.swift        create persistent browser session
  QuickLookPreview.swift       UIViewControllerRepresentable around QLPreviewController

Models/
  BrowserSession.swift         drawer-row metadata (id + name + startingPath)
  BrowserState.swift           @Observable per-session state (currentPath, entries)

Networking/
  CacheJanitor.swift           browser-cache dir manager (purge / deleteOne)
```

Commit:

```bash
git add ios/README.md
git commit -m "docs: README — P6 file-browser components"
```

---

## Done Criteria

- [ ] All 10 tasks complete.
- [ ] `xcodebuild test` is green.
- [ ] CacheJanitor purges on launch and on SSH disconnect.
- [ ] BrowserSurfaceView previews previewable files via QuickLook.
- [ ] Long-press capsule opens quick-peek at cwd.
- [ ] No regressions in tmux / direct-shell / grid / scroll / voice flows.

## Hand-off

After P6, all six plans (P1-P6) of the mobile-input-and-scroll redesign + file-browser spec are complete. The feature branch is ready for review and merge to main.
