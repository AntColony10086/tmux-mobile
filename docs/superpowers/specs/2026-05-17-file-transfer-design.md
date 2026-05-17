# SFTP file transfer (upload + download)

## Goal

Let the user move files between their iPhone/iPad and the SSH-connected Mac
from within TmuxMobile, with the upload destination defaulting to the active
tmux pane's working directory so a transferred file shows up where the
session is "looking" without any path typing.

## Non-goals

- No new dependency. Use Citadel's existing `openSFTP()` → `SFTPClient`.
- No new gesture vocabulary in the drawer body. The only new UI is the
  context-sensitive InputBar button + two sheets (file picker, server
  browser) + a thin transfer-progress strip.
- No background transfers. Transfers run while the app is foregrounded
  (or in the iOS-standard short-lived background task window for the
  app's session); resuming after kill is out of scope.
- No conflict resolution beyond "overwrite" or "skip". No rename-on-collision
  in v1.
- No encrypted-at-rest local cache of downloaded files. Files go straight
  through iOS's share sheet to wherever the user picks.

## Visual model

### InputBar trailing button (replaces today's `SendButton`)

| `inputText` | active terminal | Icon | Action on tap | Action on long-press |
|---|---|---|---|---|
| empty | yes | `paperclip` | iOS file importer → upload(s) to pane cwd | menu: *Upload from device* / *Browse server* |
| empty | no | `paperclip` | — (disabled gray) | — |
| non-empty | yes | `paperplane.fill` | send text (existing behaviour) | — |
| non-empty | no | `paperplane.fill` | — (disabled gray) | — |

The button always occupies the same slot. Icon changes are wrapped in
`withAnimation(.easeInOut(duration: 0.15))` so the swap is visually soft.

### Transfer progress strip (drawer body)

Inserted into the drawer-body `VStack` immediately after `drawerTitleBar`
and before the `Divider()` that precedes the terminal area, **only when**
`TransferManager.activeCount > 0`. One row per in-flight transfer:

```
↑  README.md                       42%  [▰▰▰▰▱▱▱▱▱▱]   ✕
↓  logs.tar.gz                     78%  [▰▰▰▰▰▰▰▰▱▱]
```

Arrow = direction (`↑` upload / `↓` download). `✕` cancels.
Completed transfers fade out after 1.5 s; failed ones stay until
tapped-to-dismiss, with the error message inline.

### Server browser sheet

Half-height sheet (`.medium` detent) with full-height pull-up:

- Top: breadcrumb path (tappable to jump back), refresh button, "Done" cancel.
- Body: list of entries — folder icon + name for directories, document icon
  + name + size for files. Tap directory = navigate in. Tap file = download.
- Initial dir: the active session's pane cwd (same source as upload
  default). User can navigate freely.

Downloaded files are presented immediately via `UIDocumentInteractionController`
or SwiftUI `ShareLink` so the user picks where they land
(Files / Photos / Mail / etc.).

### iOS file importer

Standard SwiftUI `.fileImporter(isPresented:, allowedContentTypes: [.item],
allowsMultipleSelection: true)`. Items returned as security-scoped URLs;
we `startAccessingSecurityScopedResource()` for the duration of each upload.

## Behaviours

### Upload flow

1. User taps `paperclip` button (or picks *Upload from device* in the
   long-press menu).
2. `.fileImporter` opens.
3. On confirm: for each picked URL, create a `TransferTask` with
   direction `.up`, status `.pending`, target path =
   `<paneCurrentPath>/<filename>`.
4. `TransferManager` enqueues; max 2 concurrent. Each task opens the
   shared `SFTPClient`, streams the file in 32 KiB chunks, updating
   `bytesSent`.
5. On success: status → `.done`. The progress row fades after 1.5 s.
6. On failure: status → `.failed(message)`. The row stays visible with
   error text; user taps `✕` to dismiss.

### Download flow

1. User long-presses `paperclip` → *Browse server* → sheet appears.
2. User navigates directories, taps a file.
3. Create `TransferTask` with direction `.down`, target = temp URL in
   `FileManager.default.temporaryDirectory`.
4. Download via SFTP `readFile` in chunks; update `bytesSent`.
5. On success: dismiss sheet, present `ShareLink` (or
   `UIActivityViewController`) for the temp file so the user picks
   destination.
6. After share-sheet dismiss: delete the temp file.

### Path resolution

`AppState` gains:

```swift
func paneCurrentPath(forSession id: String) async -> String?
```

Implementation: runs `tmux display -p -t '<id>' '#{pane_current_path}'`
against the existing SSH connection, trims output, returns nil on any
error or non-absolute response. Cached per-session for 30 s (cheap
optimization; tmux query is usually <50 ms but cwd doesn't change often
mid-edit).

### Errors

- Connection lost mid-transfer → task fails with "connection lost".
  No auto-retry in v1.
- File already exists at target → silently overwrite (v1 simplicity).
  Document in the InputBar's accessibility hint.
- Permission denied → task fails with the SFTP error string.
- User backgrounds the app → in-flight transfers continue best-effort
  in the short iOS background window; if killed, tasks fail with
  "interrupted".

## Architecture

### New files

- `ios/TmuxMobile/Models/FileTransfer.swift` — `TransferTask` value type
  (id, direction, sourceURL, remotePath, bytesSent, bytesTotal, status,
  startedAt). Status is an enum: `.pending`, `.inProgress`, `.done`,
  `.failed(String)`, `.cancelled`.

- `ios/TmuxMobile/Models/TransferManager.swift` — `@Observable` class.
  Holds `tasks: [TransferTask]` and a max-2 concurrency limit. Owns an
  `SFTPTransferClient` (which in turn lazily opens the underlying
  `SFTPClient` via a factory closure passed in at init). Public API:
  `enqueueUpload(localURL:remotePath:)`,
  `enqueueDownload(remotePath:localURL:)`, `cancel(_ taskId:)`,
  `dismiss(_ taskId:)`. Streams chunks and publishes progress updates on
  the main actor.

- `ios/TmuxMobile/Networking/SFTPTransferClient.swift` — thin wrapper over
  Citadel's `SFTPClient` exposing async `upload(local:URL, remotePath:String,
  progress: (UInt64) -> Void) async throws` and the download counterpart,
  plus `listDirectory(remotePath:) async throws -> [SFTPEntry]`. Owns the
  one-per-SSH-connection SFTPClient; lazily opens and reuses.

- `ios/TmuxMobile/Views/ServerFileBrowser.swift` — the sheet UI.

- `ios/TmuxMobile/Views/TransferProgressOverlay.swift` — the per-row
  progress strip rendered above the terminal area.

### Modified files

- `ios/TmuxMobile/Networking/SSHTmuxClient.swift` — add
  `openSFTP() async throws -> SFTPClient` (delegates to Citadel) and
  `runCommand(_:) async throws -> String` (or expose existing primitive)
  so `TransferManager` can query `pane_current_path` via tmux.

- `ios/TmuxMobile/Models/AppState.swift` — own a `TransferManager`
  instance, expose `paneCurrentPath(for:)`.

- `ios/TmuxMobile/Views/InputBar.swift` — `SendButton` becomes
  `TrailingActionButton` driven by `inputText.isEmpty`. New helpers handle
  the `.fileImporter` presentation, the long-press menu, and the
  *Browse server* sheet wiring.

- `ios/TmuxMobile/Views/DrawerListView.swift` — insert
  `TransferProgressOverlay()` between the pinned title bar and the
  terminal area's `Divider()`. Visible only when
  `appState.transfers.activeCount > 0`.

### Untouched

- `ScrollbackWheelOverlay`, `ArcSwitcherOverlay`, `TerminalHostView`,
  `ConnectionStatusBar`, `SettingsView`, `KeychainManager`, `StateCache`,
  `Models/Session.swift`, `Models/ConnectionConfig.swift`.

## SFTP API surface used from Citadel

- `SSHClient.openSFTP() async throws -> SFTPClient`
- `SFTPClient.openFile(filePath:flags:attributes:) async throws -> SFTPFile`
- `SFTPFile.write(_:at:) async throws` / `read(from:length:) async throws`
- `SFTPFile.close() async throws`
- `SFTPClient.listDirectory(atPath:) async throws -> [SFTPMessage.Name.File]`

(Subagent verifies exact symbol names during implementation against
`build/SourcePackages/checkouts/Citadel/Sources/Citadel/SFTP/Client/`.)

## Manual test plan

1. With drawer open and `inputText` empty, the trailing button shows the
   paperclip icon.
2. Type a character — icon morphs to the paperplane within 150 ms.
3. Delete the character — icon morphs back to paperclip.
4. Tap paperclip → iOS file picker opens; pick one file; sheet dismisses;
   transfer strip appears at the top of the terminal area; progress
   advances; row fades after success. Verify in terminal via `ls` that the
   file landed in the pane's cwd.
5. Pick three files at once. Three rows appear; up to 2 transfer in
   parallel; the third waits.
6. During upload, tap `✕` on a row — task cancels; row vanishes.
7. Long-press paperclip → menu appears with two options.
8. Choose "Browse server" → sheet opens at pane cwd; navigate; tap a file;
   download progress; iOS share sheet appears to pick a destination.
9. Send text (paperplane mode) — existing send works unchanged.
10. With no active session (impossible in current drawer UX but still): the
    button should be disabled gray. Verify in a debug build by clearing
    `activeTerminalId` manually if reachable.
11. Disconnect Wi-Fi mid-upload → transfer fails with a visible error;
    other queued transfers also fail; reconnecting and retrying works.

## Out of scope (v2 ideas)

- Background transfers via `URLSession.background` or similar.
- Drag-and-drop file targets (drop a file onto the terminal).
- Watching a remote directory and live-syncing.
- Resume-on-failure / partial-byte resumption.
- Multi-host SFTP (matches the single-Mac assumption in v1).
- Conflict resolution UI (rename / keep both).
