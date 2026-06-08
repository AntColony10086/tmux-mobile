# Server File Browser — Sessions, In-App Preview, Cache Hygiene

**Date:** 2026-05-21
**Branch:** `feature/ssh-direct-terminal` (continuation)
**Status:** Design — pending user review before implementation plan

---

## Problem

The app already has solid SFTP plumbing — `SFTPTransferClient` (list /
upload / download / 32KB streaming), `TransferManager` (progress
tracking), and a `ServerFileBrowser` sheet that lets the user pick a
file and download it. But two things are missing:

1. **The browser is a modal sheet**, summoned only from `InputBar`'s 📎
   long-press menu. The user wants it as a **peer to tmux / direct-shell
   sessions** — selectable from the drawer, multiple instances allowed,
   ArcSwitcher-switchable, with persistent per-session state (current
   path).
2. **Files always exit the app** via `ShareLink`. The user wants
   **in-app preview** for images, PDFs, and any other format iOS can
   render — without bouncing through the system share sheet for the
   common case.

A secondary concern: **cache hygiene**. Downloads currently stream to
the system temp directory, where iOS eventually evicts them but only
under disk pressure. The user wants explicit cleanup so files don't
linger on the device.

## Goal

- Treat a "file browser" as a first-class drawer entry, like a
  direct-shell row.
- Tap a previewable file → in-app `QLPreviewController` — never leaves
  the app.
- Tap a non-previewable file → straight to system share sheet (so the
  user can pick "Files", "Save Image", "Open with…", etc.). No
  intermediate "do you want to download?" prompt — by user choice.
- Files > 50MB → prompt "download (X MB) over SSH?" before transfer.
- Browser sessions can be created multiple times (each with its own
  starting path), and the warm pool / ArcSwitcher treats them just like
  terminal sessions.
- Cache: dedicated subdirectory `tmp/server-browser-cache/`, wiped at
  app launch, SSH disconnect, and immediately after each `QLPreview`
  dismisses.

## Research

`QLPreviewController` (Apple's QuickLook framework) is the
industry-standard in-app preview component. Apple's own Files, Mail,
Notes, and Photos use it for attachment preview. It natively handles:

- Images: JPG, PNG, HEIC, GIF, WebP, TIFF, BMP
- PDFs (full pagination, search, scrubbing)
- Office: .docx, .xlsx, .pptx
- Plain text + many programming source files
- Markdown
- ZIP archives (browseable contents)
- 3D models: .usdz, .reality
- Video: .mp4, .mov, .m4v (with playback controls)
- Audio: .mp3, .m4a, .wav (with scrubber)
- Property lists, RTF, vCard

For SwiftUI: wrap `QLPreviewController` in `UIViewControllerRepresentable`
and present in a `.fullScreenCover`. Apple ref:
[QLPreviewController](https://developer.apple.com/documentation/quicklook/qlpreviewcontroller).

QuickLook decides previewability via `QLPreviewController.canPreview(_:)`,
which we use to drive the tap behavior.

## Design

### 1. Data model

```swift
/// One row in the drawer that represents a remote file-browser session.
/// Like DirectShell, intentionally NOT Codable — browser sessions do not
/// persist across app launches (matches the cache-cleanup discipline).
struct BrowserSession: Identifiable, Hashable, Sendable {
    let id: UUID
    var name: String          // user-facing label (e.g. "logs", "projects")
    var startingPath: String  // immutable; used when (re)warming
}
```

`AppState` gains:

```swift
var browserSessions: [BrowserSession] = []
// Warm "state" for browser sessions: current path, listing cache, etc.
var browserStates: [UUID: BrowserState] = [:]
```

`BrowserState` is the in-memory equivalent of `TerminalSession` for
browsers:

```swift
@Observable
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

`WarmKey` gets a third case:

```swift
enum WarmKey: Hashable, Sendable {
    case tmux(Int)
    case direct(UUID)
    case browser(UUID)   // ← new
}
```

ArcSwitcher and `activationOrder` already key off `WarmKey`, so the new
case slots in with no further changes there.

### 2. UX flow

**Create:** The existing `BottomCreateButton` confirmation dialog grows
a third option:

```
新建
─────────────────────────
新建 tmux 会话
新建 SSH 直连终端
新建文件浏览器                  ← new
取消
```

Tapping "新建文件浏览器" opens a small sheet asking for:
- **Name** (default: last path component of starting path)
- **Starting path** (text field, default `~`; recents shown below as
  tappable chips)

On commit, a new `BrowserSession` is appended and (optionally,
auto-activates same as direct shells).

**Activate & enter:** Same gestures as direct shells — tap the
activation dot, tap the row to enter.

**Inside the browser surface:**

```
┌──────────────────────────────────────────────────┐
│   /Users/example/logs                   ↻        │  ← header
├──────────────────────────────────────────────────┤
│ ↰ ..                                              │
│ 📁 archive/                                       │
│ 📁 nginx/                                         │
│ 📄 access.log                          24.7 MB    │
│ 🖼 latest-screenshot.png                  1.2 MB  │
│ 📄 report.pdf                            812 KB   │
│ ...                                               │
└──────────────────────────────────────────────────┘
```

- **Tap a directory** → navigate in (current `cd-into` behavior)
- **Tap a file** → flow described below
- **Long-press a file** → action menu
- **Swipe down on header** → pull-to-refresh (reuses SwiftUI
  `.refreshable`)
- **Path tap** → breadcrumb dropdown to jump to any ancestor

The browser inherits the same chrome the terminal sessions have:
`CapsuleTitleBar` shows the browser name; the popup-icon slot is hidden
(no popup concept for browsers).

### 3. File tap behavior

Pseudocode:

```swift
func tap(_ entry: SFTPTransferClient.Entry) {
    if entry.isDirectory { navigate(to: entry); return }

    if entry.size > 50 * 1024 * 1024 {
        confirmLargeDownload(entry) // user confirms; on accept: continue
    }

    let cached = cacheURL(for: entry)
    download(entry, to: cached) { [weak self] result in
        switch result {
        case .success(let url):
            if QLPreviewController.canPreview(url as QLPreviewItem) {
                self?.presentQuickLook(url)
            } else {
                self?.presentShareSheet(url)   // option (b) — user's pick
            }
        case .failure: surfaceError(...)
        }
    }
}
```

`presentQuickLook` shows a `.fullScreenCover` wrapping
`QLPreviewController`. On dismiss, the cached file is deleted
immediately (see § 5).

`presentShareSheet` uses `UIActivityViewController` so iOS shows
"Save to Files", "Save Image", "Copy", etc. The file stays in cache
until the next cleanup tick (caching scope outlives the share sheet
intentionally — the user might pick Files which then moves it).

### 4. Long-press menu

Reachable on long-press of any file row:

- **Preview** — same as tap if previewable, else "Open with…"
- **Download to device** — explicit ShareLink (skip QuickLook)
- **Open in system share sheet** — `UIActivityViewController`
- **Copy remote path** — to pasteboard
- **Send to active terminal as cd** — if there's a foreground terminal
  in the warm pool, write `cd <path>\n` into it. (Tiny power-user
  convenience; the dir analogue of "drag a folder onto Terminal" on
  macOS.)

### 5. Cache management

**Storage location:**

```swift
let cacheDir = FileManager.default.temporaryDirectory
    .appendingPathComponent("server-browser-cache", isDirectory: true)
```

This directory is **owned exclusively by the browser feature**. Other
transfers (upload-from-device, the legacy ShareLink-style server browse
on InputBar 📎) keep using their existing paths. We never delete files
outside this subdirectory.

**Filename scheme:** `<UUID>-<remote-basename>` so it's unambiguous and
human-readable when viewed in QuickLook's title bar.

**Cleanup triggers** — `CacheJanitor.purge()` runs:

1. **On app launch.** Wired into `TmuxMobileApp.init` / `App` scene
   `.onAppear`. Synchronous, blocks startup by milliseconds.
2. **On SSH disconnect.** `AppState.connection` transitioning to
   `.error` or `.disconnected` calls `purge()`. This catches the user's
   exact phrasing "当这个连接被强制中断的时候".
3. **After QuickLook dismisses.** Per-file deletion of just the
   previewed item — minimal residency.
4. **On app backgrounding** (optional, Phase 2). `scenePhase ==
   .background` → purge older-than-N-minutes files. Skipped from v1 to
   avoid deleting files still being shared via system share sheet.

**Purge implementation:**

```swift
enum CacheJanitor {
    static let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("server-browser-cache", isDirectory: true)

    static func purge() {
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir,
            withIntermediateDirectories: true)
    }

    static func ensureExists() { ... }

    static func deleteOne(_ url: URL) {
        guard url.path.hasPrefix(dir.path) else { return }  // safety
        try? FileManager.default.removeItem(at: url)
    }
}
```

Test invariants:
- `purge()` after writing N files → directory contains 0 files.
- `purge()` outside the cache subdir → does not touch unrelated tmp
  files (verified by writing a sentinel elsewhere first).

### 6. Multi-browser support

`browserSessions` is a free-grow list (same as `directShells`). Each
session has its own `BrowserState` in `browserStates`. Activation and
warm-pool semantics reuse `WarmKey` → no special-case logic in
ArcSwitcher / activation order / `enter()`.

There's no "max warm browsers" limit by default (browsers are cheap —
just a path and an entry list). If we hit perf issues we can apply the
same `maxWarmSessions` cap, but it's unlikely.

### 7. Preview component

```swift
struct QuickLookPreview: UIViewControllerRepresentable {
    let url: URL
    let onDismiss: () -> Void

    func makeUIViewController(context: Context) -> QLPreviewController {
        let vc = QLPreviewController()
        vc.dataSource = context.coordinator
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ vc: QLPreviewController,
                                 context: Context) { }

    func makeCoordinator() -> Coordinator { Coordinator(url: url,
                                                         onDismiss: onDismiss) }

    final class Coordinator: NSObject,
        QLPreviewControllerDataSource, QLPreviewControllerDelegate {
        let url: URL
        let onDismiss: () -> Void
        init(url: URL, onDismiss: @escaping () -> Void) {
            self.url = url; self.onDismiss = onDismiss
        }
        func numberOfPreviewItems(in c: QLPreviewController) -> Int { 1 }
        func previewController(_ c: QLPreviewController,
                                previewItemAt i: Int) -> QLPreviewItem {
            url as NSURL
        }
        func previewControllerWillDismiss(_ c: QLPreviewController) {
            onDismiss()
        }
    }
}
```

Used as:

```swift
.fullScreenCover(item: $previewURL) { id in
    QuickLookPreview(url: id.url) {
        CacheJanitor.deleteOne(id.url)
        previewURL = nil
    }
    .ignoresSafeArea()
}
```

### 8. Quick-peek from a terminal session

A common workflow: you're in a shell, `cd`'d somewhere, and want to look
at a file there — say, a screenshot you just generated, a log, a
report. Building a new browser session is overkill. Bridge:

**Long-press anywhere on `CapsuleTitleBar`** → context menu pops up.
First (and currently only) item:

```
📁  浏览当前路径
   (Browse files at <pane_current_path>)
```

Selecting it:

1. Calls `appState.paneCurrentPath(forSessionId:)` to resolve the cwd of
   the active shell (works for both tmux panes and direct shells —
   direct shells resolve from `$PWD` via `pwd` over the existing SSH
   channel).
2. Opens an **ephemeral** `BrowserSurfaceView` as a sheet (mirroring
   the existing `PopupTerminalView` pattern at 88% height with the same
   chrome). This is **not** a persistent `BrowserSession`; dismissing
   the sheet drops the state entirely. The user stays in the terminal.
3. All tap / preview behavior inside the sheet is identical to a
   permanent browser session, including QuickLook and cache discipline.

Why ephemeral instead of permanent: dogfooding showed users usually
want a one-shot peek; persisting every cwd browse would clutter the
drawer. If the user wants a permanent browser at that path, the sheet
has an "📌 钉在 drawer" button in its top bar that converts the
ephemeral state into a real `BrowserSession` on commit.

The capsule's existing tap-to-collapse, tap-to-swap (§ 7 of the
input/scroll spec), and tap-to-toggle-popup gestures are preserved.
Long-press is currently free for both tmux and direct-shell capsules,
so this is a non-conflicting addition.

### 9. Drawer body polymorphism

`DrawerListView.drawerBody` currently switches on
`appState.popupTerminal` to choose between `PopupTerminalView` and
`TerminalHostsZStack`. We extend that switch with a third branch:

```swift
if let popup = appState.popupTerminal {
    PopupTerminalView(terminal: popup)
} else if appState.activeKey?.isBrowser == true {
    BrowserSurfaceView(key: appState.activeKey!)
} else {
    TerminalHostsZStack(...)
}
```

`BrowserSurfaceView` is the per-session UI — basically the existing
`ServerFileBrowser` body but driven by a long-lived `BrowserState`
instead of `@State` properties, and with the chrome stripped (no
NavigationStack header — the drawer's `CapsuleTitleBar` already plays
that role).

## Implementation Sketch (file-level)

| File | Change |
|---|---|
| `Models/BrowserSession.swift` | **New.** Identifiable + Hashable + Sendable, no Codable. |
| `Models/BrowserState.swift` | **New.** @Observable. Owns `currentPath`, `entries`, `loading`, `error`, history navigation. |
| `Models/WarmKey.swift` | Add `case browser(UUID)`. Update derived helpers (`isTmux`, etc.). |
| `Models/AppState.swift` | `browserSessions` + `browserStates` + CRUD methods. Activation/enter/deactivate gain `case .browser`. |
| `Views/NewBrowserSheet.swift` | **New.** Name + starting path + recent paths. Mirrors `NewDirectShellSheet`. |
| `Views/DrawerListView.swift` | "+" sheet gains the 3rd row; drawer body switches in `BrowserSurfaceView`; new state `quickPeekBrowserPath: String?` drives the ephemeral peek sheet. |
| `Views/CapsuleTitleBar.swift` | Add `.contextMenu` (long-press) with "Browse current path" item. Plus the leading-side `⇆` swap button from the input/scroll spec § 7. |
| `Views/BrowserSurfaceView.swift` | **New.** The in-drawer file list. Adapted from `ServerFileBrowser`. Accepts an optional `BrowserState` (persistent) or initializes its own (ephemeral peek mode). Top-bar shows "📌 钉在 drawer" button only in ephemeral mode. |
| `Views/QuickLookPreview.swift` | **New.** UIViewControllerRepresentable wrapper. |
| `Views/SessionRowView.swift` | Recognize `.browser` and render with `folder.badge.gear` icon. |
| `Networking/CacheJanitor.swift` | **New.** purge / deleteOne / ensureExists. |
| `Networking/TerminalSession.swift` or `Models/AppState.swift` | On `.connection` transition to `.error` / `.disconnected`, call `CacheJanitor.purge()`. |
| `TmuxMobileApp.swift` | Call `CacheJanitor.purge()` at startup. |

The existing `ServerFileBrowser` sheet (📎 long-press → "Browse
server") stays — that's a quick-grab path for *uploading* and the legacy
share. Eventually it could be deprecated, but it's orthogonal to this
spec.

## Persistence

- `BrowserSession` is **not Codable**, by design — browser sessions die
  on app exit just like direct shells. The user can quickly recreate
  via "+" if they had a frequently-used path.
- Recent-path **suggestions** in `NewBrowserSheet` *do* persist — a
  small `recentBrowserPaths: [String]` in `ConnectionConfig` (capped at
  10). New schema field, additive, custom decoder already handles
  missing-key fallback.

## Out of Scope (v1)

- **In-place editing** of remote files. (Requires a text editor surface
  + write-back; separate effort.)
- **Drag and drop** files between browser surfaces / out to other apps.
- **Multi-select / bulk download.**
- **Server-side search** (`find`-driven). Filter-in-current-dir is fine.
- **Symlink resolution UI.** Symlinks render with their immediate
  target listed; following them is deferred.
- **Thumbnails for images in the list.** v2 polish. v1 shows a generic
  doc icon for files of any type.

## Testing

- **Unit:** `BrowserState` navigation (cd / .., breadcrumb jumps);
  `CacheJanitor.purge` deletes everything under the cache dir and
  *only* under it; `WarmKey.browser` equality / hash.
- **Integration:** SFTP listing against a recorded server fixture (the
  existing `SSHTmuxClient` test harness can be extended).
- **Manual:** create 3 browser sessions at different paths; switch
  among them via ArcSwitcher and verify per-session current-path is
  preserved; tap a PNG → QuickLook opens; dismiss QuickLook → cached
  file is gone (`ls tmp/server-browser-cache`); pull SSH cable → cache
  is empty on next foreground; kill and relaunch app → cache empty.
- **Manual (quick peek):** `cd /var/log` in a shell session → long-press
  the capsule → "Browse current path" → sheet opens at `/var/log`;
  dismiss → terminal still foregrounded; tap "📌 钉在 drawer" instead
  of dismissing → a new `BrowserSession` row appears in the drawer at
  `/var/log`.

## Open Questions

_(None — all three brainstorm questions resolved: 50MB threshold,
unknown types go straight to system share, multi-browser supported.)_
