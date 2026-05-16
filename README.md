# tmux-mobile

An iPad/iPhone app to monitor & chat with AI coding agents (Claude Code, Codex CLI,
aider, etc.) running in tmux on your Mac. The app connects via SSH and runs tmux
directly — no Mac-side daemon required.

```
┌──────────────┐   SSH (password)    ┌──────────────────┐
│   iPad       │ ──────────────────→ │   Mac            │
│  (SwiftUI)   │  persistent SSH     │   • tmux         │
│              │  connection         │     (sessions)   │
│  list view   │ ←────────────────── │                  │
│  scrollback  │  tmux output        │                  │
│  voice input │                     │                  │
└──────────────┘                     └──────────────────┘
```

---

## Status (as of 2026-05-16)

### Mac side ✅ zero setup required
- No daemon. No install script. Just `tmux` (already on most Macs) and Remote Login.

### iOS side ✅ complete
- Complete SwiftUI app under `ios/` — builds and installs via Xcode
- 29 unit tests pass (ModelTests + SSHTmuxClientTests + ArcSwitcherModelTests)
- End-to-end tested: iPad → SSH → tmux pipeline works

### Design doc ✅
[`docs/superpowers/specs/2026-05-16-tmux-mobile-design.md`](docs/superpowers/specs/2026-05-16-tmux-mobile-design.md)

---

## Setup

**On your Mac:** install `tmux` if you don't have it (`brew install tmux`)
and turn on Remote Login in System Settings → General → Sharing. That's all.

**On your iPad:** install TmuxMobile (the iOS app). Open Settings and
enter your Mac's IP / username / password. The app connects via SSH and
runs `tmux` directly — no daemon needed.

(If you previously installed the Python daemon from an older version of
this repo, run `mac/uninstall.sh --purge` to clean it up.)

---

## Repo layout

```
apple/
├── README.md                              ← you are here
├── docs/superpowers/specs/
│   └── 2026-05-16-tmux-mobile-design.md   ← full design doc
├── mac/
│   └── uninstall.sh                       stop/purge legacy daemon installs
└── ios/                                   ← iPad/iPhone app (SwiftUI)
    ├── README.md                          build instructions
    ├── TmuxMobile.xcodeproj               Xcode project
    ├── Package.swift                      Citadel SSH dependency
    ├── TmuxMobile/
    │   ├── TmuxMobileApp.swift
    │   ├── ContentView.swift              State 1 ↔ State 2 routing
    │   ├── Models/                        Session, ConnectionConfig, AppState, ArcSwitcher
    │   ├── Networking/                    SSHTmuxClient (Citadel)
    │   ├── Views/                         SessionListView, ConversationView, InputBar, Settings
    │   ├── Voice/SpeechRecognizer.swift   hold-to-talk
    │   └── Storage/                       Keychain + on-disk state cache
    └── TmuxMobileTests/                   29 unit tests
```

---

## iOS setup

Open `ios/TmuxMobile.xcodeproj` in Xcode, set your team under Signing & Capabilities, plug in your iPad, and hit Build & Run (⌘R). See `ios/README.md` for the full walkthrough.

---

## Known limitations / caveats

- **No remote notifications** (free Apple ID can't use APNs). Open the app
  to check on your agents.
- **Password auth only in v1** (iOS keychain stores it encrypted). SSH key
  support is a v2 add.
- **Single Mac in v1**. Multi-host is a small config change away.
- **No ANSI colors**. Plain text only. v2 could add SwiftTerm rendering.
- **Active pane only per session**. Multi-pane navigation is v2.
- **Free certificate expires weekly** — rebuild in Xcode to refresh.
- **iOS app has not been run on hardware yet** — first device install will
  surface any signing or runtime issues. See troubleshooting below.

---

## Troubleshooting (likely issues on first build)

| Symptom | Fix |
|---|---|
| `xcodebuild: command not found` | Open Xcode once, accept license, install components |
| `Bundle identifier already taken` | Append random characters to make it unique |
| `Could not find a valid provisioning profile` | In Xcode signing tab, click "Try Again" or sign out / back in to your Apple ID |
| Citadel build errors | `xcodegen generate` again to refresh the SPM resolution; try Xcode → File → Packages → Reset Package Caches |
| "Untrusted developer" on iPhone | Settings → General → VPN & Device Management → trust |
| iOS app shows "offline" forever | On Mac: System Settings → General → Sharing → Remote Login = ON; test SSH from a desktop SSH client first |
| iOS app connects but no sessions | Make sure tmux has at least one session running on the Mac (`tmux ls`) |
| Speech recognition gives no output | Settings → Privacy & Security → Speech Recognition → grant permission |

---

## What was built (chronological)

1. Brainstorming: greenfield SwiftUI over forking; direct SSH+tmux over Mac daemon;
   single-layer UI with persistent bottom input bar; password auth for v1
2. Full design doc
3. iOS app: SwiftUI app (SSHTmuxClient, SessionList, ConversationView, InputBar,
   ArcSwitcher arc-switcher overlay, voice input, keychain storage)
4. 29 unit tests across ModelTests, SSHTmuxClientTests, ArcSwitcherModelTests
5. End-to-end verified: iPad → SSH → tmux pipeline
6. `mac/uninstall.sh` for anyone migrating from the legacy daemon

The app is **green**. Open `ios/TmuxMobile.xcodeproj` and build.
