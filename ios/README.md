# TmuxMobile iOS

SwiftUI iOS app that connects to a Mac over SSH and controls stock `tmux`
directly. The home screen is a lightweight session list; live terminal rendering
starts only after the user enters a session.

## Requirements

- macOS with Xcode.
- iOS 17.0 or newer.
- `xcodegen` to regenerate `TmuxMobile.xcodeproj` from `project.yml`.
- Target Mac with Remote Login enabled and `tmux` on PATH.

## Generate The Project

```bash
cd ios
brew install xcodegen
xcodegen generate
open TmuxMobile.xcodeproj
```

`project.yml` is the source of truth for package versions, targets, bundle IDs,
Info.plist values, and signing defaults. Do not hand-edit the generated
`TmuxMobile.xcodeproj`.

For your own device builds, change the bundle identifier and Apple team in
Xcode Signing & Capabilities, or edit `project.yml` and run `xcodegen generate`
again.

## Build And Test

```bash
xcodebuild \
  -project TmuxMobile.xcodeproj \
  -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  build

xcodebuild test \
  -project TmuxMobile.xcodeproj \
  -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17'
```

If `iPhone 17` is not installed:

```bash
xcrun simctl list devices available
```

## Device Install

Use Xcode for normal local installs:

1. Open `TmuxMobile.xcodeproj`.
2. Select the `TmuxMobile` scheme and your connected iPhone/iPad.
3. Set your signing team and a unique bundle identifier.
4. Press Cmd+R.

Command-line install is also possible after a device build:

```bash
xcodebuild \
  -project TmuxMobile.xcodeproj \
  -scheme TmuxMobile \
  -destination 'generic/platform=iOS' \
  -allowProvisioningUpdates \
  build

APP=$(find ~/Library/Developer/Xcode/DerivedData -path '*Products/Debug-iphoneos/TmuxMobile.app' | head -1)
xcrun devicectl list devices
xcrun devicectl device install app --device <DEVICE_UDID> "$APP"
xcrun devicectl device process launch --device <DEVICE_UDID> com.example.tmuxmobile
```

Replace `com.example.tmuxmobile` with the bundle identifier you actually signed.

## Distribution

This repo keeps distribution manual. There is no Xcode Cloud, GitHub Actions, or
fastlane setup.

1. Increment the build number when needed.
2. Select a generic iOS device destination.
3. Product -> Archive.
4. Organizer -> Distribute App -> App Store Connect.
5. Add the processed build to TestFlight in App Store Connect.

## Architecture

```
TmuxMobile/
├── TmuxMobileApp.swift
├── ContentView.swift
├── Models/
│   ├── AppState.swift            app lifecycle, SSH polling, terminal ownership
│   ├── ConnectionConfig.swift    persisted settings
│   ├── Session.swift             tmux session metadata and pane title parsing
│   ├── DrawerEntry.swift         unified tmux/direct/browser list entries
│   └── TransferManager.swift     SFTP transfer queue
├── Networking/
│   ├── SSHClient.swift           Citadel wrapper and shell quoting
│   ├── SSHTmuxClient.swift       tmux list/create/kill/rename/capture commands
│   ├── TerminalSession.swift     live SSH PTY for tmux/direct shell
│   └── SFTPTransferClient.swift  file transfer transport
├── Views/
│   ├── DrawerListView.swift      root list/drawer host
│   ├── SessionListView.swift     list rows, tap enter, long-press rename, swipe delete
│   ├── GestureAwareScrollView.swift
│   ├── TerminalHostView.swift    SwiftTerm bridge
│   ├── InputBar.swift
│   ├── VoicePushToTalkOverlay.swift
│   ├── ScrollWheelOverlay.swift
│   └── Settings/
├── Voice/
│   └── SpeechRecognizer.swift
└── Storage/
    ├── KeychainManager.swift
    └── StateCache.swift
```

## Runtime Model

- The list screen polls `tmux list-sessions` on the shared SSH client. The
  default interval is 1000 ms and is configurable in Advanced settings.
- The list does not keep terminal panes mounted or refreshed.
- Entering a terminal creates or reuses a live SSH PTY and attaches to tmux.
- Returning to the list keeps the selected key stable, but the list is still the
  lightweight metadata surface.
- Rename and delete are routed through `SSHTmuxClient` for tmux sessions and
  local state for direct shells/browser rows.

## Caveats

- Host-key validation currently uses Citadel's accept-anything behavior. Do not
  use this unchanged on untrusted networks.
- Password auth is currently the only login path.
- `Package.swift` / `TmuxMobileSources/` is a historical SwiftPM mirror and is
  not the release build path. Treat `xcodebuild build/test` as authoritative.
