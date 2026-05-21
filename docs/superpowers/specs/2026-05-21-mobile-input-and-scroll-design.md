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

### 1. Input mode: `direct` vs `buffered`

A new piece of session-scoped state:

```swift
enum InputMode { case direct, buffered }
```

Default per session type:

| Session type | Default mode | Why |
|---|---|---|
| Direct SSH shell | `.direct` | Users want shell hints/completion as they type |
| tmux session | `.buffered` | Users compose multi-line prompts for Claude Code etc. |

Manual override: **long-press the keyboard toggle button** in `InputBar`
flips the mode for the active session. Toggle persists per-session for
the lifetime of the warm terminal; resets to the per-type default when
the session is killed.

Behavior matrix:

|  | `.direct` | `.buffered` |
|---|---|---|
| `SwiftTerm.TerminalView.canBecomeFirstResponder` | true | false |
| InputBar layout | **single row** — text field removed; the special-keys horizontal scroll moves into its middle slot | two rows (current): special-keys row on top, text-field row below |
| Typing on soft keyboard | flows directly into PTY via `UIKeyInput` | accumulates in InputBar; send on submit |
| Mic button | dictation bytes flow directly into the PTY | inserts transcript into the text-field buffer (current) |
| Trailing button | paperclip / file transfer only (no "send") | send when text non-empty, paperclip when empty (current) |
| Soft keyboard auto-shows when terminal tapped | yes | no (must tap keyboard button) |

Vertical-space win for `.direct`: collapsing two rows to one frees roughly
46pt for the terminal grid — meaningful on iPhone in landscape.

`NoFocusTerminalView` is removed. `TerminalHostView` instead tells the
underlying `TerminalView` whether it can accept first-responder based on
the current mode.

### 2. Scrollback: two-finger pan everywhere

`ScrollbackWheelOverlay` is deleted entirely. The left-edge ruler,
dead-zone bands, speed badges, and tmux copy-mode line-by-line plumbing
all go away.

Replacement: re-enable SwiftTerm's own `UIScrollView` mechanics with a
single tweak — require **two touches** to drive `panGestureRecognizer`:

```swift
view.isScrollEnabled = true
view.panGestureRecognizer.isEnabled = true
view.panGestureRecognizer.minimumNumberOfTouches = 2
view.panGestureRecognizer.maximumNumberOfTouches = 2
```

This gives us:

- 60fps native scroll with rubber-band inertia at top/bottom
- Position-agnostic gesture (any two fingers anywhere)
- One-finger remains free for SwiftTerm's existing tap-to-position-cursor
  / long-press-to-select
- Identical UX in `.direct` and `.buffered` modes
- Identical UX for direct SSH and tmux sessions

**tmux extension — older history:** SwiftTerm's own scrollback buffer is
configured to **10,000 lines** (via the engine's `Terminal.options`
during `TerminalView` setup — separate from `ConnectionConfig.historyTail`
which controls the initial tmux seed fetch). When the user scrolls to
the top of the local buffer in a tmux session, a small "↑ Load older
history" pill appears at the top of the visible area. Tapping it calls
`tmux capture-pane -p -S -<N>` for the next 1000 lines, the bytes are
fed into the existing terminal buffer, and the user can keep scrolling.
This is the only tmux-specific scrollback path; everything else is
native.

For direct SSH: there is no "older history" beyond what SwiftTerm has
already buffered (the shell streams output once). The pill never appears.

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

### 4. Special keys row and accessory

The special keys row (`specialKeysRow` in `InputBar`) is always reachable
without summoning the soft keyboard — the user often needs Esc / ⌃C /
arrows while watching a running process. We do **not** move it to
`inputAccessoryView`-only (which would hide it when the keyboard is down).

Its position depends on mode:

- **`.buffered` mode** (current): horizontal scroll row pinned above the
  text-field row. Two rows total in the InputBar stack.
- **`.direct` mode**: the row moves down into the middle slot of the now
  single-row InputBar (where the text field used to sit), flanked by the
  keyboard button on the left and Mic/Paperclip on the right. The
  horizontal-scroll geometry, sizing and `CustomKey` plumbing are
  unchanged — only the parent slot changes.

Same byte-array `CustomKey` plumbing sends to the active PTY in both
modes.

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

Scrolling fires a layered haptic stack:

| Event | Generator | Throttle |
|---|---|---|
| Two fingers land, scroll engages | `.soft` impact | once |
| Each terminal-row crossed (≈16pt scroll) | `UISelectionFeedbackGenerator.selectionChanged()` | ≤ 30 Hz |
| Crossing slow→medium velocity (>15 lines/s) | `.light` impact | once per crossing |
| Crossing medium→fast velocity (>40 lines/s) | `.light` impact | once per crossing |
| Hit top of local buffer | `.heavy` impact | once |
| Hit bottom (returned to live tail) | `.medium` impact | once |
| "Load older history" pill appears | `.soft` impact | once |
| Older history finishes loading | `UINotificationFeedbackGenerator.success` | once |
| Inertia decay | continued per-row ticks | natural decay |

Generator instances are cached on the host view (creating per-event is
the common haptic-feels-laggy bug). All generators are `prepare()`d
when two fingers first touch down.

Mode-toggle haptics (long-press keyboard button):

- 0.0s–0.3s of press: nothing (avoid false triggers)
- 0.3s in: start "charging" — `.soft` every 80ms with rising intensity
- Toggle commits: `.medium` impact for `.buffered` ("one firm click"),
  double `.medium` ~70ms apart for `.direct` ("da-da", distinguishes it
  by feel without looking)

**Optional Phase 2:** Core Haptics continuous texture during fast scroll
(low-amplitude `CHHapticEngine` continuous event whose intensity scales
with finger velocity). Premium feel, larger lift, deferred from v1.

### 7. Last-used session quick-swap

A common pattern: ping-pong between two sessions (e.g. read logs on
`server-a`, run command on `server-b`, repeat). Cmd-Tab on desktop.
Today this requires opening the ArcSwitcher each time.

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

### 8. Session switcher redesign — swipe-summoned, thumbnail-driven

The existing `ArcSwitcherOverlay` couples three things into one
continuous gesture: summon, scrub, and commit all happen while the
finger is held down. After dogfooding it's clear that's the smoothness
ceiling. Fix: split the three phases into independent actions so the
finger can leave the screen between them, and replace the abstract
colored dots with live terminal thumbnails so users identify sessions
by *what they look like* instead of by remembered order.

#### Phase model

| Phase | Trigger | Visual / haptic |
|---|---|---|
| **Summon** | Right-edge one-finger leftward swipe > 40pt horizontal | Backdrop dim fades in (`.ultraThinMaterial` over `Color.black.opacity(0.45)`), cards stagger-in from off-screen-right with 35ms delay between cards (0.28s spring), `.medium` impact |
| **Browse** | One-finger vertical pan anywhere on screen (no edge constraint) | Arc rotates continuously; focused-card scale 1.4× and full opacity; off-focus cards 0.85× and 0.55 opacity. `UISelectionFeedbackGenerator.selectionChanged()` per integer focus crossing |
| **Commit** | Tap any card (focused or not — taps on off-focus cards jump-then-commit in one action) | Selected card scales up to 1.55× then fades; underlying drawer body crossfades to the new active session in 0.18s; `.commit` haptic |
| **Cancel** | Right-edge rightward swipe **or** tap on empty backdrop **or** Esc on hardware keyboard | Cards stagger out to the right, backdrop fades; no haptic on cancel |

The summon trigger gets a 40pt horizontal-motion threshold to
distinguish from accidental edge brushes (the current implementation
fires on any edge touch, which is part of the felt jankiness).

#### Card content and dynamic thumbnails

Each card shows:

```
┌──────────────────────┐
│ ● tmux-1     [tmux]  │  ← name + type badge (top 24pt)
│ ────────────────────│
│ $ tail -f /var/log…  │
│ 2026-05-21 09:12 OK  │  ← live thumbnail body, ~15 cols × 10 rows
│ 2026-05-21 09:13 OK  │     at 4-6pt monospace, 0.85 opacity, 0.65
│ Starting next batch… │     contrast against card background
│ ▍                    │
└──────────────────────┘
```

The thumbnail is rendered from the same `SwiftTerm.Terminal` model the
live drawer view is using — no separate snapshot pipeline. A small
`TerminalThumbnailView` (`UIViewRepresentable` over a minimal
`UIView` that reads `terminal.buffer.lines` and draws them with
`Menlo-Regular` at 5pt) is instantiated per warm session.

Refresh cadence: **driven by the terminal's `onBytes` callback**, not a
timer. When new output arrives, the thumbnail invalidates and redraws.
This is cheaper than 500ms polling (free in idle sessions) and feels
strictly more responsive (you see characters appear as the agent
types). Coalesced via `DispatchQueue.main.asyncAfter` at 60ms to avoid
redrawing on every byte.

For cold sessions (in `sessions` but not in `warmTerminals`) the card
shows a "tap to activate" placeholder — still useful for muscle-memory
selection.

#### Adaptive sizing (iPhone vs iPad)

Driven by `@Environment(\.horizontalSizeClass)`:

| Class | Card size | Arc radius | Visible window | Angle step |
|---|---|---|---|---|
| `.compact` (iPhone, iPhone landscape, iPad split-view narrow) | 80 × 110pt | 130pt | focused + ±1 (3 cards) | 24° |
| `.regular` (iPhone Pro Max landscape, iPad full-width) | 130 × 175pt | 220pt | focused + ±2 (5 cards) | 22° |

Geometry check — iPhone portrait (393×852pt): radius 130 + card half-
width 40 = 170pt inset from right; cards span vertically across ~2 ×
130 × sin(24°) ≈ 106pt + card height ≈ 216pt total — comfortable. iPad
portrait (810×1080pt): radius 220 + card width 130 = 350pt inset; cards
in landscape iPhone (852×393pt): smaller radius keeps the focused card
near vertical center with the off-focus cards still on-screen.

#### Reusing `ArcSwitcherModel`

The pure-Swift model in `ArcSwitcherModel.swift` already has the math
for angular layout, scale/opacity falloff, and float-index focusing.
Keep it. Changes:

- Add `visibleHalfWindow` as a parameter instead of a static constant
  (1 on compact, 2 on regular).
- Add `angleStepDegrees` as a parameter (24° / 22°).
- Add `radius`, `maxScale`, `minScale`, `edgeOpacity` as parameters.
- The summon-and-release model means `baseIndex` is set at summon time
  and `focusedIndex` is driven by the *cumulative* drag since summon —
  not by the original continuous-drag delta. Add a `setFocus(float:)`
  for direct manipulation by tap-on-off-focus-card.

Model methods stay pure; testability preserved.

#### Interaction details

- **Tap on focused card** is treated as commit-to-current (no-op switch
  + dismiss). Avoids "I tapped to dismiss but my session changed".
- **Tap on off-focus card** animates the focus to that card over 0.18s
  spring **and then** commits. Single user action, no second tap.
- **During browse**, a long vertical drag past visible-window edges
  smooth-scrolls more sessions into view (arc keeps rotating
  beyond ±2). No hard clamp until literally hitting the last session.
- **Holding still while focused** for 600ms triggers a subtle
  "ready-to-commit" pulse on the focused card (scale 1.4 → 1.45 → 1.4)
  — discoverability for "you can release and tap now".

The existing left-side ⇆ swap button (§ 7) stays untouched and
complements this: ⇆ is the **fast path** (single tap → ping-pong to
previous), this switcher is the **browse path** (visual identify →
pick any).

#### Out-of-scope edges

- Card reordering by drag (e.g. dragging tmux-3 above tmux-1) — useful
  but not v1; current `activationOrder` shows insertion order.
- "Close session" gesture in the switcher (swipe-up-on-card). v2.
- Snapshot-on-cold-close persistence (so cold sessions show what they
  *used to* look like). v2.

| File | Change |
|---|---|
| `Models/AppState.swift` | Add `inputModes: [WarmKey: InputMode]` + `inputMode(for:)`, `toggleInputMode(for:)`. Default-resolves per session type. Add `previousActiveKey: WarmKey?`, populate in `enter(_:)`, expose `swapToPrevious()`. Clear it on `deactivate` / `killSession` / `removeDirectShell` when the dead key matches. |
| `Views/TerminalHostView.swift` (setup) | Configure SwiftTerm's internal scrollback buffer to 10,000 lines during `TerminalView` init. |
| `Views/TerminalHostView.swift` | Drop `NoFocusTerminalView`. New `directInputActive` binding drives `canBecomeFirstResponder`, `isScrollEnabled`, `pan` recognizer touch-count, two-finger pan recognizer wiring. |
| `Views/InputBar.swift` | Long-press on keyboard toggle button → `appState.toggleInputMode(...)`. When mode is `.direct`: hide text field + trailing-send entirely; move `specialKeysRow` into the middle slot of a single-row layout. Mic stays but routes dictated bytes directly to PTY. Buffered mode unchanged. |
| `Views/DrawerListView.swift` | Auto-collapse `CapsuleTitleBar` when `keyboard.height > 0`. Drop `ScrollbackWheelOverlay` reference. |
| `Views/ScrollbackWheelOverlay.swift` | **Delete.** |
| `Views/TerminalScrollHaptics.swift` | **New.** UIScrollViewDelegate proxy that converts `contentOffset` changes into row-tick + velocity-tier haptics. Attaches to the underlying `TerminalView`. |
| `Views/TmuxOlderHistoryPill.swift` | **New.** Top-of-terminal overlay that appears when `contentOffset.y ≤ 0` in a tmux session; tap loads ~1000 more lines via `capture-pane`. |
| `Networking/TerminalSession.swift` | `fetchOlderHistory(lines:)` — calls `tmux capture-pane -p -S -<start> -E -<end>` and emits the bytes into the existing `onBytes` stream so SwiftTerm renders them at the top of its buffer. |
| `Views/SettingsView.swift` | New section "Snippets & Macros" with the four entry templates (Snippet / Tmux Prefix / Ctrl combo / Raw bytes). |
| `Views/CapsuleTitleBar.swift` | Add a leading-side `⇆` button bound to `swapToPrevious()`. Visible only when `previousActiveKey` is set + warm. Same `.commit` haptic + same 32×32 hit target as the trailing popup button. |
| `Views/ArcSwitcherOverlay.swift` | Major rewrite per § 8: phase model (summon / browse / commit / cancel), one-finger horizontal-swipe summon, hands-off browse, tap-to-commit. Backdrop dim with stagger animation. |
| `Views/ArcSwitcherModel.swift` | Parameterize `visibleHalfWindow`, `angleStepDegrees`, `radius`, `maxScale`, `minScale`, `edgeOpacity` (move from static constants to instance fields driven by size class). Add `setFocus(float:)` for direct off-focus-card-tap manipulation. Existing pure-Swift tests adjusted; math unchanged. |
| `Views/TerminalThumbnailView.swift` | **New.** UIViewRepresentable that reads `SwiftTerm.Terminal.buffer` and renders the last N lines at 5pt Menlo into a fixed-size box. Listens on the session's `onBytes` for invalidation, coalesced at 60ms. |

## Out of Scope (v1)

- One-finger text selection in the terminal (Blink-style copy mode UI).
  SwiftTerm has the primitive; the polished UI is its own design.
- Pinch-to-zoom font scaling.
- Hardware-keyboard Cmd-shortcut layer.
- Core Haptics continuous texture (Phase 2, captured above).
- iPad split-input/display-page layout. Rejected during brainstorming.

## Testing

- **Unit:** `AppState.inputMode(for:)` default-resolution + toggle
  semantics; `CustomKey` encoder for snippet/Tmux-prefix/Ctrl-combo/raw
  templates; `previousActiveKey` ping-pong invariant across two
  `enter()` calls, and that it's cleared on `deactivate` of the
  target; `ArcSwitcherModel` math with parameterized radius / visible
  window / angle step matches expected positions and scales (extend
  existing `ArcSwitcherModelTests`).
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
