import SwiftUI
import UIKit

/// Right-edge hold-to-scroll for tmux scrollback. Touch lands near the
/// right edge and a background loop fires scroll-line commands while
/// the finger is held away from the anchor: above anchor = scroll up
/// (older), below = scroll down (newer). Speed is tiered by distance
/// from anchor; a dead zone around the anchor lets the user pause
/// scrolling without lifting.
///
/// Copy-mode entry uses `S-PageUp`, which jumps the viewport half a
/// page up — undesirable on every gesture, so the entry state lives on
/// `appState.inScrollback` and persists across gestures. It's cleared
/// only when composed input is sent (which usually exits copy-mode) or
/// warm sessions are torn down.
///
/// No visual is rendered — haptic taps per scroll line are the only
/// feedback.
struct ScrollbackWheelOverlay: View {
    @Environment(AppState.self) private var appState

    /// Touch must start within this many points of the right edge to engage.
    static let edgeWidth: CGFloat = 24
    /// |dy| below this is the dead zone — no scrolling.
    static let deadZone: CGFloat = 15
    /// |dy| at or above this scrolls at `fastInterval` instead of `slowInterval`.
    static let fastZone: CGFloat = 80
    /// Inter-tick delay when finger is in the slow zone (~8 lines/sec).
    static let slowInterval: TimeInterval = 0.125
    /// Inter-tick delay when finger is in the fast zone (~25 lines/sec).
    static let fastInterval: TimeInterval = 0.04

    @State private var anchor: CGPoint? = nil
    @State private var fingerDy: CGFloat = 0
    @State private var scrollTask: Task<Void, Never>? = nil

    private let haptic = UIImpactFeedbackGenerator(style: .light)

    var body: some View {
        GeometryReader { _ in
            Color.clear
        }
        .overlay(alignment: .trailing) {
            Color.clear
                .frame(width: Self.edgeWidth)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .global)
                        .onChanged { value in handleChange(value) }
                        .onEnded { _ in handleEnd() }
                )
        }
    }

    private func handleChange(_ value: DragGesture.Value) {
        if anchor == nil {
            anchor = value.startLocation
            fingerDy = 0
            haptic.prepare()
            startScrollLoop()
        }
        guard let anchorPt = anchor else { return }
        fingerDy = value.location.y - anchorPt.y
    }

    private func handleEnd() {
        scrollTask?.cancel()
        scrollTask = nil
        anchor = nil
        fingerDy = 0
    }

    private func startScrollLoop() {
        scrollTask?.cancel()
        scrollTask = Task { @MainActor in
            while !Task.isCancelled {
                let dy = fingerDy
                let absDy = abs(dy)
                guard absDy >= Self.deadZone else {
                    try? await Task.sleep(for: .milliseconds(50))
                    continue
                }
                let interval = absDy < Self.fastZone ? Self.slowInterval : Self.fastInterval
                let goingUp = dy < 0
                if !appState.inScrollback {
                    appState.activeTerminal?.sendEnterScrollback()
                    appState.inScrollback = true
                    haptic.impactOccurred()
                    if goingUp {
                        // S-PageUp's half-page jump is the first up tick.
                        try? await Task.sleep(for: .seconds(interval))
                        continue
                    }
                }
                if goingUp {
                    appState.activeTerminal?.sendScrollLineUp()
                } else {
                    appState.activeTerminal?.sendScrollLineDown()
                }
                haptic.impactOccurred()
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }
}
