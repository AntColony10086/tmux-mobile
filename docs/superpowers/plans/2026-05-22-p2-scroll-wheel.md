# P2 — Right-Edge Scroll Wheel Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the rejected `ScrollbackWheelOverlay` (left-edge hold-and-drag ruler that sends tmux copy-mode commands per line) with a one-handed right-edge `ScrollWheelOverlay`. The new wheel is summoned by a swipe-in gesture, allows hands-off interaction, drives `SwiftTerm.TerminalView.contentOffset` for smooth local-buffer scrolling, has velocity-adaptive line/pt mapping, inertia, tap-to-jump, and dense haptics. tmux sessions get a "↑ Load older history" pill at buffer top that batches `capture-pane` over SSH.

**Architecture:** SwiftTerm's local scrollback buffer is bumped to 10,000 lines so the wheel's primary surface is the local buffer (instant scroll, no SSH round-trips). The wheel summons via a right-edge `UIScreenEdgePanGestureRecognizer`-style threshold, then the user drags vertically anywhere on the 56pt-wide strip to scroll. Pure-Swift `ScrollWheelMath` struct holds the velocity classification + line-per-pt mapping for unit testing. Inertia is a `Timer`-driven decay loop. tmux older-history is a separate code path triggered by the pill.

**Tech Stack:** SwiftUI (iOS 17+), SwiftTerm (`TerminalView`'s UIScrollView base + `Terminal.options.scrollback`), `UIImpactFeedbackGenerator` / `UISelectionFeedbackGenerator` / `UINotificationFeedbackGenerator`, Citadel SFTP/SSH (existing client via tmux `capture-pane`). Build via `xcodegen` → `xcodebuild`.

**Spec:** [`docs/superpowers/specs/2026-05-21-mobile-input-and-scroll-design.md`](../specs/2026-05-21-mobile-input-and-scroll-design.md) — sections § 2 (scroll wheel) and the relevant rows of § 6 (haptics).

**Depends on:** P1 (`feature/ssh-direct-terminal` HEAD after commit `f7e0c0b`).

---

## File Structure

**Created:**
- `ios/TmuxMobile/Views/ScrollWheelOverlay.swift` — the SwiftUI overlay: summon/dismiss state, vertical drag with velocity tracking, inertia loop, tap-to-jump, position thumb, headroom labels, knurled-tick visual, haptics integration. Lives in its own file because it owns substantial gesture state.
- `ios/TmuxMobile/Views/ScrollWheelMath.swift` — pure-Swift struct holding the velocity tiers and line-per-pt mapping. Decoupled for unit testing.
- `ios/TmuxMobile/Views/TmuxOlderHistoryPill.swift` — small top-of-terminal pill ("↑ Load older history") shown when the wheel reaches the local buffer top in a tmux session.
- `ios/TmuxMobileTests/ScrollWheelMathTests.swift` — unit tests for velocity-tier classification + line-per-pt math + inertia decay.

**Modified:**
- `ios/TmuxMobile/Views/TerminalHostView.swift` — set `isScrollEnabled = true` (keep `panGestureRecognizer.isEnabled = false` so direct one-finger pan still doesn't scroll). Configure SwiftTerm's `Terminal.options.scrollback` to 10,000 lines during init (verify the actual API name on SwiftTerm).
- `ios/TmuxMobile/Networking/TerminalSession.swift` — add `func fetchOlderHistory(lines: Int) async` that runs `tmux capture-pane -p -S -<offset>` and feeds the bytes into the existing `onBytes` callback.
- `ios/TmuxMobile/Views/DrawerListView.swift` — replace `ScrollbackWheelOverlay()` with `ScrollWheelOverlay()` in the overlay layer. Add `TmuxOlderHistoryPill` as a conditional top overlay on the terminal area when in tmux mode.

**Deleted:**
- `ios/TmuxMobile/Views/ScrollbackWheelOverlay.swift` — the old left-edge hold-and-drag ruler.
- `ios/TmuxMobileTests/*` (none of the existing tests touch ScrollbackWheelOverlay, so no deletions here).

**Untouched in P2** (changes deferred to later plans):
- `Views/ArcSwitcherOverlay.swift`, `ArcSwitcherModel.swift` — still present, removed in P3.
- `Views/InputTextView.swift` — still orphaned, deletion deferred.
- `AppState.inputText`, `sendInputToActiveTerminal`, `ConnectionConfig.autoEnter` — dead code, cleanup in P5.

---

## Build & Test Commands

```bash
# Regenerate project after adding/removing files:
cd /Users/ant/apple/ios && xcodegen generate

# Compile check (preferred fast):
/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift build \
  --triple arm64-apple-ios17.0-simulator

# Full build:
xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' build

# Tests:
xcodebuild test -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17'

# Run just the new math tests:
xcodebuild test -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -only-testing:TmuxMobileTests/ScrollWheelMathTests
```

If iPhone 17 simulator is unavailable, use the latest installed iPhone simulator name (`xcrun simctl list devices | grep iPhone`).

---

## Tasks

### Task 1: SwiftTerm scrollback buffer to 10,000 lines + enable isScrollEnabled

**Files:**
- Modify: `ios/TmuxMobile/Views/TerminalHostView.swift`

Set the SwiftTerm-owned scrollback to 10,000 lines so the wheel's primary surface is rich. Keep `panGestureRecognizer.isEnabled = false` (no direct one-finger pan) but flip `isScrollEnabled = true` so the wheel can drive `contentOffset` programmatically.

- [ ] **Step 1: Check the SwiftTerm scrollback API name**

```bash
grep -rn "scrollback\|setHistorySize\|historyLimit\|maxHistory" \
  ~/Library/Developer/Xcode/DerivedData/TmuxMobile-*/SourcePackages/checkouts/SwiftTerm/Sources/SwiftTerm/*.swift 2>/dev/null | head -20
```

Look for a method/property on `SwiftTerm.Terminal` that sets the scrollback line limit. Likely candidates: `Terminal.options.scrollback`, `setHistorySize(_:)`, or `Terminal.maxHistory`. Record the correct identifier.

If the SwiftTerm sources aren't present under DerivedData, fall back to GitHub: open `https://github.com/migueldeicaza/SwiftTerm/blob/main/Sources/SwiftTerm/Terminal.swift` and grep for "scrollback".

If the API doesn't exist as a settable property, fall back to leaving the SwiftTerm default scrollback in place and record this as DONE_WITH_CONCERNS — the local buffer will be smaller than 10,000 lines, the tmux pill becomes more frequent, no functional break.

- [ ] **Step 2: Modify `makeUIView` in `TerminalHostView.swift`**

Find the existing block:

```swift
view.isScrollEnabled = false
view.panGestureRecognizer.isEnabled = false
```

Change to:

```swift
view.isScrollEnabled = true
view.panGestureRecognizer.isEnabled = false   // wheel drives contentOffset; no direct pan
```

Below that, before the `context.coordinator.session = session` line, add the scrollback configuration. Use whatever API name you confirmed in Step 1. Example (verify exact spelling):

```swift
// 10,000-line local buffer so the right-edge wheel (§ 2) can do
// most scrollback locally without round-tripping to tmux.
view.getTerminal().setHistorySize(10_000)
```

If the API is a property instead, e.g. `view.getTerminal().options.scrollback = 10_000`, use that form. **Verify the call compiles** — if it doesn't, fall back to the API you found in Step 1.

- [ ] **Step 3: Compile-check**

```bash
cd /Users/ant/apple/ios
xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' build 2>&1 | tail -5
```

Expected: `** BUILD SUCCEEDED **`.

- [ ] **Step 4: Commit**

```bash
git add ios/TmuxMobile/Views/TerminalHostView.swift
git commit -m "ios: TerminalHostView — 10k scrollback + enable isScrollEnabled

Per spec § 2: SwiftTerm's local buffer is the primary scroll surface;
the wheel drives contentOffset programmatically. Direct one-finger pan
on the terminal stays disabled (panGestureRecognizer.isEnabled = false)
so the wheel is the only scroll input.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

### Task 2: Add ScrollWheelMath pure-Swift struct + unit tests

**Files:**
- Create: `ios/TmuxMobile/Views/ScrollWheelMath.swift`
- Create: `ios/TmuxMobileTests/ScrollWheelMathTests.swift`

Pure model for the wheel's velocity-tier classification and line-per-pt mapping. Decoupled from SwiftUI so it can be unit-tested without simulator gestures.

- [ ] **Step 1: Write the failing tests first**

Create `ios/TmuxMobileTests/ScrollWheelMathTests.swift`:

```swift
import XCTest
@testable import TmuxMobile

final class ScrollWheelMathTests: XCTestCase {

    func testVelocityTierSlow() {
        XCTAssertEqual(ScrollWheelMath.velocityTier(absVelocity: 0), .slow)
        XCTAssertEqual(ScrollWheelMath.velocityTier(absVelocity: 50), .slow)
        XCTAssertEqual(ScrollWheelMath.velocityTier(absVelocity: 80), .slow)
    }

    func testVelocityTierMedium() {
        XCTAssertEqual(ScrollWheelMath.velocityTier(absVelocity: 80.1), .medium)
        XCTAssertEqual(ScrollWheelMath.velocityTier(absVelocity: 150), .medium)
        XCTAssertEqual(ScrollWheelMath.velocityTier(absVelocity: 200), .medium)
    }

    func testVelocityTierFast() {
        XCTAssertEqual(ScrollWheelMath.velocityTier(absVelocity: 200.1), .fast)
        XCTAssertEqual(ScrollWheelMath.velocityTier(absVelocity: 500), .fast)
        XCTAssertEqual(ScrollWheelMath.velocityTier(absVelocity: 10_000), .fast)
    }

    func testLinesPerPointPerTier() {
        // Slow: 20pt per line  -> 0.05 lines/pt
        XCTAssertEqual(ScrollWheelMath.linesPerPoint(for: .slow), 1.0 / 20.0, accuracy: 1e-9)
        // Medium: 12pt per line -> 0.0833 lines/pt
        XCTAssertEqual(ScrollWheelMath.linesPerPoint(for: .medium), 1.0 / 12.0, accuracy: 1e-9)
        // Fast: 6pt per line   -> 0.1667 lines/pt
        XCTAssertEqual(ScrollWheelMath.linesPerPoint(for: .fast), 1.0 / 6.0, accuracy: 1e-9)
    }

    func testLinesForDeltaSlow() {
        // 100pt at slow velocity = 5 lines
        let lines = ScrollWheelMath.lines(forFingerDelta: 100, velocity: 50)
        XCTAssertEqual(lines, 5.0, accuracy: 1e-6)
    }

    func testLinesForDeltaFast() {
        // 100pt at fast velocity = ~16.67 lines
        let lines = ScrollWheelMath.lines(forFingerDelta: 100, velocity: 500)
        XCTAssertEqual(lines, 100.0 / 6.0, accuracy: 1e-6)
    }

    func testInertiaDecayMonotonic() {
        // Velocity must decrease over time
        let v0 = 500.0
        let v1 = ScrollWheelMath.inertiaVelocity(initial: v0, elapsed: 0.1)
        let v2 = ScrollWheelMath.inertiaVelocity(initial: v0, elapsed: 0.5)
        let v3 = ScrollWheelMath.inertiaVelocity(initial: v0, elapsed: 1.0)
        XCTAssertGreaterThan(v0, v1)
        XCTAssertGreaterThan(v1, v2)
        XCTAssertGreaterThan(v2, v3)
    }

    func testInertiaDecayApproachesZero() {
        // After max decay window (~1.4s), velocity is near zero
        let v = ScrollWheelMath.inertiaVelocity(initial: 500, elapsed: 1.4)
        XCTAssertLessThan(abs(v), 5.0)  // within 5 pt/s of zero
    }

    func testInertiaCapsAtMax() {
        // Max inertia is 40 lines/sec; convert to pt/sec for input.
        // Cap should kick in for very high initial velocities.
        let v = ScrollWheelMath.inertiaVelocity(initial: 10_000, elapsed: 0)
        // 40 lines/sec * 6pt/line (fast tier) = 240 pt/sec ceiling
        XCTAssertLessThanOrEqual(abs(v), 240.0 + 1e-6)
    }
}
```

- [ ] **Step 2: Create the failing module reference**

Create `ios/TmuxMobile/Views/ScrollWheelMath.swift` with an empty stub so the test compiles:

```swift
import CoreGraphics
import Foundation

struct ScrollWheelMath { }
```

- [ ] **Step 3: Regenerate Xcode project**

```bash
cd /Users/ant/apple/ios && xcodegen generate
```

- [ ] **Step 4: Run tests, verify they fail**

```bash
xcodebuild test -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -only-testing:TmuxMobileTests/ScrollWheelMathTests 2>&1 | tail -20
```

Expected: FAIL (every test, since ScrollWheelMath is empty).

- [ ] **Step 5: Implement ScrollWheelMath**

Replace the stub `ScrollWheelMath.swift` content with:

```swift
import CoreGraphics
import Foundation

/// Pure model for the right-edge scroll wheel (§ 2) — velocity-tier
/// classification, line-per-point mapping, and inertia decay. No
/// SwiftUI / UIKit dependencies; fully unit-testable.
struct ScrollWheelMath {

    enum VelocityTier {
        case slow      // ≤ 80 pt/s
        case medium    // 80 – 200 pt/s
        case fast      // > 200 pt/s
    }

    // MARK: Velocity tier thresholds

    static let slowMax: CGFloat = 80
    static let mediumMax: CGFloat = 200

    static func velocityTier(absVelocity: CGFloat) -> VelocityTier {
        if absVelocity <= slowMax { return .slow }
        if absVelocity <= mediumMax { return .medium }
        return .fast
    }

    // MARK: Line-per-point mapping (pt of finger movement per line)

    static func pointsPerLine(for tier: VelocityTier) -> CGFloat {
        switch tier {
        case .slow:   return 20
        case .medium: return 12
        case .fast:   return 6
        }
    }

    static func linesPerPoint(for tier: VelocityTier) -> CGFloat {
        1 / pointsPerLine(for: tier)
    }

    /// Number of lines scrolled for a given finger delta at the given
    /// instantaneous velocity. Sign of returned value matches sign of
    /// `fingerDelta` (positive delta → positive lines, i.e. scroll down).
    static func lines(forFingerDelta delta: CGFloat, velocity: CGFloat) -> CGFloat {
        let tier = velocityTier(absVelocity: abs(velocity))
        return delta * linesPerPoint(for: tier)
    }

    // MARK: Inertia decay

    /// Maximum scroll velocity during inertia in lines/sec — caps how
    /// fast inertia can throw the wheel.
    static let inertiaMaxLinesPerSec: CGFloat = 40

    /// Compute scaled initial velocity that respects the inertia cap.
    /// We cap in pt/sec terms using the "fast tier" pt-per-line (6pt),
    /// since that's the densest scroll mode the inertia would use.
    private static func cappedInitial(_ initial: CGFloat) -> CGFloat {
        let sign: CGFloat = initial >= 0 ? 1 : -1
        let cap = inertiaMaxLinesPerSec * pointsPerLine(for: .fast)  // 240 pt/s
        return sign * min(abs(initial), cap)
    }

    /// Log-decaying inertia: v(t) = v0 * exp(-decayRate * t).
    /// `decayRate = 3.0` gives a settling envelope of ~1.4s before v
    /// drops below ~1% of v0.
    static let inertiaDecayRate: CGFloat = 3.0

    static func inertiaVelocity(initial: CGFloat, elapsed: TimeInterval) -> CGFloat {
        let v0 = cappedInitial(initial)
        return v0 * CGFloat(exp(-Double(inertiaDecayRate) * elapsed))
    }
}
```

- [ ] **Step 6: Run tests, verify they pass**

```bash
xcodebuild test -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -only-testing:TmuxMobileTests/ScrollWheelMathTests 2>&1 | tail -10
```

Expected: all 8 tests pass.

- [ ] **Step 7: Commit**

```bash
git add ios/TmuxMobile/Views/ScrollWheelMath.swift \
        ios/TmuxMobileTests/ScrollWheelMathTests.swift \
        ios/TmuxMobile.xcodeproj
git commit -m "ios: ScrollWheelMath — velocity tiers, line mapping, inertia decay

Pure-Swift model for the right-edge scroll wheel (§ 2). Decoupled from
SwiftUI for unit testing. 8 unit tests cover tier classification,
lines-per-point mapping, monotonic inertia decay, and the 40 lines/sec
inertia cap.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

### Task 3: TerminalSession.fetchOlderHistory for tmux capture-pane batch

**Files:**
- Modify: `ios/TmuxMobile/Networking/TerminalSession.swift`

When the wheel reaches the top of the local buffer in a tmux session, the user can tap a pill to load more older history via `tmux capture-pane -p -S -<offset> -E -<endOffset>`. Add the SSH-side method now; the pill (Task 8) consumes it.

- [ ] **Step 1: Read existing tmux command plumbing**

```bash
grep -n "capture-pane\|tmux " ios/TmuxMobile/Networking/SSHTmuxClient.swift | head -20
grep -n "class TerminalSession\|tmuxSessionId\|isTmux" ios/TmuxMobile/Networking/TerminalSession.swift | head -10
```

Identify (a) how existing tmux commands are issued (likely via `SSHTmuxClient` or a similar wrapper), (b) whether `TerminalSession` knows its `tmuxSessionId` when applicable.

- [ ] **Step 2: Add fetchOlderHistory method**

In `TerminalSession.swift`, add (near other public methods):

```swift
/// Fetch `lines` older scrollback lines for this tmux session and
/// feed them into the existing `onBytes` stream so SwiftTerm prepends
/// them to its buffer.
///
/// `offset` is how many lines back from the current local-buffer top
/// to start fetching. Passes `tmux capture-pane -p -S -<offset+lines>
/// -E -<offset>` and the result is fed via `onBytes`.
///
/// No-op for direct shells (no remote history exists).
/// Spec § 2 (tmux older-history pill).
func fetchOlderHistory(lines: Int, offsetFromTop: Int = 0) async {
    guard isTmux, let tmuxId = tmuxSessionId else { return }
    let startOffset = offsetFromTop + lines
    let endOffset = offsetFromTop
    do {
        let bytes = try await client.captureOlderPane(
            sessionId: tmuxId,
            startOffset: startOffset,
            endOffset: endOffset
        )
        await MainActor.run {
            onBytes?(Data(bytes))
        }
    } catch {
        // Silently bail; the pill can be re-tapped if it failed.
        // A future enhancement could surface a toast.
    }
}
```

Adjust property names (`isTmux`, `tmuxSessionId`, `client`) to whatever the actual `TerminalSession` exposes. If `TerminalSession` doesn't already know if it's tmux, derive it from how it was constructed.

- [ ] **Step 3: Add the SSH-side helper**

In `ios/TmuxMobile/Networking/SSHTmuxClient.swift`, add a method:

```swift
/// Capture older tmux pane history. `startOffset` is the upper bound
/// (negative lines from current top), `endOffset` the lower bound.
/// Spec § 2 — used by the older-history pill.
func captureOlderPane(sessionId: Int, startOffset: Int, endOffset: Int) async throws -> [UInt8] {
    let cmd = "tmux capture-pane -p -t \(sessionId) -S -\(startOffset) -E -\(endOffset)"
    return try await runShellCapturingBytes(cmd)
}
```

If `SSHTmuxClient` doesn't have a `runShellCapturingBytes` (or equivalent that returns bytes from a one-shot command), look at how `paneCurrentPath` is implemented and follow the same shape. Don't invent a new SSH primitive — reuse what's there.

- [ ] **Step 4: Compile-check**

```bash
cd /Users/ant/apple/ios
xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' build 2>&1 | tail -5
```

Expected: BUILD SUCCEEDED.

- [ ] **Step 5: Commit**

```bash
git add ios/TmuxMobile/Networking/TerminalSession.swift ios/TmuxMobile/Networking/SSHTmuxClient.swift
git commit -m "ios: TerminalSession — fetchOlderHistory for tmux capture-pane

Per spec § 2: the scroll wheel's older-history pill calls
fetchOlderHistory(lines:offsetFromTop:) to batch-pull older lines via
tmux capture-pane. Bytes are fed into the existing onBytes stream so
SwiftTerm prepends them to its local buffer.

No-op for direct shells.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

### Task 4: ScrollWheelOverlay skeleton — summon, appearance, dismiss

**Files:**
- Create: `ios/TmuxMobile/Views/ScrollWheelOverlay.swift`

Build the overlay's structure: summon via right-edge swipe-left, render the 56pt vertical strip with knurled ticks and material backdrop, dismiss via reverse swipe / outside tap / 4s idle. No actual scrolling logic yet (that's Task 5).

- [ ] **Step 1: Create the file**

```swift
import SwiftUI
import UIKit

/// Right-edge-summoned vertical scroll wheel (§ 2). Replaces the
/// rejected `ScrollbackWheelOverlay`. Summon → drag → release with
/// inertia; tap-to-jump; dismiss on outside tap, reverse swipe, or 4s
/// idle. Drives `contentOffset` of the active SwiftTerm view.
///
/// This task (T4) introduces the skeleton: summon detection, the
/// vertical strip visual, dismiss. Drag/inertia/labels come in T5–T7.
struct ScrollWheelOverlay: View {
    @Environment(AppState.self) private var appState

    /// Touch must start within this many points of the right edge to
    /// engage the summon gesture.
    static let edgeWidth: CGFloat = 24
    /// Horizontal motion needed past `edgeWidth` to commit to summon.
    static let summonThreshold: CGFloat = 40
    /// Wheel strip width.
    static let stripWidth: CGFloat = 56
    /// Auto-dismiss timeout after the user lifts the finger.
    static let idleDismissSeconds: TimeInterval = 4

    @State private var isSummoned: Bool = false
    @State private var summonAnchor: CGPoint? = nil

    /// Idle-dismiss work item. Cancelled and rescheduled on every
    /// gesture event; fires once after `idleDismissSeconds` of quiet.
    @State private var idleDismissTask: Task<Void, Never>? = nil

    var body: some View {
        ZStack(alignment: .trailing) {
            if isSummoned {
                Color.black.opacity(0.2)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { dismiss() }
                    .transition(.opacity)

                wheelStrip
                    .transition(.move(edge: .trailing))
            }
        }
        .animation(.spring(response: 0.22, dampingFraction: 0.85), value: isSummoned)
        .overlay(alignment: .trailing) {
            // Invisible right-edge strip that detects the summon
            // gesture. Always present (regardless of isSummoned) so the
            // user can re-summon after dismissing.
            edgeSummonStrip
        }
    }

    @ViewBuilder
    private var edgeSummonStrip: some View {
        GeometryReader { geo in
            Color.clear
                .frame(width: Self.edgeWidth, height: geo.size.height * 0.7)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .global)
                        .onChanged { value in
                            handleEdgeDrag(value: value)
                        }
                )
                .frame(maxHeight: .infinity)
        }
        .frame(width: Self.edgeWidth)
    }

    @ViewBuilder
    private var wheelStrip: some View {
        GeometryReader { geo in
            let h = geo.size.height * 0.7
            let stripY = (geo.size.height - h) / 2
            ZStack {
                // Knurled tick marks — every 7pt vertically.
                ForEach(0..<Int(h / 7), id: \.self) { i in
                    Rectangle()
                        .fill(Color.gray.opacity(0.35))
                        .frame(width: 14, height: 1)
                        .offset(y: CGFloat(i) * 7 - h / 2 + 3.5)
                }
            }
            .frame(width: Self.stripWidth, height: h)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 28))
            .overlay(RoundedRectangle(cornerRadius: 28)
                .stroke(Color.white.opacity(0.06), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.2), radius: 10, x: -4)
            .padding(.trailing, 4)
            .position(x: geo.size.width - Self.stripWidth / 2 - 4, y: stripY + h / 2)
        }
    }

    // MARK: Gesture handling

    private func handleEdgeDrag(value: DragGesture.Value) {
        // Summon when the gesture starts at the right edge and the
        // finger moves leftward past summonThreshold.
        let dx = value.translation.width
        guard !isSummoned else {
            // Reverse-swipe-to-dismiss while summoned: rightward motion
            // past summonThreshold on the same edge zone.
            if dx > Self.summonThreshold { dismiss() }
            return
        }
        if dx < -Self.summonThreshold {
            isSummoned = true
            Haptics.commit()  // .medium impact (will be refined in T7)
            scheduleIdleDismiss()
        }
    }

    private func dismiss() {
        guard isSummoned else { return }
        isSummoned = false
        idleDismissTask?.cancel()
        idleDismissTask = nil
        Haptics.tap()  // .soft on dismiss (T7 will refine)
    }

    private func scheduleIdleDismiss() {
        idleDismissTask?.cancel()
        idleDismissTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(Self.idleDismissSeconds))
            if !Task.isCancelled { dismiss() }
        }
    }
}
```

- [ ] **Step 2: Regenerate Xcode project**

```bash
cd /Users/ant/apple/ios && xcodegen generate
```

- [ ] **Step 3: Compile-check**

```bash
xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' build 2>&1 | tail -5
```

Expected: BUILD SUCCEEDED.

- [ ] **Step 4: Commit**

```bash
git add ios/TmuxMobile/Views/ScrollWheelOverlay.swift ios/TmuxMobile.xcodeproj
git commit -m "ios: ScrollWheelOverlay skeleton — summon, strip visual, dismiss

Per spec § 2 skeleton: right-edge swipe-in summons a 56pt vertical
knurled-tick strip; reverse-swipe / outside-tap / 4s idle dismisses.
No drag/scroll logic yet — drives nothing yet. T5 adds scrolling.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

### Task 5: ScrollWheelOverlay — drag to scroll + velocity-adaptive mapping + inertia

**Files:**
- Modify: `ios/TmuxMobile/Views/ScrollWheelOverlay.swift`
- Modify: `ios/TmuxMobile/Networking/TerminalSession.swift` (add `terminalViewRef`)
- Modify: `ios/TmuxMobile/Views/TerminalHostView.swift` (register the view ref on the session)

Wire the drag → contentOffset. Use ScrollWheelMath for velocity-adaptive line-per-pt. Inertia after release.

- [ ] **Step 1: Expose the underlying terminal view on TerminalSession**

In `TerminalSession.swift`, add (near `requestFocus`):

```swift
/// Reference to the underlying SwiftTerm UIView so wheel-driven
/// scrolling can drive its contentOffset programmatically. Set by
/// TerminalHostView.makeUIView; cleared (weak) on view teardown.
weak var terminalViewRef: UIView?
```

Note: `UIView` is intentionally generic to avoid importing SwiftTerm here. The wheel will cast back to a UIScrollView when it accesses contentOffset.

In `TerminalHostView.swift`'s `makeUIView`, after wiring `requestFocus`/`requestUnfocus`, add:

```swift
session.terminalViewRef = view
```

- [ ] **Step 2: Add state to ScrollWheelOverlay**

Add to the existing state block:

```swift
@State private var lastDragLocation: CGPoint? = nil
@State private var lastDragTime: Date? = nil
@State private var currentVelocity: CGFloat = 0
@State private var inertiaTask: Task<Void, Never>? = nil
```

- [ ] **Step 3: Attach a DragGesture to the wheel strip**

Modify the `wheelStrip` view: wrap the strip in a `.gesture(DragGesture()...)` that handles the vertical drag.

Add this gesture to the strip:

```swift
.gesture(
    DragGesture(minimumDistance: 0)
        .onChanged { value in handleStripDrag(value: value) }
        .onEnded { value in handleStripDragEnd(value: value) }
)
```

- [ ] **Step 4: Implement the drag handlers**

Add to `ScrollWheelOverlay`:

```swift
private func handleStripDrag(value: DragGesture.Value) {
    inertiaTask?.cancel()
    inertiaTask = nil
    let now = Date()
    if let prev = lastDragLocation, let prevTime = lastDragTime {
        let dy = value.location.y - prev.y
        let dt = max(now.timeIntervalSince(prevTime), 0.001)
        currentVelocity = dy / CGFloat(dt)
        let lines = ScrollWheelMath.lines(forFingerDelta: dy, velocity: currentVelocity)
        scrollActiveTerminalBy(lines: lines)
    }
    lastDragLocation = value.location
    lastDragTime = now
    scheduleIdleDismiss()
}

private func handleStripDragEnd(value: DragGesture.Value) {
    lastDragLocation = nil
    lastDragTime = nil
    // Inertia decay if release velocity is meaningful (> 50 pt/s).
    guard abs(currentVelocity) > 50 else {
        scheduleIdleDismiss()
        return
    }
    startInertia(initial: currentVelocity)
}

private func scrollActiveTerminalBy(lines: CGFloat) {
    guard let session = appState.targetTerminal,
          let scrollView = session.terminalViewRef as? UIScrollView else { return }
    // 1 line ≈ font line height. SwiftTerm Menlo 13pt → ~17pt line height.
    let lineHeight: CGFloat = 17
    var offset = scrollView.contentOffset
    offset.y += lines * lineHeight
    // Clamp to valid range.
    offset.y = max(0, min(offset.y, scrollView.contentSize.height - scrollView.bounds.height))
    scrollView.setContentOffset(offset, animated: false)
}

private func startInertia(initial: CGFloat) {
    inertiaTask?.cancel()
    let startTime = Date()
    let v0 = initial
    inertiaTask = Task { @MainActor in
        while !Task.isCancelled {
            let elapsed = Date().timeIntervalSince(startTime)
            let v = ScrollWheelMath.inertiaVelocity(initial: v0, elapsed: elapsed)
            if abs(v) < 5 { break }
            // Apply at 60fps cadence
            let dt: CGFloat = 1.0 / 60.0
            let dy = v * dt
            let lines = ScrollWheelMath.lines(forFingerDelta: dy, velocity: v)
            scrollActiveTerminalBy(lines: lines)
            try? await Task.sleep(for: .milliseconds(16))
        }
        scheduleIdleDismiss()
    }
}
```

- [ ] **Step 5: Compile-check + build**

```bash
xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' build 2>&1 | tail -10
```

Expected: BUILD SUCCEEDED.

- [ ] **Step 6: Commit**

```bash
git add ios/TmuxMobile/Views/ScrollWheelOverlay.swift \
        ios/TmuxMobile/Networking/TerminalSession.swift \
        ios/TmuxMobile/Views/TerminalHostView.swift
git commit -m "ios: ScrollWheelOverlay — drag-to-scroll + velocity-adaptive + inertia

Per spec § 2: drag on the wheel strip drives the active SwiftTerm
view's contentOffset. Line-per-pt mapping comes from ScrollWheelMath
(slow=20, medium=12, fast=6 pt/line). Release with velocity > 50 pt/s
triggers log-decaying inertia capped at 40 lines/sec, max ~1.4s
settling. Tapping the wheel during inertia hard-stops.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

### Task 6: ScrollWheelOverlay — tap-to-jump + position thumb + headroom labels

**Files:**
- Modify: `ios/TmuxMobile/Views/ScrollWheelOverlay.swift`

Visual + interactive details: position thumb showing where in the total scrollback the user is, "↑ N lines" headroom labels above/below the strip, and tap-anywhere-on-strip-to-jump-proportionally.

- [ ] **Step 1: Add thumb position computed property**

Add to `ScrollWheelOverlay`:

```swift
/// 0.0 = at top of scrollback (oldest), 1.0 = at bottom (live tail).
private var thumbPosition: CGFloat {
    guard let session = appState.targetTerminal,
          let scrollView = session.terminalViewRef as? UIScrollView else { return 1.0 }
    let maxOffset = scrollView.contentSize.height - scrollView.bounds.height
    guard maxOffset > 0 else { return 1.0 }
    return min(1.0, max(0.0, scrollView.contentOffset.y / maxOffset))
}

private var headroomLines: (above: Int, below: Int) {
    guard let session = appState.targetTerminal,
          let scrollView = session.terminalViewRef as? UIScrollView else { return (0, 0) }
    let lineHeight: CGFloat = 17
    let above = Int(scrollView.contentOffset.y / lineHeight)
    let total = Int(scrollView.contentSize.height / lineHeight)
    let visible = Int(scrollView.bounds.height / lineHeight)
    let below = max(0, total - above - visible)
    return (above, below)
}
```

- [ ] **Step 2: Add the thumb overlay to wheelStrip**

Inside the `ZStack` in `wheelStrip`, after the tick marks, add:

```swift
// Position thumb
let thumbY = thumbPosition * (h - 16) + 8 - h / 2
Capsule()
    .fill(Color.accentColor)
    .frame(width: 22, height: 16)
    .offset(y: thumbY)
    .shadow(color: Color.accentColor.opacity(0.4), radius: 4)

// Headroom labels above and below the strip
let head = headroomLines
VStack {
    if head.above > 0 {
        Text("↑ \(head.above)")
            .font(.system(size: 9, weight: .medium, design: .monospaced))
            .foregroundStyle(.secondary)
    }
    Spacer()
    Text(head.below == 0 ? "live" : "↓ \(head.below)")
        .font(.system(size: 9, weight: .medium, design: .monospaced))
        .foregroundStyle(.secondary)
}
.frame(width: Self.stripWidth, height: h + 28)
```

- [ ] **Step 3: Add tap-to-jump**

Add a `.simultaneousGesture` on the strip (so it coexists with the drag):

```swift
.simultaneousGesture(
    TapGesture()
        .onEnded { _ in
            // Tap location not provided by SwiftUI TapGesture — use
            // the latest drag location, falling back to the strip
            // midpoint (no jump).
            // For real tap-to-jump on iOS 17+, use a SpatialTapGesture
            // or convert to a coordinate-tracking drag gesture.
        }
)
```

**Realistic tap-to-jump**: use iOS 17's `SpatialTapGesture` instead:

```swift
.gesture(
    SpatialTapGesture()
        .onEnded { value in handleTap(at: value.location) }
)
```

And add the handler:

```swift
private func handleTap(at location: CGPoint) {
    inertiaTask?.cancel()
    guard let session = appState.targetTerminal,
          let scrollView = session.terminalViewRef as? UIScrollView else { return }
    let h = max(1, scrollView.bounds.height) * 0.7  // strip is 70% of screen height
    let fraction = max(0, min(1, location.y / h))
    let maxOffset = scrollView.contentSize.height - scrollView.bounds.height
    let target = CGPoint(x: 0, y: fraction * maxOffset)
    UIView.animate(withDuration: 0.32, delay: 0,
                   usingSpringWithDamping: 0.78, initialSpringVelocity: 0,
                   options: []) {
        scrollView.contentOffset = target
    }
    scheduleIdleDismiss()
}
```

If `SpatialTapGesture` doesn't behave as expected with concurrent drag gestures, fall back to a DragGesture with `minimumDistance: 0` that checks `value.translation` magnitude — small (<8pt) = tap, larger = drag. Adapt as needed.

- [ ] **Step 4: Build**

```bash
xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' build 2>&1 | tail -5
```

Expected: BUILD SUCCEEDED.

- [ ] **Step 5: Commit**

```bash
git add ios/TmuxMobile/Views/ScrollWheelOverlay.swift
git commit -m "ios: ScrollWheelOverlay — position thumb, headroom labels, tap-to-jump

Per spec § 2: accent-colored capsule thumb shows proportional position
in total scrollback; \"↑ N\" / \"↓ N\" / \"live\" labels above and below
hint scroll headroom; tap anywhere on strip springs to that
proportional position over 0.32s.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

### Task 7: ScrollWheelOverlay — full haptic stack

**Files:**
- Modify: `ios/TmuxMobile/Views/ScrollWheelOverlay.swift`

Replace the placeholder `Haptics.commit()` / `Haptics.tap()` calls with the full spec § 6 haptic stack.

- [ ] **Step 1: Add cached haptic generators**

At the top of `ScrollWheelOverlay`:

```swift
@State private var selectionFeedback = UISelectionFeedbackGenerator()
@State private var lightImpact = UIImpactFeedbackGenerator(style: .light)
@State private var mediumImpact = UIImpactFeedbackGenerator(style: .medium)
@State private var heavyImpact = UIImpactFeedbackGenerator(style: .heavy)
@State private var softImpact = UIImpactFeedbackGenerator(style: .soft)
@State private var notification = UINotificationFeedbackGenerator()

@State private var linesScrolledSinceLastTick: CGFloat = 0
@State private var lastTierForHaptic: ScrollWheelMath.VelocityTier = .slow
@State private var lastTickTime: Date = .distantPast
```

- [ ] **Step 2: Prepare generators on summon**

In the existing summon code (where `isSummoned = true`), add:

```swift
selectionFeedback.prepare()
lightImpact.prepare()
mediumImpact.prepare()
heavyImpact.prepare()
softImpact.prepare()
notification.prepare()
mediumImpact.impactOccurred()   // summon haptic
```

Remove the placeholder `Haptics.commit()` from the same spot.

- [ ] **Step 3: Wire haptics into drag**

In `handleStripDrag`, after computing `lines`, replace the existing scroll call with:

```swift
let lines = ScrollWheelMath.lines(forFingerDelta: dy, velocity: currentVelocity)
scrollActiveTerminalBy(lines: lines)

// Row-crossing tick (≤ 25 Hz throttle)
linesScrolledSinceLastTick += abs(lines)
let throttleDt: TimeInterval = 1.0 / 25.0
let now = Date()
if linesScrolledSinceLastTick >= 1.0,
   now.timeIntervalSince(lastTickTime) >= throttleDt {
    selectionFeedback.selectionChanged()
    selectionFeedback.prepare()
    linesScrolledSinceLastTick = 0
    lastTickTime = now
}

// Velocity-tier crossing
let tier = ScrollWheelMath.velocityTier(absVelocity: abs(currentVelocity))
if tier != lastTierForHaptic {
    lightImpact.impactOccurred()
    lightImpact.prepare()
    lastTierForHaptic = tier
}

// Edge bumps
if let session = appState.targetTerminal,
   let scrollView = session.terminalViewRef as? UIScrollView {
    if scrollView.contentOffset.y <= 0 && lines < 0 {
        heavyImpact.impactOccurred()
        heavyImpact.prepare()
    }
    let bottom = scrollView.contentSize.height - scrollView.bounds.height
    if scrollView.contentOffset.y >= bottom && lines > 0 {
        mediumImpact.impactOccurred()
        mediumImpact.prepare()
    }
}
```

- [ ] **Step 4: Wire haptics on dismiss**

Replace the existing `Haptics.tap()` in `dismiss()` with:

```swift
softImpact.impactOccurred()
softImpact.prepare()
```

- [ ] **Step 5: Build + run a quick gesture test**

```bash
xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' build 2>&1 | tail -5
```

Expected: BUILD SUCCEEDED.

- [ ] **Step 6: Commit**

```bash
git add ios/TmuxMobile/Views/ScrollWheelOverlay.swift
git commit -m "ios: ScrollWheelOverlay — full haptic stack (spec § 6 wheel events)

Per spec § 6: summon = .medium; row crossings = selection tick at ≤25 Hz;
velocity-tier crossings = .light; top/bottom bumps = .heavy / .medium;
dismiss = .soft. All generators are cached on the view and prepared
on summon for low-latency feel.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

### Task 8: TmuxOlderHistoryPill + fetchOlderHistory wiring

**Files:**
- Create: `ios/TmuxMobile/Views/TmuxOlderHistoryPill.swift`
- Modify: `ios/TmuxMobile/Views/DrawerListView.swift` (mount the pill)

A "↑ Load older history" pill that appears at the top of the terminal when the wheel is scrolled to local-buffer top in a tmux session.

- [ ] **Step 1: Create the pill view**

```swift
import SwiftUI
import UIKit

/// Top-of-terminal pill (§ 2) shown when the local scrollback buffer
/// is at its top in a tmux session. Tapping it batches-loads the next
/// 1000 lines via tmux capture-pane.
struct TmuxOlderHistoryPill: View {
    @Environment(AppState.self) private var appState

    @State private var isLoading: Bool = false
    @State private var visible: Bool = false

    private let batchSize: Int = 1000

    var body: some View {
        Button {
            Task { await loadOlder() }
        } label: {
            HStack(spacing: 6) {
                if isLoading {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 11, weight: .semibold))
                }
                Text(isLoading ? "Loading…" : "Load older history")
                    .font(.caption2)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.06), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.2), radius: 6, y: 2)
        }
        .accessibilityLabel("Load older terminal history")
        .disabled(isLoading)
        .opacity(visible ? 1 : 0)
        .animation(.spring(response: 0.22, dampingFraction: 0.85), value: visible)
        .onChange(of: shouldShow) { _, newValue in
            visible = newValue
            if newValue {
                Haptics.tap()  // soft tick when pill appears
            }
        }
    }

    private var shouldShow: Bool {
        guard let session = appState.targetTerminal,
              session.isTmux,
              let scrollView = session.terminalViewRef as? UIScrollView else { return false }
        return scrollView.contentOffset.y <= 0
    }

    private func loadOlder() async {
        guard !isLoading, let session = appState.targetTerminal else { return }
        isLoading = true
        await session.fetchOlderHistory(lines: batchSize)
        isLoading = false
        // Notification feedback on completion
        let n = UINotificationFeedbackGenerator()
        n.notificationOccurred(.success)
    }
}
```

If `session.isTmux` doesn't exist as-is, replace with whatever existing predicate distinguishes tmux from direct shell (e.g. `session.tmuxSessionId != nil`).

- [ ] **Step 2: Mount the pill in DrawerListView**

In `DrawerListView.swift`'s `drawerBody`, find the terminal area's ZStack. Add a top overlay:

```swift
.overlay(alignment: .top) {
    TmuxOlderHistoryPill()
        .padding(.top, 56)  // sits below the capsule chrome
}
```

Adjust the `.padding(.top, 56)` so the pill doesn't collide with `capsuleAndChrome`. The exact value depends on `capsuleAndChrome`'s frame height — verify visually.

- [ ] **Step 3: Regenerate Xcode project**

```bash
cd /Users/ant/apple/ios && xcodegen generate
```

- [ ] **Step 4: Build**

```bash
xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' build 2>&1 | tail -5
```

Expected: BUILD SUCCEEDED.

- [ ] **Step 5: Commit**

```bash
git add ios/TmuxMobile/Views/TmuxOlderHistoryPill.swift \
        ios/TmuxMobile/Views/DrawerListView.swift \
        ios/TmuxMobile.xcodeproj
git commit -m "ios: TmuxOlderHistoryPill — load 1k older lines on tap

Per spec § 2: when the scroll wheel reaches the top of SwiftTerm's
local buffer in a tmux session, the pill appears with a soft haptic.
Tapping it batches \`tmux capture-pane -p -S -<N>\` for 1000 more
lines via TerminalSession.fetchOlderHistory; success haptic on done.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

### Task 9: Replace ScrollbackWheelOverlay with ScrollWheelOverlay; delete old

**Files:**
- Modify: `ios/TmuxMobile/Views/DrawerListView.swift`
- Delete: `ios/TmuxMobile/Views/ScrollbackWheelOverlay.swift`

Wire the new overlay; remove the old.

- [ ] **Step 1: Find the existing ScrollbackWheelOverlay mount in DrawerListView**

```bash
grep -n "ScrollbackWheelOverlay\|ScrollWheelOverlay" ios/TmuxMobile/Views/DrawerListView.swift
```

- [ ] **Step 2: Swap the overlay**

Replace `ScrollbackWheelOverlay()` with `ScrollWheelOverlay()`. There may be conditional modifiers like `.overlay(alignment: .topLeading)` — the new wheel is right-aligned, so adjust accordingly:

```swift
// Before:
.overlay(alignment: .topLeading) {
    if appState.arcPreviewKey == nil && appState.popupTerminal == nil {
        ScrollbackWheelOverlay()
    }
}

// After:
.overlay(alignment: .trailing) {
    if appState.arcPreviewKey == nil && appState.popupTerminal == nil {
        ScrollWheelOverlay()
    }
}
```

The `arcPreviewKey == nil && popupTerminal == nil` guard stays — same conditions as the old.

- [ ] **Step 3: Delete the old file**

```bash
git rm ios/TmuxMobile/Views/ScrollbackWheelOverlay.swift
cd ios && xcodegen generate
```

- [ ] **Step 4: Build**

```bash
xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' build 2>&1 | tail -5
```

Expected: BUILD SUCCEEDED. If a build error mentions `ScrollbackWheelOverlay` somewhere else in the codebase, locate and remove the orphan reference.

- [ ] **Step 5: Commit**

```bash
git add -A ios/
git commit -m "ios: swap in ScrollWheelOverlay; delete old ScrollbackWheelOverlay

Per spec § 2: the rejected left-edge hold-and-drag ruler is gone.
DrawerListView now mounts the right-edge ScrollWheelOverlay under the
same conditions (no arc preview, no popup terminal).

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

### Task 10: End-to-end verification

**Files:** None (verification only)

- [ ] **Step 1: Clean build + tests**

```bash
cd /Users/ant/apple/ios
xcodebuild clean
xcodebuild test -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' 2>&1 | tail -10
```

Expected: TEST SUCCEEDED. ScrollWheelMathTests' 8 tests pass.

- [ ] **Step 2: Manual UI checklist on Simulator**

Run the app, open a tmux session, then:

1. **Wheel summons.** Swipe leftward from the right edge of the screen, moving > 40pt horizontally. The 56pt-wide knurled strip animates in from the right with a `.medium` haptic. ✅
2. **Drag scrolls smoothly.** Drag the strip down — terminal scrolls up in the buffer (showing older lines). 20pt finger movement ≈ 1 line at slow speed. Crossing each line fires a selection tick haptic. ✅
3. **Velocity adapts.** Drag faster: each pt of finger movement maps to more lines. Crossing the slow→medium boundary (~80 pt/s) and medium→fast (~200 pt/s) fires a `.light` impact at the crossing. ✅
4. **Inertia after flick.** Quick swipe + release with high velocity — the wheel keeps scrolling after release with decaying speed. Tap the wheel mid-inertia → hard-stops. ✅
5. **Tap-to-jump.** Tap the very top of the strip → scrolls to oldest history (or to local buffer top in tmux). Tap the very bottom → snaps to live tail. ✅
6. **Position thumb.** Drag and observe — the accent-colored thumb moves up/down the strip, showing your proportional position in the total scrollback. ✅
7. **Headroom labels.** "↑ N" appears above the strip showing lines above the visible area; "↓ N" or "live" below. ✅
8. **Edge bumps.** Scroll to the top of the buffer — feel a `.heavy` haptic. Scroll back to live tail — feel a `.medium` haptic. ✅
9. **tmux older-history pill.** In a tmux session at buffer top, the "↑ Load older history" pill appears (soft haptic on appearance). Tap → 1000 more lines load (visible as content appearing at top); success haptic on completion. ✅
10. **Dismiss gestures.** Swipe right from the right edge while summoned → dismisses. Tap outside the strip → dismisses. Wait 4 seconds with no interaction → auto-dismisses. ✅
11. **Direct shell session: no pill.** Open a direct SSH shell, scroll wheel to top of buffer — no pill appears (correct, since there's no remote history for direct shells). ✅
12. **No regressions.** Capsule paperclip still works for upload. Keyboard toggle still summons/dismisses keyboard. ⇆ swap button (if previousActiveKey is set) still works. ArcSwitcher right-edge — wait, the ArcSwitcher was on the right edge too! Verify it still works or is properly conditional. ✅

- [ ] **Step 3: Resolve any ArcSwitcher gesture conflict**

The ArcSwitcher (still alive in P2, deleted in P3) currently grabs right-edge gestures. The new ScrollWheelOverlay also wants right-edge gestures. They'll conflict.

Check the actual behavior in step 2. If ArcSwitcher steals the gesture, two options:
- **A**: in `DrawerListView`, disable `ArcSwitcherOverlay` when ScrollWheel is summoned (and vice versa). Mutual exclusion.
- **B**: distinguish by horizontal-only movement: ScrollWheelOverlay's edge zone uses an `onChanged` that requires >40pt horizontal motion before claiming, so a vertical-only swipe falls through to ArcSwitcher. Adjust the summon logic to bail if the gesture's predominant motion is vertical.

If a conflict exists, implement option B (less intrusive). Adjust `handleEdgeDrag` to:

```swift
let dx = value.translation.width
let dy = value.translation.height
// Only claim if motion is clearly horizontal-leftward.
if dx < -Self.summonThreshold && abs(dx) > abs(dy) * 1.5 {
    isSummoned = true
    ...
}
```

If a fix was needed, commit:

```bash
git add ios/TmuxMobile/Views/ScrollWheelOverlay.swift
git commit -m "ios: ScrollWheelOverlay — only claim horizontal swipes (avoid ArcSwitcher conflict)

ArcSwitcher (still present until P3) also uses the right edge. Adding
a horizontal-dominant motion guard so vertical swipes still reach the
arc.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

If no conflict surfaced, this step is a no-op.

- [ ] **Step 4: Update README**

In `ios/README.md`, find:

```
│   ├── ScrollbackWheelOverlay.swift right-edge swipe to scroll the terminal
```

Replace with:

```
│   ├── ScrollWheelOverlay.swift     right-edge summon to scroll wheel (spec § 2)
│   ├── ScrollWheelMath.swift        velocity-tier + line-per-pt + inertia math
│   ├── TmuxOlderHistoryPill.swift   load 1k more lines from tmux capture-pane
```

Commit:

```bash
git add ios/README.md
git commit -m "docs: README — P2 scroll wheel components"
```

---

## Done Criteria

P2 is complete when:

- [ ] All 10 tasks above are checked.
- [ ] `xcodebuild test` is green.
- [ ] `ScrollbackWheelOverlay.swift` no longer exists.
- [ ] `ScrollWheelOverlay.swift`, `ScrollWheelMath.swift`, `TmuxOlderHistoryPill.swift` exist and are in `project.pbxproj`.
- [ ] Manual checklist Steps 1–12 all ✅.

## Hand-off

Once P2 is verified green, next plan is **P3 — Home grid + zoom + thumbnails** (biggest visual change). Or **P5 — Settings reorganization** (independent, parallel-eligible).
