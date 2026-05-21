# P4 — Left-Edge Voice + Edit Overlay Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Reintroduce voice input on the now-unused left edge per spec § 9 — swipe-and-hold to dictate, release direction commits the action (↑ send / ↓ edit / ← cancel). A no-voice "type-path" alternative (swipe + immediate downward flick) opens an empty editable text field. Both paths route through PTY-direct typing. The overlay is translucent so the terminal stays visible underneath.

**Architecture:** A single SwiftUI overlay (`VoicePushToTalkOverlay`) owns the left-edge `DragGesture`, a state machine (`armed` → `engaged` → `zone` → `committed`), the SpeechRecognizer lifecycle, and the review-state TextEditor. It mounts in DrawerListView when `appState.activeKey != nil` (no voice on the home grid). On Send, it types the transcript character-by-character into the active PTY at ~60 chars/sec (matches direct typing semantics from § 1).

**Tech Stack:** SwiftUI, AVFoundation (mic amplitude via existing `AVAudioEngine` tap), SFSpeechRecognizer (already wired in `Voice/SpeechRecognizer.swift`), `UIImpactFeedbackGenerator`. iOS 17+.

**Spec:** [`docs/superpowers/specs/2026-05-21-mobile-input-and-scroll-design.md`](../specs/2026-05-21-mobile-input-and-scroll-design.md) — § 9 (voice + edit overlay) and the relevant rows of § 6 (haptics).

**Depends on:** P3 complete (`feature/ssh-direct-terminal` HEAD after `344d002`).

---

## File Structure

**Created:**
- `ios/TmuxMobile/Views/VoicePushToTalkOverlay.swift` — the overlay: gesture handler, state machine, speaking-state UI (waveform + transcript + zone labels), review-state TextEditor, commit routing.

**Modified:**
- `ios/TmuxMobile/Voice/SpeechRecognizer.swift` — expose audio-level (peak amplitude) for the waveform via a new `@Published` `audioLevel: Float` updated on the existing `audioEngine.inputNode` tap.
- `ios/TmuxMobile/Views/DrawerListView.swift` — mount `VoicePushToTalkOverlay()` when `appState.activeKey != nil`.

**Untouched:**
- All other files. P4 is self-contained.

---

## Build & Test Commands

```bash
cd /Users/ant/apple/ios && xcodegen generate

xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' build

xcodebuild test -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17'
```

---

## Tasks

### Task 1: SpeechRecognizer — expose audioLevel for waveform

**Files:**
- Modify: `ios/TmuxMobile/Voice/SpeechRecognizer.swift`

Add a `@Published`-equivalent observable `audioLevel: Float` (0…1) updated from the existing `audioEngine.inputNode` tap during recording.

- [ ] **Step 1: Read existing tap installation**

```bash
grep -n "installTap\|inputNode\|audioEngine" ios/TmuxMobile/Voice/SpeechRecognizer.swift
```

The existing code installs an audio tap during `start(locale:)`. Find that block.

- [ ] **Step 2: Add observable audioLevel property**

In SpeechRecognizer's `@Observable` class body, add:

```swift
/// Peak audio amplitude (0…1) of the latest captured buffer. Updated
/// on the audio thread but coalesced to the main actor via @Observable.
/// Used by VoicePushToTalkOverlay (§ 9) to draw the waveform.
private(set) var audioLevel: Float = 0
```

- [ ] **Step 3: Compute peak inside the existing tap block**

In the existing `audioEngine.inputNode.installTap(onBus: 0, ...)` closure (probably in `start(locale:)`), after the `request.append(buffer)` call, add:

```swift
// Update audio level for the waveform overlay (§ 9).
let level = Self.peakLevel(of: buffer)
Task { @MainActor [weak self] in
    self?.audioLevel = level
}
```

And add a static helper:

```swift
private static func peakLevel(of buffer: AVAudioPCMBuffer) -> Float {
    guard let channelData = buffer.floatChannelData?[0] else { return 0 }
    let frames = Int(buffer.frameLength)
    var peak: Float = 0
    for i in 0..<frames {
        peak = max(peak, abs(channelData[i]))
    }
    return min(1, peak)
}
```

- [ ] **Step 4: Reset audioLevel on stop**

In `stop()` and `cancel()` (or whatever methods end recording), add `audioLevel = 0`.

- [ ] **Step 5: Build**

```bash
cd /Users/ant/apple/ios
xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' build 2>&1 | tail -5
```

Expected: BUILD SUCCEEDED.

- [ ] **Step 6: Commit**

```bash
git add ios/TmuxMobile/Voice/SpeechRecognizer.swift
git commit -m "ios: SpeechRecognizer — expose audioLevel for voice overlay waveform

Per spec § 9: the voice overlay needs a real-time audio amplitude to
draw the waveform. Compute peak amplitude in the existing audio tap;
publish via @Observable audioLevel; reset to 0 on stop/cancel.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

### Task 2: VoicePushToTalkOverlay skeleton — left-edge gesture + speaking state

**Files:**
- Create: `ios/TmuxMobile/Views/VoicePushToTalkOverlay.swift`

The overlay's structure: left-edge swipe-rightward detection, hold-to-engage voice, basic speaking-state UI (transcript + waveform placeholder + zone labels). No zone preview animations yet (T4). No review state yet (T5).

- [ ] **Step 1: Create the file**

```swift
import SwiftUI
import UIKit

/// Left-edge push-to-talk voice + edit overlay (spec § 9). Two entry
/// paths: (a) swipe-right-and-hold ≥ 200ms → voice; (b) swipe-right +
/// immediate downward flick → empty edit field (no voice). Both end
/// at the review state, where the transcript is editable, or commit
/// directly if released in the ↑ "send" zone.
struct VoicePushToTalkOverlay: View {
    @Environment(AppState.self) private var appState

    @State private var speech = SpeechRecognizer()

    enum Phase {
        case armed         // touch on edge, no commitment yet
        case engagedVoice  // held long enough; recognizer running
        case reviewing     // overlay morphed to TextEditor
        case dismissed     // not visible
    }

    @State private var phase: Phase = .dismissed
    @State private var anchor: CGPoint? = nil
    @State private var fingerLocation: CGPoint = .zero
    @State private var armStartTime: Date? = nil

    enum Zone {
        case middle, send, edit, cancel
    }

    @State private var currentZone: Zone = .middle

    /// Edge zone width — touches here arm the gesture.
    static let edgeWidth: CGFloat = 24
    /// Horizontal motion past this engages voice.
    static let engageThreshold: CGFloat = 40
    /// Hold-still time before transitioning armed→voice.
    static let voiceArmDelay: TimeInterval = 0.2

    var body: some View {
        ZStack {
            if phase != .dismissed {
                // Translucent backdrop — terminal stays visible
                Color.clear
                    .ignoresSafeArea()
                    .background(.ultraThinMaterial)
                    .transition(.opacity)

                speakingStateView
                    .padding(.horizontal, 32)
            }
        }
        .animation(.spring(response: 0.20, dampingFraction: 0.82), value: phase != .dismissed)
        .overlay(alignment: .leading) {
            // Always-present left-edge strip catches the summon gesture
            edgeStrip
        }
        .allowsHitTesting(phase != .dismissed || true)  // strip always live
    }

    @ViewBuilder
    private var edgeStrip: some View {
        GeometryReader { geo in
            Color.clear
                .frame(width: Self.edgeWidth, height: geo.size.height * 0.7)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .global)
                        .onChanged { value in handleEdgeDrag(value) }
                        .onEnded { value in handleEdgeEnd(value) }
                )
                .frame(maxHeight: .infinity)
        }
        .frame(width: Self.edgeWidth)
    }

    @ViewBuilder
    private var speakingStateView: some View {
        VStack(spacing: 24) {
            // Waveform — 10 vertical bars driven by speech.audioLevel
            HStack(spacing: 4) {
                ForEach(0..<10, id: \.self) { i in
                    Capsule()
                        .fill(Color.accentColor.opacity(0.85))
                        .frame(width: 6,
                               height: barHeight(index: i))
                }
            }
            .frame(height: 60)

            // Live transcript
            Text(speech.transcript.isEmpty ? "Listening…" : speech.transcript)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 24)

            // Zone hints
            HStack {
                Text("↑ 发送")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary.opacity(currentZone == .send ? 1 : 0.4))
                Spacer()
                Text("↓ 编辑")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary.opacity(currentZone == .edit ? 1 : 0.4))
            }
            .padding(.top, 12)
        }
    }

    private func barHeight(index: Int) -> CGFloat {
        // Pseudo-randomised bar heights driven by audioLevel
        let level = CGFloat(speech.audioLevel)
        let base: CGFloat = 8
        let jitter = CGFloat([0.6, 0.9, 0.7, 1.0, 0.85, 0.95, 0.75, 1.0, 0.7, 0.8][index])
        return base + level * 50 * jitter
    }

    // MARK: Gesture state machine

    private func handleEdgeDrag(_ value: DragGesture.Value) {
        let dx = value.translation.width
        switch phase {
        case .dismissed, .armed:
            if anchor == nil {
                anchor = value.startLocation
                armStartTime = Date()
                phase = .armed
            }
            fingerLocation = value.location

            // Engage voice once past horizontal threshold + held
            if phase == .armed,
               dx > Self.engageThreshold,
               let startTime = armStartTime,
               Date().timeIntervalSince(startTime) >= Self.voiceArmDelay {
                phase = .engagedVoice
                Task { @MainActor in
                    await speech.start(locale: appState.config.speechLocale)
                }
                let h = UIImpactFeedbackGenerator(style: .medium)
                h.impactOccurred()
            }

        case .engagedVoice:
            fingerLocation = value.location
            updateZone(from: value)

        case .reviewing, .dismissed:
            break
        }
    }

    private func handleEdgeEnd(_ value: DragGesture.Value) {
        defer {
            anchor = nil
            armStartTime = nil
        }
        if phase == .engagedVoice {
            // Commit per zone — implementation in T4-T6
            speech.stop()
            phase = .reviewing  // for skeleton, always go to review (T4 will route per zone)
        } else {
            phase = .dismissed
        }
    }

    private func updateZone(from value: DragGesture.Value) {
        // Compute screen zone — T4 will refine
        let screenH = UIScreen.main.bounds.height
        let topBand = screenH * 0.3
        let bottomBand = screenH * 0.7
        let new: Zone
        if value.location.y < topBand {
            new = .send
        } else if value.location.y > bottomBand {
            new = .edit
        } else {
            new = .middle
        }
        if new != currentZone {
            currentZone = new
        }
    }
}
```

- [ ] **Step 2: Regenerate + build**

```bash
cd /Users/ant/apple/ios && xcodegen generate
xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' build 2>&1 | tail -5
```

Expected: BUILD SUCCEEDED.

- [ ] **Step 3: Commit**

```bash
git add ios/TmuxMobile/Views/VoicePushToTalkOverlay.swift ios/TmuxMobile.xcodeproj
git commit -m "ios: VoicePushToTalkOverlay skeleton — left-edge gesture + speaking UI

Per spec § 9 skeleton: left-edge swipe-right-and-hold engages voice;
backdrop is .ultraThinMaterial only (terminal stays visible);
speaking-state UI has waveform driven by audioLevel + live transcript
+ zone hints. No zone-transition animations or review state yet.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

### Task 3: Mount the overlay in DrawerListView

**Files:**
- Modify: `ios/TmuxMobile/Views/DrawerListView.swift`

Add the overlay so it's live when a session is active. Not in the home grid.

- [ ] **Step 1: Find drawerBody's outer modifier chain**

```bash
grep -n "drawerBody\|overlay(alignment:" ios/TmuxMobile/Views/DrawerListView.swift
```

drawerBody already has `.overlay(alignment: .trailing) { ScrollWheelOverlay() }`. Add a mirror on the leading side for voice.

- [ ] **Step 2: Add the leading overlay**

In drawerBody, after the existing right-side ScrollWheel overlay, add:

```swift
.overlay(alignment: .leading) {
    if appState.popupTerminal == nil {
        VoicePushToTalkOverlay()
    }
}
```

The `popupTerminal == nil` guard mirrors the right-edge guard: voice doesn't interfere when a popup terminal is open.

- [ ] **Step 3: Build**

```bash
cd /Users/ant/apple/ios
xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' build 2>&1 | tail -5
```

Expected: BUILD SUCCEEDED.

- [ ] **Step 4: Commit**

```bash
git add ios/TmuxMobile/Views/DrawerListView.swift
git commit -m "ios: mount VoicePushToTalkOverlay on left edge of drawerBody

Visible when a session is active and no popup is open. Mirrors the
right-edge ScrollWheelOverlay mount pattern.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

### Task 4: Zone-transition morph animations (↑/↓/← previews)

**Files:**
- Modify: `ios/TmuxMobile/Views/VoicePushToTalkOverlay.swift`

When the finger crosses into ↑ send / ↓ edit / ← cancel zones, the whole overlay morphs to preview the imminent action — large action label + symbol + tint.

- [ ] **Step 1: Add cancel zone detection**

In `updateZone(from:)`, add a cancel check:

```swift
// Cancel zone: swiped back leftward past the original anchor.
if let anchor, value.location.x < anchor.x - 20 {
    new = .cancel
}
```

Place this before the other zone checks (so it takes precedence).

- [ ] **Step 2: Add zone-preview view**

Replace `speakingStateView` with a switch on `currentZone`:

```swift
@ViewBuilder
private var speakingStateView: some View {
    switch currentZone {
    case .send:    sendZonePreview
    case .edit:    editZonePreview
    case .cancel:  cancelZonePreview
    case .middle:  middleStateView
    }
}
```

And add the four sub-views:

```swift
@ViewBuilder
private var middleStateView: some View {
    VStack(spacing: 24) {
        waveformBars
        Text(speech.transcript.isEmpty ? "Listening…" : speech.transcript)
            .font(.system(size: 22, weight: .medium))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 24)
        HStack {
            Text("↑ 发送")
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary.opacity(0.4))
            Spacer()
            Text("↓ 编辑")
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary.opacity(0.4))
        }
        .padding(.top, 12)
    }
}

@ViewBuilder
private var sendZonePreview: some View {
    VStack(spacing: 16) {
        Image(systemName: "paperplane.fill")
            .font(.system(size: 60, weight: .heavy))
            .foregroundStyle(.tint)
            .symbolEffect(.bounce, value: currentZone)
        Text("发送")
            .font(.system(size: 44, weight: .heavy))
            .foregroundStyle(.primary)
        if !speech.transcript.isEmpty {
            Text(speech.transcript)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .padding(.horizontal, 32)
        }
    }
    .padding(40)
    .background(Color.green.opacity(0.18))
}

@ViewBuilder
private var editZonePreview: some View {
    VStack(spacing: 16) {
        Image(systemName: "pencil.and.outline")
            .font(.system(size: 60, weight: .heavy))
            .foregroundStyle(.tint)
            .symbolEffect(.bounce, value: currentZone)
        Text("编辑")
            .font(.system(size: 44, weight: .heavy))
            .foregroundStyle(.primary)
    }
    .padding(40)
    .background(Color.blue.opacity(0.18))
}

@ViewBuilder
private var cancelZonePreview: some View {
    VStack(spacing: 16) {
        Image(systemName: "xmark.circle")
            .font(.system(size: 50, weight: .semibold))
            .foregroundStyle(.red)
        Text("取消")
            .font(.system(size: 28, weight: .semibold))
            .foregroundStyle(.secondary)
    }
    .padding(40)
    .background(Color.red.opacity(0.12))
}

@ViewBuilder
private var waveformBars: some View {
    HStack(spacing: 4) {
        ForEach(0..<10, id: \.self) { i in
            Capsule()
                .fill(Color.accentColor.opacity(0.85))
                .frame(width: 6, height: barHeight(index: i))
        }
    }
    .frame(height: 60)
}
```

- [ ] **Step 3: Add zone-entry haptic in updateZone**

In `updateZone(from:)`, after `if new != currentZone {`:

```swift
let h = UIImpactFeedbackGenerator(style: .light)
h.impactOccurred()
```

- [ ] **Step 4: Build + commit**

```bash
cd /Users/ant/apple/ios
xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' build 2>&1 | tail -5
git add ios/TmuxMobile/Views/VoicePushToTalkOverlay.swift
git commit -m "ios: voice overlay zone-transition morph animations

Per spec § 9: when finger enters ↑/↓/← zones, the overlay swaps to
a big preview of the imminent action (paperplane/pencil/xmark + 44pt
label + tinted background). Light haptic on every zone crossing.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

### Task 5: Review-state UI (editable TextEditor + Send/Cancel)

**Files:**
- Modify: `ios/TmuxMobile/Views/VoicePushToTalkOverlay.swift`

When the gesture ends in ↓ edit / middle (or via the no-voice type-path in T6), morph to a TextEditor with the transcript pre-filled.

- [ ] **Step 1: Add review-state state**

Add to `VoicePushToTalkOverlay`:

```swift
@State private var editorText: String = ""
@FocusState private var editorFocused: Bool
```

- [ ] **Step 2: Add reviewStateView**

```swift
@ViewBuilder
private var reviewStateView: some View {
    VStack(spacing: 12) {
        TextEditor(text: $editorText)
            .scrollContentBackground(.hidden)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
            .frame(minHeight: 100, maxHeight: 240)
            .padding()
            .focused($editorFocused)

        HStack {
            Button("Cancel") {
                phase = .dismissed
                editorText = ""
            }
            .buttonStyle(.bordered)

            Spacer()

            Button("Send") {
                commitToActiveTerminal(editorText)
                phase = .dismissed
                editorText = ""
            }
            .buttonStyle(.borderedProminent)
            .disabled(editorText.isEmpty)
        }
        .padding(.horizontal, 16)
    }
    .padding(.bottom, 16)
}
```

- [ ] **Step 3: Add commitToActiveTerminal**

```swift
/// Type each character of `text` into the active PTY at ~60 chars/sec.
/// No automatic trailing newline (per spec § 9 routing).
private func commitToActiveTerminal(_ text: String) {
    guard let session = appState.targetTerminal else { return }
    Task { @MainActor in
        for char in text {
            session.write(ArraySlice(Array(char.utf8)))
            try? await Task.sleep(for: .milliseconds(17))  // ~60 chars/sec
        }
    }
    let h = UIImpactFeedbackGenerator(style: .heavy)
    h.impactOccurred()  // .commit haptic
}
```

- [ ] **Step 4: Switch body to render reviewStateView when phase == .reviewing**

Update the body's ZStack content:

```swift
if phase != .dismissed {
    Color.clear
        .ignoresSafeArea()
        .background(.ultraThinMaterial)
        .transition(.opacity)

    Group {
        if phase == .reviewing {
            reviewStateView
        } else {
            speakingStateView
        }
    }
    .padding(.horizontal, 32)
}
```

- [ ] **Step 5: When entering review, pre-fill editorText**

In `handleEdgeEnd`, when phase transitions to `.reviewing`:

```swift
if phase == .engagedVoice {
    speech.stop()
    editorText = speech.transcript
    phase = .reviewing
    editorFocused = true
}
```

- [ ] **Step 6: Build + commit**

```bash
cd /Users/ant/apple/ios
xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' build 2>&1 | tail -5
git add ios/TmuxMobile/Views/VoicePushToTalkOverlay.swift
git commit -m "ios: voice overlay review state — editable TextEditor + Send/Cancel

Per spec § 9: after voice ends (in ↓ edit / middle zones), the overlay
morphs to a TextEditor pre-filled with the transcript. Send commits
by typing each character into the active PTY at ~60 chars/sec; Cancel
discards. TextEditor background is .thinMaterial (terminal stays
visible).

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

### Task 6: Directional commit routing on release

**Files:**
- Modify: `ios/TmuxMobile/Views/VoicePushToTalkOverlay.swift`

In `handleEdgeEnd`, route per the zone the finger was in at release.

- [ ] **Step 1: Replace handleEdgeEnd with directional routing**

```swift
private func handleEdgeEnd(_ value: DragGesture.Value) {
    defer {
        anchor = nil
        armStartTime = nil
    }
    switch phase {
    case .engagedVoice:
        speech.stop()
        switch currentZone {
        case .send:
            // Direct commit — no review
            let text = speech.transcript
            commitToActiveTerminal(text)
            phase = .dismissed
            let h = UIImpactFeedbackGenerator(style: .heavy)
            h.impactOccurred()  // .commit
        case .edit, .middle:
            editorText = speech.transcript
            phase = .reviewing
            editorFocused = true
            let h = UIImpactFeedbackGenerator(style: .light)
            h.impactOccurred()  // morph transition
        case .cancel:
            speech.cancel()
            phase = .dismissed
            editorText = ""
            let h = UIImpactFeedbackGenerator(style: .soft)
            h.impactOccurred()  // cancel
        }
    default:
        phase = .dismissed
    }
    currentZone = .middle
}
```

(`speech.cancel()` — check if SpeechRecognizer has a cancel method; if not, just call `speech.stop()` and ignore the transcript.)

- [ ] **Step 2: Build + commit**

```bash
cd /Users/ant/apple/ios
xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' build 2>&1 | tail -5
git add ios/TmuxMobile/Views/VoicePushToTalkOverlay.swift
git commit -m "ios: voice overlay — directional commit routing (↑ send / ↓ edit / ← cancel)

Per spec § 9: release in ↑ zone commits voice transcript directly to
PTY (.heavy haptic); ↓ or middle opens review (.light morph haptic);
← cancels (.soft haptic, transcript discarded).

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

### Task 7: Type-path entry (no voice — open empty editor)

**Files:**
- Modify: `ios/TmuxMobile/Views/VoicePushToTalkOverlay.swift`

Per spec § 9: swipe + immediate downward flick (without holding still) → open empty TextEditor for keyboard input.

- [ ] **Step 1: Add type-path detection to handleEdgeDrag**

In `handleEdgeDrag`, before the voice-engage check (in the `.armed` branch), add:

```swift
// Type-path: > 60pt downward motion within the arm delay window
let dy = value.location.y - (anchor?.y ?? value.location.y)
if phase == .armed,
   let startTime = armStartTime,
   Date().timeIntervalSince(startTime) < Self.voiceArmDelay,
   dy > 60 {
    phase = .reviewing
    editorText = ""
    editorFocused = true
    let h = UIImpactFeedbackGenerator(style: .medium)
    h.impactOccurred()
    return
}
```

- [ ] **Step 2: Build + commit**

```bash
cd /Users/ant/apple/ios
xcodebuild -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' build 2>&1 | tail -5
git add ios/TmuxMobile/Views/VoicePushToTalkOverlay.swift
git commit -m "ios: voice overlay — type-path (swipe + immediate downward = empty editor)

Per spec § 9: if the user swipes from the left edge and immediately
flicks downward > 60pt within the 200ms voice-arm delay, skip voice
and open the review-state TextEditor empty. Lets users type via IME
without speaking.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>"
```

---

### Task 8: End-to-end verification + README update

- [ ] **Step 1: Build + tests**

```bash
cd /Users/ant/apple/ios
xcodebuild test -project TmuxMobile.xcodeproj -scheme TmuxMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' 2>&1 | tail -5
```

Expected: TEST SUCCEEDED.

- [ ] **Step 2: Manual UI checklist** (requires simulator + mic)

1. Launch app, enter a session. ✅
2. Swipe right from left edge, hold > 200ms → overlay appears, waveform jumps with mic input, transcript updates as I speak. ✅
3. Release with finger near top of screen → "发送" preview during, transcript types into PTY on release. ✅
4. Re-engage, release with finger near bottom → "编辑" preview during, TextEditor opens pre-filled with transcript. ✅
5. In editor: edit text, tap Send → text types to PTY. ✅
6. Re-engage, swipe back leftward → "取消" preview, release discards. ✅
7. Swipe right from edge + immediately flick downward (no holding) → empty TextEditor opens. Type via keyboard, tap Send. ✅
8. Terminal is visible underneath overlay throughout. ✅
9. ScrollWheelOverlay (right edge) still works. ✅
10. No voice on the home grid (overlay only mounts when in a session). ✅

- [ ] **Step 3: Update README**

In `ios/README.md`, add VoicePushToTalkOverlay to the Views section:

```
│   ├── VoicePushToTalkOverlay.swift  left-edge voice / type-path (spec § 9)
```

Commit:

```bash
git add ios/README.md
git commit -m "docs: README — P4 voice overlay"
```

---

## Done Criteria

- [ ] All 8 tasks complete.
- [ ] `xcodebuild test` is green.
- [ ] `VoicePushToTalkOverlay.swift` exists and is in project.pbxproj.
- [ ] SpeechRecognizer publishes `audioLevel`.

## Hand-off

After P4, the remaining plans are P5 (Settings reorganization + snippets editor — independent) and P6 (File browser — depends on P1's capsule chrome).
