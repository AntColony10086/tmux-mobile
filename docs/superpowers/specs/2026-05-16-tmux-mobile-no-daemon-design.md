# tmux-mobile: drop the daemon, redesign the terminal screen

**Status**: design (approved by user; pre-implementation)
**Date**: 2026-05-16
**Supersedes**: the daemon polling parts of `2026-05-16-tmux-mobile-design.md`.
Adds to: `2026-05-16-tmux-mobile-terminal.md`.

## Goal

Three coupled changes:

1. **Zero Mac-side deployment.** The Python `scanner` daemon, its launchd
   plist, the per-session log files, `state.json`, the `tmux-mobile` CLI,
   and `dashboard.sh` all go away. The iPad goes straight to `tmux ls`
   over SSH for the session list, and `tmux attach` (via the existing
   PTY pipeline) for the live session.
2. **Fix two bugs in the live terminal:**
   - The terminal only fills the top half of the screen, leaving the
     bottom half black.
   - Tapping the pinned header (or anywhere on it) collapses the
     terminal back to the list, with no way to *just* see the title.
3. **Bring the persistent input bar back, with two modes.**
   - Docked at the bottom (default). Drag handle on the left.
   - Long-press + drag handle = the bar becomes a draggable floating
     pill. Double-tap handle = re-dock. Position is remembered.
   - Input writes into the active terminal's PTY, not the old daemon
     CLI. Voice (hold-to-talk) fills the field; the user reviews and
     presses send.
4. **(New) Add an arc switcher for fast session switching from inside a
   live terminal.** Right-edge swipe-in opens a radial menu centered on
   the finger. Sessions are laid out along an arc; finger angle picks
   the focused session; release to switch; release outside the arc to
   cancel.

The user picked this combined direction during the 2026-05-16
brainstorming pass; see "Decisions" below for the locked-in answers
to each axis.

## Non-goals

- Multi-pane / multi-window tmux navigation from the iPad UI. tmux's own
  `Ctrl-B`-prefixed bindings still work because they go through the PTY,
  but no custom UI for `next-window`, `split`, etc.
- Multiple concurrent live terminals (still one PTY at a time).
- Mouse reporting.
- Customisable accessory bars.
- Activity indicators (the green/gray "outputting" dot) and per-row text
  previews. They required the daemon; we explicitly accept the loss to
  get to zero deployment.

## Architecture

```
iOS app
  ├─ Networking
  │   ├─ SSHTransport (existing)            — list-side SSH actor
  │   ├─ SSHTmuxClient (new, replaces TmuxMobileClient)
  │   │     listSessions() / createSession / killSession / renameSession
  │   │     via `bash -lc 'tmux <subcmd> -F ...'`
  │   └─ TerminalSession (existing, fixed)  — own SSH + withPTY → attach
  ├─ Models
  │   ├─ TmuxSession (slimmed: id, name, attached, windows only)
  │   ├─ ConnectionConfig (existing + inputBarMode)
  │   └─ AppState (existing, with new fields + sendInputToActiveTerminal)
  ├─ Views
  │   ├─ ListView (slim — just rows + CRUD + pull-to-refresh)
  │   ├─ TerminalScreen (new wrapper)
  │   │     ├─ TerminalHeader (← back, name, attached, windows, Done)
  │   │     ├─ TerminalHostView (existing, fixed)
  │   │     ├─ InputBar (new, docked|floating)
  │   │     └─ ArcSwitcher (new, edge-triggered overlay)
  │   └─ SettingsView (existing)
  └─ Storage
      └─ StateCache (slim — only sessions.json; history bits already gone)

Mac:
  (nothing)
```

### Decisions locked in

| Axis | Decision |
|---|---|
| Mac deployment | None. Tmux invoked via `bash -lc` over SSH. |
| Session list info | Name + window count + attached icon. No status dot, no preview. |
| List refresh | Pull-to-refresh + on app foreground. No auto-polling. |
| Switcher invocation | Right-edge swipe-in (full-edge sensitive, not a fixed handle). |
| Switcher capacity | 5 sessions visible on the arc; >5 → finger past the arc edge scrolls the rest. |
| Input bar default | Docked at the bottom. |
| Input bar toggle | Drag handle on the left of the bar. Long-press + drag → floating. Double-tap handle → re-dock. |
| Voice | Hold-to-talk fills the text field. User reviews, then sends. No auto-send on release. |
| Back-to-list | Explicit `←` button at top-left of the terminal header; `Done` at top-right also works. No tap-anywhere collapse. |

## Components

### SSHTmuxClient (replaces TmuxMobileClient)

A thin actor wrapping the existing `SSHTransport`. Every method runs one
remote command with an explicit PATH prefix so the SSH non-interactive
shell can find tmux without depending on the user's `.zshrc` /
`.zshenv` / `.profile`. The prefix covers both Apple Silicon
(`/opt/homebrew/bin`) and Intel (`/usr/local/bin`) Homebrew layouts
plus the default `$PATH` already seen by the SSH session.

```swift
private let pathPrefix = "PATH=/opt/homebrew/bin:/usr/local/bin:$PATH "

actor SSHTmuxClient {
    let transport: SSHTransport

    /// `PATH=... tmux list-sessions -F "#{session_id}|#{session_name}|#{session_attached}|#{session_windows}"`
    /// Parsed into [TmuxSession]. Errors propagate (caller surfaces).
    func listSessions() async throws -> [TmuxSession]

    /// `PATH=... tmux new-session -d -s NAME`. Returns nothing — caller re-fetches.
    func createSession(name: String) async throws

    /// `PATH=... tmux kill-session -t $N`
    func killSession(id: Int) async throws

    /// `PATH=... tmux rename-session -t $N NEW`
    func renameSession(id: Int, newName: String) async throws
}
```

Same `pathPrefix` is used when launching the PTY: the first input
written to the SSH shell becomes
`PATH=... tmux attach -t '$N'\n` instead of bare `tmux attach …`.

Notes:
- All names that come from the user are shell-quoted via `shellSingleQuote`.
- "Session ID" is the integer N from tmux's `$N`. We strip `$` on parse,
  and re-prefix it when sending commands.
- The list-side SSH connection is separate from each `TerminalSession`'s
  PTY connection (already true, unchanged).
- Zero Mac-side deployment required. Prerequisites are only that tmux is
  installed (any way the user prefers) and that sshd is enabled.

### TmuxSession (slimmed)

```swift
struct TmuxSession: Identifiable, Hashable, Sendable {
    let id: Int
    let name: String
    let attached: Bool
    let windows: Int
}
```

All daemon-derived fields gone (`preview`, `status`, `lastChangeAt`,
`logFile`, `logTotalLines`, `logSizeBytes`).

### AppState additions

```swift
enum InputBarMode: Equatable {
    case docked
    case floating(origin: CGPoint)   // top-left in screen coords
}

@Observable
final class AppState {
    // existing: config, connection, sessions, expandedSessionId, activeTerminal, ...

    var inputBarMode: InputBarMode = .docked
    var inputText: String = ""

    // Convenience for the InputBar's send button / submit.
    func sendInputToActiveTerminal() {
        guard let t = activeTerminal, !inputText.isEmpty else { return }
        let payload = config.autoEnter ? inputText + "\n" : inputText
        t.write(ArraySlice(Array(payload.utf8)))
        inputText = ""
    }
}
```

`inputBarMode` is persisted in `ConnectionConfig` (so the user's layout
survives kills). Same for the floating origin.

### TerminalScreen (new view)

Replaces the inline `expandedLayout` VStack in `ListView`. Owns the
bug-fix details (size gating) and the new affordances (header, input
bar, arc switcher overlay).

```swift
struct TerminalScreen: View {
    @Environment(AppState.self) private var appState
    let session: TmuxSession
    let terminal: TerminalSession

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                TerminalHeader(session: session, onBack: appState.collapseSession)
                Divider()
                TerminalHostView(session: terminal)
                    .background(Color.black)
            }
            InputBarContainer()          // dock vs float layered here
            ArcSwitcherOverlay()         // invisible until edge-swipe
        }
    }
}
```

### TerminalHeader

Replaces the row-at-top with an explicit, slim 44pt header:

```
┌──────────────────────────────────────────────┐
│ ← work-claude  人  3w               Done    │
└──────────────────────────────────────────────┘
```

- `←` (left): `appState.collapseSession()`. Hit target ≥44pt.
- Center: session name, attached glyph, window count. Non-interactive.
- `Done` (right): same action as `←`. Redundant but expected.

No tap gestures elsewhere — the only ways back to the list are `←`,
`Done`, or killing the session.

### TerminalHostView fix

`Coordinator.sizeChanged` currently starts the PTY on the *first* call
regardless of dimensions. If SwiftTerm reports `(0, 0)` before the font
is measured (which happens), we open a PTY at a clamped `20x5` and tmux
paints into only the top sliver — the rest is SwiftTerm's empty black
background. Fix:

```swift
nonisolated func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
    MainActor.assumeIsolated {
        guard let session = self.session else { return }
        guard newCols > 0, newRows > 0 else { return }   // gate
        if !self.didStartSession {
            self.didStartSession = true
            session.start(cols: newCols, rows: newRows)
        } else {
            session.resize(cols: newCols, rows: newRows)
        }
    }
}
```

No PTY is opened until SwiftTerm has measured the font and laid out at a
non-zero size. The terminal area is solid black during this brief gap,
which matches the post-attach background.

### InputBar (new)

A SwiftUI view with internal state for docked vs floating. The visual
chrome is the same in both modes; only the parent layout changes.

```
[ ≡ ] [ text field (1-4 line auto-expanding) ] [ 🎙 ] [ ➤ ]
```

- `≡` drag handle. Gestures:
  - Long-press (>0.3s) + drag → switches to floating mode at the current
    drag location; subsequent drag moves the floating bar.
  - Double-tap → if floating, snap back to docked.
- Text field — `@Bindable` to `appState.inputText`. Lines 1-4, scrolls
  if longer. Disabled iff `activeTerminal == nil`.
- `🎙` mic button — hold-to-talk via SFSpeechRecognizer (existing
  `SpeechRecognizer` infrastructure). On release the transcript is
  *appended* to the text field, never auto-sent.
- `➤` send button — calls `appState.sendInputToActiveTerminal()`.

In docked mode the bar lives at the bottom of `TerminalScreen`'s VStack,
under the TerminalHostView. The terminal shrinks to accommodate it.

In floating mode the bar is in a ZStack overlay above the terminal, at
`appState.inputBarMode.origin`. It does *not* take any space away from
the terminal — TerminalView re-runs `layoutSubviews` (and thus PTY
resize) when going floating ↔ docked.

### ArcSwitcher (new)

An invisible right-edge gesture recognizer plus an overlay view that
appears during the gesture.

```
            (touch start at ●,
             near right edge)
                                      ╲
                                       ●─ s1
                                      ●╴ s2  ●  ← currently focused
                                       ●─ s3
                                      ╱
                                     ╱
                  (terminal dimmed 30%)
```

Gesture:
- DragGesture with `coordinateSpace: .global`. `onChanged` checks if
  the start point is within 24pt of the right edge.
- Compute angle from the start point to the current point. Snap to
  nearest session.
- Render the arc overlay anchored at the start point:
  - Radius ~120pt
  - Angular span ~120° (i.e., -60° to +60° from horizontal-left)
  - 5 items max in the visible window; >5 → finger past arc top/bottom
    edge scrolls the visible window through the full session list.
  - Focused item: 1.5× scale, opaque background, full name label.
  - Other items: 1.0× scale, 70% opacity, name truncated to 8 chars.
- Haptic feedback (UIImpactFeedbackGenerator `.light`) fires on each
  item snap.
- `onEnded`:
  - If finger inside the arc → `appState.expandSession(focused.id)`
    (or a dedicated `switchTo(_:)` that closes the current PTY and
    opens a new one for the focused session).
  - If finger outside the arc (e.g., back at the right edge) → cancel.

The overlay is rendered in a `ZStack` above `InputBarContainer` so the
input bar doesn't intercept the swipe.

### Session switching mechanics

`AppState.switchTo(_:)`:
1. Close current `activeTerminal` (existing `close()`).
2. Set `expandedSessionId = newId`.
3. Create + assign new `TerminalSession`.
4. `TerminalHostView` makes a fresh `UIView` on identity change — its
   coordinator gates PTY start on first non-zero `sizeChanged`.

(Implementation will need `expandedSessionId` to be the identity SwiftUI
uses for `TerminalHostView` so the SwiftUI tree rebuilds the host view
between switches.)

## Data flow

### List load / refresh

```
ListView appears OR pull-to-refresh OR app foreground
  → AppState.refreshList()
    → SSHTmuxClient.listSessions()
      → SSHTransport.run("bash -lc 'tmux list-sessions -F ...'")
        → Citadel exec → text → parse → [TmuxSession]
    → assign sessions if changed (existing inequality gate)
```

No background polling.

### Expand → attach

```
User taps row
  → AppState.expandSession(id)
    → TerminalSession(id, config, password) created
    → expandedSessionId = id; activeTerminal = session
ListView renders TerminalScreen(session, terminal)
  → TerminalHostView coordinator's first sizeChanged with cols>0
    → TerminalSession.start(cols, rows)
      → fresh Citadel connect → withPTY → write "tmux attach -t '$N'\n"
      → drain bytes ↔ feed into TerminalView; forward key input ↔ write
```

### Input bar send

```
User types in text field → appState.inputText updated
User taps ➤ (or hits return / autoEnter)
  → appState.sendInputToActiveTerminal()
    → activeTerminal.write(utf8 of inputText (+ "\n" if autoEnter))
    → inputText = ""
```

### Arc switcher

```
DragGesture starts within 24pt of right edge
  → ArcSwitcher overlay visible
  → onChanged: compute focused session by angle, haptic on change
  → onEnded:
      inside arc → appState.switchTo(focused.id)
      outside    → just hide
```

## Error handling

| Failure | Behaviour |
|---|---|
| `tmux ls` fails (no tmux, no sessions, ssh error) | List shows banner with error; pull-to-refresh available. |
| `tmux ls` returns 0 sessions | Empty state (existing) with "Create your first session" button. |
| `tmux attach` PTY can't open | TerminalSession's `onClose` fires with error → AppState collapses back to list, shows banner. |
| PTY drops mid-session (network blip) | Same as above. Future: optional auto-reconnect — out of scope for v1. |
| Switcher: target session disappeared between draw and release | `switchTo` catches the attach error → re-fetches list → collapses back to list. |
| Sending text to a closed terminal | `TerminalSession.write` guards on `outbound != nil`; silent no-op. |

## Testing

| Layer | Strategy |
|---|---|
| `SSHTmuxClient` parsing | Unit test parses sample `tmux ls -F` strings → expected `[TmuxSession]`. |
| `AppState.sendInputToActiveTerminal` | Unit test with a stub `TerminalSession` capturing writes. |
| `TerminalHostView` size gating | Hard to unit-test (UIKit); rely on manual iPad test: launch → screen fills (no top-half-only). |
| Bug regression: tap-anywhere collapse | Manual: tap centre of header → no collapse; tap `←` → collapses. |
| Arc switcher | Manual on iPad: invoke + scroll + cancel + commit. Snapshot tests not worth it for the gesture path. |
| End-to-end | Manual on iPad: connect → list loads → tap → terminal fills → vim works → arrow keys work → arc switch between sessions → input bar dock & float, send works, voice fills field. |

## Migration / cleanup

Order of operations (no in-place migration — fresh install model):

1. New code goes in. Old code stays compiling alongside.
2. iOS-side delete (in one commit):
   - `Models/HistoryResponse.swift`
   - `Networking/TmuxMobileClient.swift` (replaced by `SSHTmuxClient`)
   - daemon-derived fields on `TmuxSession`
   - `applyGetResponse`'s log-rotation branch
3. Mac-side delete (in one commit):
   - `mac/scanner.py`, `mac/common.py`, `mac/tmux-mobile` CLI
   - launchd plist + install/uninstall scripts (or reduce `install.sh`
     to: `launchctl unload <plist> && launchctl remove <label>` for users
     who previously installed)
   - `mac/dashboard.sh`
   - data dir at `~/Library/Application Support/tmux-mobile/`
4. Leave `mac/README.md` as a stub: "Live tmux mobile no longer requires
   anything on the Mac. SSH access with a shell that has tmux on PATH
   is sufficient."

For users who already installed the daemon, the new app simply ignores
state.json (it never reads it). Stale launchd job will keep scanning to
no consumer. We ship an `mac/uninstall.sh` that unloads the plist and
deletes the data dir, and document running it in `mac/README.md`. This
is a one-time chore for the upgrader; the steady state is zero Mac
deployment.

## Risks / unknowns

- **SwiftTerm cell-size measurement.** The fix gates PTY start on
  `cols>0`. If SwiftTerm *never* fires a non-zero `sizeChanged` (e.g.,
  because the view is laid out at zero size by SwiftUI), the terminal
  stays blank forever. Mitigation: ensure `TerminalScreen` gives the
  host view a non-zero frame from the start (it does via
  `.frame(maxHeight: .infinity)` inside a non-zero parent).
- **Arc gesture vs. SwiftTerm gestures.** SwiftTerm uses its own
  recognizers (selection, scrollback). Need to ensure the right-edge
  drag has priority via `simultaneously(with:)` or a higher-priority
  `UIGestureRecognizer`. Fallback: use a dedicated 24pt-wide overlay
  view on the right edge that consumes the gesture.
- **Floating input bar + soft keyboard.** When the user taps the
  floating bar's text field, the keyboard rises. The bar should
  re-position above the keyboard. iOS `keyboardLayoutGuide` handles
  this when docked; floating needs explicit observation of
  `UIResponder.keyboardWillShowNotification` and manual repositioning.
- **Per-command SSH exec overhead.** Each `tmux …` invocation rides on
  the same Citadel SSH client but allocates a fresh channel. On the
  local network this is fine (~50ms). On remote / cellular the
  pull-to-refresh feels slower. Acceptable for v1; can optimise later
  by reusing a long-lived control channel with a streaming protocol.
- **Loss of activity indicator.** Confirmed acceptable by the user.
  If we later miss it, we could reintroduce it cheaply by polling
  `tmux display-message -p '#{client_activity}'` per session on a
  longer interval (e.g., 10s).

## Phasing

To keep each commit shippable and testable on the iPad:

**Phase 1 — bug fixes + cleanup foundation.** Fix size-gating, replace
tap-collapse with `←` button, slim `TmuxSession`, swap `TmuxMobileClient`
for `SSHTmuxClient`. Daemon still running but no longer consulted by iOS.

**Phase 2 — input bar back, docked only.** Bring back the docked input
bar (without floating yet). Send goes through PTY. Voice integration
restored.

**Phase 3 — floating input bar.** Long-press + drag → floating;
double-tap → re-dock; remember position.

**Phase 4 — arc switcher.** Edge-swipe → arc overlay → switch session.

**Phase 5 — Mac-side cleanup commit.** Delete scanner, plist, dashboard,
CLI; ship `uninstall.sh`; update README.

Each phase ends with a clean build + an iPad install + a hand test.
