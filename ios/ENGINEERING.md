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
SSH-exec. The README's older mention of a "tmux-mobile" Python daemon is historical
and no longer relevant — it has been replaced by direct `tmux` commands plus a PTY.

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
│       ├── DrawerListView.swift       root list + drawer (matchedGeometry)
│       ├── TerminalHostView.swift     SwiftTerm bridge (UIViewRepresentable)
│       ├── InputBar.swift             text field + special keys + mic + send
│       ├── InputTextView.swift        AutoResizingTextView wrapper
│       ├── ArcSwitcherOverlay.swift   right-edge scrubbing session arc
│       ├── ArcSwitcherModel.swift     pure math (no view code)
│       ├── ScrollbackWheelOverlay.swift left-edge scrollback ruler + loop
│       ├── SettingsView.swift         host / port / user / behavior / keys
│       ├── ServerFileBrowser.swift    SFTP directory browser
│       └── TransferProgressOverlay.swift transfer queue rows
│
├── TmuxMobileTests/                XCTest target
│   ├── ModelTests.swift            JSON + shell-quoting + config validation
│   ├── ArcSwitcherModelTests.swift focus math, visible-item windowing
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
cd /Users/ant/apple/ios
brew install xcodegen          # one-time
xcodegen generate              # regenerates TmuxMobile.xcodeproj from project.yml
```

`xcodegen` is the source of truth for: bundle id, deployment target, signing team,
package dependencies, Info.plist keys, targets. **Never** edit `TmuxMobile.xcodeproj`
by hand — modify `project.yml` and re-run `xcodegen generate`.

### Simulator build

```bash
xcodebuild \
  -project TmuxMobile.xcodeproj \
  -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 15' \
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
xcrun devicectl device process launch --device <DEVICE_UDID> com.ant3213468846.tmuxmobile.lj
```

### Type-check via SPM (works when Metal toolchain is broken)

```bash
/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift build \
  --triple arm64-apple-ios17.0-simulator
```

This walks the full dependency tree (Citadel + NIO + Crypto + NIO-SSH) and compiles
every file under `TmuxMobileSources/`. Use it as a fast CI-style check.

### Tests

```bash
xcodebuild test \
  -project TmuxMobile.xcodeproj \
  -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 15'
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
                                         switches activeTerminalId
                                         (still in drawer state)
```

- **Driving variable:** `AppState.activeTerminalId: Int?`.
  `nil` ⇒ list visible; non-nil ⇒ drawer visible (terminal in foreground).
- **Backing pool:** `AppState.warmTerminals: [Int: TerminalSession]`. Up to
  `config.maxWarmSessions` PTYs stay alive across drawer collapses, so re-entering
  is instant. Eviction is LRU.
- **Settings:** independent sheet driven by `AppState.showSettings`, can open from
  either state.

---

## 5. AppState — the source of truth

File: `TmuxMobile/Models/AppState.swift`. Singleton via `AppState.shared`, exposed
to the view tree via `.environment(appState)`. `@MainActor @Observable`.

### Mutable state

| Field | Type | Purpose |
|---|---|---|
| `screen` | `AppScreen` | `.list` or `.settings`. Vestigial — drawer state is derived from `activeTerminalId`. |
| `activeTerminalId` | `Int?` | Foreground session id, or nil for list view. |
| `warmTerminals` | `[Int: TerminalSession]` | Warm pool (PTYs alive in background). |
| `warmOrder` | `[Int]` | LRU order, oldest first. Also the ZStack iteration order. |
| `inputText` | `String` | Composition for the active terminal's InputBar text field. |
| `showSettings` | `Bool` | Settings sheet visibility. |
| `ctrlArmed` | `Bool` | Sticky Ctrl modifier; cleared after one keystroke. |
| `inScrollback` | `Bool` | Cached tmux copy-mode state for the active session. |
| `config` | `ConnectionConfig` | Persisted to UserDefaults on `didSet`; evicts pool if `maxWarmSessions` drops. |
| `connection` | `ConnectionState` | Live polling-client state. |
| `reconnectBackoff` | `TimeInterval` | 5 → 10 → 20 → 30 (capped); resets to 5 on success. |
| `sessions` | `[TmuxSession]` | Last polled session list (also persisted to `StateCache`). |
| `transfers` | `TransferManager` | SFTP queue. Lazily wires up to the polling client's `Citadel.SSHClient`. |
| `cwdCache` | `[Int: (path, Date)]` | 30s TTL per session, fed by `paneCurrentPath`. |

### Computed conveniences

- `expandedSessionId` — alias for `activeTerminalId` (back-compat).
- `activeTerminal: TerminalSession?` — current foreground session, if warm.

### Methods (grouped by intent)

**Lifecycle**
- `start()` — wires app-foreground/background observers, calls `connect()` if config is usable.
- `connect()` async — establishes polling SSH, runs one `refreshList()`.
- `disconnect()` async — tears down all warm PTYs + polling SSH.
- `testConnection()` async → `String?` — one-shot probe used by Settings.

**Session CRUD**
- `refreshList()` / `pollListOnce()` — `tmux list-sessions`.
- `createSession(name:)` / `killSession(id:)` / `renameSession(id:, newName:)` async.

**Terminal foreground & pool**
- `expandSession(_ id)` — bring to foreground, attach if not warm, evict if over `maxWarmSessions`.
- `collapseSession()` — `activeTerminalId = nil`, keep PTY warm.
- `closeWarm(_ id)` — tear down a specific PTY (does NOT kill tmux session).
- `switchTo(_ newId)` — alias for `expandSession`.
- `isWarm(_ id) -> Bool`.

**Input**
- `sendInputToActiveTerminal()` — writes composed text (+ CR if `config.autoEnter`)
  to the active PTY, clears `inputText`, clears `inScrollback`.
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

Scrollback gesture helpers (called by `ScrollbackWheelOverlay`):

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

1. **List surface** — header + LazyVStack of `SessionRow`s. Each row's opacity and
   y-offset are computed from `activeIndex` so rows above the active one slide off
   the top, rows below slide off the bottom.
2. **Drawer body** — title bar (44 pt, tap = close), optional `TransferProgressOverlay`,
   `ZStack` of `TerminalHostView`s (all warm sessions, only `activeTerminalId` is
   opaque + hit-testing-enabled), then `InputBar` at the bottom.
   Overlays: `ArcSwitcherOverlay` (right edge), `ScrollbackWheelOverlay` (left edge).

The drawer body is **always rendered** with opacity 0 when the list is shown — this
keeps the warm-pool SwiftTerm views alive across collapses, so re-entering doesn't
require a fresh repaint.

Animation: `.spring(response: 0.45, dampingFraction: 0.85)` keyed on `activeTerminalId`.
`matchedGeometryEffect(id: session.id, in: drawerNS)` morphs the row's name into the
44 pt title bar. The selected row hides its name (`titleHidden`) so the morph has
exactly one source and one destination.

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
  (scrolling is owned by `ScrollbackWheelOverlay`)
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

**Bottom-row layout (HStack, `alignment: .bottom`, spacing 8, padding H 12 / V 8):**
- `keyboardControlStack` — VStack(spacing: 8) of `expandToggleButton` (top, 40×16)
  and `keyboardToggleButton` (bottom, 40×16), in a 40×40 frame.
- `textFieldArea` — `InputTextView` wrapped with a `secondarySystemBackground`
  rounded rectangle (corner 18) and a placeholder. Field height = `fieldMinHeight…fieldMaxHeight`
  (compact: 40…62, expanded: 220…220). Backspace overlay on top-right when non-empty.
- `MicButton` — 40×40 (matches the row baseline), `mic`/`mic.fill` SF Symbol 22 pt.
  Long-press 0.05 s + drag for hold-to-talk.
- `TrailingActionButton` — 40×40 circle, accent-color background. `paperclip` when
  empty (tap = file picker, long-press 0.4 s = upload/browse menu), `paperplane.fill`
  when text exists (tap = send). Icon morphs with `.symbolEffect(.replace)`,
  ease-in-out 0.15 s on `mode`.

**Send semantics:** `appState.sendInputToActiveTerminal()` writes `inputText + "\r"`
(CR is what the Enter key sends; the PTY line discipline maps it to "submit" — LF
appears as a literal newline inside vim/ssh). Clears the field and `inScrollback`.

**Sticky Ctrl:** A `CustomKey` with `isCtrlModifier: true` toggles `appState.ctrlArmed`.
The next ASCII letter typed in the text field is intercepted by `interceptKey` in
`textFieldArea`, mapped to a control byte (0x01–0x1A), written to the PTY, and
`markCtrlAutoDisarmed()` clears the flag. The keystroke is NOT inserted into the field.

### `InputTextView`

`UIViewRepresentable` around `AutoResizingTextView : UITextView`. Reports only
height in `intrinsicContentSize` so the surrounding `HStack` retains horizontal
flexibility. Has a 40 pt floor and a configurable cap (40–62 in compact, 220 in
expanded). Switches `isScrollEnabled` to `true` once content exceeds the cap.

`keyboardVisible: false` swaps the system keyboard for `HiddenKeyboardInputView`
(a 0-size custom inputView) so the text view stays first responder, the caret
stays visible, and tapping still works — but the keyboard never appears.

Coordinator intercepts:
- `\n` in `shouldChangeTextIn` → calls `onSubmit` (which calls `send()`), returns false.
- Single character in `interceptKey` → handles sticky-Ctrl as described above.

### `ArcSwitcherOverlay` + `ArcSwitcherModel`

Right-edge swipe-in scrubbing arc for switching among `sessions`. The overlay is
the SwiftUI front-end; the model is pure logic, fully unit-tested.

**Tunables** (`ArcSwitcherModel.swift` lines 18–31):
- `visibleHalfWindow = 3` → 7 items at once
- `angleStepDegrees = 25`
- `dragYPerItem = 30` → 30 pt finger movement shifts focus by one session
- `radius = 120` pt
- `maxScale = 1.5` (focus), `minScale = 0.5` (edge)
- `edgeOpacity = 0.4`

**Edge-strip geometry** (`ArcSwitcherOverlay.swift`):
- 24 pt wide, middle 50% of screen height. Top/bottom 25% reserved as safe zones
  for grip / status-bar / home-indicator.
- Anchored on the right edge, arc extends **leftward** via
  `dx = -radius * cos(angleRad)` in `pointOnArc`.

Haptic per integer focus change. Release commits via `appState.switchTo(targetId)`.

### `ScrollbackWheelOverlay`

Left-edge hold-to-scroll for tmux scrollback. Distance from the touch-down point
maps continuously to scroll speed (lines/sec).

**Tunables** (`ScrollbackWheelOverlay.swift` lines 22–37):
- `edgeWidth = 24` pt
- `deadZone = 15` pt (no scroll inside this band)
- `maxDistance = 200` pt (speed caps here)
- `minLinesPerSecond = 3`, `maxLinesPerSecond = 50`
- `minInterval = 0.020` s (sleep floor inside the loop)
- `rulerInset = 36` (ruler track inset from the left edge)

While dragging, an animated ruler renders 36 pt inside the left edge: vertical
track + 30 pt dead-zone band + 6 reference ticks (±maxDistance, ±100, ±deadZone)
+ a coloured thumb (gray inside dead zone, blue ≤ 12 lps, orange ≤ 30, red > 30)
that scales up with speed, plus a speed badge to its right.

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

Form with sections:
- **Server**: host, port, username, password (SecureField, written to Keychain).
- **Behaviour**: history tail (Stepper 500…10000 step 500), speech locale (picker),
  autoEnter toggle, autoScrollToBottom toggle.
- **Background**: maxWarmSessions (Stepper 1…10).
- **Input Bar Keys**: editable list with drag-to-reorder, swipe-to-delete,
  "Reset to Defaults". `+` opens `AddCustomKeySheet`.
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

### A. User taps a session row

```
SessionRow.onTapGesture
 └► appState.expandSession(id)
     ├─ if warmTerminals[id] exists: activeTerminalId = id; touchLRU; return
     ├─ else: TerminalSession(id, config, password) created
     │      onClose closure wired (removes from pool + clears activeTerminalId)
     ├─ warmTerminals[id] = session, warmOrder.append(id), activeTerminalId = id
     └─ evictIfNeeded()
         └─ while count > maxWarmSessions: closeWarm(oldest non-active)

DrawerListView re-renders (animation: spring 0.45 / 0.85)
 └─ List rows fade + slide off
 └─ Drawer body fades in (was already mounted; opacity 0 → 1)
 └─ matchedGeometryEffect morphs row name to 44 pt title bar

TerminalHostView for id appears
 └─ Coordinator.terminalView(_:sizeChangedTo:) on first layout
     └─ session.start(cols, rows)
         ├─ opens its own Citadel.SSHClient (independent of polling)
         ├─ requests PTY (xterm-256color, cols × rows)
         ├─ writes "tmux attach -t '$N'\n"
         └─ streams bytes → onBytes → terminal.feed(...)
```

### B. User types text and taps send

```
User types in InputTextView (UITextView)
 └─ Coordinator.textViewDidChange
     ├─ appState.inputText updated (binding)
     ├─ cursorPosition updated
     └─ recompute scrollEnabled vs intrinsic height

Trailing button morphs (icon + animation 0.15s ease) → .send
User taps ✈
 └─ TrailingActionButton.onSend
     └─ InputBar.send()
         └─ appState.sendInputToActiveTerminal()
             ├─ guard activeTerminal.isReady && !inputText.isEmpty
             ├─ payload = autoEnter ? inputText + "\r" : inputText
             ├─ activeTerminal.write(ArraySlice(payload.utf8))
             │    └─ TerminalSession.write → outbound.write(ByteBuffer)
             │        └─ SSH PTY stdin
             ├─ inputText = ""
             └─ inScrollback = false   // shell input → exit copy-mode tracking
```

### C. Left-edge swipe to scroll back

```
ScrollbackWheelOverlay edge-strip DragGesture.onChanged (first event)
 ├─ anchor = value.startLocation
 ├─ fingerDy = 0
 └─ startScrollLoop()
     ├─ await appState.refreshInScrollback()
     │    └─ SSHTmuxClient.paneInMode(forId: activeTerminalId)
     │        → if differs from cached inScrollback, sync it
     └─ Task loop:
         ├─ read fingerDy (lives in @State, updated by onChanged)
         ├─ lps = linesPerSecond(absDy: |fingerDy|)  // 0 inside deadZone
         ├─ if !inScrollback:
         │    activeTerminal.sendEnterScrollback()    // S-PageUp
         │    inScrollback = true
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

### D. Right-edge swipe to switch session

```
ArcSwitcherOverlay edge-strip DragGesture.onChanged (first event)
 ├─ anchor = value.startLocation
 ├─ fingerY = value.location.y
 ├─ model = ArcSwitcherModel(sessions: appState.sessions, currentId: …)
 └─ lastFocusedIndex = model.baseIndex

Subsequent onChanged events:
 ├─ fingerY updated
 ├─ idx = model.focusedIndex(dragDy: fingerY - anchor.y)
 └─ if idx != lastFocusedIndex: haptic.impactOccurred()

Render loop (each event):
 ├─ items = model.visibleItems(dragDy:)
 ├─ for each item:
 │    angle = ArcSwitcherModel.angle(forSlotOffset:)
 │    pos = pointOnArc(anchor:, angle:, radius: 120)  // mirrored: dx negated
 │    scale + opacity from helpers
 └─ render dot + label

onEnded:
 ├─ target = model.focusedIndex(dragDy:)
 ├─ if model.sessions[target].id != appState.expandedSessionId:
 │    appState.switchTo(targetId)
 │    └─ expandSession(target) — instant if warm
 └─ teardown state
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
which removes that id from warmTerminals and (if active) clears activeTerminalId.
```

---

## 9. Feature → file map

If you want to change… look at…

| Concern | File(s) | Look for |
|---|---|---|
| Bundle id, signing team, deployment target | `project.yml` | `PRODUCT_BUNDLE_IDENTIFIER`, `DEVELOPMENT_TEAM`, `IPHONEOS_DEPLOYMENT_TARGET` |
| iOS permission strings | `project.yml` § `info.properties` | `NSSpeechRecognitionUsageDescription`, … |
| Citadel / SwiftTerm versions | `project.yml` § `packages` and `Package.swift` | bump `exactVersion`; rerun `xcodegen generate` |
| Default special keys row | `Models/ConnectionConfig.swift` lines 67–85 | `defaultInputBarKeys` |
| Default speech locale, history tail, etc. | `Models/ConnectionConfig.swift` lines 87–97 | `static let defaults` |
| Max warm sessions ceiling | `Models/ConnectionConfig.swift` + `SettingsView` Stepper range | the `Stepper` `in:` argument |
| Adding a new persisted config field | `Models/ConnectionConfig.swift` (struct + decoder + defaults), `SettingsView.swift` | add the field, default it in the custom decoder, surface a UI control |
| Reconnect backoff curve | `Models/AppState.swift` `scheduleReconnect` and `reconnectBackoff` | the `min(... * 2, 30)` line |
| What "session is active" means | `Models/AppState.swift` `activeTerminalId` + `expandSession` | grep for `activeTerminalId` |
| Tmux command flags / format string | `Networking/SSHTmuxClient.swift` | one method per command |
| PATH that tmux is run under | `Networking/SSHTmuxClient.swift` `pathPrefix` | top of the actor |
| SSH host-key validation policy | `Networking/SSHClient.swift` `connect` and `TerminalSession.start` | `hostKeyValidator: .acceptAnything()` |
| Scrollback wire format (S-PageUp, Ctrl-Y/E) | `Networking/TerminalSession.swift` | `sendEnterScrollback / sendScrollLineUp / sendScrollLineDown` |
| Terminal font / colors | `Views/TerminalHostView.swift` `makeUIView` | `font`, `nativeForegroundColor`, `nativeBackgroundColor` |
| Drawer open/close animation | `Views/DrawerListView.swift` `.animation(.spring(…), value: appState.activeTerminalId)` | the spring constants |
| Title bar height | `Views/DrawerListView.swift` `drawerTitleBar` | `minHeight: 44, maxHeight: 44` |
| Row off-screen distance | `Views/DrawerListView.swift` `offscreenDistance` | one screen height |
| InputBar bottom-row layout (button sizes) | `Views/InputBar.swift` lines 86–116 + `MicButton`, `TrailingActionButton`, `keyboardControlStack` | each subview's `.frame` modifier |
| Compact vs expanded input mode heights | `Views/InputBar.swift` lines 70–74 | `compactMaxHeight = 62`, `expandedHeight = 220`, `fieldMinHeight`, `fieldMaxHeight` |
| Send-on-Enter behavior | `Views/InputTextView.swift` Coordinator + `Models/AppState.swift` `sendInputToActiveTerminal` (autoEnter) | grep `onSubmit` |
| Sticky Ctrl semantics | `Views/InputBar.swift` `interceptKey` + `Models/AppState.swift` `ctrlArmed` | A=1 … Z=26 mapping |
| Arc switcher visual layout | `Views/ArcSwitcherModel.swift` (tunables) + `ArcSwitcherOverlay.swift` `pointOnArc` | the constants and the cos/sin math |
| Arc switcher edge geometry (which edge, how wide, safe zones) | `Views/ArcSwitcherOverlay.swift` `edgeWidth` + the outer `.overlay(alignment: .trailing)` + `geo.size.height * 0.5` | grep `edgeWidth` |
| Scrollback ruler tuning (dead zone, max distance, speeds) | `Views/ScrollbackWheelOverlay.swift` lines 22–37 | the `static let`s |
| Scrollback edge geometry | `Views/ScrollbackWheelOverlay.swift` outer `.overlay(alignment: .leading)` + `geo.size.height * 0.5` | the strip GeometryReader |
| Haptic throttle for the scroll loop | `Views/ScrollbackWheelOverlay.swift` `startScrollLoop` | `if interval >= 0.05` |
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
- The motion is the `.animation(.spring(response: 0.45, dampingFraction: 0.85), value: appState.activeTerminalId)` modifier on the root ZStack.
- The off-screen direction is computed in `rowOffset(at:)`; the fade is in `rowOpacity(at:)`.
- The morphed title element is `drawerTitleBar`; the row's source is `SessionRow.body`,
  conditionally rendered based on `titleHidden`.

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

### "Make the InputBar accept a different key as send"

`Views/InputTextView.swift` Coordinator. The current send trigger is `\n` in
`textView(_:shouldChangeTextIn:)`. Add or replace the predicate; call `onSubmit()`
and return `false` to swallow the insertion. The CR-vs-LF semantics for the *PTY*
are separately controlled by `AppState.sendInputToActiveTerminal()`.

### "Increase the warm-pool ceiling"

The hard cap is in `Views/SettingsView.swift` — the Stepper's `in:` range. The
runtime enforcement is `AppState.evictIfNeeded()` which uses `max(1, config.maxWarmSessions)`.
There's no second hard-coded ceiling anywhere — keep it sane (each warm session
holds an open SSH connection).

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
- add an in-drawer window switcher overlay analogous to `ArcSwitcherOverlay`.

---

## 11. Tests

Three XCTest files (`TmuxMobileTests/`):

- **`ModelTests.swift`** — JSON round-trip of `TmuxSession`, `shellSingleQuote` edge
  cases (simple, spaces, single quotes inside, multiple, dangerous chars),
  `ConnectionConfig.isUsable` validation, decoder ignores unknown fields.
- **`ArcSwitcherModelTests.swift`** — focus float/int math, baseIndex from currentId
  (with not-found fallback), `visibleItems` truncation at list edges, pure helpers
  (angle / scale / opacity).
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
- **Metal toolchain symlink** on Xcode 26.4.1 / macOS 26.4 may be stale after a
  reboot, causing `xcodebuild` to die before compilation. Fix with either
  `sudo xcodebuild -runFirstLaunch` or a `sudo ln -snfv …` to the current cryptex
  path. The `swift build --triple arm64-apple-ios17.0-simulator` path is unaffected
  because it doesn't touch Metal.
- **No CI configured.** Add a workflow under `.github/workflows/` running the
  `swift build --triple arm64-apple-ios17.0-simulator` step plus `xcodebuild test`
  if you want one.
- **Portrait-only.** `UISupportedInterfaceOrientations` lists only
  `UIInterfaceOrientationPortrait`. Removing this would also require revisiting
  the InputBar height math and the edge-strip safe zones (which are computed as
  `geo.size.height * 0.5` and assume a portrait device).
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
input field         TmuxMobile/Views/InputBar.swift + InputTextView.swift
scroll gesture      TmuxMobile/Views/ScrollbackWheelOverlay.swift
session switcher    TmuxMobile/Views/ArcSwitcherOverlay.swift + ArcSwitcherModel.swift
drawer animation    TmuxMobile/Views/DrawerListView.swift
settings sheet      TmuxMobile/Views/SettingsView.swift
file transfer       TmuxMobile/Networking/SFTPTransferClient.swift + Models/TransferManager.swift
default keys / cfg  TmuxMobile/Models/ConnectionConfig.swift
build / signing     project.yml
```
