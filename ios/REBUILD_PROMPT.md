# Rebuild prompt — TmuxMobile

This is a single self-contained prompt for an LLM coding agent (Claude Code, Cursor,
etc.) to rebuild this app from scratch. Copy everything below the line into the
agent's first message, optionally followed by "Build it." If you want a slightly
better-than-original result, add the **Stretch goals** section at the end.

The behavioural reference for "match the original" is
[`ENGINEERING.md`](./ENGINEERING.md).

> **Read this before you use the prompt.** The prompt is opinionated on UX details
> (button sizes, animation curves, exact byte sequences) — these are real preferences
> distilled from many iterations. Don't relax them unless you have a reason. The
> prompt deliberately leaves implementation choices open where they don't affect UX.

---

## Prompt to paste into an agent

> Build a SwiftUI iPhone/iPad app called **TmuxMobile** that connects to a Mac
> over SSH, lists the user's tmux sessions, and lets them attach to one as a live
> terminal with a custom on-screen keyboard. Use no server-side daemon: drive
> stock `tmux` directly via SSH-exec, plus one SSH PTY channel per attached
> session. Add SFTP file transfer reusing the same SSH connection.
>
> Target the following exact UX. Where this prompt gives a concrete number
> (dimension, duration, byte sequence), treat it as a required spec.
>
> ### Tech stack
>
> - **Language / platform:** Swift 5.9, SwiftUI, iOS 17.0+, iPhone + iPad.
> - **Project generation:** [xcodegen](https://github.com/yonaskolb/XcodeGen). Source
>   of truth is `project.yml`. Generated `*.xcodeproj` is gitignored.
> - **Bundle id:** any com.* domain you own (e.g. `com.example.tmuxmobile`).
> - **Dependencies (Swift Package Manager):**
>   - [Citadel](https://github.com/orlandos-nl/Citadel.git) exact 0.9.2 — SSH client,
>     PTY, SFTP.
>   - [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm.git) exact 1.13.0 —
>     terminal emulator UI.
> - **Permissions (Info.plist):** `NSSpeechRecognitionUsageDescription`,
>   `NSMicrophoneUsageDescription`, `NSLocalNetworkUsageDescription`.
> - **Orientation:** portrait plus landscape left/right.
> - **Build & install:** prefer `xcodebuild build/test` plus
>   `xcrun devicectl device install/launch` for device installs. A `Package.swift`
>   mirror can be useful for non-Xcode type-checking, but keep
>   `TmuxMobileSources/` synchronized before treating `swift build --triple
>   arm64-apple-ios17.0-simulator` as a green gate.
>
> ### Architecture
>
> One **central observable singleton** `AppState` (`@MainActor @Observable`,
> `static let shared`). Inject into views via `.environment(appState)`. Owns:
>
> - polling SSH client (`SSHTmuxClient`) — for `tmux list-sessions`, `kill-session`,
>   `rename-session`, `new-session`, `display -p` (cwd, copy-mode probe);
> - a **warm pool** of `TerminalSession`s keyed by session id, each owning its own
>   `Citadel.SSHClient` and PTY. LRU eviction when over `config.maxWarmSessions`;
> - a `TransferManager` for SFTP, lazily wired to share the polling SSH connection
>   via an `SFTPFactory` closure;
> - persistence: `UserDefaults` for `ConnectionConfig`, Keychain for password, on-disk
>   JSON cache for the last-seen session list (offline cold-start);
> - reconnect: backoff 5 → 10 → 20 → 30 s capped, resets to 5 on success; cancels on
>   manual disconnect.
>
> **Two top-level UI states** in one root view:
>
> - **List** — `activeTerminalId == nil`. Header (large "Sessions" title, ＋ button,
>   gear), LazyVStack of session rows, pull-to-refresh, empty-state CTA.
> - **Drawer (terminal)** — `activeTerminalId != nil`. 44-pt centered title bar
>   (whole bar is the close tap target), optional transfer-progress overlay,
>   black-background ZStack of all warm terminals (only the active one is opaque
>   and hit-testable), `InputBar` at the bottom. Two edge overlays.
>
> Animate between them with `.spring(response: 0.45, dampingFraction: 0.85)` keyed
> on `activeTerminalId`. Use `matchedGeometryEffect(id:in:)` to morph the selected
> row's name into the drawer's title bar. Rows above/below the active row slide off
> screen by ±`UIScreen.main.bounds.height` and fade to 0; the active row hides its
> own name so the morph has exactly one source and one destination.
>
> ### Files & layout
>
> ```
> TmuxMobile/
>   TmuxMobileApp.swift        @main, single WindowGroup, AppState.shared, start()
>   ContentView.swift          ZStack: ConnectionStatusBar + DrawerListView; .sheet for Settings
>   Info.plist
>   Models/
>     AppState.swift
>     Session.swift            TmuxSession(id: Int, name: String, attached: Bool, windows: Int)
>     ConnectionConfig.swift   + CustomKey
>     FileTransfer.swift       TransferDirection / TransferStatus / TransferTask
>     TransferManager.swift    @Observable queue, max 2 concurrent
>   Networking/
>     SSHClient.swift          SSHTransport actor + shellSingleQuote
>     SSHTmuxClient.swift      one method per tmux command + parseSessions
>     TerminalSession.swift    per-session PTY (own Citadel client)
>     SFTPTransferClient.swift 32 KiB chunked up/down + list
>   Storage/
>     KeychainManager.swift
>     StateCache.swift
>   Voice/
>     SpeechRecognizer.swift   SFSpeechRecognizer wrapper, hold-to-talk
>   Views/
>     ConnectionStatusBar.swift
>     DrawerListView.swift
>     TerminalHostView.swift   UIViewRepresentable over SwiftTerm.TerminalView
>     InputBar.swift
>     InputTextView.swift      UIViewRepresentable over a UITextView subclass
>     ArcSwitcherOverlay.swift
>     ArcSwitcherModel.swift   pure math, unit-testable
>     ScrollbackWheelOverlay.swift
>     SettingsView.swift
>     ServerFileBrowser.swift
>     TransferProgressOverlay.swift
> TmuxMobileTests/
>   ModelTests.swift           JSON round-trip, shellSingleQuote, config validation
>   ArcSwitcherModelTests.swift focus math, visible items
>   SSHTmuxClientTests.swift   parseSessions edge cases, pathPrefix
> README.md                    user-facing
> ENGINEERING.md               internal navigation (write this last)
> project.yml                  xcodegen input
> Package.swift                SPM mirror for type-check
> ```
>
> ### Build order
>
> Build in this order so each phase can be type-checked and lightly tested before
> the next is added:
>
> 1. **Scaffold** — `project.yml`, `Package.swift`, empty `TmuxMobileApp` + `ContentView`
>    rendering "Hello"; verify `xcodegen generate && xcodebuild build` succeeds.
> 2. **Models & storage** — `Session.swift`, `ConnectionConfig.swift` (+ defaults
>    incl. `defaultInputBarKeys`), `KeychainManager.swift`, `StateCache.swift`.
> 3. **Networking** — `SSHClient.swift` (`SSHTransport` actor +
>    `shellSingleQuote`), `SSHTmuxClient.swift` (commands + `parseSessions`),
>    `TerminalSession.swift` (PTY lifecycle), `SFTPTransferClient.swift`.
> 4. **AppState** — combine the above; polling, warm pool, reconnect backoff.
> 5. **List UI** — `ConnectionStatusBar`, `DrawerListView` collapsed state only,
>    `SettingsView` minimal (host/port/user/password + Test Connection).
> 6. **Terminal** — `TerminalHostView` (SwiftTerm bridge), `DrawerListView`
>    drawer body + matchedGeometry morph + spring animation.
> 7. **InputBar** — text field via `InputTextView`, special keys row, send, mic
>    (`SpeechRecognizer`), trailing button morph.
> 8. **Overlays** — `ArcSwitcherModel` + `ArcSwitcherOverlay` (right edge);
>    `ScrollbackWheelOverlay` (left edge). Write the model tests in parallel.
> 9. **Settings polish** — `AddCustomKeySheet` (preset + raw-bytes modes),
>    drag-to-reorder, reset to defaults.
> 10. **File transfer** — `TransferManager`, `TransferProgressOverlay`,
>     `ServerFileBrowser`, `InputBar` paperclip ↔ paperplane morph,
>     `appState.paneCurrentPath` with 30 s cache.
> 11. **Docs** — fill in `README.md` and `ENGINEERING.md`.
>
> ### Critical behaviour specs
>
> **`shellSingleQuote(_ value: String) -> String`** — escape every embedded
> single quote with the classic `'\''` pattern and wrap the result in single
> quotes. Use it for every interpolated identifier in a remote command
> (session names, ids in `$N` form, paths). Unit-test it with empty, simple,
> spaces-included, single-quote-included, and many-quotes inputs.
>
> **PATH prefix on every tmux command** — `PATH=/opt/homebrew/bin:/usr/local/bin:$PATH `,
> as a public `static let pathPrefix` so the test can assert it. This is required
> because non-interactive SSH shells don't source `.zshrc` / `.zshenv` on most setups
> and homebrew-installed tmux otherwise won't be on PATH.
>
> **tmux list-sessions format** —
> `tmux list-sessions -F '#{session_id}|#{session_name}|#{session_attached}|#{session_windows}' 2>/dev/null || true`.
> Parse `$N|name|0_or_1|N`. Drop blank and malformed lines silently.
>
> **`tmux attach` is the first thing written to the PTY**, terminated by LF (`\n`).
> The PTY is in cooked mode; LF is what newline-on-Enter looks like to the shell.
>
> **For user input sent to the PTY, terminator is CR (`\r`)**, not LF. CR is what the
> Enter key produces; the line discipline converts it to "submit" in the active app
> (shell, vim, ssh, …). LF appears as a literal newline.
>
> **Scrollback gesture wire bytes:**
> - Enter copy-mode: `1B 5B 35 3B 32 7E` (Shift-PageUp). Relies on the user
>   binding `bind-key -T root S-PageUp copy-mode -u` (mention in README).
> - Scroll up one line: `0x19` (Ctrl-Y, vim-style scroll-up in copy-mode-vi).
> - Scroll down one line: `0x05` (Ctrl-E, vim-style scroll-down).
> - **NOT `k` / `j`** — those only move the caret, not the viewport.
>
> **SSH:** `hostKeyValidator: .acceptAnything()`, `reconnect: .never`,
> `algorithms: .all`, password auth. (Mark this as a known caveat in README;
> a real product would key-pin.)
>
> **Per-session PTY connection is independent of the polling client.** Don't try
> to multiplex `tmux attach` over the polling channel — Citadel exec channels are
> single-shot and a hung PTY shouldn't take down list polling.
>
> **SFTP reuses the polling client** via a `nonisolated func makeSFTPFactory() ->
> @Sendable () async throws -> Citadel.SSHClient` on `SSHTmuxClient`. The factory
> closure captures the `SSHTransport` `let` and returns the live client; nothing
> opens until the first transfer enqueues.
>
> **Reconnect backoff:** start at 5 s, double on each failure capped at 30 s,
> reset to 5 on successful connect. Cancel on manual disconnect.
>
> **App lifecycle:**
> - `willEnterForeground`: if `.connected`, `refreshList()`; otherwise `connect()`.
> - `didEnterBackground`: tear down ALL warm sessions (don't hold SSH open while
>   suspended). Re-attaching on next foreground does a fresh repaint, which is fine.
>
> ### UI specs (these matter — match exactly)
>
> **Drawer animation:** `.spring(response: 0.45, dampingFraction: 0.85)` keyed on
> `activeTerminalId`. Title bar height 44 pt. Off-screen distance =
> `UIScreen.main.bounds.height`. Rows above slide up `-offscreen`, below slide
> down `+offscreen`. Active row's residual content has opacity 0 (its name lives
> in the title bar via matchedGeometry).
>
> **Terminal:**
> - Font Menlo 13 pt.
> - Native foreground white (brighter than SwiftTerm's default gray), native
>   background black.
> - `allowMouseReporting = false`, `isScrollEnabled = false`,
>   `panGestureRecognizer.isEnabled = false`, `inputAccessoryView = nil`.
> - Subclass to reject first-responder transitions (so the InputBar's text field
>   keeps focus on tap).
> - `Coordinator.terminalView(_:sizeChangedTo:)`: first call → `session.start(cols,rows)`;
>   subsequent → `session.resize(cols,rows)`.
>
> **InputBar bottom row** — `HStack(alignment: .bottom, spacing: 8)`, padding H 12 /
> V 8, background `systemBackground`. Four children, ALL 40 pt tall:
>
> 1. **Left control column (40×40):** `VStack(spacing: 8)` of two 40×16 buttons —
>    expand/collapse on top (`arrow.up.left.and.arrow.down.right` ↔
>    `arrow.down.right.and.arrow.up.left`, font 13), keyboard show/hide on bottom
>    (`keyboard` ↔ `keyboard.chevron.compact.down`, font 14). Tinted accent when
>    active, secondary when not.
> 2. **Text field area** — `RoundedRectangle(cornerRadius: 18)` filled
>    `secondarySystemBackground`. Field height range:
>    - compact: `40 … 62` pt (1–2 lines, intrinsic via the wrapped UITextView with
>      a 40 pt floor),
>    - expanded: `220 … 220` pt (fixed).
>    Animate `inputText` with `.easeInOut(0.15)` (so wrap-induced height changes
>    track the trailing icon morph), animate `isExpanded` with `.easeInOut(0.22)`.
>    Placeholder: "Type a command…" in secondary. Backspace overlay
>    (`delete.left.fill`) in top-right when non-empty (deletes one grapheme cluster
>    from the field; does NOT write to PTY).
> 3. **MicButton (40×40):** SF Symbol `mic` / `mic.fill` at 22 pt. Gesture:
>    `LongPressGesture(minimumDuration: 0.05).sequenced(before: DragGesture(0))` —
>    long-press starts recording, release ends and inserts the transcript at the
>    caret (with a leading space if needed). Recording state: red fg, light-red
>    background circle (`Color.red.opacity(0.15)`).
> 4. **TrailingActionButton (40×40):** circle filled accent color (gray @ 0.35 when
>    disabled). Two modes — `.file` when `inputText.isEmpty` (icon `paperclip`,
>    tap = file picker, long-press 0.4 s = upload/browse menu) and `.send`
>    (icon `paperplane.fill`, 20 pt, tap = send). Mode morph uses
>    `.contentTransition(.symbolEffect(.replace))` + `.easeInOut(0.15)` on `mode`.
>    Suppress the tap action when a long-press already fired (via a `@State` flag
>    reset by the next tap).
>
> **Special-keys row** — horizontal `ScrollView`, `HStack(spacing: 6)` of
> `CustomKey` buttons. Each button: min width 44, padding H 12 / V 7,
> `tertiarySystemFill` background, monospaced 15 pt medium font, corner 6.
> Sticky-Ctrl key (`isCtrlModifier: true`) flips to accent-color background and
> white foreground when armed; tapping again disarms; typing one ASCII letter
> while armed sends the corresponding control byte (`A=1` … `Z=26`) and disarms.
>
> **Defaults — `defaultInputBarKeys`:**
> Esc(0x1B), Tab(0x09), ⌫(0x7F), Ctrl(modifier), ←(1B 5B 44), ↓(1B 5B 42),
> ↑(1B 5B 41), →(1B 5B 43), ⌃A(0x01), ⌃C(0x03), ⌃D(0x04), ⌃E(0x05), ⌃L(0x0C),
> ⌃R(0x12), ⌃U(0x15), ⌃W(0x17), ⌃Z(0x1A).
>
> **ArcSwitcherOverlay (RIGHT edge):**
> - 24 pt wide edge strip, **middle 50%** of screen height (top/bottom 25% reserved
>   as safe zones for grip / status bar / home indicator). Use a `GeometryReader`
>   with `.frame(height: geo.size.height * 0.5)`.
> - Anchor: right edge of the screen. Arc extends leftward by negating the
>   x-component: `dx = -radius * cos(angleRad)`, `dy = radius * sin(angleRad)`.
> - Tunables (in `ArcSwitcherModel`): `visibleHalfWindow = 3` (so 7 items at once),
>   `angleStepDegrees = 25`, `dragYPerItem = 30`, `radius = 120`, `maxScale = 1.5`,
>   `minScale = 0.5`, `edgeOpacity = 0.4`.
> - Focused item: accent-color dot, full name, black-bg pill at 0.85 opacity.
> - Other items: gray dot, name truncated to 10 chars, black-bg pill at 0.5 opacity.
> - Haptic per integer focus change while dragging.
> - On release: if focused index ≠ original session, call `appState.switchTo(targetId)`.
> - Dim backdrop: `Color.black.opacity(0.3)` over full screen while active.
>
> **ScrollbackWheelOverlay (LEFT edge):**
> - 24 pt wide edge strip, **middle 50%** of screen height (same safe-zone rule).
> - Tunables: `deadZone = 15`, `maxDistance = 200`, `minLinesPerSecond = 3`,
>   `maxLinesPerSecond = 50`, `minInterval = 0.020`, `rulerInset = 36`.
> - While dragging, render a vertical ruler 36 pt inside the left edge, centered on
>   the touch-down point:
>   - capsule track 3 pt wide, height = `maxDistance * 2`;
>   - dead-zone band: rounded rectangle 14 pt wide, height = `deadZone * 2`;
>   - 6 reference ticks at offsets `±maxDistance`, `±100`, `±deadZone`, width 12, height 1;
>   - thumb capsule (22 × 6 pt) that follows the finger (clamped to `±maxDistance`),
>     scales up with speed (Y up to 2.0, X up to 1.4), color buckets:
>     gray inside dead zone → accent → orange (>12 lps) → red (>30 lps),
>     `.easeOut(0.2)` cross-fade between buckets;
>   - speed badge to the thumb's right: direction arrow (↑/↓/·), "Nlps" monospace,
>     black pill, `.contentTransition(.numericText())`,
>     `.easeOut(0.18)` keyed on `Int(lps.rounded())`.
> - Dim backdrop: `Color.black.opacity(0.18)` over full screen while active.
> - Spring entrance/exit on the ruler: `.spring(response: 0.32, dampingFraction: 0.78)`,
>   transition `.scale(scale: 0.82, anchor: .leading).combined(with: .opacity)`.
> - Scroll loop:
>   1. on gesture start, `await appState.refreshInScrollback()`;
>   2. if not in copy-mode, send `sendEnterScrollback()`, set `inScrollback = true`,
>      haptic, wait one tick, continue;
>   3. read `fingerDy`, compute `lps` (zero inside dead zone, else linear ramp
>      `min..max`);
>   4. send `Ctrl-Y` or `Ctrl-E` depending on sign;
>   5. throttle haptic to ~20 Hz max (fire only when `interval ≥ 0.05 s`);
>   6. sleep `max(minInterval, 1.0/lps)`;
>   7. cancel on gesture end.
>
> **SettingsView:** Form with sections — Server (host, port, user, SecureField
> password → Keychain), Behaviour (`historyTail` Stepper 500..10000 step 500;
> `speechLocale` Picker; `autoEnter`, `autoScrollToBottom` Toggles), Background
> (`maxWarmSessions` Stepper 1..10), Input Bar Keys (editable list, drag-to-reorder,
> swipe-to-delete, `+` opens `AddCustomKeySheet`, "Reset to Defaults"), Test
> Connection (probes via a fresh `SSHTmuxClient`, runs one `listSessions`, reports
> result inline).
>
> **AddCustomKeySheet:** segmented picker with two modes —
> - **Preset:** categories `Basics / Arrows / Nav / Ctrl-letter / Function`, each
>   listing pre-defined `CustomKey`s.
> - **Raw bytes:** TextField for label + TextField for hex (space- or
>   comma-separated, accepts `0x` prefix); validate before enabling save.
>
> **ConnectionStatusBar:** shown only when not `.connected`. Orange for
> `.connecting` (spinner + "Connecting…"), gray for `.disconnected` (cloud-slash
> icon), red for `.error(msg)` with the error text and a Settings button.
>
> **TransferProgressOverlay:** one row per active `TransferTask`, with direction
> arrow, middle-truncated filename, status / percent text, 80-pt progress bar, X
> button. Success rows auto-fade after 1.5 s; failed rows stay until dismissed.
> Slide in from top: `.transition(.move(edge: .top).combined(with: .opacity))`.
>
> **ServerFileBrowser:** modal sheet starting at `appState.paneCurrentPath` for
> the active session (fall back to "/"). Sorted dirs-first then files alphabetical
> (case-insensitive). Tap dir → navigate; tap file → enqueue download to a temp
> URL via `transfers.enqueueDownload(...)`; on success fire `onDownloaded(URL)`
> which the caller routes into a `ShareLink` sheet.
>
> **Persistence specifics:**
> - `ConnectionConfig` JSON-encoded to UserDefaults under `"connection.config"`.
>   Custom `init(from decoder:)` that defaults every missing field — adding new
>   fields later must NOT wipe a user's saved config.
> - Keychain account: `"\(username)@\(host):\(port)"`.
> - Session JSON cache: `Documents/TmuxMobileCache/sessions.json`, written by
>   `StateCache` after each successful poll that changed the list. Load it at app
>   start so the list shows something before the first online poll completes.
> - One-time migrations to `inputBarKeys` (gated by `UserDefaults` bool flags) so
>   you can inject new keys for existing users without overriding their intentional
>   deletions. Example flag: `"migration.inputBarKeys.backspace.v1"`.
>
> ### Tests (XCTest, no mocking)
>
> - **`ModelTests`:** decode minimal `TmuxSession` JSON; round-trip arrays;
>   `shellSingleQuote` over simple / spaces / single-quote / multi-quote /
>   special-chars; `ConnectionConfig.isUsable` over missing host / missing user /
>   out-of-range port; decoder ignores unknown fields (use a JSON with a legacy
>   `"inputBarMode"` key).
> - **`ArcSwitcherModelTests`:** `baseIndex` resolves from currentId (0 fallback
>   when not found); `focusedFloatIndex` is zero at zero drag, advances with
>   positive dy, retreats with negative dy, clamps at both ends, is continuous;
>   `focusedIndex` rounds and clamps; `visibleItems` returns the focus + ±halfWindow,
>   truncates at list edges, slot offsets are float-correct under fractional drag;
>   `angle`/`scale`/`opacity` helpers.
> - **`SSHTmuxClientTests`:** `parseSessions` over happy path, ignores blank +
>   malformed lines, handles dashes in names, handles CRLF line endings (the SSH
>   stream often uses them); `pathPrefix` contains `/opt/homebrew/bin` and
>   `/usr/local/bin`.
>
> ### Polish requirements (don't ship without these)
>
> - **Always-warm-session UX.** Re-entering a session from the list is instant
>   (the warm pool keeps the SwiftTerm view alive — don't tear down on collapse).
> - **No keyboard jitter.** Drawer body uses `.ignoresSafeArea(.keyboard, edges: .bottom)`
>   and a `KeyboardObserver` (observes `keyboardWillShow/Change/Hide` notifications)
>   to drive a `.padding(.bottom, keyboard.height)` with `.easeOut(0.22)`. Don't
>   let SwiftUI's default keyboard avoidance fight you.
> - **Stale-state recovery for copy-mode.** Cache `inScrollback` so successive
>   scroll gestures don't re-enter copy-mode every time, but at the START of each
>   gesture call `appState.refreshInScrollback()` which queries
>   `#{pane_in_mode}` to catch out-of-band exits (user typed `q`, sent ESC, etc.).
> - **Per-session cwd cache, 30 s TTL.** Used by the file picker and by the
>   server browser's initial path.
> - **Edge-gesture safe zones.** Always restrict gesture strips to the middle
>   50% of screen height (top/bottom 25% reserved for grip / status bar / home
>   indicator).
> - **First mic long-press requests Speech + Microphone permissions.** If either
>   is denied, show an inline error in the InputBar instead of silently failing.
> - **Trailing icon morph.** The 📎 ↔ ✈️ swap must animate via
>   `.contentTransition(.symbolEffect(.replace))` + `.easeInOut(0.15)`. The
>   InputTextView height must animate on the SAME 0.15 s curve so wrap-induced
>   reflow stays in lockstep with the icon morph.
> - **Numeric badge crossfades for the ruler.** Use
>   `.contentTransition(.numericText())` + `.easeOut(0.18)` keyed on the rounded
>   integer rate so single-digit jitter doesn't fire animations.
> - **Background tears down warm PTYs.** Hold no SSH channels while the app is
>   suspended.
>
> ### Acceptance criteria
>
> Build is complete when ALL of the following pass:
>
> 1. `xcodegen generate && xcodebuild build -scheme TmuxMobile -destination 'platform=iOS Simulator,name=iPhone 17'` succeeds.
> 2. `xcodebuild test -scheme TmuxMobile -destination 'platform=iOS Simulator,name=iPhone 17'` passes all test files described above.
> 3. If the SwiftPM mirror is maintained, `swift build --triple
>    arm64-apple-ios17.0-simulator` (using Xcode's bundled Swift toolchain)
>    succeeds; otherwise document the mirror as stale and rely on the Xcode
>    project checks above.
> 4. Installed on a real device:
>    - Settings → enter host / port / user / password → Test Connection → success.
>    - List populates with tmux sessions in <1 s.
>    - Tap a session → drawer animates open, terminal attaches, you can type and see
>      the shell respond.
>    - Right-edge swipe → arc switcher appears, drag vertically through sessions,
>      release to switch (instant if warm).
>    - Left-edge swipe + hold → ruler appears, scrollback scrolls at variable
>      speed based on finger distance.
>    - Long-press mic → "Listening…" strip appears, release inserts transcript at
>      caret.
>    - Tap 📎 → file picker → enqueue upload → progress overlay appears at top,
>      auto-fades on success.
>    - Long-press 📎 → menu → Browse server → SFTP browser → tap a file →
>      progress overlay → on success, ShareLink sheet appears.
>    - Kill the SSH server, wait — banner turns red, reconnect attempts back off.
>      Restore the server — banner clears, list refreshes.
>
> ### Stretch goals (do these if you want better-than-original)
>
> 1. **Host-key TOFU.** Replace `acceptAnything()` with a Keychain-pinned
>    fingerprint store and a one-time prompt on first connect.
> 2. **SSH key auth.** Add a private-key picker in Settings; route through
>    `Citadel.SSHClient`'s key-auth path. Keep password as a fallback.
> 3. **CI workflow.** `.github/workflows/build.yml` running `xcodebuild build/test`
>    on pull requests; add the SwiftPM mirror only after it is synchronized.
> 4. **Window/pane navigation.** Extend `TmuxSession` with `windowsList` and
>    surface a windows row inside the drawer (or a third overlay). Useful when
>    a session has many windows.
> 5. **iPad multi-column.** Use `NavigationSplitView` on regular size class so
>    the list and terminal can be visible simultaneously on iPad.
> 6. **Search / fuzzy-jump in the list.** A small search field above the session
>    list with prefix/fuzzy matching against `name`.
> 7. **Selectable text in the terminal.** SwiftTerm supports selection; expose it
>    behind a long-press inside the drawer.
> 8. **Theming.** Pull `nativeForegroundColor` / `nativeBackgroundColor` /
>    cursor color into `ConnectionConfig` so users can pick palettes.
> 9. **Inline error toasts.** Replace the 3.5 s auto-fade banner with a system
>    that stacks (so two errors in flight don't overwrite each other).
> 10. **Telemetry-free crash reporting.** Local-only `os_log` of last error +
>     a Settings → Diagnostics screen showing recent logs.
>
> Build the project. After each phase compiles, run a quick build to confirm,
> then move to the next. Write the tests in §"Tests" alongside the code they
> cover. Finish with `README.md` (build & usage) and `ENGINEERING.md`
> (navigation + feature→file map).

---

## How to use this prompt

1. Make sure the agent is in an empty directory with a working Swift toolchain
   and `xcodegen` installed (`brew install xcodegen`).
2. Paste the block above (the part inside the blockquote `>` lines, unindented)
   into the agent's first message.
3. Optionally append: "Build it phase by phase; after each phase, run `xcodegen
   generate && xcodebuild build -scheme TmuxMobile -destination 'platform=iOS
   Simulator,name=iPhone 17'` and fix any errors before moving on."
4. Tell the agent which dependency versions are required (Citadel 0.9.2,
   SwiftTerm 1.13.0) — drift here will silently break the SSH/PTY path.
5. When done, sanity-check against the **Acceptance criteria** list above.

## Tips for getting a better-than-original result

- Hand the agent both this file AND the original `ENGINEERING.md` as context.
  The first is the spec; the second is the implementation map that tells the
  agent "this is what 'done' looks like."
- Ask it to start each phase with one paragraph stating what it's about to build
  and why — that's a cheap way to catch architectural drift early.
- After the agent ships, run the **Stretch goals** as separate follow-up
  prompts. Don't bundle them with the initial build — they're easier to review
  and revert in isolation.

## Tips for getting a faithful port (different platform / language)

- The wire protocol is the stable contract. The exact byte sequences in the
  **Critical behaviour specs** section (CR vs LF, Shift-PageUp, Ctrl-Y / Ctrl-E)
  must survive any platform port.
- The state-machine shape (single AppState owning a warm-pool of per-session
  PTYs) is the load-bearing architectural decision. Don't replace it with a
  one-SSH-channel design — Citadel exec channels are single-shot and
  multiplexing `tmux attach` over a polling channel doesn't work.
- The UX tunables (button sizes, animation curves, edge-strip safe zones,
  ArcSwitcher tunables, ScrollbackWheel tunables) were tuned by hand. If you're
  porting, copy the numbers; if you're improving, change them deliberately, one
  at a time, and verify on-device.
