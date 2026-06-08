# TmuxMobile

TmuxMobile is an iPhone/iPad app for checking and operating `tmux` sessions on
a Mac over SSH. It talks to stock `tmux` directly, so the Mac does not need a
companion daemon.

```
┌──────────────┐   SSH password auth   ┌──────────────────┐
│ iPhone/iPad  │ ────────────────────> │ Mac              │
│ SwiftUI      │                       │ OpenSSH + tmux   │
│              │ <──────────────────── │                  │
│ session list │   tmux metadata/PTY   │ tmux sessions    │
│ terminal UI  │                       │                  │
└──────────────┘                       └──────────────────┘
```

## Current App

- List-only home surface for tmux sessions, direct SSH shells, and file browser
  entries.
- The list polls tmux metadata, not live terminal panes. Default interval is
  1 second and can be changed in Settings -> Advanced.
- tmux rows mirror the pane-border title, including the activity marker used by
  tmux while work is running.
- Tap a row to enter that session. Long-press a row to rename. Swipe left to
  delete/kill.
- Once inside a session, the app uses a live SSH PTY with SwiftTerm rendering,
  direct keyboard input, special keys, scrollback controls, and hold-to-talk
  voice/review input.
- Session management uses direct `tmux` commands over SSH: list, create, kill,
  rename, pane path, pane mode, and capture.

## Requirements

- macOS with Xcode for building/signing the iOS app.
- iOS 17.0 or newer.
- A target Mac with Remote Login enabled and `tmux` installed.
- Password SSH auth. The app stores the password in the iOS Keychain.

## Quick Start

On the target Mac:

```bash
brew install tmux
```

Then enable Remote Login in System Settings -> General -> Sharing.

Build the iOS app:

```bash
cd ios
brew install xcodegen
xcodegen generate
open TmuxMobile.xcodeproj
```

In Xcode, set your own bundle identifier and Apple signing team, select an
iPhone/iPad or simulator, then run the `TmuxMobile` scheme.

## Repository Layout

```
apple/
├── README.md
├── LICENSE
├── docs/                         design notes and specs
├── mac/
│   └── uninstall.sh              removes the old daemon-era helper files
└── ios/
    ├── README.md                 build, test, and distribution notes
    ├── ENGINEERING.md            source map for maintainers
    ├── project.yml               xcodegen source of truth
    ├── TmuxMobile.xcodeproj/     generated from project.yml
    ├── TmuxMobile/               SwiftUI app
    └── TmuxMobileTests/          XCTest target
```

## Build And Test

```bash
cd ios
xcodegen generate
xcodebuild test \
  -project TmuxMobile.xcodeproj \
  -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17'
```

If that simulator is not installed, list local destinations with:

```bash
xcrun simctl list devices available
```

## Security Notes

- Host-key validation currently accepts any host key. This is acceptable for a
  personal LAN tool, but it is not safe for hostile networks.
- Password auth is the only supported login method in this version.
- Do not commit local signing files, provisioning profiles, archives, `.env`
  files, or agent scratch directories. The repository ignore rules cover the
  common local outputs.

## License

MIT. See [LICENSE](LICENSE).
