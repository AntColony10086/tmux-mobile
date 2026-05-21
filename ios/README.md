# TmuxMobile (iOS)

SwiftUI iOS app that connects via SSH to a Mac running the `tmux-mobile`
Python daemon. Lists tmux sessions, follows session scrollback, and lets
you send input via keyboard or hold-to-talk voice (Apple Speech).

## Requirements

- macOS 14+ with Xcode 16+
- iOS 17.0+ deployment target
- A Mac running the `tmux-mobile` Python daemon (exposes `get`, `history`,
  `send` subcommands over SSH)

## Building the iOS app

```bash
cd /Users/ant/apple/ios

# One-time: install xcodegen
brew install xcodegen

# Generate the Xcode project from project.yml
xcodegen generate

# Open in Xcode
open TmuxMobile.xcodeproj
# In Xcode: select a simulator or device, then Cmd+R.
```

Or from the command line:

```bash
xcodebuild \
  -project TmuxMobile.xcodeproj \
  -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 15' \
  build

# Tests:
xcodebuild test \
  -project TmuxMobile.xcodeproj \
  -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 15'
```

### Type-check & integration-build via SPM

The repository also includes a `Package.swift` that mirrors all of
`TmuxMobile/` as a swift-package library target. This is *not* used to
produce the iOS app — it exists so you can full-build the project (incl.
Citadel) without going through `xcodebuild`:

```bash
# Uses Xcode's bundled Swift toolchain. Targets the iOS-Simulator triple,
# so it links against the actual iOS Frameworks (Speech, AVFoundation,
# UIKit, SwiftUI, Security). Useful for fast iteration and CI.
/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift build \
  --triple arm64-apple-ios17.0-simulator
```

`swift build` walks all dependencies (Citadel + transitive NIO / Crypto /
NIO-SSH) and produces a clean compile of every source file in
`TmuxMobile/`. This was used during development to verify the code
type-checks against Citadel 0.9.2.

### Known environment issue: broken Metal toolchain symlink

On the development machine (Xcode 26.4.1 on macOS 26.4), `xcodebuild`
itself fails at build-system init with:

```
error: Could not initialize build system
/Applications/Xcode.app/Contents/Developer/Toolchains/Metal.xctoolchain:1:1:
  error: failed to load toolchain: could not find Info.plist
```

The cause is a stale symlink inside Xcode pointing at a Cryptex mount path
that the OS regenerated under a different suffix at boot. The actual
toolchain content is fully present at:

```
/private/var/run/com.apple.security.cryptexd/mnt/
  com.apple.MobileAsset.MetalToolchain-v17.5.188.0.xyqtUX/Metal.xctoolchain
```

…but the symlink points to a non-existent `…-HoHSBA` directory. Fix it
with one of:

```bash
# Option A: refresh first-launch (writes back the correct symlink)
sudo xcodebuild -runFirstLaunch

# Option B: re-create the symlink to the current mount
sudo ln -snfv /private/var/run/com.apple.security.cryptexd/mnt/com.apple.MobileAsset.MetalToolchain-v17.5.188.0.xyqtUX/Metal.xctoolchain \
  /Applications/Xcode.app/Contents/Developer/Toolchains/Metal.xctoolchain
```

After either fix, `xcodebuild` builds cleanly. Until then `xcodebuild`
fails *before* compilation, so this issue is unrelated to the Swift code
itself — `swift build --triple arm64-apple-ios17.0-simulator` (which uses
the bundled Swift toolchain only, not Metal) builds the entire project
successfully.

## Architecture

```
TmuxMobile/
├── TmuxMobileApp.swift          @main entry
├── ContentView.swift            root view, state machine: List <-> Conversation
├── Info.plist                   Speech + microphone usage descriptions
├── Models/
│   ├── Session.swift            GetResponse, TmuxSession, SessionStatus
│   ├── HistoryResponse.swift    history + send responses
│   ├── ConnectionConfig.swift   user-config persisted to UserDefaults
│   ├── BrowserSession.swift     drawer-row metadata for file browsers (id + name + path)
│   ├── BrowserState.swift       @Observable per-session state (currentPath + entries)
│   └── AppState.swift           @Observable central state + polling loops
├── Networking/
│   ├── SSHClient.swift          Citadel wrapper + shell-arg quoting
│   ├── CacheJanitor.swift       browser-cache dir manager (purge / deleteOne)
│   └── TmuxMobileClient.swift   high-level get / history / send + JSON
├── Views/
│   ├── DrawerListView.swift     home grid ↔ active terminal routing (spec § 8)
│   ├── SessionGridView.swift    zero-gutter LazyVGrid + pinch-resize (spec § 8)
│   ├── SessionCard.swift        per-entry grid card: name chip + ⋯ menu + thumbnail + drag-to-reorder
│   ├── TerminalThumbnailView.swift  4pt Menlo fallback render for cold tmux cards
│   ├── TerminalHostView.swift   SwiftTerm bridge + PTY plumbing (direct first-responder per spec § 1)
│   ├── InputBar.swift           keyboard toggle + special-keys row (direct typing into PTY per spec § 4)
│   ├── CapsuleTitleBar.swift    capsule chrome: ⇆ swap + name + popup-toggle (spec § 7)
│   ├── CapsulePaperclipButton.swift  floating 📎 chrome for file upload (spec § 4b)
│   ├── VoicePushToTalkOverlay.swift left-edge voice + edit overlay (spec § 9)
│   ├── ScrollWheelOverlay.swift     right-edge summon to scroll wheel (spec § 2)
│   ├── ScrollWheelMath.swift        velocity-tier + line-per-pt + inertia math
│   ├── TmuxOlderHistoryPill.swift   load 1k more lines from tmux capture-pane
│   ├── BrowserSurfaceView.swift     remote file list + QuickLook preview (file-browser spec)
│   ├── NewBrowserSheet.swift        create persistent browser session
│   ├── QuickLookPreview.swift       UIViewControllerRepresentable around QLPreviewController
│   ├── SettingsView.swift       top-level category list (NavigationStack / SplitView)
│   ├── Settings/
│   │   ├── SettingsServerView.swift     host/port/user/password + Apply & Reconnect
│   │   ├── SettingsDisplayView.swift    grid columns + auto-scroll
│   │   ├── SettingsInputView.swift      speech locale
│   │   ├── SettingsShortcutsView.swift  custom keys editor + Snippet/Tmux/Ctrl templates
│   │   └── SettingsAdvancedView.swift   historyTail + maxWarmSessions
│   └── ConnectionStatusBar.swift offline banner
├── Voice/
│   └── SpeechRecognizer.swift   SFSpeechRecognizer wrapper for hold-to-talk
└── Storage/
    ├── KeychainManager.swift    Security framework, password persistence
    └── StateCache.swift         on-disk JSON cache of sessions + history

TmuxMobileTests/
└── ModelTests.swift             JSON decoding + shell quoting tests
```

### State machine

- **State 1 (list)**: shows all tmux sessions. Polls `tmux-mobile get`
  every 3 s. Tap a row → State 2 for that session id.
- **State 2 (conversation)**: shows scrollback for one session. Polls
  `tmux-mobile history <id> --since <localTotal>` every 1 s. Auto-follows
  the bottom; if you scroll away and new lines arrive, a floating
  `↓ N new lines` pill appears.
- **Settings** sheet: host/port/user/password (Keychain), history tail
  count (500-10000), speech locale (zh-CN / en-US), auto-Enter toggle,
  Test connection.
- **Persistent input bar** (both states): text field, mic, send. In State
  1 with no session selected, all inputs are dimmed and the placeholder
  reads `选一个会话来对话`.

### Connection management

- A single `SSHTransport` (Citadel) is reused for all polls. Connection
  is never reopened per request.
- On connection loss the offline banner appears, cached data continues to
  display, and reconnection retries with backoff 5 s → 10 s → 20 s → 30 s
  (capped at 30 s).
- Going to background pauses both polling loops; resume on foreground.
- If `log_total_lines` decreases between polls, the cached history for
  that session is invalidated and a fresh `--tail` is fetched.

### Shell-argument quoting

`shellSingleQuote(String)` in `Networking/SSHClient.swift` produces a
properly single-quoted argument suitable for interpolation into a remote
shell command. Embedded single quotes are escaped with the classic
`'\''` pattern. Unit-tested in `ModelTests.swift`.

## Running

1. Build and run in the iOS Simulator or on a device.
2. Open Settings (gear icon in the list header). Enter host / port /
   username, set the password, choose a speech locale, and tap
   **Test connection**.
3. Save. The list view populates as soon as polling succeeds.
4. Tap a session to enter conversation mode. Long-press the mic for
   voice, or type and tap send.

## Caveats

- Host-key validation is `acceptAnything()` (Citadel). Reasonable for a
  personal LAN tool; not for hostile networks.
- The first mic long-press triggers a system permission prompt for
  Speech and Microphone. Without both granted, voice input is disabled
  and an inline error is shown in the input bar.
