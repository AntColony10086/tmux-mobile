# TmuxMobile (iOS)

SwiftUI iOS app that connects via SSH to a Mac running the `tmux-mobile` Python
daemon. Lists tmux sessions, follows session scrollback, and lets you send
input via keyboard or hold-to-talk voice (Apple Speech).

## Requirements

- macOS 14+ with Xcode 16+ (tested with Xcode 26.4.1 on macOS 26.4)
- iOS 17.0+ deployment target
- A Mac on the same network running the `tmux-mobile` Python daemon
  (provides `get`, `history`, `send` subcommands over SSH)

## Building

```bash
cd /Users/ant/apple/ios

# One-time: install xcodegen if needed
brew install xcodegen

# Regenerate the Xcode project from project.yml
xcodegen generate

# Open in Xcode
open TmuxMobile.xcodeproj

# Or build from the command line:
xcodebuild \
  -project TmuxMobile.xcodeproj \
  -scheme TmuxMobile \
  -destination 'generic/platform=iOS Simulator' \
  build

# Tests (model decoding + shell quoting):
xcodebuild test \
  -project TmuxMobile.xcodeproj \
  -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 15'
```

`xcodegen generate` reads `project.yml` and creates `TmuxMobile.xcodeproj`.
The project pulls Citadel 0.9.2 from
`https://github.com/orlandos-nl/Citadel.git` via Swift Package Manager.

## Architecture

```
TmuxMobile/
├── TmuxMobileApp.swift          @main entry
├── ContentView.swift            root view, state-machine for State 1 / State 2
├── Info.plist                   Speech + microphone usage descriptions
├── Models/
│   ├── Session.swift            GetResponse, TmuxSession, SessionStatus
│   ├── HistoryResponse.swift    history + send responses
│   ├── ConnectionConfig.swift   user-config persisted to UserDefaults
│   └── AppState.swift           @Observable central state, owns polling loops
├── Networking/
│   ├── SSHClient.swift          Citadel wrapper (persistent connection + shell quoting)
│   └── TmuxMobileClient.swift   high-level get/history/send + JSON decoding
├── Views/
│   ├── ListView.swift           State 1: session list
│   ├── ConversationView.swift   State 2: scrollback + auto-follow + new-lines pill
│   ├── InputBar.swift           WeChat-style text + hold-to-talk mic + send
│   ├── SettingsView.swift       host/port/user/password + speech locale + test
│   └── ConnectionStatusBar.swift   offline banner
├── Voice/
│   └── SpeechRecognizer.swift   SFSpeechRecognizer wrapper for hold-to-talk
└── Storage/
    ├── KeychainManager.swift    Security framework, password persistence
    └── StateCache.swift         on-disk JSON cache of sessions + history
```

### State machine

- **State 1 (list)**: shows all tmux sessions. Polls `tmux-mobile get` every 3s.
  Tap a row → State 2 for that session id.
- **State 2 (conversation)**: shows scrollback for one session. Polls
  `tmux-mobile history <id> --since <localTotal>` every 1s. Auto-follows the
  bottom; if you scroll away and new lines arrive, a floating
  `↓ N new lines` pill appears.
- **Settings** sheet: host/port/user/password (Keychain), history tail count,
  speech locale, auto-Enter toggle, Test connection.
- **Persistent input bar** (both states): text field, mic, send.
  In State 1 with no session selected, all inputs are dimmed and the
  placeholder reads `选一个会话来对话`.

### Connection management

- A single `SSHTransport` (Citadel) is reused for all polls. We never reconnect
  per request.
- On connection loss the offline banner appears, cached data continues to
  display, and reconnection retries with backoff 5s → 10s → 20s → 30s (capped).
- Going to background pauses both polling loops; resume on foreground.
- If `log_total_lines` decreases between polls, the cached history for that
  session is invalidated and a fresh `--tail` is fetched.

### Shell-argument quoting

`shellSingleQuote(String)` in `Networking/SSHClient.swift` produces a
properly single-quoted argument suitable for interpolation into a remote
shell command. Embedded single quotes are escaped with the classic
`'\''` pattern.

## Running

1. Build and run in the iOS Simulator or on a device.
2. Open Settings (gear icon in the list header), enter host / port / username,
   set the password, choose a speech locale, and tap "Test connection".
3. Save. The list view will populate as soon as polling succeeds.
4. Tap a session to enter conversation mode. Long-press the mic for voice,
   or type and tap send.

## Notes / Caveats

- The first time you tap the mic the system will request Speech + Microphone
  permission. Without both granted, voice input is disabled and an error is
  shown in the input bar.
- Tested against Citadel 0.9.2; password authentication accepts any host key
  (i.e. trust-on-first-use is *not* implemented — this is documented in
  `SSHClient.swift` and is reasonable for a personal app on a LAN).
- Voice and speech permissions are declared in `Info.plist`; remember to
  approve the on-device prompt the first time you record.
