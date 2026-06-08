# tmux-mobile: iPhone controller for tmux-hosted AI agents

**Date:** 2026-05-16
**Status:** Design approved by user, autonomous implementation in progress
**Authors:** Ant + Claude Opus 4.7

---

## 1. Overview

`tmux-mobile` lets you monitor and chat with AI coding agents (Claude Code,
Codex CLI, aider, etc.) running in tmux on your Mac, from your iPhone. The
phone is a thin display + voice-input client; all state management lives in a
small Python daemon on the Mac, accessed over plain SSH.

It is **deliberately tool-agnostic**: the daemon doesn't parse Claude Code's
prompt format, doesn't try to extract option lists, doesn't guess at what an
agent is "doing." It captures raw pane content and lets the human read it.

The expected workflow:

1. You start a Claude Code session in tmux on your Mac.
2. You walk away from the Mac.
3. On your phone, the app shows a list of all your tmux sessions with a
   green/grey dot per session indicating recent output activity.
4. You tap a session and see its pane content — the last ~2000 lines,
   scrollable, with new output following.
5. You hold the microphone button, speak ("yes, then refactor the parser
   too"), release, edit the transcription, tap send. The text goes into the
   tmux session as if you'd typed it on the Mac keyboard.

---

## 2. Goals and non-goals

### Goals

- **Tool-agnostic**: works for any CLI program in tmux, not just Claude Code.
- **Resilient to flaky networks**: phone shows Mac's already-captured history,
  not a live terminal feed. A 30-second connection drop is invisible to the user.
- **Zero parsing fragility**: no regex matching against Claude Code's prompt
  format. Anything Claude changes about its UI doesn't break the app.
- **One-time Mac setup**: `bash install.sh` once, then it survives reboots,
  Mac sleep, daemon crashes.
- **No proprietary infrastructure**: SSH + Python + tmux. No relay servers,
  no third-party push services, no commercial dependencies.
- **MVP shippable in 2–3 weeks** at solo-developer pace.

### Non-goals (v1)

- **No terminal emulation on the phone**. No ANSI color rendering, no cursor
  positioning, no curses-app interaction. Pane content is shown as plain
  monospace text. (`SwiftTerm` was considered and dropped from v1.)
- **No remote notifications**. Free Apple ID can't use APNs; we don't try to
  paper over this. Local-only.
- **No multi-host support**. v1 connects to a single Mac. Adding more is a
  config-schema change, not architectural.
- **No SSH key support in v1**. Password auth only, stored in iOS Keychain.
  (Keychain *can* store keys; we just chose password for simpler first-run UX.)
- **No window/pane navigation**. Each tmux session is shown as a single stream
  (the active pane). Multi-pane sessions show whichever pane has focus.
- **No streaming / push from Mac to phone**. Phone polls. Pure pull model.

### Out of scope entirely

- Editing or executing arbitrary shell commands (this isn't a generic SSH
  client — Blink Shell does that, badly licensed for our purposes).
- Mosh-style stateful sessions.
- Background fetch on iOS. Free Apple ID doesn't enable APNs and BGTaskScheduler
  is too unreliable to design around. The app does its work when in the
  foreground; the Mac does its work always.

---

## 3. Architecture

Three processes on two machines:

```
┌──────────────────────────────────────────────────────────────┐
│                    iPhone                                    │
│  ┌─────────────────────────────────────────────────────┐    │
│  │ TmuxMobile.app (SwiftUI, iOS 17+)                   │    │
│  │  • UI state machine (State 1: list / State 2: conv) │    │
│  │  • Citadel SSHClient — persistent TCP connection    │    │
│  │  • FileManager state cache (survives app launch)    │    │
│  │  • Keychain credential store                        │    │
│  │  • SFSpeechRecognizer for voice                     │    │
│  └────────────────────┬────────────────────────────────┘    │
└───────────────────────┼─────────────────────────────────────┘
                        │ SSH (long-lived, multiplexed, -C compressed)
                        │ password auth from Keychain
┌───────────────────────┼─────────────────────────────────────┐
│                    Mac (sshd)                                │
│                       ▼                                      │
│  ┌─────────────────────────────────────────────────────┐    │
│  │ tmux-mobile CLI (Python, short-lived per SSH call)  │    │
│  │  • get                  → emit state.json            │    │
│  │  • history <id> ...     → emit incremental log       │    │
│  │  • send <id> "text"     → tmux send-keys            │    │
│  └─────────────────────┬───────────────────────────────┘    │
│                        │ reads                                │
│  ┌─────────────────────▼───────────────────────────────┐    │
│  │ ~/.tmux-mobile/                                     │    │
│  │ ├── state.json   (all session metadata + status)    │    │
│  │ ├── s0.log       (per-session append-only history)  │    │
│  │ ├── s2.log                                          │    │
│  │ └── ...                                             │    │
│  └─────────────────────▲───────────────────────────────┘    │
│                        │ writes (atomic rename)              │
│  ┌─────────────────────┴───────────────────────────────┐    │
│  │ scanner.py (launchd KeepAlive=true)                 │    │
│  │  • Every 2s: tmux list-sessions → capture each pane │    │
│  │  • Diff vs previous → append new lines to <id>.log  │    │
│  │  • Determine outputting/idle from change recency    │    │
│  │  • Atomic rewrite state.json                        │    │
│  │  • Log rotation at 100MB                            │    │
│  └─────────────────────┬───────────────────────────────┘    │
│                        ▼ tmux commands                       │
│              ┌──────────────────────┐                        │
│              │  tmux server         │                        │
│              │  (user's sessions)   │                        │
│              └──────────────────────┘                        │
└──────────────────────────────────────────────────────────────┘
```

### Why SSH and not HTTP/WebSocket?

This came up during design. The phone needs an authenticated, encrypted
channel into the Mac. SSH is the cheapest option:

- macOS ships with `sshd` — enable Remote Login, no install
- Auth built in (password or key)
- Encryption + compression built in
- One port to manage
- No certificate provisioning
- Citadel (the iOS SSH library) handles channel multiplexing — many command
  invocations share one TCP connection

HTTP would need a small web server on the Mac, a TLS setup (self-signed certs
on iOS are painful), and a separate auth scheme. WebSockets adds even more.
For v2, if SSH-exec overhead becomes a bottleneck (it won't at 3-second polling),
we can swap the transport without touching the daemon's logic.

### Why a daemon and not phone-side polling?

The phone could SSH in every 3 seconds and run `tmux capture-pane` itself.
Functionally equivalent for online users. Two reasons we don't:

1. **Network resilience**: the Mac keeps capturing history even when the phone
   is offline. When the phone reconnects after 5 minutes of no signal, it sees
   5 minutes of accumulated history immediately.
2. **Bandwidth**: phone fetches *incremental* history (only lines since the
   last sync). With phone-side polling, every poll would re-fetch the whole
   capture window.

The cost is one ~150-line Python daemon. Worth it.

---

## 4. Mac daemon

### File layout (`~/.tmux-mobile/`)

```
common.py                      shared utilities (path, time, diff, log I/O)
scanner.py                     the daemon, run by launchd
tmux-mobile                    the CLI, invoked by iOS app over SSH
state.json                     current state, atomically rewritten every 2s
state.json.<rand>.tmp          (transient) atomic-write staging
scanner.log                    daemon stdout
scanner.err                    daemon stderr
s0.log, s2.log, s3.log, ...    per-session append-only history
s0.log.1, ...                  rotated old logs (one generation kept)
```

Companion file outside this dir:
```
~/Library/LaunchAgents/com.user.tmux-mobile.scanner.plist
```

### scanner.py

A simple loop:

```
forever:
    sessions = tmux list-sessions
    for each session:
        current = tmux capture-pane -p -t '$id' -S -500    # plain text
        new_lines = compute_new_lines(current, last_capture[id])
        if new_lines:
            append to ~/.tmux-mobile/s{id}.log
            mark session status=outputting, last_change_at=now
        elif now - last_change_at > 5s:
            mark session status=idle
        else:
            keep status=outputting (hysteresis)
        update preview = last 3 non-empty lines of current
    mark sessions present in last scan but missing now as status=gone
    atomic write state.json
    sleep 2
```

### Diff algorithm

Given:
- `current` = list of lines from this scan's `capture-pane`
- `last_capture` = list of lines from the previous scan (kept in memory only)

The challenge: TUI apps (Claude Code, etc.) repaint the visible region every
frame. A naive tail-anchor diff would log thousands of redraw frames per
minute. The fix: anchor in the **scrollback** portion of the buffer (lines
that have already scrolled past the visible region) — these don't change
when the TUI redraws.

```python
# When buffer is long enough (>= 80 lines):
anchor_end   = len(last_capture) - 60      # ~60 lines below visible top
anchor_start = anchor_end - 20             # 20-line anchor window
anchor       = last_capture[anchor_start:anchor_end]
prev_after_anchor = len(last_capture) - anchor_end

# Find anchor in current (it should match — scrollback is stable)
if anchor matches at position i:
    after = current[i + 20:]
    new_lines = after[prev_after_anchor:]   # skip what was already-known
else:
    new_lines = current   # pane cleared, or burst output scrolled all of prev away

# For short buffers (< 80 lines), fall back to the simpler tail-anchor approach.
# It's prone to TUI false positives, but the append-time dedup catches those.
```

This handles:
- Normal incremental output (scrollback anchor matches; correct delta isolated)
- TUI repaints (visible region changes don't affect the scrollback anchor)
- Burst output up to ~500 lines per 2-second window
- `clear` / `tmux clear-history` (anchor not found, take all of current)
- Daemon restart (no `last_capture` → take all of current)

Trailing empty lines (tmux's cursor padding) are stripped before diffing so
they don't shift the anchor. The append-time dedup (see §"Log file format")
catches any false positives that slip through.

### state.json schema

```json
{
  "version": 1,
  "scanned_at": "2026-05-16T10:30:00.123Z",
  "scanner_pid": 12345,
  "scan_interval_seconds": 2,
  "sessions": [
    {
      "id": 0,
      "name": "main",
      "attached": true,
      "windows": 3,
      "status": "outputting",          // "outputting" | "idle" | "gone" | "error"
      "last_change_at": "2026-05-16T10:29:58.456Z",
      "preview": ["line1", "line2", "line3"],
      "log_file": "s0.log",
      "log_total_lines": 1247,
      "log_size_bytes": 89123,
      "error": "..."                   // present only when status == "error"
    }
  ]
}
```

`id` is the tmux session_id with the `$` stripped (so `$3` → `3`). The CLI
converts back internally. This avoids shell-escaping headaches when the
iOS app constructs SSH commands.

### Log file format

`s<id>.log` — plain UTF-8 text, append-only, one captured line per file line.
Trailing newlines on each line.

**Line-level dedup at append time** is applied as a safety net for the
TUI-redraw case: each candidate new line is checked against the last 200
lines of the log; if it already exists there, it's dropped. Empty lines are
also dropped. This filters out spinner/status redraws when the diff
algorithm produces false positives (e.g., very short buffers where the
scrollback anchor can't be placed). Cost: a user who legitimately runs
`echo hello` twice will see one "hello" in the log — acceptable for an
AI-agent-monitoring app, not for a general-purpose tail replacement.

**Rotation**: when size > 100 MB, rename to `s<id>.log.1` (overwriting the
previous `.1`) and start a fresh log. The iOS app handles this by tracking
`log_total_lines`; if a subsequent fetch returns a lower total than what's
cached, the client invalidates its cached history for that session and
refetches with `--tail`.

### tmux-mobile CLI

Three subcommands, all output single-line JSON:

#### `tmux-mobile get`
```json
{"version":1, "scanned_at":"...", "scanner_pid":..., "sessions":[...]}
```
Reads `state.json` and outputs verbatim.

#### `tmux-mobile history <id> [--since N] [--tail M]`
```json
{"lines":["..."], "total":N, "truncated":false, "since":N}
```
- `--since N` returns lines N..end (incremental)
- `--tail M` returns last M lines, regardless of `--since`
- `truncated` is true when `--tail` was applied and older lines exist
- If `--since` is past EOF (suggests log rotation), returns the tail with
  `reset: true` so the client knows to invalidate its cache

#### `tmux-mobile send <id> <text> [--no-enter]`
```json
{"ok":true}
```
Two tmux invocations:
```
tmux send-keys -t '$<id>' -l '<text>'   # literal text, no key interpretation
tmux send-keys -t '$<id>' Enter         # one press of Return
```
The `-l` flag is critical: it prevents tmux from interpreting strings like
"Enter", "Tab", "C-c" as key names. The user's literal text goes through;
we then send a real Enter separately. With `--no-enter`, the trailing
Enter is suppressed (rarely needed; reserved for future arrow-key support).

### launchd configuration

`~/Library/LaunchAgents/com.user.tmux-mobile.scanner.plist`:

```xml
<dict>
  <key>Label</key><string>com.user.tmux-mobile.scanner</string>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/bin/python3</string>
    <string>/Users/USER/.tmux-mobile/scanner.py</string>
  </array>
  <key>RunAtLoad</key><true/>            <!-- start at login -->
  <key>KeepAlive</key><true/>            <!-- restart on crash -->
  <key>ThrottleInterval</key><integer>3</integer>
  <key>WorkingDirectory</key><string>/Users/USER/.tmux-mobile</string>
  <key>StandardOutPath</key><string>/Users/USER/.tmux-mobile/scanner.log</string>
  <key>StandardErrorPath</key><string>/Users/USER/.tmux-mobile/scanner.err</string>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key><string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin</string>
    <key>TMUX_MOBILE_DIR</key><string>/Users/USER/.tmux-mobile</string>
  </dict>
  <key>ProcessType</key><string>Background</string>
</dict>
```

`install.sh` renders `__PYTHON3__`, `__INSTALL_DIR__`, and `__PATH__` from the
local environment so the plist is portable to any user's machine.

---

## 5. iOS app

### UI states

Single-screen app. Bottom input bar is **always** present. Upper region has
two states:

**State 1 — list state (root)**:
- Top: small title bar with gear icon (Settings)
- Middle: scrollable list of `SessionRow` cells, one per tmux session
  - Status dot: 🟢 (outputting) / ⚪ (idle) / 💤 (gone) / ⚠️ (error)
  - Session name (bold)
  - Preview: last 3 lines of pane (dim, monospaced, truncated to fit)
  - Tap → transition to State 2 for that session
- Bottom: input bar (placeholder "选一个会话来对话", mic/send disabled)

**State 2 — conversation state**:
- Top: `← session-name` (tappable to return); also responds to swipe-right
- Middle: scrollable monospace text view of history (last N lines, N
  configurable, default 2000)
  - If user is at the bottom: new lines auto-follow
  - If user has scrolled up: floating pill at bottom shows "↓ K new lines";
    tap to scroll to bottom and resume auto-follow
- Bottom: input bar (active)
  - Tap text field → keyboard
  - Long-press 🎤 → live transcription via SFSpeechRecognizer
  - Release 🎤 → transcribed text inserted into text field
  - Tap ▶ → send + auto-Enter (toggleable in settings)

Transitions are smooth animations; swipe-right (UIScreenEdgePanGestureRecognizer
or SwiftUI equivalent) follows iOS conventions.

### Networking layer

Two classes:

`SSHClient` (wraps Citadel):
- Maintains one persistent `Citadel.SSHClient`
- `executeCommand(_ cmd: String) async throws -> Data` — runs a single command
  over the existing connection, returns stdout
- Handles reconnection on disconnect with exponential backoff (5s, 10s, 20s, 30s cap)
- Notifies app of connection state changes (`connected` / `connecting` / `offline`)

`TmuxMobileClient` (the daemon's protocol):
- `getState() async throws -> StateResponse`
- `getHistory(sessionId: Int, since: Int) async throws -> HistoryResponse`
- `getHistoryTail(sessionId: Int, tail: Int) async throws -> HistoryResponse`
- `send(sessionId: Int, text: String, appendEnter: Bool) async throws`

Each method constructs a properly-quoted command string. Shell escaping uses
single-quotes; embedded single-quotes use the `'\''` pattern. The CLI path
is computed once per session as `/Users/<username>/.tmux-mobile/tmux-mobile`.

### Polling cadence

- **State 1**: every 3 seconds, call `getState()`, refresh list
- **State 2**: every 1 second, call `getHistory(sessionId, since: localTotal)`
  - If `total` returned < localTotal → log rotated on server, refetch with `getHistoryTail(tail: configuredHistoryLines)`, replace cache
  - Else append `lines` to local cache, update `localTotal`
- Both pause when `scenePhase` is `.background`, resume immediately on `.active`
- Both share the same `SSHClient` instance — no per-poll TCP handshake

### Local cache

`StateCache` persists to `FileManager.default.urls(for: .documentDirectory)`:
- `state.json` — last successfully fetched state response
- `history/s<id>.txt` — last fetched history lines per session

On app launch:
1. Load cached state, render State 1 immediately
2. Start SSH connection in background
3. When connected, fetch fresh state, update UI

When user enters State 2:
1. Show cached history immediately
2. Fetch incremental update from `localTotal`

This makes the app feel instant even before the SSH connection completes.

### Settings

- Host (text)
- Port (int, default 22)
- Username (text)
- Password (secure, stored in Keychain via `KeychainManager`)
- CLI path (text, default `/Users/<username>/.tmux-mobile/tmux-mobile`)
- History tail count (slider, 500–10000, default 2000)
- Speech locale (picker: `zh-CN`, `en-US`)
- Auto-append Enter on send (toggle, default ON)
- Test connection button — runs `getState()` and shows result

### Speech recognition

`SpeechRecognizer` wraps `SFSpeechRecognizer`:
- Requests authorization on first use
- Locale from settings
- `start()` begins live transcription, results delivered as Strings via
  Combine or `AsyncStream`
- `stop()` finalizes and returns the last best transcript
- Hold gesture: `.onLongPressGesture` with `onPressingChanged` calls
  start/stop, transcribed text appended to text field's draft string

Requires `Info.plist` keys:
- `NSSpeechRecognitionUsageDescription`
- `NSMicrophoneUsageDescription`

---

## 6. Protocol over SSH

Every iOS-to-Mac interaction is one of these three commands. JSON responses
on stdout, exit code reflects errors:

```
$ tmux-mobile get
{"version":1,"scanned_at":"...","sessions":[...]}

$ tmux-mobile history 0 --since 1247
{"lines":["new1","new2"],"total":1249,"truncated":false,"since":1249}

$ tmux-mobile history 0 --tail 2000
{"lines":[...],"total":1247,"truncated":false,"since":0}

$ tmux-mobile send 0 "yes please"
{"ok":true}

$ tmux-mobile send 0 "yes" --no-enter
{"ok":true}
```

Errors are surfaced as JSON with `"ok": false, "error": "..."` and non-zero
exit code.

### Shell-escaping

The iOS app constructs commands by interpolating into a shell string. Use:

```swift
func shellQuote(_ s: String) -> String {
    "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
}
```

so:
```
let cmd = "/Users/example/.tmux-mobile/tmux-mobile send 0 \(shellQuote(text))"
```

Citadel's `executeCommand` doesn't quote for you — caller's responsibility.

---

## 7. Error handling

| Failure mode | Mac side | iOS side |
|---|---|---|
| tmux server not running | scanner emits `sessions: []` | UI shows "no tmux sessions on Mac" empty state |
| Per-session capture-pane error | session marked `status: "error"` with `error` field | row shows ⚠️ with tooltip |
| Daemon crash | launchd restarts within ~3s (ThrottleInterval) | scan gap shows as "outputting" → "idle" transition; phone doesn't notice |
| Mac sleep | daemon paused by OS; resumes on wake | phone shows "offline" briefly, reconnects |
| Mac reboot | daemon restarts at login; previous `last_capture` lost → next scan treats everything as new (some duplicate lines in log, harmless) | reconnect on SSH retry |
| Disk full | scanner.err records OSError; state.json still updates; some sessions may show `status: "error"` | UI shows error per-session |
| Log file > 100MB | rotated to `.log.1`; client sees `total` drop; client refetches with `--tail` | history view briefly clears, then refills from current tail |
| SSH disconnects | n/a | "offline" banner; retry with backoff 5s→10s→20s→30s cap |
| Phone backgrounded | n/a | polling pauses; resumes immediately on foreground |
| Phone offline 30min | daemon keeps capturing | on reconnect, get + history (since localTotal) catches up immediately |

### What's intentionally not handled (and why)

- **Concurrent multi-device clients**: if you SSH from two phones at once, both
  work, no coordination. They might send conflicting input. We don't lock or
  sequence.
- **Sub-second jitter in `status`**: a session that produces output every 4
  seconds will flicker outputting↔idle. The 5-second hysteresis covers most
  cases; we accept the rest.
- **ANSI escapes in output**: stripped by tmux's default capture-pane behavior
  (no `-e`). If a program writes literal ANSI escape strings (rare), they
  appear as gibberish text — acceptable for v1.

---

## 8. Installation

### Mac (one-time)

```bash
# 1. Enable SSH:
#    System Settings → General → Sharing → Remote Login → ON

# 2. Make sure tmux is installed:
brew install tmux                # if not already

# 3. Clone or copy the repo, then:
cd /path/to/apple/mac
bash install.sh
```

What `install.sh` does:
1. Copies `common.py`, `scanner.py`, `tmux-mobile` to `~/.tmux-mobile/`
2. Renders the launchd plist from template with local paths
3. Writes plist to `~/Library/LaunchAgents/`
4. `launchctl bootstrap gui/$UID <plist>` (modern macOS), falls back to
   `launchctl load` on older systems
5. Waits 2s then runs a smoke test: `tmux-mobile get`

To uninstall: `bash uninstall.sh` (keeps data) or `bash uninstall.sh --purge`.

### iOS (one-time per device)

For a free Apple ID build:

1. Open `ios/` in Xcode (project generated by `xcodegen generate`)
2. Set the bundle identifier in the project settings to something unique
3. Connect iPhone via USB, trust the computer
4. Select iPhone as run target, hit Build & Run
5. Trust the developer certificate: Settings → General → VPN & Device Management
6. App launches; enter Mac IP, username, password in Settings; tap Test Connection

The free certificate expires every 7 days — re-build via Xcode to refresh.

---

## 9. Testing strategy

### Mac daemon

Unit tests cover:
- Session-id integer ↔ tmux string conversion
- `compute_new_lines` for first capture, no-change, simple append, scrolled
  window, no anchor match, pane clear, empty current, trailing-empty handling,
  anchor size at threshold
- `strip_trailing_empty`
- Log I/O: append + count, append with newlines, empty append, read since,
  read tail (with/without truncation), missing file
- Atomic JSON write
- CLI subcommands (subprocess-driven): get, history --tail, history --since,
  history past EOF, history missing session, send to nonexistent session

Total: 31 tests in `mac/tests/test_daemon.py`. Run with:
```
cd mac && python3 tests/test_daemon.py
```

Integration test (manual): create two test tmux sessions, install daemon,
verify state.json is updated within 2s, send a command, verify it appears
in pane and log.

### iOS app

Unit tests cover:
- JSON decoding of `Session`, `HistoryResponse`, `StateResponse`
- `shellQuote` for various edge cases (empty, embedded quotes, special chars)
- `StateCache` round-trip (save + load)

Manual UI testing on a connected iPhone:
- Cold-start with no cache → renders "connecting" → loads state
- State 1 → tap session → State 2 → see scrollback
- New output arrives while scrolled up → pill appears
- Hold mic → speak → release → text appears
- Send → verify it appears in Mac tmux pane
- Kill SSH connection (turn off Wi-Fi) → "offline" banner appears
- Re-enable Wi-Fi → reconnects, history backfills

---

## 10. Future work (v2 and beyond)

These are explicitly *not* part of v1, but the architecture is designed
to accommodate them:

- **SSH key auth**: add to Settings, store in Keychain via the same
  KeychainManager, swap Citadel auth strategy
- **Multiple Macs**: change config from single `ConnectionConfig` to array;
  add Mac switcher in UI top bar; the daemon side requires no changes
- **Window/pane navigation**: extend scanner.py to enumerate panes per
  session; state.json gains a `panes` array per session; UI gets a
  horizontal swipe-between-panes in State 2
- **ANSI color rendering**: integrate SwiftTerm for the State 2 view;
  daemon switches to `capture-pane -e` and emits raw bytes
- **Push notifications**: requires paid Apple Developer account; daemon
  gains a "watch" mode that posts to APNs (or to ntfy.sh for free with
  separate ntfy iOS app) when status changes from outputting to idle
- **Multi-pane in one session**: today only the active pane is captured
- **Connection multiplexing via Mac daemon HTTP**: if SSH-exec overhead
  becomes a problem (it shouldn't at 3-second polling), daemon can also
  expose a local HTTP socket, tunneled over SSH port forward — but this
  is an optimization, not a feature
- **Tool-specific helpers**: optional, opt-in plugins that recognize
  Claude Code's prompt format and offer one-tap buttons for options.
  Built on top of the tool-agnostic foundation, not replacing it
- **Search across history**: full-text search the `s<id>.log` files
- **Export / share**: tap-and-hold a line in history → copy / share

---

## 11. Open questions / known risks

- **Capture-pane width**: tmux capture-pane returns lines as wide as the
  pane. If the pane is 200 cols wide, lines may wrap awkwardly on a phone.
  v1 renders with `.lineLimit(nil)` so lines wrap to the phone's width;
  long lines remain readable but lose visual alignment with the original.
- **High-volume output**: a session producing 1000 lines/sec for 30 seconds
  produces 30,000 lines, exceeding our 500-line capture window per 2-second
  scan. We'd lose ~29,500 lines. v1 accepts this; v2 could use `tmux pipe-pane`
  to stream output to a fifo for the scanner to consume.
- **Locale switching mid-utterance**: if the user changes Speech locale
  while recording, behavior is undefined. We disable locale picker while
  recording.
- **Daemon-versus-CLI version skew**: if the daemon writes a state.json
  schema the CLI doesn't understand (after upgrades), behavior is undefined.
  v1 has version field in state.json; we'd add compat shims if we ever
  bump it.
