# tmux-mobile

An iPhone app to monitor & chat with AI coding agents (Claude Code, Codex CLI,
aider, etc.) running in tmux on your Mac. The phone is a thin display + voice
input client; all state management runs in a small Python daemon on the Mac.
SSH between them.

```
┌──────────────┐   SSH (password)    ┌──────────────────┐
│   iPhone     │ ──────────────────→ │   Mac            │
│  (SwiftUI)   │  Citadel persistent │   • scanner.py   │
│              │  TCP connection     │     (launchd)    │
│  list view   │ ←────────────────── │   • tmux-mobile  │
│  scrollback  │  JSON over SSH      │     CLI          │
│  voice input │                     │   • tmux sessions│
└──────────────┘                     └──────────────────┘
```

---

## Status (as of 2026-05-16)

### Mac side ✅ done, installed, tested
- `scanner.py` daemon running under launchd on **this** Mac right now
- 31 unit tests pass (`mac/tests/test_daemon.py`)
- End-to-end tested with real tmux sessions:
  `get` returns sessions, `history` returns lines, `send` delivers input

### iOS side ✅ scaffolded, needs platform install + signing
- Complete SwiftUI app under `ios/` — 21 files, ~2200 LOC
- `xcodebuild -list` confirms the project is structurally valid; Citadel
  and all dependencies resolved
- **`xcodebuild build` blocked**: this Mac has Xcode installed but no iOS
  platform component (no simulator runtime, no device support files).
  Symptom: "iOS 26.4 is not installed."
  Fix: open Xcode → Settings → Components → install **iOS 26.4 simulator runtime**.
  Or from the CLI:
  ```bash
  xcodebuild -downloadPlatform iOS
  ```
  (multi-GB download; takes 10–30 min on a fast connection)
- After the platform is installed, you still need to set your Apple ID team
  and bundle identifier before deploying to a real iPhone — see
  `ios/README.md`

### Design doc ✅
[`docs/superpowers/specs/2026-05-16-tmux-mobile-design.md`](docs/superpowers/specs/2026-05-16-tmux-mobile-design.md)

---

## Try the Mac side RIGHT NOW

The daemon is already installed and running. Verify:

```bash
# 1. Pretty dashboard of all tmux sessions and their state
bash mac/dashboard.sh

# 2. Or raw JSON
~/.tmux-mobile/tmux-mobile get | python3 -m json.tool

# 3. See history of a session (pick any session id from the dashboard)
~/.tmux-mobile/tmux-mobile history 0 --tail 50 | python3 -m json.tool

# 4. Send a message into a session
~/.tmux-mobile/tmux-mobile send <some-test-session-id> "echo hello from CLI"

# 5. Confirm the daemon is alive
launchctl list | grep tmux-mobile
# → <pid>  0  com.user.tmux-mobile.scanner
```

If you have issues, check daemon logs:
```bash
tail -f ~/.tmux-mobile/scanner.log    # stdout
tail -f ~/.tmux-mobile/scanner.err    # stderr
```

---

## Repo layout

```
apple/
├── README.md                              ← you are here
├── docs/superpowers/specs/
│   └── 2026-05-16-tmux-mobile-design.md   ← full design doc
├── mac/                                   ← Mac daemon & CLI (Python)
│   ├── common.py                          shared utilities (paths, time, diff, log I/O)
│   ├── scanner.py                         daemon, scans tmux every 2s
│   ├── tmux-mobile                        CLI: get / history / send
│   ├── com.user.tmux-mobile.scanner.plist.template
│   ├── install.sh                         render plist + load launchd job + smoke test
│   ├── uninstall.sh                       stop daemon, optionally purge data
│   └── tests/test_daemon.py               31 unit tests
└── ios/                                   ← iPhone app (SwiftUI)
    ├── README.md                          build instructions
    ├── project.yml                        xcodegen config
    ├── Package.swift                      Citadel dependency
    ├── TmuxMobile/
    │   ├── TmuxMobileApp.swift
    │   ├── ContentView.swift              State 1 ↔ State 2 routing
    │   ├── Models/                        Session, HistoryResponse, ConnectionConfig, AppState
    │   ├── Networking/                    SSHClient (Citadel), TmuxMobileClient
    │   ├── Views/                         ListView, ConversationView, InputBar, Settings
    │   ├── Voice/SpeechRecognizer.swift   hold-to-talk
    │   └── Storage/                       Keychain + on-disk state cache
    └── TmuxMobileTests/ModelTests.swift
```

---

## Mac setup (already done on this machine)

If you ever need to reinstall, or want to set up on a different Mac:

```bash
cd /Users/ant/apple/mac
bash install.sh
```

This:
1. Copies `common.py`, `scanner.py`, `tmux-mobile` to `~/.tmux-mobile/`
2. Renders `~/Library/LaunchAgents/com.user.tmux-mobile.scanner.plist`
3. Bootstraps the launchd job (starts now, runs at every login, auto-restarts on crash)
4. Runs a 2-second smoke test

Uninstall:
```bash
bash mac/uninstall.sh             # stops daemon, keeps logs
bash mac/uninstall.sh --purge     # also removes ~/.tmux-mobile/
```

Re-running `install.sh` is idempotent — safe to re-run after code changes.

---

## iOS setup (your remaining work)

You have Xcode 26.4 installed. To build:

```bash
cd /Users/ant/apple/ios

# 1. xcodegen needs to be installed once
brew install xcodegen

# 2. Generate the Xcode project from project.yml
xcodegen generate

# 3. Open in Xcode
open TmuxMobile.xcodeproj
```

In Xcode:
1. Select the **TmuxMobile** target, then **Signing & Capabilities**
2. Change Bundle Identifier to something globally unique (e.g.
   `com.ant.tmuxmobile.5xkj9` — the random suffix prevents collisions with
   anyone else's free-account apps)
3. Under **Signing**, set Team to your Apple ID (Add Account if needed)
4. Plug in your iPhone, trust the computer
5. Select your iPhone as the run destination
6. Hit **Build & Run** (⌘R)
7. On your iPhone: Settings → General → VPN & Device Management → trust the
   developer certificate
8. App launches. Open in-app Settings (gear icon), enter:
   - Host: your Mac's IP (find with `ipconfig getifaddr en0` on the Mac)
   - Port: 22
   - Username: your Mac's username (`ant`)
   - Password: your Mac login password
   - Tap **Test connection** — should turn green

The free certificate expires every 7 days. To refresh, re-build via Xcode
with the iPhone connected. (Or pay $99/year to skip the weekly dance.)

---

## What works without the iPhone

You can use the Mac daemon as a "tmux activity dashboard" even without the
phone app:

```bash
# Color-formatted dashboard with all sessions + their state + previews
bash mac/dashboard.sh

# Live-watch one session
watch -n 1 "~/.tmux-mobile/tmux-mobile history 0 --tail 30 | python3 -m json.tool"

# Or just tail the log directly
tail -f ~/.tmux-mobile/s0.log
```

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

If something genuinely breaks, daemon logs are the first place to look:
```bash
tail -50 ~/.tmux-mobile/scanner.log
tail -50 ~/.tmux-mobile/scanner.err
```

---

## What was built tonight (chronological)

1. ~3 hours of brainstorming clarified requirements:
   - Path 1 (Greenfield SwiftUI) over forking existing apps (researched GitHub —
     no good base exists)
   - Thin iOS client + fat Mac daemon over phone-side polling
   - Tool-agnostic raw content over Claude-Code-specific parsing
   - Single-layer UI with persistent bottom input bar
   - Password auth, no notifications, no terminal rendering for v1
2. Wrote complete Mac daemon (`scanner.py` + `tmux-mobile` CLI + launchd plist
   + install/uninstall scripts), 31 unit tests, installed and verified end-to-end
3. Wrote the full design doc, self-reviewed
4. Delegated iOS app implementation to a subagent (21 files, ~2200 LOC)
5. Wrote this README

The Mac side is **green**. The iOS side is **scaffolded** — you should be able
to `open TmuxMobile.xcodeproj` and build with at most a 5-minute signing dance.

Sleep well.
