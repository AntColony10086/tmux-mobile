# Drawer-style session UI

## Goal

Replace the current "tap row → push new full-screen view" (WeChat-style) navigation with an in-place drawer expansion. Tapping a session row lifts its name to a pinned position at the top of the screen, expands the live terminal directly under it, and reveals the InputBar at the bottom — without ever leaving the list. Tapping the floated title closes the drawer and restores the list view exactly as it was.

## Non-goals

- Not changing the behavior of any individual piece (InputBar, terminal rendering, ArcSwitcher, ScrollbackWheel, warm pool, voice input).
- Not changing the `AppState` contract (`activeTerminalId`, `expandSession`, `collapseSession`, warm pool).
- Not adding new gestures beyond what already exists.
- Not adding any new close affordance (chevron / drag handle / swipe-down). The whole 44pt title bar is the close target; that's it.
- Not making the InputBar persistent in the list state.

## Visual model

Two states, driven by `appState.activeTerminalId`.

### List state (`activeTerminalId == nil`)

- **Top:** existing list header — `Sessions` largeTitle + `＋` button + `⚙` button.
- **Body:** vertical scrollable list of `SessionRow`s (existing layout: name + `person.fill` if attached + `Nw` capsule + warm dot + chevron).
- **Bottom:** **no InputBar** (hidden).

### Drawer state (`activeTerminalId != nil`)

- **Top:** 44pt bar (immediately below the top safe area) with the active session's **name centered**, nothing else — no back button, no Done button, no windows count, no attached indicator, no chevron. Whole bar is one tap target; tap → `appState.collapseSession()`.
- **Middle:** live terminal (`TerminalHostView` from warm pool, in a ZStack so warm peers stay alive at opacity 0). `ArcSwitcherOverlay` on the left edge; `ScrollbackWheelOverlay` on the right edge.
- **Bottom:** `InputBar` (existing component, unchanged).

The drawer state's layout is the same as today's `TerminalScreen` except: the top bar is centered-name-only instead of `← name … Done`.

## Transitions

Single source of truth: `appState.activeTerminalId`. All animations triggered by changes to it under the existing `spring(response: 0.45, dampingFraction: 0.85)`.

### Opening drawer (tap row → `expandSession(id)`)

- Selected row's name `Text` morphs to the top-pinned position via `matchedGeometryEffect(id: session.id, in: drawerNS)`. Source = row's name; destination = centered title bar.
- List header + every row **above** the selected one: `.offset(y: -<height above>)` + `.opacity(0)`, animating off-screen upward.
- Every row **below** the selected one: `.offset(y: +<height below>)` + `.opacity(0)`, animating off-screen downward.
- Selected row's residual content (windows count capsule, attached icon, warm dot, chevron) fades to `opacity(0)`; row collapses to zero height.
- Terminal area: warm `TerminalHostView` was already running at opacity 0 — flips to opacity 1.
- `InputBar` enters via `.transition(.move(edge: .bottom))`.
- Pinned title bar's background fades in (the name itself geometry-matches from the row).

### Closing drawer (tap pinned title → `collapseSession()`)

- Exact reverse of opening. matchedGeometry sends the name back to its row; rows slide back into their original positions; terminal opacity returns to 0; InputBar slides down out of view; pinned-bar background fades out.
- Scroll position of the list is preserved (rows live in a single `List`; we never tear it down).

### Switching session while drawer is open (ArcSwitcher swipe)

- `activeTerminalId` flips from one warm id to another.
- Terminal: ZStack opacity swaps between warm peers (existing behavior).
- Pinned title text: animates to the new name (matchedGeometry destination updates).
- The drawer frame itself does NOT close/re-open. Only the *contents* change.

## Architecture

### New file

- **`Views/DrawerListView.swift`** — replaces both the current `ListView` and `TerminalScreen`. Owns:
  - the `@Namespace` for matchedGeometry,
  - the list of `SessionRow`s with their offset/opacity bindings keyed off `activeTerminalId`,
  - the pinned title bar,
  - the warm-pool `TerminalHostView` ZStack,
  - `InputBar`,
  - `ArcSwitcherOverlay` and `ScrollbackWheelOverlay` overlays,
  - the `@StateObject KeyboardObserver` and the bottom-padding / keyboard-avoidance hookup that today lives in `TerminalScreen`.
- `SessionRow` and `NameInputSheet` move into `DrawerListView.swift` (they have no other consumer).

### Modified files

- **`ContentView.swift`** — change `ListView()` to `DrawerListView()`. Nothing else.

### Deleted files

- **`Views/TerminalHeader.swift`** — entirely gone. The pinned 44pt centered-name bar is a few lines inline in `DrawerListView`.
- **`Views/ListView.swift`** — subsumed by `DrawerListView`.
- **`Views/TerminalScreen.swift`** — subsumed by `DrawerListView`.

### Untouched

- `Models/`, `Networking/`, `Storage/`, `Voice/` — no change.
- `AppState.expandSession`, `AppState.collapseSession`, `activeTerminalId`, warm pool, `warmOrder`, `warmTerminals` — unchanged.
- `InputBar.swift`, `InputTextView.swift`, `TerminalHostView.swift`, `ArcSwitcherOverlay.swift`, `ArcSwitcherModel.swift`, `ScrollbackWheelOverlay.swift`, `ConnectionStatusBar.swift`, `SettingsView.swift` — unchanged.
- `KeyboardObserver` class — stays where it currently lives (in `InputBar.swift`); only the *consumer* moves into `DrawerListView`.

## Implementation notes

- Use `matchedGeometryEffect(id: session.id, in: drawerNS)` on the row's name `Text` (source) and on the pinned title bar's name `Text` (destination). Only one of the two is rendered at a time based on `activeTerminalId`; SwiftUI animates between them.
- The list uses SwiftUI `List` today. Animating row offsets inside a `List` is fragile. The expected change is to migrate the list body to `ScrollView { LazyVStack }` for full control over per-row offsets and opacities. Try `List` first only if it visibly animates clean per-row offsets in iOS 18+; otherwise migrate.
- Migrating to `LazyVStack` means reimplementing what `List` gives for free:
  - `.swipeActions` (rename / kill / close warm) — needs a custom drag gesture or a long-press context menu fallback.
  - `.refreshable` (pull-to-refresh) — `ScrollView` supports `.refreshable` directly; should drop in.
  - Row separators — optional thin `Divider()` between rows.
- "Off-screen distance" for above/below rows: use a constant safely larger than screen height (e.g., `UIScreen.main.bounds.height`) rather than measuring. Cheaper and visually identical.

## Manual test plan

1. Tap a row → drawer expands; selected name lands centered at top; InputBar appears at bottom; ArcSwitcher / ScrollbackWheel still work.
2. Tap the floated title → drawer collapses; list restored at original scroll position; InputBar gone.
3. With drawer open, swipe ArcSwitcher → swaps session without closing drawer; title text changes; warm content swap is instant.
4. With drawer open, swipe ScrollbackWheel → scrolls active terminal.
5. Open drawer, type into InputBar (don't send), close drawer, reopen same session → text is preserved (already true; `inputText` is on `AppState`).
6. Cold tap on a never-attached session → drawer opens immediately; terminal warms in place (no regression vs current).
7. Rename a session via swipe action → name updates in both the list row and (if drawer is open on it) the pinned title.
8. Open drawer → soft keyboard → InputBar rides above keyboard (KeyboardObserver still hooked up).
9. Tap top-row session → drawer opens with no rows-above-to-slide-up.
10. Tap bottom-row session → drawer opens with no rows-below-to-slide-down.
