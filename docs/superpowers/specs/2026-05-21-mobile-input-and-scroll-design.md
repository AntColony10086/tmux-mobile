# Mobile Input & Scroll — Smooth-First Redesign

**Date:** 2026-05-21
**Branch:** `feature/ssh-direct-terminal` (continuation)
**Status:** Design — pending user review before implementation plan

---

## Problem

Three intertwined mobile-UX pains, surfaced after recent dogfooding:

1. **Keyboard obscures terminal context.** When the soft keyboard opens, the
   visible terminal grid shrinks; the user can see the cursor row but loses
   context above it.
2. **Scrollback is not smooth.** The current left-edge "ruler" gesture
   (`ScrollbackWheelOverlay`) is location-restricted (must start in the left
   24pt × middle 50% strip) and sends tmux copy-mode line-by-line commands
   over SSH — every line costs a network round-trip. It also has no
   inertia and doesn't apply to direct-SSH sessions at all (those have
   *no* scrolling today).
3. **Direct typing lost.** All keystrokes route through `InputBar`'s
   buffered text field, which is great for composing LLM prompts but kills
   shell features users actually want: zsh autosuggestions, fish-style
   inline hints, tab completion as you type, history-search-as-you-type.

These all share a single root cause: the v1 design **deliberately disabled
SwiftTerm's native iOS capabilities** (`NoFocusTerminalView` subclass +
`isScrollEnabled = false` + cleared `inputAccessoryView`) and re-built
those behaviors on top in a way that's optimized for LLM chat but degrades
shell ergonomics and scroll smoothness.

## Goal

Restore SwiftTerm's native iOS path so input and scroll go through the
fastest, smoothest, most iOS-canonical code path available — **without
losing** the buffered-InputBar LLM-chat workflow that's the app's primary
use case.

Concretely:

- Direct-SSH sessions become **truly direct-typing** by default (shell
  hints come back).
- tmux sessions keep the **buffered InputBar** by default (LLM prompts stay
  good).
- Either mode toggleable per-session via **long-press of the keyboard
  button** (the existing UI affordance the user already reaches for).
- Scrollback works **everywhere** via **two-finger pan** (Blink Shell
  pattern, the industry baseline).
- The whole experience is **abundantly haptic** during scroll.

## Research Summary

| Source | Pattern | Source links |
|---|---|---|
| Blink Shell (iOS) | Direct typing, persistent SmartKeys, **two-finger swipe = scrollback**, one-finger for selection. | [docs.blink.sh](https://docs.blink.sh/), [blinksh/blink](https://github.com/blinksh/blink) |
| Termius (iOS) | Two-finger swipe = PageUp (page-based), long-tap = gesture mode for arrow emulation. | [Termius blog](https://termius.com/blog/new-touch-terminal-on-ios), [@termiushq tweet](https://x.com/termiushq/status/1077483239831416833) |
| SwiftTerm | `UIScrollView` subclass + `UIKeyInput` + built-in `TerminalAccessory` + `scrollRectToVisible` on cursor when first responder. | [iOSTerminalView.swift](https://github.com/migueldeicaza/SwiftTerm/blob/main/Sources/SwiftTerm/iOS/iOSTerminalView.swift), [iOSAccessoryView.swift](https://github.com/migueldeicaza/SwiftTerm/blob/main/Sources/SwiftTerm/iOS/iOSAccessoryView.swift) |

Conclusion: **two-finger pan over native UIScrollView contentOffset** is
the consensus smooth-scroll gesture; **direct typing with persistent or
input-accessory key bar** is the consensus input pattern. Both are already
implemented in SwiftTerm and need only to be re-enabled.

## Design Overview

### 1. Unified direct-typing input model

The prior draft had two input modes (`direct` and `buffered`) with a
long-press toggle to switch between them. Dogfooding showed this was
over-engineered: the user actually wants **direct typing always** for
shell ergonomics (autosuggest, history search, tab completion), with
a separate, gesture-summoned **edit overlay** for IME composition and
multi-line prompt drafting (§ 9). Single model, no per-session state.

#### What this means concretely

- **`SwiftTerm.TerminalView` always accepts first-responder** when an
  active session is open. Tapping the terminal pops the soft keyboard
  and routes keystrokes via `UIKeyInput` straight to the PTY.
- **`NoFocusTerminalView` subclass is deleted.**
- **`InputBar` is drastically simplified** — see § 4. It loses the
  text field, the mic button, the expand button, and the trailing
  send/paperclip. What remains: a **keyboard toggle** on the left and
  the **special-keys horizontal scroll** filling the rest.
- **Multi-line / IME composition** lives in an edit overlay summoned
  by the left-edge gesture (§ 9). Two paths in: with voice (hold +
  speak + release downward) or without voice (swipe + immediate
  downward flick — opens an empty editable text field).
- **No `InputMode` enum, no `inputModes` dict, no `inputMode(for:)`,
  no `toggleInputMode(for:)`.** All deleted from `AppState`.
- **Long-press on the keyboard toggle button no longer does anything
  special** — it's a plain tap target (show/hide keyboard).

#### Trade-off vs the rejected dual-mode design

The dual-mode plan optimized for the LLM-chat case (buffered text in
InputBar that you edit before sending). Now that case is satisfied by
the edit overlay instead — same outcome, gated by one gesture. The
benefit is uniformity: every input path eventually reaches the PTY
the same way, shell hints work everywhere, and the bottom bar reclaims
~46pt for the terminal regardless of session type.

### 2. Scrollback: right-edge-summoned scroll wheel (one-handed)

The two-finger-pan approach was rejected during brainstorming because
it forces two-handed (or awkward thumb+index) operation on iPhone. The
old `ScrollbackWheelOverlay`'s hold-and-drag was also rejected — start
zone too narrow, no inertia, no way to release the finger mid-scroll.

**New approach: summon a one-handed scroll wheel from the right edge,
hands-off allowed between drags.** Mirrors the left-edge session
switcher (§ 8) — both summon → interact → dismiss are decoupled.

The old `ScrollbackWheelOverlay` is **deleted**; the new component is
`ScrollWheelOverlay`. SwiftTerm's underlying `UIScrollView` mechanics
are still re-enabled (`isScrollEnabled = true`,
`panGestureRecognizer.isEnabled = true`) — but the wheel **drives**
`contentOffset` programmatically rather than the user touching SwiftTerm
directly with two fingers.

#### Phase model

| Phase | Trigger | Behaviour |
|---|---|---|
| **Summon** | Right-edge one-finger leftward swipe > 40pt horizontal | A vertical wheel strip animates in from the right edge (0.22s spring), backdrop dims subtly (0.2 opacity) — terminal content stays fully visible behind it (wheel is 56pt wide, on the right edge only) |
| **Browse** | One-finger vertical drag anywhere on the wheel strip | `contentOffset.y` of the underlying SwiftTerm view updates in lockstep with the finger; **20pt finger movement = 1 terminal row** by default (calibrated to feel like Apple Watch's Digital Crown) |
| **Flick** | Quick vertical drag + release with high velocity | UIScrollView-style inertia: decelerates over 0.6–1.4s depending on release velocity. User can stop the inertia by tapping the wheel |
| **Tap-to-jump** | Tap any point along the wheel strip | Smoothly scrolls to that proportional position in the scrollback (0.32s spring). Tap top = oldest, tap bottom = live tail |
| **Dismiss** | Right-edge rightward swipe **or** tap on terminal area (outside the wheel) **or** 4s idle | Wheel slides back off the right edge (0.18s); `contentOffset` is committed to whatever line the user landed on |

#### Wheel visual

```
                                          ┌──┐
                                          │══│ ← knurled tick marks
                                          │══│   (5 px tall, 2 px gap,
   ┌──────────────────────────────┐       │██│   subtle gray)
   │ $ tail -f /var/log/nginx.log │       │██│
   │ 2026-05-21 09:12 OK          │       │██│ ← position thumb
   │ 2026-05-21 09:13 OK          │       │██│   (16 px, accent color)
   │ Starting next batch…         │       │══│
   │ ▍                            │       │══│
   │                              │       │══│
   └──────────────────────────────┘       └──┘
                                           ↑
                                  56pt wide right-edge strip,
                                  70% of screen height vertically,
                                  ultraThinMaterial background.
```

- Tick density gives the visual cue of "a wheel I'm turning" — each
  tick crossed corresponds to one row scrolled.
- The position thumb shows where in the **total scrollback** you
  currently are (top of strip = oldest history, bottom = live tail).
- A tiny "↑ 10,234 lines" / "↓ live" label above/below the strip
  hints scroll headroom in each direction.
- Wheel is on the right edge **only** — never covers more than the
  rightmost 56pt of the screen, so the terminal content the user is
  actually trying to read stays visible. This is the explicit user
  requirement "我滑动的同时，我一定要能看清我屏幕的内容是什么".

#### Smoothness contract (anti-flying-pages)

User's explicit constraint: "不要稍微滑动一点就滑动了好多页". Tuning:

| Gesture | Behaviour |
|---|---|
| Slow drag (≤ 80 pt/sec finger velocity) | 1 line per 20pt finger movement. Selection-haptic per crossed line. |
| Medium drag (80–200 pt/sec) | 1 line per 12pt finger movement. Selection-haptic per crossed line. |
| Fast drag (> 200 pt/sec) | 1 line per 6pt finger movement. Selection-haptic throttled to ≤ 25 Hz so it doesn't merge into a buzz. |
| Released with velocity | Apple-Watch-style inertia: log-decelerating, max ≈ 40 lines/sec, decays to zero over 0.6–1.4s. Tapping the wheel during inertia hard-stops. |

The line-per-pt ratio is finger-velocity adaptive (not displacement-
adaptive like the old ScrollbackWheelOverlay's "drag farther = faster"
mental model, which surprised users by accelerating *after* they'd
stopped moving). With velocity-adaptive: slow drag → controlled,
finger speed equals scroll speed; fast drag → fast scroll, but
predictable.

#### tmux older-history pill

Unchanged from the prior draft: SwiftTerm's internal scrollback buffer
is **10,000 lines**. When the wheel scrolls to `contentOffset.y == 0`
in a tmux session, a "↑ Load older history" pill appears at the top
of the terminal. Tapping it calls
`tmux capture-pane -p -S -<N> -E -<M>` for the next 1000 lines; the
returned bytes are fed into SwiftTerm's existing `onBytes` stream so
SwiftTerm prepends them to its buffer. The wheel position thumb
recalibrates to reflect the new total length.

For direct SSH sessions: the pill never appears (no older history
exists beyond what SwiftTerm has already buffered).

### 3. Keyboard-open layout

Two changes give the terminal more vertical room when the soft keyboard
is up:

1. **Auto-collapse the capsule title bar** (`CapsuleTitleBar`) when
   `keyboard.height > 0`. The capsule animates from its current 8pt-top
   position to off-screen with a 0.22s ease, freeing ~32pt of vertical
   space. The title is still reachable via a small chevron at the top
   that shows on tap.
2. **`scrollRectToVisible` on cursor** comes back free once SwiftTerm is
   a real scroll view again — when the keyboard opens and the grid
   shrinks, SwiftTerm scrolls so the cursor row stays visible. In
   `.buffered` mode, the InputBar's existing keyboard-height padding
   already does the right thing; we just need to not fight it.

### 4. Bottom bar = keyboard toggle + special keys (single row)

With the unified direct-typing model (§ 1), the active-session bottom
bar reduces to two elements:

```
┌──────────────────────────────────────────────────────────────┐
│ [⌨]   Esc Tab Enter ⌫ Ctrl ← ↓ ↑ → ⌃A ⌃C ⌃D ⌃Z ... (scroll) │
└──────────────────────────────────────────────────────────────┘
   40pt keyboard toggle | horizontal scroll of CustomKey buttons
```

#### Keyboard toggle (40pt, leftmost)

The user explicitly wants this preserved — "我有时候可能不喜欢展开这个
键盘".

- **Keyboard up at tap** → resign first-responder from SwiftTerm so the
  soft keyboard dismisses, but the underlying view keeps the
  conceptual focus (cursor renders, special-keys-row bytes still go
  to PTY, hardware keyboard still types if attached). Icon flips to
  `keyboard`.
- **Keyboard down at tap** → make SwiftTerm first responder again, soft
  keyboard pops up. Icon flips to `keyboard.chevron.compact.down`.
- Same 32–40pt circular button styling as the current
  `keyboardToggleButton`. `.tap` haptic on press.

The system rule for soft keyboard is "first responder + `UIKeyInput`
conformance ⇒ keyboard shows." So toggle is: when on, terminal is
first responder; when off, no view holds first-responder (we
explicitly `resignFirstResponder` the terminal view).

#### Special keys scroll (rest of the bar)

The existing `specialKeysRow` from `InputBar` — a horizontal scroll
of `CustomKey` buttons. Each key sends its `bytes` directly to the
active PTY when tapped (current behaviour, unchanged). The default
key set gets one addition: **`Enter`** (sends `[0x0D]`) — important
because in direct-typing mode the user often hides the keyboard to
watch output but still wants to confirm a prompt.

Updated default `inputBarKeys`:

```swift
static let defaultInputBarKeys: [CustomKey] = [
    CustomKey(label: "Esc",   bytes: [0x1B]),
    CustomKey(label: "Tab",   bytes: [0x09]),
    CustomKey(label: "Enter", bytes: [0x0D]),   // ← NEW
    CustomKey(label: "⌫",     bytes: [0x7F]),
    CustomKey(label: "Ctrl",  bytes: [], isCtrlModifier: true),
    // arrows + ⌃A/C/D/E/L/R/U/W/Z … (unchanged)
]
```

#### Removed from InputBar

The following are **deleted** from `InputBar.swift` along with their
state and callbacks:

- Text field (`InputTextView` integration)
- Expand button (`expandToggleButton`)
- Backspace overlay (was an overlay on the text field)
- Mic button (`MicButton`) — voice now lives in § 9 via left-edge swipe
- Trailing action button (`TrailingActionButton`) — send button is
  obsolete (no buffer to send); paperclip moves to capsule chrome
  (see § 4b)
- Voice strip (recording indicator) — voice has its own full overlay
  in § 9
- `isExpanded` / `keyboardVisible` / `lastTranscriptCount` /
  `showFileImporter` / `showTransferMenu` / `showServerBrowser` /
  `downloadedFileURL` / `initialBrowserPath` state — all gone
- The `disabled(...)` modifier that grayed the whole bar when
  `targetTerminal == nil` — kept (still useful)

What remains in `InputBar.swift`: ~60 lines holding the
keyboard-toggle button + specialKeysRow + the disabled guard. A
significant cleanup.

### 4b. Capsule chrome — paperclip "Dynamic Island" circle

The paperclip / file-upload entry point can no longer live in the
InputBar (no trailing button slot). Per user: "你可以放到标题栏 ... 类
似于灵动岛添加一个圆圈". Add a **separate floating circle to the left
of `CapsuleTitleBar`**, mimicking the Dynamic Island visual idiom:

```
   ┌─────┐         ┌────────────────────────────────┐
   │ 📎  │   [⇆]   │ Display Name              ⟩ ⌥ │
   └─────┘         └────────────────────────────────┘
   36pt           the existing capsule (§ 7 + § 8)
   floating
   circle
```

- 36pt diameter circle, `.ultraThinMaterial` background + 0.5pt
  white-stroke outline + soft shadow (matches the capsule's chrome)
- 6pt gap between this circle and the main capsule
- Visible only when a session is active (i.e. same condition as the
  capsule itself)
- Glyph: `paperclip` (SF Symbol), 16pt semibold, secondary tint

Actions:

| Gesture | Behaviour |
|---|---|
| **Tap** | Opens the system `fileImporter` for uploading to the active session's `pane_current_path`. Same flow that was previously triggered by the empty-text-field paperclip in `InputBar`. |
| **Long-press** | Confirmation dialog with two options: **Upload from device** (default tap action) and **Cancel**. Browsing server files lives in the file-browser feature, not here — keeps responsibilities clean. |

#### Relationship to the file-browser feature

These are complementary, not overlapping:

| Concern | Entry point |
|---|---|
| Upload device → server | 📎 floating circle (this section) |
| Browse remote files in-place at cwd | Long-press on the **capsule name** → "Browse current path" (file-browser spec) |
| Persistent server browse (multiple paths) | Drawer entries of type `BrowserSession` (file-browser spec) |
| In-app preview of remote files | `QLPreviewController` inside any browser surface (file-browser spec) |

The 📎 circle is pure upload — no "Browse server" option in its menu
(removed from the legacy paperclip behaviour). That keeps it
discoverable and single-purpose. Users who want to browse server
files use the dedicated affordances above.

### 5. Custom snippets and macro keys

`CustomKey` already has a `bytes: [UInt8]` field that can hold *any* byte
sequence — including Ctrl-prefix combos and arbitrary UTF-8 strings. The
data layer needs zero changes. We add a settings editor that exposes
three friendly templates:

- **Snippet:** user enters a string (e.g. `git status` or `cd ~/proj\n`),
  we encode to UTF-8 bytes. Optional `\n` toggle to auto-send.
- **Tmux prefix combo:** user picks a letter; we generate `[0x02, letter]`
  (Ctrl-B + letter, the tmux prefix sequence). Labeled with a "tmux"
  badge so the user can quickly see what it does.
- **Ctrl combo:** user picks a letter; we generate `[letter - 0x40]` for
  uppercase or `[letter - 0x60]` for lowercase.
- **Raw bytes:** hex input for power users (e.g. function keys, esc
  sequences).

Each saved key gets a label and joins the existing horizontal scroll row.
Reorder via drag in settings. The defaults set (`defaultInputBarKeys`)
stays as-is.

### 6. Haptics ("the more the better")

Scroll wheel (§ 2) fires a layered haptic stack:

| Event | Generator | Throttle |
|---|---|---|
| Wheel summons (right-edge swipe completes) | `.medium` impact | once |
| Each terminal-row crossed during drag | `UISelectionFeedbackGenerator.selectionChanged()` | ≤ 25 Hz |
| Crossing slow→medium velocity (>80 pt/s) | `.light` impact | once per crossing |
| Crossing medium→fast velocity (>200 pt/s) | `.light` impact | once per crossing |
| Hit top of local buffer | `.heavy` impact | once |
| Hit bottom (returned to live tail) | `.medium` impact | once |
| "Load older history" pill appears | `.soft` impact | once |
| Older history finishes loading | `UINotificationFeedbackGenerator.success` | once |
| Inertia decay (post-release flick) | continued per-row ticks | natural decay |
| Wheel dismisses | `.soft` impact | once |

Grid → session zoom (§ 8) also fires:

| Event | Generator |
|---|---|
| Tap card to enter | `.light` impact |
| Pinch-in commits to grid (passed threshold) | `.medium` impact |
| Pinch-in cancels (released above threshold) | `.commit` (existing helper) |

Voice push-to-talk (§ 9) fires:

| Event | Generator |
|---|---|
| Speech engages (after 40pt rightward swipe) | `.medium` impact |
| New transcript character recognized | `.soft` (existing transcript-growth tick, reused) |
| Crossing into ↑ send zone | `.light` impact + `selectionChanged()` |
| Crossing into ↓ edit zone | `.light` impact + `selectionChanged()` |
| Crossing into ← cancel zone | `.soft` impact |
| Returning to middle zone from any side | `.soft` impact |
| Dwell in send/edit zone past 150ms | `.soft` impact (commitment cue) |
| Release in ↑ zone (commits send) | `.commit` impact |
| Release in ↓ zone or middle (commits review) | `.light` impact at morph |
| Send tapped from review state | `.commit` impact |
| Cancel from review state, or release in ← zone | `.soft` impact |

Generator instances are cached on the host view (creating per-event is
the common haptic-feels-laggy bug). All generators are `prepare()`d
when the wheel starts to summon or a pinch begins.

Keyboard toggle (§ 4) is now a plain tap target — `.tap` haptic on
press, no charging / mode-toggle haptics (§ 1's dual-mode design was
removed).

**Optional Phase 2:** Core Haptics continuous texture during fast scroll
(low-amplitude `CHHapticEngine` continuous event whose intensity scales
with finger velocity). Premium feel, larger lift, deferred from v1.

### 7. Last-used session quick-swap

A common pattern: ping-pong between two sessions (e.g. read logs on
`server-a`, run command on `server-b`, repeat). Cmd-Tab on desktop.
Today this requires opening the (now-deleted) ArcSwitcher each time
or going through the home grid (§ 8) — both work but neither is
sub-second.

Add a **left-side button on `CapsuleTitleBar`**, mirroring the existing
right-side popup-toggle. Glyph: `arrow.left.arrow.right` ("⇆") — chosen
over `arrow.uturn.backward` ("↩") because it conveys *toggle between
two*, not a one-way back.

```
Before:        [Display Name─────────] [⌥ popup-toggle (tmux only)]
After:   [⇆]   [Display Name─────────] [⌥ popup-toggle (tmux only)]
```

State and logic — additive to `AppState`:

```swift
var previousActiveKey: WarmKey? = nil

func enter(_ key: WarmKey) {
    guard warmTerminals[key] != nil else { return }
    ...
    if let current = activeKey, current != key {
        previousActiveKey = current
    }
    activeKey = key
}

func swapToPrevious() {
    guard let prev = previousActiveKey,
          warmTerminals[prev] != nil else { return }
    enter(prev)   // re-enters: previousActiveKey now points back, enabling ping-pong
}
```

Cleanup invariants (must hold to avoid pointing at a dead session):

- `deactivate(key)` — if `previousActiveKey == key`, set to `nil`.
- `killSession(id)` and `removeDirectShell(id)` — same.
- `collapseToList()` — leaves `previousActiveKey` intact (user might
  drop to list and want to come back).

Visibility: the `⇆` button is hidden when `previousActiveKey == nil`
or when its target is no longer warm. Haptic: `.commit` on tap, same
as the right-side toggle.

This piggybacks on `AppState`'s existing observability — no new model
plumbing needed.

### 8. Home grid + zoom-to-session + pinch-to-overview

The current home view is a vertical list of session rows, each with
an "activation dot" toggle plus a body tap to enter. Entering animates
the row off-screen while the active session expands inline (the
"drawer" metaphor). Two problems:

1. **Information-poor home.** You can't see what's *happening* in any
   session from the list — just names. Was Claude Code's task done?
   Did the log tail catch the error? No way to tell without entering
   each one.
2. **Two-step activation.** The "activate first, then enter" model is
   a leaky implementation detail — the warm-pool concept shouldn't be
   a UI mode users have to manage. Power users can manually
   deactivate, but everyone else just wants to tap and use.

Fix: **home becomes a live grid of session cards**, each showing a
real-time thumbnail of the terminal. The activation toggle is
removed — tap a card = activate-if-needed + enter, in one motion. The
left-edge arc switcher (the previous draft of § 8) is **deleted**: the
grid does its job better, with permanent visibility.

This also lets us delete `ArcSwitcherOverlay.swift` and
`ArcSwitcherModel.swift` and the existing `ArcSwitcherModelTests`. The
left edge becomes free for system gestures (iOS swipe-back, control
center on iPad, etc.) — fewer accidents.

#### Grid layout

```
┌────────────────────────────────────────────────┐
│              tmux-mobile          ⚙  (settings)│  ← list header (collapsed to single row)
├────────────────────────────────────────────────┤
│  ┌──────────────┐  ┌──────────────┐             │
│  │ ● dev-server │  │ ● log-tail   │             │
│  │ ─────────────│  │ ─────────────│             │
│  │ $ claude     │  │ 2026-05-21   │             │
│  │  Working on… │  │ 09:14 OK     │             │
│  │              │  │ 09:15 OK     │             │
│  │ ▍ (cursor)   │  │ ▍            │             │
│  └──────────────┘  └──────────────┘             │
│                                                  │
│  ┌──────────────┐  ┌──────────────┐             │
│  │ ● my-mac     │  │ ╋  New       │             │
│  │ ─────────────│  │              │             │
│  │ $ ls         │  │   tmux       │             │
│  │ src/  tests/ │  │   shell      │             │
│  │ Package.swift│  │   browser    │             │
│  │ ▍            │  │              │             │
│  └──────────────┘  └──────────────┘             │
└──────────────────────────────────────────────────┘
```

Grid layout — **zero-gutter tiled wall**, column-count-driven, rows
auto-flow, vertical scroll if cards overflow. Matches the user's
phrasing "我只管说我一行有多少个，然后剩下的就是按次去排开就好了 ...
我可以进行上下滑动":

- **No gutter between cards.** Adjacent cards share a 0.5pt hairline
  divider (`Color.secondary.opacity(0.35)`). Cards form a flush tiled
  wall — a live "terminal wall" feel, like a tmux pane layout
- **User picks the COLUMN count only.** Rows are auto-flow — if the
  user has 17 sessions and picked 3 columns, that's a 3×6 grid where
  the last row has 17 - 15 = 2 cards + the "╋ New" tile. No
  requirement that "everything fits on one screen"; the grid is
  `LazyVGrid` inside a `ScrollView`, so users scroll vertically when
  it overflows
- **Card aspect ratio stays constant** regardless of how many rows —
  each card is `cardWidth × cardWidth × 1.5` (3:2 portrait or 1:1 in
  landscape, deriving cardWidth from `screenWidth / gridColumns`)
- Stored as `gridColumns: Int` in `ConnectionConfig`, valid range
  2–6, defaults per size class below
- **Pinch on grid changes density.** Pinch-in (fingers come together)
  → `gridColumns + 1` (denser/smaller); pinch-out → `gridColumns - 1`
  (sparser/larger). Clamped to [2, 6]. Soft impact on each step

Default `gridColumns` if user hasn't set:

| Class | Default | Card aspect (auto) | Thumbnail rows × cols at default | Thumbnail font |
|---|---|---|---|---|
| `.compact` portrait (iPhone) | 3 | 2:3 (taller, auto from width) | ~24 × 14 | 4pt Menlo |
| `.compact` landscape (iPhone landscape) | 5 | ~1:1 | ~16 × 16 | 4pt Menlo |
| `.regular` portrait (iPad portrait) | 4 | 2:3 | ~28 × 18 | 4pt Menlo |
| `.regular` landscape (iPad full-width) | 5 | 2:3 | ~28 × 20 | 4.5pt Menlo |

When `gridColumns` is overridden by the user (or via pinch), all four
size-class defaults are bypassed for that device — column count is
constant across orientations.

**Card content layout** (zero-gutter means no chrome can be on the
card outside its rectangle, so name/menu/status all live as overlay
chips on top of the thumbnail):

```
┌──────────────────────────────────────┐
│ [●dev-server]              🟢  [⋯]   │  ← floating chips at top corners
│                                       │     (10pt SF Mono name on ultraThinMaterial,
│  $ tail -f /var/log/nginx.log         │      6pt padding, capsule shape)
│  2026-05-21 09:12 OK                  │
│  2026-05-21 09:13 OK                  │
│  Starting next batch…                 │
│  [pattern of small text fills card]   │
└──────────────────────────────────────┘
```

- **Floating name chip** top-left: capsule with `.ultraThinMaterial`
  background, 10pt SF Mono name truncated to 14 chars, 6pt horizontal
  + 3pt vertical padding. Status dot prepended (color encoding per
  the earlier table). Casts a 4pt blur shadow for legibility against
  any thumbnail content
- **Floating ⋯ button** top-right: 22×22pt circle with the same
  material. Tap → context menu (rename / deactivate / delete)
- **Thumbnail** fills the entire card rectangle, including behind the
  chips — chips are translucent so the live content shows through
  faintly, reinforcing the "this is a window into a real session"
  feel

The Menlo glyphs at 4pt on 3x retina (≈ 12px tall) are below the
"comfortable reading" threshold, but the thumbnails are **pattern-
recognition surfaces**, not reading surfaces. Users see the shape of
prompts, the column of timestamps, the burst of red error text —
without reading individual chars.

**Drag-to-reorder visual on zero-gutter grid** — since cards are
flush, the standard "make space at drop position" animation needs a
zero-gutter-friendly variant: the hairline divider at the projected
drop position bolds to 2pt and tints accent color, and cards on
either side shift 4pt away from it. Drop → divider snaps back to
0.5pt; the dropped card slides into place. Visual cue is the
divider, not gutter expansion.

The "╋ New" tile is always the last card; tapping it opens the
existing three-way "新建" confirmation dialog (tmux / direct shell /
file browser per the file-browser spec).

#### Card content

Each card is its own micro-`TerminalView` mirror — the same approach
as the old § 8 plan, just used here in a permanent grid instead of a
transient overlay. Top 24pt is name + type badge (`[tmux]` /
`[shell]` / `[browser]`); rest is a `TerminalThumbnailView`.

**Rendering architecture — one view per warm session, scaled.** This
follows the iOS App Switcher / WindowScene pattern: each warm
terminal has exactly **one** `TerminalHostView` in the view
hierarchy, period. Its geometry (frame, scaleEffect, position)
animates between "card slot in grid" and "fullscreen" based on
`appState.activeKey`. **No duplicate rendering.** SwiftTerm draws
once per content update; the grid view is the same bitmap scaled
via `CALayer.transform` — a GPU operation, effectively free.

This satisfies the user's "缩小的时候，整个布局是跟我点开是一样的" —
the card *is* the active view, just at a smaller scale. The relative
positions of every glyph, cursor, prompt, and ANSI region match
exactly between card and full view because they are literally the
same layer tree.

| Card state | Source | Refresh |
|---|---|---|
| **Warm** tmux / direct shell | The session's actual `TerminalHostView`, scaled to fit the card slot via `.scaleEffect`. Single rendering — same view used at full scale when entered | `onBytes` callback on the live SwiftTerm engine (coalesced 60ms), drives the source-of-truth render that the card and fullscreen both observe |
| **Cold** tmux | `tmux capture-pane -p -t <session>` polled every **2.5s** into a lightweight `TerminalThumbnailView` (its own small renderer — fallback path used only when no live SwiftTerm exists for this key) | 2.5s timer, paused when app backgrounded or active session foregrounded |
| **Cold** direct shell | "Tap to start" placeholder — no remote state to mirror | n/a |
| Cold tmux, last known | The previously polled snapshot is persisted so re-launch shows something | overwritten on next poll |

The cold-tmux poll uses the same SSH channel that already lists
sessions; one `capture-pane` per cold session per 2.5s is well under
the SSH-channel capacity. For a typical 3 warm + 3 cold tmux setup,
that's ~1 SSH command per second total — invisible cost. Warm
sessions don't poll at all (their card observes the live engine).

The grid is **never a static snapshot**, per user's ask "我希望它是
动态更新的". Status dots update on every poll/onBytes tick, so users
can scan the grid and immediately see what changed.

**Activation on tap from cold state:** when the user taps a cold tmux
card, the SessionCard view stays in place while `tapCard` warms the
session in the background (LRU-evicting if needed). On the first
`onBytes` callback (≈ within 200ms over LAN), the
`TerminalThumbnailView` swaps for the real `TerminalHostView` at the
same scale. The matched-geometry zoom-in then animates the warm view
to fullscreen. The thumbnail-to-live swap is hidden inside the
zoom — the user sees one smooth scale-up.

A subtle **status indicator** on each card (top-left corner dot)
encodes activity heuristically:

| Color | Means |
|---|---|
| 🟢 Green | Idle (cursor at a shell prompt, no output for > 5s) |
| 🟡 Yellow | Working (output within last 5s) |
| 🔴 Red | Last visible line matches `^Error\|fatal\|panic\b` (case-insensitive) |
| ⚪ Gray | Cold / unknown |

Heuristic, not exhaustive — useful at a glance. v2 can add per-card
"agent prompt detection" for Claude Code etc.

#### Tap targets on each card

| Tap target | Action |
|---|---|
| Card body | `appState.tapCard(key)` → auto-activate + LRU evict + enter + zoom-in animation |
| Top-right `⋯` button | Context menu: **Rename** / **Deactivate** (manual eviction) / **Delete** |
| Long-press on card body (≥ 0.5s) | Enter drag-to-reorder mode (see below) |

The `⋯` button is 28×28pt, top-right of the card with 6pt inset.
This replaces the previous "long-press anywhere to context menu"
because long-press is now claimed by drag-reorder.

#### Drag-to-reorder

Per user request "通过长按来拖动这个不同窗口的位置":

- Long-press a card → card scales to 1.04× and lifts a soft shadow,
  `.medium` impact ("picked up")
- While still held, drag → other cards smoothly reshuffle to make
  space at the projected drop position (0.25s spring per reshuffle)
- Release → card snaps into the drop slot, `.commit` impact
- Order persists to `ConnectionConfig.cardOrder: [String]` (encoded
  WarmKey IDs like `"tmux:5"`, `"direct:UUID-…"`, `"browser:UUID-…"`)
- New cards created later append to the end of `cardOrder`

Implementation: SwiftUI `.draggable` + `.dropDestination` (iOS 16+,
already required by other features in this app). Custom transferable
type wraps the `WarmKey` for in-app drag only. No cross-app drag
support in v1.

#### Returning to the grid

Four ways to leave an active session and return to the grid — **three
are one-handed**, matching the app's general one-handed design
principle:

| Trigger | Hands | Animation | Notes |
|---|---|---|---|
| **Tap the capsule title name** | 1 | Zoom-out to source card | Preserves existing `onTapName` → `collapseToList()`. User explicitly asked to keep this |
| **Swipe down on the session area** (start anywhere except InputBar / edge zones, drag > 80pt vertically) | 1 | Interactive: terminal shrinks proportionally, snaps to grid past threshold | One-finger drag from **anywhere** in the terminal/capsule area. **Primary one-handed dismiss** |
| **Pinch in on the active view** (two fingers) | 2 | Interactive scale-down following the pinch, snaps below 70% scale | iOS-app-switcher feel; kept for two-handed users who prefer it |
| **Hardware Esc** (external keyboard) | 0 | Same as tap-name | Quick return without lifting hands |

All four converge on the same matched-geometry zoom-out animation, so
the visual is consistent regardless of how the user got back.

**Swipe-down details** (the new primary one-handed gesture):

**Hit-test eligibility** — touch start must be in the "session canvas"
region:
- ✅ Capsule title bar
- ✅ Terminal area (the SwiftTerm view)
- ❌ Left 80pt (reserved for voice push-to-talk; horizontal swipe-in)
- ❌ Right 56pt (reserved for scroll wheel; horizontal swipe-in)
- ❌ InputBar / special-keys row (special-keys taps shouldn't trigger
  zoom-out; the row is small enough that this exclusion is trivial)

**Direction disambiguation** — after the first 10pt of finger motion,
classify the gesture:
- Mostly downward (`dy > 0 && dy > |dx| × 2.5`) → claim as zoom-out;
  other recognizers (e.g. SwiftTerm's tap-to-position-cursor) yield
- Mostly horizontal or upward → bail; let other recognizers handle

Once claimed, the rest of the motion is captured as a continuous
zoom-out drag:
- Track `dy` from start point; while `dy > 0`:
  - Terminal view scales toward source-card geometry, interpolated by
    `min(1.0, dy / 240pt)` — finger 240pt down = fully zoomed out
  - Grid fades up behind it from 0 → 0.7 opacity proportionally
  - Selection haptic tick every 60pt of `dy`
- Release with `dy ≥ 80pt` **or** release-velocity > 600 pt/s downward:
  commits to grid (matched-geometry zoom completes in remaining 0.18s
  spring); `.medium` impact
- Release with `dy < 80pt` and below velocity threshold: springs back
  to fullscreen (0.20s); no haptic

The 2.5× vertical-to-horizontal ratio is loose enough that a casual
downward swipe with mild diagonal still triggers, but a clearly
sideways gesture (e.g. accidentally brushing the screen while
reaching for the keyboard) doesn't. SwiftTerm has no single-finger
drag behavior in our setup (its pan is disabled, selection requires
long-press first), so we never steal a meaningful gesture from it.

#### Removing the activation step

`SessionRowView` currently has a left-side activation-dot button
(`onToggleActivation` callback). It's removed. Tap-card semantics
become:

```swift
func tapCard(_ key: WarmKey) {
    if warmTerminals[key] == nil {
        // Auto-activate. Evict LRU if at cap.
        if warmTerminals.count >= config.maxWarmSessions {
            evictLeastRecentlyUsed()
        }
        activate(key)
    }
    enter(key)
}
```

LRU tracking: a `lastEnteredAt: [WarmKey: Date]` map updated in
`enter(_:)`. Eviction picks the warm key with the oldest timestamp
that isn't the current `activeKey` and isn't `previousActiveKey`
(don't evict the ⇆ ping-pong target). If no candidate is evictable
(unlikely — would require maxWarmSessions to be 1 or 2), fall back to
oldest absolute.

**Long-press a card** keeps the existing context menu: Rename /
Deactivate (manual eviction, for power users) / Delete. The
`Deactivate` item is the explicit "free a warm slot" — same as
today, just no longer surfaced as a tap-target on the row itself.

`activate(_:)` and `deactivate(_:)` stay on `AppState` (used
internally and via long-press). What goes away:

- `onToggleActivation` callback in `SessionRowView`
- The activation-dot subview
- "Tap row to enter requires prior activation" semantics in
  `DrawerListView.toggleActivation` / `enter`
- The empty-state hint "tap dot to activate" (replaced with a more
  direct empty-grid message)

Other functionality is preserved:

- `previousActiveKey` and § 7 ⇆ button: unchanged
- ArcSwitcher overlay: **deleted**
- Warm pool, persistence, popup terminal, transfers: untouched

#### Zoom transition (grid → fullscreen → grid)

The drawer-slide animation is replaced by a **matched-geometry
zoom**: the tapped card morphs continuously into the fullscreen
terminal view, and pinch-in reverses it. SwiftUI's
`matchedGeometryEffect` does the interpolation for free.

```swift
// On each card in the grid:
.matchedGeometryEffect(id: entry.id, in: drawerNS,
                        isSource: appState.activeKey == nil)

// On the active terminal host view:
.matchedGeometryEffect(id: appState.activeKey!, in: drawerNS,
                        isSource: appState.activeKey != nil)
```

The same `drawerNS` namespace already exists in `DrawerListView`. The
old `rowOffset(at:)` / `rowOpacity(at:)` math used for the
slide-rows-off effect is deleted.

**Spring**: `response: 0.30, dampingFraction: 0.78` — gives ~6%
overshoot that settles by ~0.26s. Lively but not slow. The user's
explicit constraint: "保持一定的弹性 ... 不要影响我的效率，不要太卡
顿，太长时间".

**Cross-session switch** (already active, swap to another via ⇆ or
later via tap-in-grid): no zoom — just a 0.18s crossfade in the
terminal host slot. The capsule title bar still uses its existing
matchedGeometry from `DrawerListView` for the name transition.

#### Pinch-to-overview gesture (two-handed alternative)

Kept as an alternative for users who hold the device with both hands
or are on iPad. Same matched-geometry destination as swipe-down, so
muscle memory transfers either way.

| User action | Effect |
|---|---|
| Pinch starts (scale > 0.9) | Active view edges soften slightly |
| Pinch progresses (scale 0.9 → 0.7) | Interactive shrink toward source card; grid fades from 0 → 0.6 opacity behind |
| Released **above** scale 0.7 | Spring back to fullscreen (0.20s, no haptic) |
| Released **below** scale 0.7 | Snap to grid (0.24s); `.medium` impact |
| Release-velocity > threshold (fast pinch) | Always commits to grid regardless of final scale |

The pinch recognizer is added to `TerminalHostView`'s wrapper, not
to SwiftTerm itself (whose own pinch is reserved for v2 font-size
scaling). For v1 there's no conflict.

#### Out-of-scope (v2)

- Swipe-up-on-card to deactivate (faster than the `⋯` menu).
- "Pin to top" for favorite sessions.
- Per-session-type filter chips above the grid.
- Cross-app card drag (e.g. drag a session card into another app —
  iOS 16 `.draggable` could support this in theory, but it's not a v1
  use case).

### 9. Left-edge gesture: voice input + edit overlay

With the arc switcher removed (§ 8 supersedes it), the left edge is
unused. Repurpose it as the **composition/voice entry point** — drag
from the left edge rightward; depending on what the user does next,
either start voice recognition or jump straight to a text-editor
overlay. Both paths converge on the same edit overlay, which is the
**only** non-PTY text buffer in the app now that the InputBar's text
field is gone (§ 1, § 4).

#### Two entry paths

| Path | Gesture | Outcome |
|---|---|---|
| **Voice** | Swipe right from left edge **and hold** ≥ 200ms | `SpeechRecognizer.start()` engages; speaking overlay appears; release direction decides the action (↑ send, ↓ edit, ← cancel) |
| **Type** (no voice) | Swipe right from left edge **and immediately flick downward** without holding still | Skips voice entirely; opens the edit overlay with an empty text field and keyboard up |

Disambiguation: after the engage threshold (40pt right), if the
finger stays held within a 30pt radius of its current position for
200ms, we transition to **voice path**. If it instead moves > 60pt
downward within those 200ms, we transition to **type path**. Either
classification is sticky — once chosen, the gesture commits to that
path.

#### Translucent overlay — terminal always visible

The user's explicit constraint: "我希望可以看到我终端的状态，别突然终
端冒出来的奇怪的东西，然后我不知道". So the overlay does **not**
fully obscure the terminal — at every state of every path, the live
terminal renders behind it.

- Backdrop: `.ultraThinMaterial` **only**, no additional dark tint.
  Material gives a subtle frost; the terminal's text and cursor remain
  readable underneath (lower contrast, but visible)
- Text editor (review state) sits on the same translucent backdrop —
  the editor's own `.background(.thinMaterial)` adds another frost
  layer just behind the typing area, so the user can still read the
  terminal in the unblocked regions while typing
- Zone-entry tints (faint green for ↑ send, faint blue for ↓ edit,
  faint red for ← cancel) are 0.18 opacity over the material — even
  with the tint, the terminal is visible
speech transcribes in real time. Release sends the transcript to the
active session. This is the "Function-key Siri" pattern from macOS,
adapted to touch.

This is **additive** to the existing bottom-mic button in `InputBar`
(which stays for v1 — discoverable, accessible, established). The
left-edge gesture is the **fast path** for users who learned it.

#### Trigger and lifecycle — direction commits

The gesture is one continuous swipe: **start on left edge → enter speaking
zone → finish by lifting in one of three directional zones**. The
release direction picks the commit action, eliminating any settings
toggle — the gesture *is* the choice.

Active only when a session is open (`appState.activeKey != nil`); the
home grid doesn't react to it.

```
            ┌──────────────────────────────┐
            │   ↑ 发送 zone (top 30%)       │ ← release here = SEND
            │   ───────────────────────    │
            │                              │
   start ──→│   [transcript + waveform]    │ ← speaking zone (middle 40%)
   here     │                              │   (release here = REVIEW)
            │   ───────────────────────    │
            │   ↓ 编辑 zone (bottom 30%)    │ ← release here = REVIEW
            └──────────────────────────────┘
       ↰ cancel zone (left 80pt)             release here = CANCEL
```

| Phase | Trigger | Behaviour |
|---|---|---|
| **Arm** | Touch lands within 20pt of the left edge | Nothing yet; track horizontal motion |
| **Engage** | Cumulative rightward motion > 40pt with finger still down | `SpeechRecognizer.start(locale:)` begins. Full-screen voice overlay fades in over 0.18s. `.medium` impact |
| **Speaking** | Finger held anywhere on screen | Overlay shows live transcript large + waveform. Soft tick haptic on every transcript-character added. **Nothing routed yet** |
| **Zone transition** | Finger crosses into ↑ or ↓ zone (the 30% bands) | That zone label fades up to full opacity + outlines; `.light` impact on entry. Re-cross thresholds re-tick |
| **Commit — send** | Release with finger in ↑ zone | `SpeechRecognizer.stop()`; transcript routed per active input mode (§ 1); `.commit` impact; overlay fades 0.16s |
| **Commit — review** | Release with finger in ↓ zone, **or** in the middle band (default) | `SpeechRecognizer.stop()`; overlay morphs to review state (see below); user can edit then send. `.light` impact at the morph |
| **Cancel** | Release with finger in left 80pt cancel zone (i.e. swiped back) | `SpeechRecognizer.cancel()`; nothing sent; overlay fades; `.soft` impact |

Why default-on-middle = review (not send): safer fallback. If the user
hesitates and lifts without a clear vertical movement, we preserve
their words for editing rather than sending a possibly-misheard line.
For a "fire and forget" feel, users learn the upward flick.

Zone transitions are not subtle — the whole overlay morphs to
preview the imminent action, with haptic confirmation:

**Middle zone (default speaking state)**:

```
        ┌──────────────────────┐
        │   ░░░ ░░ ░ ░░░ ░     │  waveform
        │                       │
        │  build the project    │  live transcript
        │  and run the tests▍   │  (24pt, accent-tinted)
        │                       │
        │   ↑ 发送      ↓ 编辑   │  zone labels at 0.4 opacity
        └──────────────────────┘
```

**Crossing into ↑ zone (send preview)**:

- 0.18s spring: transcript shrinks to a small preview pill at top,
  waveform fades out
- **Large "发送" appears centered** (44pt SF Pro Display Heavy)
- Paperplane glyph (`paperplane.fill`) symbol-effect bursts in beside
  it (0.22s `.scale.up`)
- Background tints from neutral → faint accent-green (`Color.green
  .opacity(0.18)`)
- Haptic: `.light` impact at zone-entry threshold + `UISelectionFeedback
  .selectionChanged()` for the morph
- If finger remains in zone past 150ms: `.soft` impact (commitment cue
  — "you can release now")

**Crossing into ↓ zone (edit preview)**:

- Same 0.18s spring morph; transcript shrinks to a preview pill at top
- **Large "编辑" appears centered** (44pt)
- Pencil glyph (`pencil.and.outline`) bursts in beside it
- Background tints faint blue (`Color.blue.opacity(0.18)`)
- Same haptic cadence as ↑ zone

**Returning to middle zone**:

- 0.16s spring reverse: large action label fades, transcript returns
  to centered position, waveform comes back, background tint clears
- `.soft` impact to signal "you're back in speak mode"

**Crossing into ← cancel zone (left 80pt)**:

- Transcript text desaturates to grayscale
- Subtle red "取消" glyph (`xmark.circle`) appears at center, 32pt
- Background tints faint red
- `.soft` impact at zone-entry

If finger oscillates between zones, animations interrupt and rewind
smoothly (SwiftUI's spring interpolator handles this). The
`.selectionChanged()` haptic only fires on **fresh** zone entries —
not on every micro-jitter.

#### Implementation notes for zone tracking

A single `DragGesture(minimumDistance: 0, coordinateSpace: .global)`
attached to the overlay tracks finger position post-engage. We derive
the current zone from the finger's `value.location` against
precomputed zone boundaries (split the screen into ↑ / middle / ↓ /
left-cancel rects on overlay open). State machine:

```swift
enum VoiceZone { case middle, send, edit, cancel }

@State private var zone: VoiceZone = .middle
// On every drag onChange:
let new = classifyZone(value.location)
if new != zone {
    Haptics.zoneEntered(new)
    withAnimation(.spring(response: 0.18, dampingFraction: 0.78)) {
        zone = new
    }
}
```

The actual transcript/waveform/big-label views animate off `zone`
via `if`/`switch` plus `.transition(.scale.combined(with: .opacity))`.

#### Edit overlay (review state UI)

Reached two ways: (a) voice release in the ↓ zone or middle, or
(b) the no-voice "type path" — left swipe + immediate downward flick.
In path (a) the editor opens pre-filled with the transcript; in path
(b) the editor opens empty and ready for IME input.

Layout:

```
┌────────────────────────────────────────┐
│                                         │
│  ┌──────────────────────────────────┐   │
│  │ build the project and then run    │   │
│  │ the tests, after that commit      │   │
│  │ and push▍                          │   │
│  └──────────────────────────────────┘   │
│                                         │
│       [ Cancel ]      [  Send  ]        │
│                                         │
│   (keyboard auto-presents below)        │
└────────────────────────────────────────┘
```

- Top: editable `TextEditor` — pre-filled with the transcript (voice
  path) or empty (type path). Caret at the end so the user can
  immediately keep typing
- `TextEditor` background is `.thinMaterial` (translucent) so the
  terminal stays visible behind even the typing area — user can
  still see what's happening
- Keyboard auto-presents on overlay entry (focus the field
  immediately)
- Bottom: **Cancel** (discard, overlay dismisses) and **Send**
- The "🎤 hold to add more voice" affordance: tapping and holding
  anywhere outside the text field re-engages speech recognition,
  *appending* to the existing transcript. Release returns to review.
  This lets users iteratively dictate-edit-dictate.

#### Routing on Send

Single behaviour now that there's only one input model (§ 1): type
each character of the transcript directly into the PTY at
typing-rate-paced intervals (≈ 60 chars/sec). No automatic trailing
newline — user explicitly adds one via the Enter special-key (now in
the default key set, § 4) or types it themselves before pressing
Send. Overlay dismisses immediately; characters arrive in the shell
over the next ≈ 1-2s; user can watch them appear in the still-visible
terminal behind the (now-dismissing) overlay.

#### Speaking-state overlay UI

```
┌────────────────────────────────────────┐
│                                         │
│      ░░░░░░░░░ ░ ░░░ ░░░░░░░            │  ← waveform (audio level)
│                                         │
│      ▍                                  │
│      "build the project and then run    │  ← live transcript, big
│       the tests, after that commit       │     (24pt SF Pro Display)
│       and push"                          │
│                                         │
│       ↰  滑回取消         松手编辑  ⤴     │  ← bottom hints
└────────────────────────────────────────┘
```

Hint copy: "松手编辑" (bottom of screen) and "松手发送" (top of
screen) appear as zone labels — they're not state-dependent (no more
`voiceAutoSend` toggle), they're just the directional labels of the
↑/↓ zones.

- Backdrop: `.ultraThinMaterial` **only** — no dark tint. Terminal
  remains visible underneath at lower contrast (the material is a
  frost, not an opaque dim)
- Waveform: a 10-bar amplitude bar driven by the speech recognizer's
  audio-level callback, updated at 30Hz
- Transcript: animated as chars stream in; auto-shrinks font size if
  > 4 lines
- Hints fade in after 0.6s (don't distract first-timers immediately;
  show as scaffolding after a beat)

The overlay sits **above** the input bar and special-keys row (full
screen) so it can't be obscured by the keyboard. The terminal stays
visible behind the material — if something unexpected appears in
the terminal during voice/edit, the user still sees it (their
explicit ask).

#### Permissions

`SpeechRecognizer` already handles `SFSpeechRecognizer.requestAuthorization`
and microphone permission via `AVAudioSession`. First engagement
shows the system permission prompt; if denied, we show a one-time
toast directing the user to Settings.

#### Concurrency with bottom mic

Both entry points use the same shared `SpeechRecognizer` instance.
Engaging one while the other is recording is impossible (the gesture
recognizers are mutually exclusive: the bottom mic button consumes
its long-press, while the left-edge gesture only fires on edge-
anchored drags).

#### Out-of-scope (v2)

- Continuous dictation across multiple holds (pause/resume).
- In-overlay language switcher (use the bottom-mic locale for now).
- Voice commands ("send", "newline", "control-c") interpreted as
  actions instead of literal text.
- Pinned wake-word activation.

### 10. Settings reorganization — categorized two-level

The current `SettingsView` is one long `Form` with five flat sections
(Server / Behaviour / Background / Input Bar Keys / Test). After this
spec lands we'd add another ~6 toggles to it, pushing it past the
"scroll-fatigue" threshold. Reorganize as a **two-level navigation**:
top level is a list of categories, each pushes to a detail screen.

iPhone: `NavigationStack` with push-to-detail per category — standard
iOS Settings app pattern.
iPad: `NavigationSplitView` with sidebar + detail pane — uses the
extra width, lets the user keep one category visible while editing
another. Same content, layout adapts automatically.

#### Categories

| Category | Icon | Contents |
|---|---|---|
| **Server** | `server.rack` | Host, Port, Username, Password, **Test connection** button |
| **Display** | `square.grid.3x3.fill` | `gridColumns` (stepper 2–6 with live preview thumbnails); auto-scroll-to-bottom toggle; thumbnail font preset (auto/compact/dense) |
| **Input** | `keyboard` | Speech locale picker (zh-CN / en-US / system); haptic intensity toggle; (future) per-session input preferences |
| **Shortcuts** | `command.square.fill` | The existing CustomKey editor — list with add/reorder/delete, "Add Key" sheet with preset catalog + raw hex, reset-to-defaults button. Standalone screen because this section was the largest contributor to scroll fatigue |
| **Advanced** | `slider.horizontal.3` | History tail count stepper; max background warm sessions stepper; (debug) cache directory size + manual purge button |

The top-level list is one `Section` with five `NavigationLink` rows.
Each row shows icon + category name + a one-line summary of the most
representative setting (e.g. Server row's summary: "ant@192.168.1.10").
This makes the home screen scannable.

```
   ┌────────────────────────────────────┐
   │ Settings                            │
   ├────────────────────────────────────┤
   │  🖥  Server          ant@192.168…  ⟩│
   │  ▦   Display        4 columns      ⟩│
   │  ⌨   Input          en-US           ⟩│
   │  ⌘   Shortcuts      17 keys        ⟩│
   │  ⚙   Advanced                      ⟩│
   └────────────────────────────────────┘
```

#### Live editing vs. confirm-to-save

The current Settings uses a draft-then-save pattern (Cancel /
Save in the toolbar). With multi-screen navigation, the draft pattern
gets awkward (Cancel where?). Switch to **live editing with
auto-save**: every change writes to `appState.config` immediately,
which persists on the next event loop tick. Network-affecting fields
(host/port/username/password) still require explicit "Apply &
Reconnect" because changing them mid-session needs reconnection.

So Server gets a special-case bottom button "Apply & Reconnect" when
any of its four fields has unsaved changes. Other categories — no
save button, changes are live.

This matches iOS Settings (no Save button anywhere — toggles take
effect immediately).

#### Implementation

- `SettingsView.swift` becomes the top-level list view
- Five new files: `SettingsServerView.swift`,
  `SettingsDisplayView.swift`, `SettingsInputView.swift`,
  `SettingsShortcutsView.swift`, `SettingsAdvancedView.swift`
- Shared `SettingsModelEnvironment` (an `@Observable` wrapper around
  `appState.config` for child views to bind to without prop-drilling)
- `NavigationSplitView` only kicks in on `.regular` size class

## Implementation Sketch (file-level)

| File | Change |
|---|---|
| `Models/AppState.swift` | Add `previousActiveKey: WarmKey?`, populate in `enter(_:)`, expose `swapToPrevious()`. Clear it on `deactivate` / `killSession` / `removeDirectShell` when the dead key matches. **No `InputMode` / `inputModes` / `toggleInputMode` — single direct-typing model per § 1.** |
| `Views/TerminalHostView.swift` (setup) | Configure SwiftTerm's internal scrollback buffer to 10,000 lines during `TerminalView` init. |
| `Views/TerminalHostView.swift` | Drop `NoFocusTerminalView` — SwiftTerm is always first-responder when an active session is open (§ 1). Wire `isScrollEnabled = true` for SwiftTerm's UIScrollView, but the wheel (§ 2) drives its `contentOffset` rather than direct user pan. |
| `Views/InputBar.swift` | **Major slim-down** per § 4: keep only the keyboard toggle button + `specialKeysRow`. Delete: text field, expand button, mic button, trailing send/paperclip, voice strip, all the associated `@State` and callbacks. ~60 lines remain. |
| `Views/CapsuleChromeView.swift` (new, or inside `CapsuleTitleBar.swift`) | Add the 36pt floating paperclip circle to the left of the capsule per § 4b. Tap = file importer at `paneCurrentPath`. |
| `Views/DrawerListView.swift` | Auto-collapse `CapsuleTitleBar` when `keyboard.height > 0`. Drop `ScrollbackWheelOverlay` reference. Switch home view from list to grid; remove activation-toggle UI (see § 9). Replace drawer-slide animation with matched-geometry zoom transition. |
| `Views/ScrollbackWheelOverlay.swift` | **Delete.** |
| `Views/ScrollWheelOverlay.swift` | **New.** Right-edge-summoned scroll wheel per § 2. Drives `contentOffset` of the active terminal's UIScrollView with velocity-adaptive line-per-pt mapping + spring inertia. Wheel renders as a 56pt-wide vertical knurled strip with position thumb; never covers more than the rightmost edge. |
| `Views/TmuxOlderHistoryPill.swift` | **New.** Top-of-terminal overlay that appears when `contentOffset.y ≤ 0` in a tmux session; tap loads ~1000 more lines via `capture-pane`. |
| `Networking/TerminalSession.swift` | `fetchOlderHistory(lines:)` — calls `tmux capture-pane -p -S -<start> -E -<end>` and emits the bytes into the existing `onBytes` stream so SwiftTerm renders them at the top of its buffer. |
| `Views/SettingsView.swift` | New section "Snippets & Macros" with the four entry templates (Snippet / Tmux Prefix / Ctrl combo / Raw bytes). |
| `Views/CapsuleTitleBar.swift` | Add a leading-side `⇆` button bound to `swapToPrevious()`. Visible only when `previousActiveKey` is set + warm. Same `.commit` haptic + same 32×32 hit target as the trailing popup button. |
| `Views/ArcSwitcherOverlay.swift` | **Delete.** |
| `Views/ArcSwitcherModel.swift` | **Delete.** |
| `Tests/ArcSwitcherModelTests.swift` | **Delete.** |
| `Views/SessionGridView.swift` | **New.** The home grid per § 8. Driven by `appState.sessions + directShells + browserSessions`. Renders `SessionCard` per entry plus a trailing "╋ New" tile. `LazyVGrid` with adaptive columns from `horizontalSizeClass` + orientation. |
| `Views/SessionCard.swift` | **New.** One card: name + type badge + status dot + top-right `⋯` button + `TerminalThumbnailView`. matchedGeometryEffect with `id: entry.id, in: drawerNS`. Tap card body → `appState.tapCard(key)` (auto-activate + enter with LRU eviction, triggers zoom-in transition). Tap `⋯` → context menu (rename/deactivate/delete). Long-press → enter drag-to-reorder mode via `.draggable` (iOS 16+). |
| `Views/SessionGridView.swift` (addition) | `.dropDestination` on each grid slot. On drop, reorder the underlying list and persist to `ConnectionConfig.cardOrder`. |
| `Views/TerminalHostView.swift` (addition) | Top-edge `UIScreenEdgePanGestureRecognizer` for one-handed swipe-down-to-dismiss; `UIPinchGestureRecognizer` for two-handed pinch alternative. Both drive the same matchedGeometry zoom-out toward the source card. |
| `Views/TerminalThumbnailView.swift` | **New.** UIViewRepresentable that reads either `SwiftTerm.Terminal.buffer` (warm) or polled `capture-pane` output (cold tmux). Listens on `onBytes` for warm invalidation (coalesced 60ms). Tracks 5pt Menlo, 0.85 opacity. |
| `Views/SessionRowView.swift` | **Delete** (replaced by `SessionCard`). |
| `Networking/TmuxPreviewPoller.swift` | **New.** Manages 4s `capture-pane -p -t <id>` polling for all visible cold tmux cards. Pauses when app backgrounded or `appState.activeKey != nil`. |
| `Models/AppState.swift` (additional) | Add `lastEnteredAt: [WarmKey: Date]`, `tapCard(_:)` (auto-activate + LRU + enter), `evictLeastRecentlyUsed()` (skipping `activeKey` and `previousActiveKey`). Add tmux preview-snapshot cache `lastPreview: [Int: Data]` updated by `TmuxPreviewPoller`. |
| `Views/VoicePushToTalkOverlay.swift` | **New.** Full-screen overlay for § 9. Handles the left-edge-swipe gesture (anchored to a `UIScreenEdgePanGestureRecognizer` for reliable detection), shared `SpeechRecognizer` lifecycle, speaking-state UI (waveform + transcript), review-state UI (editable TextEditor + Send/Cancel), and routing on Send. |
| `Models/ConnectionConfig.swift` | Add `cardOrder: [String]` (encoded WarmKey IDs for user-defined grid order, default `[]`). Additive — custom decoder handles missing-key fallback. **No** `voiceAutoSend` (direction-of-release picks the action instead, per § 9). |
| `Voice/SpeechRecognizer.swift` | Expose audio-level callback (already wraps `SFSpeechRecognizer` / `AVAudioEngine` — add tap on the audio engine's `mainMixerNode` to feed amplitudes). Extract the existing transcript-growth haptic tick to a shared utility so both bottom-mic and left-edge-overlay can reuse it. |

## Out of Scope (v1)

- One-finger text selection in the terminal (Blink-style copy mode UI).
  SwiftTerm has the primitive; the polished UI is its own design.
- Pinch-to-zoom font scaling.
- Hardware-keyboard Cmd-shortcut layer.
- Core Haptics continuous texture (Phase 2, captured above).
- iPad split-input/display-page layout. Rejected during brainstorming.

## Testing

- **Unit:** `CustomKey` encoder for snippet/Tmux-prefix/Ctrl-combo/raw
  templates; `previousActiveKey` ping-pong invariant across two
  `enter()` calls, and that it's cleared on `deactivate` of the
  target; `AppState.tapCard` correctly auto-activates a cold session,
  LRU-evicts when at cap (skipping `activeKey` and `previousActiveKey`),
  and enters the target.
- **Integration:** TerminalSession `fetchOlderHistory` round-trip with a
  recorded tmux server (existing `SSHTmuxClient` test harness).
- **Manual / device:** mode toggle persistence across session switches;
  two-finger scroll smoothness with keyboard up/down; haptic density
  feels rich but not buzzy; tmux pill triggers within 1000ms; direct-SSH
  zsh autosuggestion visibly appears as user types; capsule collapse
  animation reads smoothly with keyboard show/hide.

## Open Questions

_(Resolved during brainstorm: long-press uses the iOS-standard
`UILongPressGestureRecognizer` default duration (~0.5s); direct-mode
InputBar collapses to a single row with the special-keys scroll in the
middle slot — no pill, no text field.)_
