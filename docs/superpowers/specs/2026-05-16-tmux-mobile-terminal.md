# tmux-mobile: terminal mode

**Status**: design (not yet implemented)
**Date**: 2026-05-16
**Supersedes nothing — additive to the existing `2026-05-16-tmux-mobile-design.md` polling architecture.**

## Goal

Let the user interact with a tmux session from the iPad as if it were a real
terminal: ANSI colors, working arrow keys / Tab / Esc / Ctrl, can run TUI apps
(vim, less, Claude Code, htop, etc.) interactively. Complements — does not
replace — the existing scrollback view (the daemon-backed read-only log).

## Non-goals (v1)

- Multiple concurrent terminals (one live PTY at a time).
- Server-side window/pane navigation from the iPad. tmux's own bindings
  (`Ctrl-B` then `n` / `p` / `c` / etc.) will work because they go through
  the PTY like any other input — but no custom UI for them.
- Mouse support.
- Customizable keyboard accessory bar.
- Multi-user collaborative editing semantics.

## Architecture

### iOS layer

**Terminal emulator: [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm)**

Swift port of xterm.js. iOS-supported via a `UIView`-based `TerminalView`. It
handles ANSI parsing, colors (truecolor + 256), cursor, scrollback, mouse
reporting (when enabled), soft-keyboard bridging, and `UIKeyCommand` for
hardware keyboards. Adds one SPM dependency; no system frameworks needed.

**State (additions to `AppState`):**

```swift
/// At most one live PTY at a time in v1.
var activeTerminal: TerminalSession? = nil

@MainActor
final class TerminalSession: Identifiable {
    let id = UUID()
    let sessionId: Int            // tmux session id
    let terminal: Terminal        // SwiftTerm model the view binds to
    private var task: Task<Void, Never>?

    func start() async            // opens SSH PTY, runs tmux attach
    func write(_ bytes: ArraySlice<UInt8>) async  // stdin → SSH
    func resize(cols: Int, rows: Int) async       // SIGWINCH → SSH
    func close()                  // cancels task, closes channel
}
```

`AppState.openTerminal(sessionId:)` creates a `TerminalSession`, kicks off
its task, sets `activeTerminal`. `AppState.closeTerminal()` cancels + tears
down.

### SSH layer

Citadel 0.9.2 already exposes the right primitives
(`/Users/ant/apple/ios/.build/checkouts/Citadel/Sources/Citadel/TTY/Client/TTY.swift`):

```swift
client.withPTY(
    SSHChannelRequestEvent.PseudoTerminalRequest(
        wantReply: true,
        term: "xterm-256color",
        terminalCharacterWidth:  cols,
        terminalRowHeight:       rows,
        terminalPixelWidth:      0,
        terminalPixelHeight:     0,
        terminalModes:           .init([:])
    )
) { inbound, outbound in
    // inbound:  AsyncSequence of ExecCommandOutput (.stdout/.stderr/.eof)
    // outbound: TTYStdinWriter — write(_:), changeSize(cols, rows, ...)
    //
    // 1. send "tmux attach -t '$<id>'\n" as first input
    // 2. for await chunk in inbound { feed bytes into SwiftTerm }
    // 3. concurrently: forward SwiftTerm key events into outbound.write
    // 4. on view resize: outbound.changeSize(...)
}
```

`withPTY`'s `perform` closure holds the SSH channel open for its entire
duration. The terminal stays alive as long as we don't return from it — so
we `await` on a never-completing Task that the user cancels via close().

**New method on `TmuxMobileClient`:**

```swift
func openTerminal(
    sessionId: Int,
    initialSize: (cols: Int, rows: Int),
    onBytes: @escaping (Data) -> Void,
    onError: @escaping (Error) -> Void
) async -> TerminalHandle

struct TerminalHandle {
    func write(_ data: Data) async throws
    func resize(cols: Int, rows: Int) async throws
    func close() async
}
```

This wraps the `withPTY` lifecycle and presents an actor-friendly handle the
view layer can drive.

### Connection: reuse vs. fresh?

Two options:
- **Reuse** the existing `SSHTransport`'s NIOSSH client and open a second
  channel on the same connection. Saves the auth handshake (~half a second
  on Wi-Fi, more on cellular).
- **Open a fresh** `SSHClient.connect()` for the terminal.

**Recommend: fresh connection.** The polling loop and the live PTY have very
different lifecycles and failure modes. If `tmux attach` exits or the user
backgrounds the terminal mid-session, we don't want to tear down the polling
client. Auth cost is paid once on terminal entry, which is fine.

## UX

### Inside the terminal screen

```
┌─────────────────────────────┐
│ ← work-claude         Done  │   ← top bar: name + close
├─────────────────────────────┤
│                             │
│   (SwiftTerm view fills)    │
│   $ vim foo.swift           │
│   ...                       │
│                             │
├─────────────────────────────┤
│ Esc Tab ⌃ ← ↓ ↑ → ⌃C ⌃D ⌃Z │   ← inputAccessoryView
├─────────────────────────────┤
│   [system soft keyboard]    │
└─────────────────────────────┘
```

### Keyboard

- **Hardware (Magic Keyboard / external):** SwiftTerm handles arrows,
  modifiers, function keys via `UIKeyCommand` natively.
- **Soft keyboard:** custom `inputAccessoryView` row above the system
  keyboard with: `Esc | Tab | Ctrl | ← ↓ ↑ → | ⌃C | ⌃D | ⌃Z`.
  - `Ctrl` is a sticky modifier — tap to arm, next character sent
    with Ctrl.
  - Arrows send standard CSI sequences (`\x1b[A` etc.).
- **Paste / copy:** SwiftTerm's built-in selection + standard iOS edit menu.

### Lifecycle

- **Enter:** button on the expanded session header. Tap → modal sheet (or
  full-screen, see Decisions below) hosting the terminal.
- **Initial size:** computed from the view's bounds and SwiftTerm's reported
  cell size, sent as the PTY request's cols/rows. Then the first command
  written to stdin is `tmux attach -t '$<id>'\n`.
- **Resize:** observe view-size changes (rotation, Split View, keyboard
  show/hide) → `outbound.changeSize(cols, rows, 0, 0)`.
- **Exit:** tap "Done" or drag-down to dismiss. We cancel the task → the
  `withPTY` closure returns → channel closes. The tmux session itself stays
  alive on the server (we attached, we didn't kill).
- **Backgrounding:** keep PTY alive for 30 s, then close it. Re-entering
  re-attaches with fresh state (tmux re-paints).

### Coexistence with the existing scrollback view

**Keep both.** They serve different jobs:

| Mode | Source | Best for |
|---|---|---|
| Scrollback (current) | daemon-cached log on Mac | Reading what happened — persists across reconnects, scrollable through arbitrarily long history, no auth cost to (re-)open, ANSI-stripped so easy to read |
| Terminal (new) | direct SSH PTY → `tmux attach` | Doing something — full ANSI, interactive TUI apps, real keystrokes, current pane state only |

The expanded session header gets a new "Terminal" affordance (icon TBD) that
launches terminal mode. Scrollback remains the default tap behaviour.

## Phasing

**Phase 1 — prove the bridge** (smallest end-to-end vertical slice)

- Add SwiftTerm SPM dep.
- Hardcoded "open terminal for first session" debug button at the bottom
  of ListView.
- `TmuxMobileClient.openTerminal` + `TerminalSession` actor.
- Basic SwiftTerm view + bridge. No resize, no accessory bar.
- Verify: `tmux attach -t '$0'` displays correctly, arrow keys + Tab work.

**Phase 2 — real UX**

- Entry point on expanded session header.
- Modal presentation with "Done" + drag-down dismissal.
- Resize on layout change (rotation, keyboard, Split View).
- Soft-keyboard accessory bar (Esc, Tab, Ctrl, arrows, Ctrl-{C,D,Z}).

**Phase 3 — polish**

- Background → close-after-30s.
- Hardware-keyboard refinements (Cmd-key passthrough, function keys).
- Reconnect on transient network drop (auto-retry the PTY task once).
- Optional: copy buffer integration with iOS clipboard.

## Decisions (locked in 2026-05-16)

1. **Entry point placement: Option C — terminal replaces scrollback.**
   Tap a session row → expand directly into the SwiftTerm terminal. The
   daemon-backed scrollback view is removed from the iPad UI. The daemon
   itself keeps logging (the `tmux-mobile history` CLI still works for any
   future re-introduction of a log view, and the Mac dashboard still
   shows it).

   Implications:
   - `AppState.history`, `historyPollTask`, `fetchInitialHistory`,
     `pollHistoryOnce`, `applyHistory` become unused → delete.
   - `startConversationPolling` / `stopConversationPolling` rename to
     `startTerminal` / `stopTerminal` and drive the PTY lifecycle instead.
   - `StateCache.saveHistory/loadHistory/clearHistory` are no-op'd (or
     deleted — TBD during implementation).
   - The session list's `preview` (last 3 lines of capture) stays — it's
     still useful for the row's at-a-glance summary.

2. **Connection: independent SSH for the PTY.**
   `SSHTransport` continues to host the JSON-over-exec polling loop. A
   separate `SSHClient.connect()` is opened lazily on terminal entry,
   torn down on exit. They never share state.

## Risks / unknowns

- **SwiftTerm cell-size measurement on iPad.** Cells need to be measured
  before we can compute initial cols/rows. Should be solved by waiting for
  the SwiftTerm view's first layout pass before issuing the PTY request.
- **Citadel `withPTY` longevity.** The closure must not return for the
  duration of the session. Risk: an unhandled error inside `inbound` could
  exit the closure and silently drop the terminal. Mitigation: catch and
  surface to the user; don't auto-rethrow on cosmetic errors.
- **`@available(macOS 15.0, *)` annotation on `withPTY`.** This restricts
  macOS 15+ but leaves iOS unrestricted (the `*` covers other platforms).
  Should compile fine for iOS 17+; verify on first build.
- **First-paint flicker.** `tmux attach` repaints the screen on attach —
  brief flicker is expected and acceptable.
- **Two attached clients (this terminal + a Mac terminal at the same
  time).** Standard tmux behaviour: they share a view, smaller window
  wins for sizing. Acceptable.
