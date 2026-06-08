# TmuxMobile — Engineering Reference

**Audience:** Anyone modifying this project (including future-you).
**Goal:** From this single file, find any feature's source location, understand how it
fits the whole, and know which knobs to turn for any reasonable change.

The user-facing intro is in [`README.md`](./README.md). This file is the navigation
map. If you want to rebuild the project from scratch with an LLM agent, see
[`REBUILD_PROMPT.md`](./REBUILD_PROMPT.md).

---

## 1. One-page mental model

```
                       ┌─────────────────────────────────────┐
                       │     iPhone / iPad (this app)        │
                       │                                     │
                       │  SwiftUI views ────► AppState ◄──── │
                       │      │                  │           │
                       │      │                  │ owns      │
                       │      ▼                  ▼           │
                       │  TerminalHost      SSHTmuxClient ──┐│
                       │  (SwiftTerm)            │          ││
                       │      ▲                  │ exec     ││
                       │      │   bytes          │ tmux ls, ││
                       │      │                  │ kill,    ││
                       │  TerminalSession ◄──────┤ rename,  ││
                       │  (per-session PTY)      │ pane_in_ ││
                       │      │                  │ mode etc ││
                       └──────┼──────────────────┼──────────┘│
                              │                  │           │
                              ▼                  ▼           │
                       ┌───────────────────────────────┐     │
                       │     Mac running OpenSSH       │     │
                       │            +                  │     │
                       │       tmux (server)           │     │
                       │                               │     │
                       │  • exec channel: tmux cmds    │     │
                       │  • PTY channel: tmux attach   │     │
                       │  • SFTP channel: file xfer ◄──┘     │
                       └───────────────────────────────┘
```

Three TCP connections per app session:
1. **Polling SSH** (one, shared): `SSHTmuxClient`/`SSHTransport`, executes `tmux ls`,
   `kill-session`, `rename-session`, `pane_current_path`, `pane_in_mode`. Also serves
   as the SFTP host (lazy `makeSFTPFactory()`).
2. **Per-PTY SSH** (one per warm session): `TerminalSession` opens its own
   `Citadel.SSHClient`, requests a PTY, runs `tmux attach -t '$N'`, streams stdout/
   stderr to `onBytes`. Independent on purpose: a PTY hang won't take down polling.
3. **SFTP** (lazy, shared with polling SSH): `SFTPTransferClient` reuses the polling
   `Citadel.SSHClient`, so no extra connection unless a transfer is actually queued.

There is **no server-side daemon**. The app drives a stock tmux server via plain
SSH-exec. Older design notes that mention a "tmux-mobile" Python daemon are
historical; the current app uses direct `tmux` commands plus a PTY.

---

## 2. Directory map

```
ios/
├── README.md                       end-user / build doc
├── ENGINEERING.md                  this file
├── REBUILD_PROMPT.md               agent-rebuild prompt
├── project.yml                     xcodegen input → Xcode project
├── Package.swift                   SPM mirror for type-checking via swift build
├── TmuxMobile.xcodeproj/           generated, do NOT hand-edit
│
├── TmuxMobile/                     iOS app target sources
│   ├── TmuxMobileApp.swift         @main, WindowGroup, AppState.shared
│   ├── ContentView.swift           ZStack of ConnectionStatusBar + DrawerListView
│   ├── Info.plist                  bundle id, usage descriptions
│   │
│   ├── Models/
│   │   ├── AppState.swift          @Observable singleton; everything lives here
│   │   ├── Session.swift           TmuxSession (id, name, attached, windows)
│   │   ├── ConnectionConfig.swift  user-config + CustomKey + defaults
│   │   ├── FileTransfer.swift      TransferDirection / Status / Task
│   │   └── TransferManager.swift   queue, ≤2 concurrent, observable
│   │
│   ├── Networking/
│   │   ├── SSHClient.swift         SSHTransport actor (Citadel wrapper)
│   │   ├── SSHTmuxClient.swift     tmux operations + parseSessions
│   │   ├── TerminalSession.swift   per-session PTY lifecycle
│   │   └── SFTPTransferClient.swift 32 KiB chunked up/down + dir list
│   │
│   ├── Storage/
│   │   ├── KeychainManager.swift   password persistence
│   │   └── StateCache.swift        on-disk session JSON cache
│   │
│   ├── Voice/
│   │   └── SpeechRecognizer.swift  SFSpeechRecognizer hold-to-talk wrapper
│   │
│   └── Views/
│       ├── ConnectionStatusBar.swift  red/orange/gray banner
│       ├── DrawerListView.swift       root list + drawer host
│       ├── SessionListView.swift      list rows: tap enter, long-press rename, swipe delete
│       ├── GestureAwareScrollView.swift UIKit-backed scroll/tap arbiter
│       ├── TerminalHostView.swift     SwiftTerm bridge (UIViewRepresentable)
│       ├── InputBar.swift             keyboard toggle + special keys row
│       ├── VoicePushToTalkOverlay.swift voice + review editor send
│       ├── ScrollWheelOverlay.swift   scrollback ruler + inertia loop
│       ├── CapsuleTitleBar.swift      drawer title + popup trigger
│       ├── SettingsView.swift         host / port / user / behavior / keys
│       ├── ServerFileBrowser.swift    SFTP directory browser
│       └── TransferProgressOverlay.swift transfer queue rows
│
├── TmuxMobileTests/                XCTest target
│   ├── ModelTests.swift            JSON + shell-quoting + config/policy validation
│   ├── AppStateActivationTests.swift grid/warm/send routing state tests
│   ├── ScrollWheelMathTests.swift  scroll wheel pure math
│   └── SSHTmuxClientTests.swift    parseSessions, path prefix
│
├── TmuxMobileSources/              SPM mirror of TmuxMobile/ (subset)
└── .build/                         SPM artifacts (gitignored typically)
```

`TmuxMobileSources/` exists only so `Package.swift` can type-check the project
against Citadel without going through Xcode (useful when the Metal toolchain is
broken — see §14). Treat it as a generated mirror; the iOS app builds from
`TmuxMobile/` only.

---

## 3. Build & install

### Generate the Xcode project

```bash
cd ios
brew install xcodegen          # one-time
xcodegen generate              # regenerates TmuxMobile.xcodeproj from project.yml
```

`xcodegen` is the source of truth for: bundle id, deployment target, package
dependencies, Info.plist keys, targets, and signing defaults. **Never** edit
`TmuxMobile.xcodeproj` by hand — modify `project.yml` and re-run
`xcodegen generate`.

### Simulator build

```bash
xcodebuild \
  -project TmuxMobile.xcodeproj \
  -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  build
```

### Device install (over USB)

```bash
# 1. Build for the device
xcodebuild \
  -project TmuxMobile.xcodeproj \
  -scheme TmuxMobile \
  -destination 'generic/platform=iOS' \
  -allowProvisioningUpdates \
  build

# 2. Locate the .app bundle
APP=$(find ~/Library/Developer/Xcode/DerivedData -path '*Products/Debug-iphoneos/TmuxMobile.app' | head -1)

# 3. List devices, install, launch
xcrun devicectl list devices
xcrun devicectl device install app --device <DEVICE_UDID> "$APP"
xcrun devicectl device process launch --device <DEVICE_UDID> com.example.tmuxmobile
```

Replace `com.example.tmuxmobile` with the bundle id you signed.

### SwiftPM mirror check (currently stale; not a green gate)

```bash
/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift build \
  --triple arm64-apple-ios17.0-simulator
```

This mirror is useful only after `TmuxMobileSources/` is refreshed to match the
Xcode app target. As of 2026-05-31 it is stale: several mirrored symlinks are
broken and newer app types are missing from the mirror, so the authoritative
local verification path is `xcodebuild build/test` against `TmuxMobile.xcodeproj`.

### Tests

```bash
xcodebuild test \
  -project TmuxMobile.xcodeproj \
  -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17'
```

---

## 4. The state machine

There are exactly two top-level UI states. They live in one root view (`DrawerListView`)
that uses `matchedGeometryEffect` to morph between them.

```
                   tap session row
   ┌────────────┐ ─────────────────► ┌──────────────────────┐
   │            │                    │                      │
   │  List      │                    │   Terminal drawer    │
   │  (default) │                    │   (one session live) │
   │            │ ◄───────────────── │                      │
   └────────────┘  tap title bar     └──────────────────────┘
        │                                       │
        │ tap gear                              │ swipe right-edge
        ▼                                       ▼
   ┌────────────┐                        ┌──────────────────┐
   │ Settings   │                        │ Arc switcher     │
   │  sheet     │                        │ (overlay, modal) │
   └────────────┘                        └──────────────────┘
                                                 │
                                                 ▼ release
                                         switches activeKey
                                         (still in drawer state)
```

- **Driving variables:** `AppState.activeKey: WarmKey?` selects the current
  tmux/direct/browser target; `drawerExpanded` decides whether the full drawer is
  visible or the list remains in front.
- **Backing pool:** `AppState.warmTerminals: [WarmKey: TerminalSession]` holds
  live tmux/direct PTYs after a user enters a terminal. The list screen does not
  mount live terminal panes.
- **List refresh policy:** the list polls tmux metadata at
  `config.effectiveListRefreshMs` (default 1000 ms). Open a terminal for live PTY
  output.
- **Settings:** independent sheet driven by `AppState.showSettings`, can open from
  either state.

---

## 5. AppState — the source of truth

File: `TmuxMobile/Models/AppState.swift`. Singleton via `AppState.shared`, exposed
to the view tree via `.environment(appState)`. `@MainActor @Observable`.

### Mutable state

| Field | Type | Purpose |
|---|---|---|
| `activeKey` | `WarmKey?` | Selected tmux/direct/browser target for the drawer and InputBar. |
| `drawerExpanded` | `Bool` | Whether the full drawer is visible; when false the list is visible. |
| `warmTerminals` | `[WarmKey: TerminalSession]` | Warm tmux/direct PTYs. Browser sessions use `browserStates`, not PTYs. |
| `previousActiveKey` | `WarmKey?` | Most recent prior selected target for swap/warm priority. |
| `lastPreview` / `lastPreviewPolledAt` | `[Int: String]` / `[Int: Date]` | Legacy snapshot state retained for tests/old config paths. |
| `showSettings` | `Bool` | Settings sheet visibility. |
| `ctrlArmed` | `Bool` | Sticky Ctrl modifier; cleared after one keystroke. |
| `config` | `ConnectionConfig` | Persisted to UserDefaults on `didSet`; also reconciles list polling and terminal ownership. |
| `connection` | `ConnectionState` | Live polling-client state. |
| `reconnectBackoff` | `TimeInterval` | 5 → 10 → 20 → 30 (capped); resets to 5 on success. |
| `sessions` | `[TmuxSession]` | Last polled session list (also persisted to `StateCache`). |
| `transfers` | `TransferManager` | SFTP queue. Lazily wires up to the polling client's `Citadel.SSHClient`. |
| `cwdCache` | `[Int: (path, Date)]` | 30s TTL per session, fed by `paneCurrentPath`. |

### Computed conveniences

- `expandedSessionId` / `activeTerminalId` — tmux-only aliases derived from
  `activeKey` for older call sites.
- `activeTerminal: TerminalSession?` — current foreground session, if warm.
- `targetTerminal: TerminalSession?` — popup terminal if open, otherwise the
  selected active terminal.
- `visibleSendFailureNotice` — per-target send failure banner for the current
  input target.

### Methods (grouped by intent)

**Lifecycle**
- `start()` — wires app-foreground/background observers, calls `connect()` if config is usable.
- `connect()` async — establishes polling SSH, runs one `refreshList()`.
- `disconnect()` async — tears down all warm PTYs + polling SSH.
- `testConnection()` async → `String?` — one-shot probe used by Settings.

**Session CRUD**
- `refreshList()` / `pollListOnce()` — `tmux list-sessions`.
- `createSession(name:)` / `killSession(id:)` / `renameSession(id:, newName:)` async.

**Terminal foreground and live PTY ownership**
- `tapCard(_:)` — legacy alias; row taps should use `enterCard(_:)`.
- `enterCard(_:)` / `enter(_:)` — select a row, open or reuse its live PTY, and
  show the drawer.
- `deactivate(_:)` / `closeWarm(_:)` — tear down a warm PTY without killing tmux.
- `reconcileGridRefreshPolicy()` — legacy name; now prunes vanished tmux PTYs and
  keeps list preview polling stopped.
- `isWarm(_:) -> Bool`.

**Input**
- `sendBytesToTarget(_:)` / `sendTextToTarget(_:submit:)` — readiness-aware
  send helpers that return/report `SendResult` and retain editor text on failure.
- `toggleCtrl()` / `markCtrlAutoDisarmed()`.

**Tmux pane queries (used by gestures)**
- `paneCurrentPath(forSessionId:)` — 30s cache, returns absolute path or nil.
- `refreshInScrollback()` — verifies `inScrollback` against tmux's `pane_in_mode`.

**Secrets**
- `currentPassword()` / `savePassword(_)` — keychain account is `"user@host:port"`.

### Why a singleton?

The two SSH connection types (polling and per-session PTYs) need a shared owner so
their lifecycles can be coordinated (background → tear down PTYs, foreground →
refresh list). Putting that owner in a singleton lets any view reach it via
`@Environment(AppState.self)` without prop-drilling.

---

## 6. Networking layer

### `SSHClient.swift` — `SSHTransport` actor

Wraps a single `Citadel.SSHClient`. Serializes `executeCommand` calls (Citadel's
single-channel semantics), wraps errors into `SSHError`, and exposes the underlying
client for SFTP reuse.

Notable choices:
- `hostKeyValidator: .acceptAnything()` — fine for personal LAN, not for hostile networks.
- `reconnect: .never` — AppState handles reconnect with backoff.
- `algorithms: .all` — broad compatibility, covers RSA + AES128-CTR + DH-group14.

`shellSingleQuote(_:)` lives here. Always wrap user-controlled strings (session names,
ids in `$N` form, paths) before interpolating into a remote command.

### `SSHTmuxClient.swift` — `actor SSHTmuxClient`

High-level wrapper. One method per tmux operation:

| Method | tmux command |
|---|---|
| `listSessions()` | `tmux list-sessions -F '#{session_id}\|#{session_name}\|#{session_attached}\|#{session_windows}' 2>/dev/null \|\| true` |
| `createSession(name:)` | `tmux new-session -d -s NAME` |
| `killSession(id:)` | `tmux kill-session -t '$N'` |
| `renameSession(id:, newName:)` | `tmux rename-session -t '$N' NEW` |
| `paneCurrentPath(forId:)` | `tmux display -p -t '$N' '#{pane_current_path}'` |
| `paneInMode(forId:)` | `tmux display -p -t '$N' '#{pane_in_mode}'` (returns `"1"` or `"0"`) |

Every command is prefixed with `pathPrefix` =
`PATH=/opt/homebrew/bin:/usr/local/bin:$PATH ` so non-interactive SSH shells find
tmux regardless of `.zshrc` quirks.

`parseSessions(_:)` is `static` and tested in isolation
(`SSHTmuxClientTests.testParseSessionsLine` and friends).

`makeSFTPFactory()` returns a closure that hands the *same* `Citadel.SSHClient` to
the SFTP layer — so the SFTP channel multiplexes onto the polling connection
instead of opening a second TCP socket.

### `TerminalSession.swift` — `@MainActor final class TerminalSession`

One instance per warm session. Each owns its own `Citadel.SSHClient` (independent
of the polling client).

Lifecycle: `init` → `start(cols:rows:)` → `write(_:)` and `resize(cols:rows:)` from
the view → `close()` → `onClose(error?)` fires exactly once.

Inside `start`, after PTY negotiation, the very first write is:
```
tmux attach -t '$N'\n
```
(LF terminator, because the PTY is in cooked mode and needs Enter to submit.)

Scrollback gesture helpers (called by `ScrollWheelOverlay`):

| Method | Bytes | Meaning |
|---|---|---|
| `sendEnterScrollback()` | `1B 5B 35 3B 32 7E` | S-PageUp; relies on user's tmux binding `bind-key -T root S-PageUp copy-mode -u` or equivalent |
| `sendScrollLineUp()` | `19` | Ctrl-Y — vim-style scroll-up in copy-mode-vi |
| `sendScrollLineDown()` | `05` | Ctrl-E — vim-style scroll-down in copy-mode-vi |

> **Why Ctrl-Y / Ctrl-E and not `k` / `j`?** `k`/`j` only move the caret, not the
> viewport — at the edge of the visible region they appear to do nothing. Ctrl-Y /
> Ctrl-E always shift the view.

### `SFTPTransferClient.swift` — `actor SFTPTransferClient`

Chunk size: **32 KiB** (matches Citadel's internal block). Higher counts re-roundtrip
overhead per byte but cap concurrency.

- `upload(localURL:, remotePath:, progress:)` — streams via `FileHandle`.
- `download(remotePath:, localURL:, progress:)` — streams to a `FileHandle`. Total
  size unknown for some servers, so progress UI uses a stretching curve.
- `list(remotePath:)` — directories first, then files, both alphabetical (case-insensitive).

Wired into `AppState.transfers` (a `TransferManager`) which enforces ≤2 concurrent
transfers and exposes observable rows for `TransferProgressOverlay`.

---

## 7. UI components

### Root: `ContentView` + `DrawerListView`

`ContentView` is thin: a `ZStack` of `ConnectionStatusBar` and `DrawerListView`,
plus a `.sheet` for Settings.

`DrawerListView` is the workhorse. Two layers:

1. **Home surface** — `SessionListView`, a lightweight list of tmux, direct shell,
   and browser rows. Row tap enters, long-press renames, and trailing swipe
   reveals delete. `GestureAwareScrollView` lets scrolling win when the finger
   moves.
2. **Drawer body** — `CapsuleTitleBar`, optional `TransferProgressOverlay`, the
   selected `TerminalHostView` or `BrowserSurfaceView`, then `InputBar` at the
   bottom for terminal targets. `ScrollWheelOverlay` is mounted for terminal drawers.

The drawer host mounts only when expanded, so sitting on the list does not keep
terminal panes rendering. List progress comes from tmux metadata polling.

Animation is keyed on `drawerExpanded`; the selected row and title share the
`drawerNS` namespace.

### `TerminalHostView`

`UIViewRepresentable` around `SwiftTerm.TerminalView` directly. Tapping the
terminal makes it first responder (via SwiftTerm's own tap handler), summoning
the soft keyboard and routing keystrokes directly into the PTY via
`UIKeyInput`. The InputBar's keyboard-toggle button drives focus explicitly
via two closures on `TerminalSession` (`requestFocus` / `requestUnfocus`)
that `makeUIView` wires to `becomeFirstResponder` / `resignFirstResponder` on
the view.

Key configuration:
- Font: Menlo 13 pt
- Foreground: white (brighter than SwiftTerm default)
- Background: black
- `allowMouseReporting = false` (taps must not become mouse events)
- `isScrollEnabled = false` and `panGestureRecognizer.isEnabled = false`
  (scrolling is owned by `ScrollWheelOverlay`)
- `inputAccessoryView = nil` (the custom `InputBar` is the keyboard accessory)

Coordinator wires `terminal.feed(byteArray:)` from `session.onBytes` and posts
`session.start(cols:rows:)` on first size callback, `session.resize(...)` on each
subsequent change.

### `InputBar`

Stacked vertically:

```
┌───────────────────────────────────────────────────────┐
│ voice strip (only while recording)                    │
├───────────────────────────────────────────────────────┤
│ special keys row — horizontal scroll, customizable    │
├───────────────────────────────────────────────────────┤
│ ┌──┐  ┌────────────────────────────────┐  ┌──┐ ┌──┐  │
│ │EE│  │  text field (40–62 pt compact, │  │mi│ │ ✈ │  │
│ │KB│  │   220 pt expanded)             │  │c │ │ 📎│  │
│ └──┘  └────────────────────────────────┘  └──┘ └──┘  │
└───────────────────────────────────────────────────────┘
```

**Current layout:** `InputBar` is intentionally slim: a 40×40 keyboard-toggle
button plus a horizontally scrolling row of custom/special keys. Typing itself
goes through the active SwiftTerm view after the keyboard toggle focuses it; the
bar does not keep a buffered text field.

**Editor/voice entry:** long-press the keyboard button (or use the voice
gestures from the list/drawer) to open `VoicePushToTalkOverlay` in review mode.
The review editor sends `text + CR` as one logical operation through
`appState.sendTextToTarget(_:submit:)`.

**Send semantics:** all user-originated sends go through completion-aware
`SendResult` paths:
- `InputBar` special keys call `appState.sendBytesToTarget`.
- Voice/review editor calls `appState.sendTextToTarget`.
- SwiftTerm keyboard delegate calls `TerminalSession.writeUserInput` and reports
  the result back to `AppState`.

Success means the local PTY writer accepted the bytes. Not-ready/write-failure
records a per-target `visibleSendFailureNotice`; editor/review text is retained
and only clears after success.

**Sticky Ctrl:** A `CustomKey` with `isCtrlModifier: true` toggles
`appState.ctrlArmed`. SwiftTerm consumes the next ASCII letter, maps it to a
control byte (0x01–0x1A), sends it to the PTY, and notifies AppState to disarm.

### `VoicePushToTalkOverlay`

Owns both voice capture and the review text editor. Review sends go through
`AppState.sendTextToTarget(_:submit:)`; success dismisses and clears the editor,
while not-ready/failure keeps the text and shows an inline error. List-row voice
gestures and InputBar keyboard-button long-press both route into this overlay.

### `GestureAwareScrollView`

UIKit-backed scroll view used by `SessionListView` so list scrolling wins when
the finger moves, while taps/long-presses still reach rows. The hosted SwiftUI
root is only replaced when `contentFingerprint` changes.

### `ScrollWheelOverlay`

Right-edge-summoned scroll wheel. In terminal mode it is tmux-aware: it enters
copy-mode via S-PageUp and sends line-scroll keys. Pure velocity/line math lives
in `ScrollWheelMath`.

**Tunables** (`ScrollWheelOverlay.swift`):
- `edgeWidth = 24` pt
- `summonThreshold = 40` pt
- `stripWidth = 36` pt
- `idleDismissSeconds = 4`
- `tmuxEnterSeedLines = 12`

While dragging, an animated wheel/ruler renders near the right edge with
headroom labels in tmux-aware mode.

The scroll loop is a single `Task` started in `handleChange` when the gesture
begins:
1. `await appState.refreshInScrollback()` — verify current copy-mode state.
2. If not in copy-mode, send `sendEnterScrollback()` (S-PageUp), wait one tick,
   then start scrolling.
3. Loop: read `fingerDy`, compute `lps`, sleep `1.0/lps`, send `Ctrl-Y` or `Ctrl-E`.
4. Haptic throttled to ~20 Hz (only fires when interval ≥ 0.05 s).
5. Cancelled by `handleEnd`.

Animations: thumb color cross-fades with `.easeOut(0.2)` on `thumbColor`; speed
badge transitions with `.easeOut(0.18)` keyed on `Int(lps.rounded())` plus
`.contentTransition(.numericText())` for smooth digit rolls.

### `SettingsView`

Form with sections/tabs for server, display, input, advanced, and about:
- **Server**: host, port, username, password (SecureField, written to Keychain).
- **Display**: terminal display behavior such as auto-scroll.
- **Input**: speech locale and editable custom/special key row.
- **Advanced**: history tail (Stepper 500...10000 step 500), list progress
  polling interval, cache/debug controls.
- **Test Connection**: spawns a probe `SSHTmuxClient`, runs one `listSessions`,
  reports success or error.

`AddCustomKeySheet` has two modes:
- **Preset**: categories (Basics / Arrows / Nav / Ctrl-letter / Function).
- **Raw bytes**: label + hex string (space- or comma-separated, accepts `0x` prefix).

### `ConnectionStatusBar`

Renders nothing when `connection == .connected`. Otherwise:
- `.connecting` → orange banner + spinner.
- `.disconnected` → gray banner with icon.
- `.error(msg)` → red banner with message + Settings button.

### `ServerFileBrowser`

Sheet that lets the user navigate SFTP and tap a file to download to a temp URL.
On success, `onDownloaded(URL)` fires; `InputBar` then opens a `ShareLink` sheet.

### `TransferProgressOverlay`

One row per `TransferTask` from `appState.transfers`. Direction icon, filename
(middle-truncated), status text or percent, 80 pt progress bar, dismiss button.
Success rows auto-fade after 1.5 s; failures stay until dismissed.

---

## 8. Data flow walkthroughs

### A. User taps a terminal row

```
SessionListView / SessionListRow
 └─ row tap: appState.enterCard(key)
      ├─ open/reuse TerminalSession if needed (tmux/direct only)
      ├─ selectWarmKey(key)
      └─ drawerExpanded = true

TerminalSession.start(default cols/rows)
 ├─ opens its own Citadel.SSHClient (independent of polling)
 ├─ requests PTY (xterm-256color, cols × rows)
 ├─ tmux: writes "tmux attach -t '$N'\n"
 ├─ direct: optionally writes "cd <cwd>; clear\n"
 └─ streams bytes → previewText + SwiftTerm subscribers
```

### B. User sends text / keys

```
InputBar special key
 └─ appState.sendBytesToTarget(bytes)
     ├─ snapshots current target key / popup-vs-host target
     ├─ targetTerminal.writeUserInput(bytes)
     │    └─ TerminalSession.write → await outbound.write(ByteBuffer)
     └─ reportSendResult(success/notReady/failed)

Voice/review editor Send
 └─ appState.sendTextToTarget(text, submit: true)
     ├─ payload = UTF8(text) + CR
     ├─ await TerminalSession.writeUserInput(payload)
     ├─ success: dismiss review + clear text
     └─ notReady/failed: keep text + show inline retry/error

SwiftTerm keyboard delegate
 └─ TerminalHostView.Coordinator.send(source:data:)
     ├─ suppress replay-generated terminal responses synchronously
     ├─ snapshot send target at delegate emission time
     └─ await writeUserInput then report the scoped SendResult
```

### C. Left-edge swipe to scroll back

```
ScrollWheelOverlay edge-strip DragGesture.onChanged (first event)
 ├─ anchor = value.startLocation
 ├─ fingerDy = 0
 └─ startScrollLoop()
    ├─ await appState.refreshInScrollback()
    │    └─ SSHTmuxClient.paneInMode(forId: activeTerminalId alias)
    │        → if differs from TerminalSession.inScrollback, sync it
     └─ Task loop:
         ├─ read fingerDy (lives in @State, updated by onChanged)
         ├─ lps = linesPerSecond(absDy: |fingerDy|)  // 0 inside deadZone
        ├─ if !session.inScrollback:
        │    activeTerminal.sendEnterScrollback()    // S-PageUp
        │    session.inScrollback = true
         │    haptic.impactOccurred()
         │    sleep one tick, continue
         ├─ goingUp ? sendScrollLineUp() : sendScrollLineDown()
         ├─ haptic throttled to interval ≥ 0.05s
         └─ sleep max(minInterval, 1/lps)

Concurrently, ruler view re-renders:
 ├─ thumb position = anchor.y + clampedDy
 ├─ thumb color = gray/blue/orange/red bucket from lps
 ├─ thumb scaleY/scaleX = function of speedFraction
 └─ speed badge text contentTransition(.numericText())

onEnded:
 ├─ scrollTask.cancel()
 └─ anchor = nil  → triggers spring transition to scale 0.82 + opacity 0
```

### D. Grid refresh policy reconciles

```
Trigger: config change, interval change, active/previous change, drawer/list
visibility change, successful list refresh, disconnect/error.

AppState.reconcileGridRefreshPolicy()
 ├─ prune vanished tmux warm terminals/previews if requested
 ├─ compute GridRefreshPolicy.plan(...)
 │    ├─ active tmux: live + force warm + never snapshot-polled
 │    ├─ previous/fast tmux: live if budget allows
 │    └─ slow/cold tmux: snapshot interval
 ├─ stop policy-owned warm sessions no longer desired
 ├─ activate desired live tmux keys inside budget
 └─ previewPoller.start(intervalsMs:) or stop()
```

### E. Connection loss + reconnect

```
SSHTmuxClient throws (e.g. network drop)
 └─ AppState.handleClientError(error)
     ├─ connection = .error(error.localizedDescription)
     ├─ client.disconnect()
     └─ scheduleReconnect()
         └─ Task.sleep(reconnectBackoff seconds)
             ├─ reconnectBackoff = min(reconnectBackoff * 2, 30)
             └─ connect()
                 ├─ success → connection = .connected, reconnectBackoff = 5,
                 │            refreshList()
                 └─ failure → schedule again (5, 10, 20, 30, 30, ...)

ConnectionStatusBar mirrors state (orange/gray/red banner).
Warm PTYs are independent — they may also die, each triggering its own onClose
which removes that key from `warmTerminals`, clears scoped send notices, and
clears `activeKey`/`previousActiveKey` if needed.
```

---

## 9. Feature → file map

If you want to change… look at…

| Concern | File(s) | Look for |
|---|---|---|
| Bundle id and deployment target | `project.yml` | `PRODUCT_BUNDLE_IDENTIFIER`, `IPHONEOS_DEPLOYMENT_TARGET` |
| iOS permission strings | `project.yml` § `info.properties` | `NSSpeechRecognitionUsageDescription`, … |
| Citadel / SwiftTerm versions | `project.yml` § `packages` and `Package.swift` | bump `exactVersion`; rerun `xcodegen generate` |
| Default special keys row | `Models/ConnectionConfig.swift` lines 67–85 | `defaultInputBarKeys` |
| Default speech locale, history tail, etc. | `Models/ConnectionConfig.swift` lines 87–97 | `static let defaults` |
| List progress polling interval | `Models/ConnectionConfig.swift`, `Models/AppState.swift`, `Views/Settings/SettingsAdvancedView.swift` | `listRefreshMs`, `SessionListPollingPolicy` |
| Legacy grid/snapshot policy kept for tests | `Models/ConnectionConfig.swift`, `Models/AppState.swift`, `Networking/TmuxPreviewPoller.swift` | `GridRefreshPolicy`, `gridSnapshotIntervalsForPolling` |
| Live terminal pool ceiling | `Models/ConnectionConfig.swift`, `Models/AppState.swift` | `effectiveMaxWarmSessions`, `evictLeastRecentlyUsed` |
| Adding a new persisted config field | `Models/ConnectionConfig.swift` (struct + decoder + defaults), `SettingsView.swift` | add the field, default it in the custom decoder, surface a UI control |
| Reconnect backoff curve | `Models/AppState.swift` `scheduleReconnect` and `reconnectBackoff` | the `min(... * 2, 30)` line |
| What "session is active" means | `Models/AppState.swift` `activeKey` + `drawerExpanded` | grep for `selectWarmKey`, `tapCard`, `enterCard` |
| Tmux command flags / format string | `Networking/SSHTmuxClient.swift` | one method per command |
| PATH that tmux is run under | `Networking/SSHTmuxClient.swift` `pathPrefix` | top of the actor |
| SSH host-key validation policy | `Networking/SSHClient.swift` `connect` and `TerminalSession.start` | `hostKeyValidator: .acceptAnything()` |
| Scrollback wire format (S-PageUp, Ctrl-Y/E) | `Networking/TerminalSession.swift` | `sendEnterScrollback / sendScrollLineUp / sendScrollLineDown` |
| Terminal font / colors | `Views/TerminalHostView.swift` `makeUIView` | `font`, `nativeForegroundColor`, `nativeBackgroundColor` |
| Drawer open/close animation | `Views/DrawerListView.swift` `.animation(.spring(…), value: appState.drawerExpanded)` | the spring constants |
| Title bar height | `Views/DrawerListView.swift` `drawerTitleBar` | `minHeight: 44, maxHeight: 44` |
| Row off-screen distance | `Views/DrawerListView.swift` `offscreenDistance` | one screen height |
| InputBar layout / special keys | `Views/InputBar.swift` | `keyboardToggleButton`, `specialKeysScroll` |
| Editor/voice send behavior | `Views/VoicePushToTalkOverlay.swift`, `Models/AppState.swift` | `commitToActiveTerminal`, `sendTextToTarget`, `showSendFailure` |
| Direct keyboard send behavior | `Views/TerminalHostView.swift`, `Networking/TerminalSession.swift` | `Coordinator.send`, `writeUserInput`, `SendResult` |
| Sticky Ctrl semantics | `Views/InputBar.swift` + `Models/AppState.swift` `ctrlArmed` | `isCtrlModifier`, `markCtrlAutoDisarmed` |
| List scroll/tap arbitration | `Views/GestureAwareScrollView.swift`, `Views/SessionListView.swift` | `contentFingerprint`, tap/long-press callbacks |
| Scroll wheel tuning / edge geometry | `Views/ScrollWheelOverlay.swift`, `Views/ScrollWheelMath.swift` | `edgeWidth`, `summonThreshold`, `lines(forFingerDelta:)` |
| Haptic throttle for the scroll loop | `Views/ScrollWheelOverlay.swift` `startScrollLoop` | tier / interval checks |
| Connection-status banner colors / copy | `Views/ConnectionStatusBar.swift` | the `switch` on `connection` |
| Settings sheet sections / controls | `Views/SettingsView.swift` | one section per `Section { }` |
| Adding a new entry to the keys-row picker | `Views/SettingsView.swift` `AddCustomKeySheet` + `PresetCategory` | add a `PresetKey` |
| SFTP chunk size | `Networking/SFTPTransferClient.swift` | constant near the top |
| Transfer concurrency cap | `Models/TransferManager.swift` | `maxConcurrent` |
| Where the file picker resolves the remote path | `Views/InputBar.swift` `handleFilePick` + `AppState.paneCurrentPath` | uses `pane_current_path` via 30 s cache |

---

## 10. Common modification recipes

### "Add a new tmux command"

1. Add a method to `Networking/SSHTmuxClient.swift`, prefixed with `pathPrefix`,
   quoting any user input with `shellSingleQuote(_:)`.
2. If the result needs parsing, write a static `parse...` and unit-test it in
   `TmuxMobileTests/SSHTmuxClientTests.swift`.
3. Add an `AppState` method that calls it and routes errors through
   `handleClientError` (for connection failures) or returns a string (for one-shot
   actions like `createSession`).
4. Wire a UI affordance.

### "Add a new persisted user setting"

1. In `Models/ConnectionConfig.swift`:
   - Add the `var` to the struct.
   - Add a default in `static let defaults`.
   - Add a fallback line to the custom `init(from decoder:)` — this is what keeps
     old saved configs from being wiped when you add fields.
   - Add the field to `CodingKeys` if you've broken automatic synthesis.
2. In `Views/SettingsView.swift`, add a control inside the appropriate `Section`.
   Use `@Bindable var appState` and bind to `appState.config.yourField` (the
   `didSet` on `config` will persist + evict).

### "Change the drawer expand/collapse feel"

`Views/DrawerListView.swift`:
- The motion is keyed on `appState.drawerExpanded` on the root ZStack.
- List/row hit handling lives in `SessionListView` + `GestureAwareScrollView`.
- The morphed title/card element uses the shared `drawerNS` namespace.

### "Move a gesture from one edge to the other"

Two things have to flip together:
1. The outer **edge strip alignment** — `.overlay(alignment: .leading)` vs
   `.overlay(alignment: .trailing)` and the corresponding `value.startLocation.x`
   check in `handleChange`.
2. The **interior layout math** — for an arc, negate the `cos` in `pointOnArc`;
   for the ruler, change `rulerX` (e.g. `Self.rulerInset` vs
   `screenWidth - Self.rulerInset`) and the badge horizontal offset, and the
   transition's `anchor:`.

(History: a recent commit `f25f09b ios: align mic to 40pt + swap edges (left=scroll,
right=switcher)` did exactly this swap — useful diff to read if you're doing it again.)

### "Change send behavior"

For buffered text/review sends, edit `VoicePushToTalkOverlay.commitToActiveTerminal`
and `AppState.sendTextToTarget`. For direct keyboard bytes, edit
`TerminalHostView.Coordinator.send` and `TerminalSession.writeUserInput`. Keep
the `SendResult` contract: success clears editor state; not-ready/failure keeps
text and shows a scoped notice.

### "Change list polling cost"

The user setting is `ConnectionConfig.listRefreshMs`, normalized by
`ConnectionConfig.normalizedListRefreshMs`. Runtime scheduling lives in
`AppState.startSessionListPolling` and `SessionListPollingPolicy`. Keep list
polling metadata-only; do not reintroduce background live pane rendering on the
list.

### "Use a different SSH library"

Practically: `Networking/SSHClient.swift`, `Networking/TerminalSession.swift`, and
`Networking/SFTPTransferClient.swift` are the only files that import Citadel. Replace
`Citadel.SSHClient` with whichever library's primary; preserve the interface that
`SSHTmuxClient` and `TerminalSession.start` expect (`withPTY`, `executeCommand`,
SFTP factory). Then update `project.yml` § packages and `Package.swift` dependencies.

### "Add support for tmux windows / panes (not just sessions)"

This would be a structural change. Today, `TmuxSession` is the unit of navigation;
`TerminalHostView` shows one PTY per session and tmux's own window navigation is
left to the user via Ctrl-B keystrokes. To add a list of windows, you'd extend
`TmuxSession` with `windowsList`, add a `tmux list-windows -t '$N'` method, and
either:
- expose windows in `DrawerListView` as a nested layer, or
- add an in-drawer/window picker overlay that selects the active tmux target.

---

## 11. Tests

Current XCTest files (`TmuxMobileTests/`):

- **`ModelTests.swift`** — JSON round-trip of `TmuxSession`, `shellSingleQuote` edge
  cases, `ConnectionConfig` normalization, refresh policy, poll attempt tracking,
  and send-target pure helpers.
- **`AppStateActivationTests.swift`** — warm/active selection, grid refresh
  reconciliation, browser/direct cleanup, send failure notice scoping, and
  not-ready/failure send contracts.
- **`ScrollWheelMathTests.swift`** — scroll wheel pure math for line counts,
  velocity tiers, and inertia.
- **`SSHTmuxClientTests.swift`** — `parseSessions` happy path, malformed/blank lines,
  dashes in names, CRLF endings, `pathPrefix` content.

Not covered by tests: network I/O, SwiftUI views, speech recognition, file transfers,
keychain. Manual on-device testing handles those.

---

## 12. Server-side requirements

The Mac you're connecting to needs:
1. **SSH server enabled** — System Settings → General → Sharing → Remote Login.
2. **A username + password** for that account. (Or extend the SSH layer to add
   key-based auth.)
3. **tmux installed** — `brew install tmux`. The app prepends
   `PATH=/opt/homebrew/bin:/usr/local/bin:$PATH` so non-interactive shells find it
   without depending on the user's `.zshrc`.
4. **A tmux config that binds Shift-PageUp to enter copy-mode**, e.g.
   ```
   bind-key -T root S-PageUp copy-mode -u
   ```
   This is what `sendEnterScrollback()` triggers. Without it, the first scroll-up
   gesture will do nothing — the loop will continue trying to send Ctrl-Y but the
   pane won't be in copy-mode.

The polling client and PTY connections each open ports on demand. No daemon, no
listener, no extra software.

---

## 13. Persistence

- **Password** — Keychain. Account string: `"<username>@<host>:<port>"`. See
  `Storage/KeychainManager.swift`.
- **ConnectionConfig** — `UserDefaults` under `"connection.config"`, JSON-encoded.
  Custom decoder defaults missing fields, so adding new fields doesn't wipe saved
  configs.
- **Sessions snapshot** — JSON file in the app's Documents directory under
  `TmuxMobileCache/sessions.json`, written by `Storage/StateCache.swift` after
  every poll that changes. Used to populate the list before the first online poll
  completes (offline cold-start).
- **One-time key migrations** — `AppState.applyOneTimeKeyMigrations(_:)` runs once
  per migration flag (UserDefaults bool) to inject keys into existing users' rows
  without overriding intentional deletions. Add new ones inside the same function.

---

## 14. Known issues & caveats

- **`acceptAnything()` host-key validator.** Reasonable for a personal LAN tool;
  not for a hostile network. To harden, swap the validator in `SSHClient.swift`
  (and `TerminalSession.swift`) for a fingerprint-pinned variant and surface a
  TOFU UI on first connect.
- **Permission prompts** for Speech and Microphone fire on first mic long-press.
  Without both granted, voice input is disabled and the InputBar shows an inline
  hint. The Info.plist strings are in `project.yml` § `info.properties`.
- **SwiftPM mirror is stale.** `Package.swift` / `TmuxMobileSources/` is not the
  release build path. Use `xcodebuild build/test` against the generated Xcode
  project as the green gate.
- **No CI configured.** Add a workflow under `.github/workflows/` running
  `xcodebuild build/test`; include the SwiftPM mirror only after
  `TmuxMobileSources/` is repaired.
- **Landscape enabled.** `UISupportedInterfaceOrientations` includes portrait and
  both landscape directions. Keep terminal size calculations based on current
  window bounds, not static portrait screen assumptions.
- **InputBar consumes the entire bottom row.** SwiftUI's keyboard avoidance is
  disabled (`.ignoresSafeArea(.keyboard, edges: .bottom)` on the drawer body) and
  `KeyboardObserver` drives the bottom padding manually. If you redesign the
  bar, keep both of these consistent or the keyboard will jiggle on appearance.

---

## Quick navigation cheat sheet

```
HACK THE…           OPEN…
state               TmuxMobile/Models/AppState.swift
tmux wire           TmuxMobile/Networking/SSHTmuxClient.swift
PTY scrollback keys TmuxMobile/Networking/TerminalSession.swift (sendScrollLine* / sendEnterScrollback)
input/send          TmuxMobile/Views/InputBar.swift + VoicePushToTalkOverlay.swift
scroll gesture      TmuxMobile/Views/ScrollWheelOverlay.swift + ScrollWheelMath.swift
list gestures       TmuxMobile/Views/GestureAwareScrollView.swift + SessionListView.swift
drawer animation    TmuxMobile/Views/DrawerListView.swift
settings sheet      TmuxMobile/Views/SettingsView.swift
file transfer       TmuxMobile/Networking/SFTPTransferClient.swift + Models/TransferManager.swift
default keys / cfg  TmuxMobile/Models/ConnectionConfig.swift
build / signing     project.yml
```
