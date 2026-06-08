import SwiftUI
import UIKit

enum GestureAwareRootRefreshPolicy {
    static func shouldReplaceRoot(lastFingerprint: Int?, nextFingerprint: Int) -> Bool {
        lastFingerprint != nextFingerprint
    }
}

enum GestureAwareScrollPointMapper {
    static func contentPoint(locationInScrollView point: CGPoint,
                             contentOffset: CGPoint) -> CGPoint {
        CGPoint(
            x: point.x + contentOffset.x,
            y: point.y + contentOffset.y
        )
    }
}

enum GestureAwareLongPressStatePolicy {
    static func shouldCancelVoiceOverlay(for state: UIGestureRecognizer.State) -> Bool {
        state == .cancelled || state == .failed
    }
}

/// Replaces SwiftUI's `ScrollView` for grid / list. Uses a real
/// UIScrollView whose pan gesture is configured to **require child
/// taps and long-presses to fail first** (`require(toFail:)`):
///
///  - Finger moves >18pt → tap + long-press fail → pan starts → scroll
///  - Finger lifts within ~0.3s → tap recognizes → action fires
///  - Finger held 0.4s within 18pt → long-press recognizes → voice
///
/// SwiftUI content is hosted by one `UIHostingController` and refreshed
/// only when `contentFingerprint` changes. Byte-stream redraws flow
/// through `@Environment` observation, so routine terminal output does
/// does not destroy/recreate the hosted SwiftUI tree.
struct GestureAwareScrollView<Content: View>: UIViewRepresentable {

    let isScrollEnabled: Bool

    /// Point in scroll-content space (incl. top spacer).
    let onSingleTap: (CGPoint) -> Void
    let onDoubleTap: (CGPoint) -> Void

    /// Anchor / location in screen coordinates (voice zone overlay).
    let onLongPressBegan:     (_ anchor: CGPoint, _ location: CGPoint) -> Void
    let onLongPressChanged:   (_ location: CGPoint) -> Void
    let onLongPressEnded:     (_ location: CGPoint) -> Void
    let onLongPressCancelled: () -> Void

    /// Current content offset, updated every scroll frame.
    let onScroll: (CGPoint) -> Void

    /// Changes when entries / order or layout-affecting values change;
    /// triggers rootView refresh in updateUIView so the ForEach and grid
    /// layout pick up added/removed sessions, rotation, or pinch changes.
    let contentFingerprint: Int

    @ViewBuilder let content: () -> Content

    func makeUIView(context: Context) -> UIScrollView {
        let scrollView = UIScrollView()
        scrollView.delegate = context.coordinator
        scrollView.alwaysBounceVertical = true
        scrollView.showsVerticalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.backgroundColor = .clear
        scrollView.isScrollEnabled = isScrollEnabled

        // Host SwiftUI content — created ONCE, never replaced.
        let host = UIHostingController(rootView: content())
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        host.sizingOptions = [.intrinsicContentSize]
        context.coordinator.hostingController = host
        context.coordinator.lastFingerprint = contentFingerprint

        scrollView.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            host.view.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
        ])

        // Gesture recognizers on the scroll view itself.
        let singleTap = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1

        let doubleTap = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        singleTap.require(toFail: doubleTap)

        let longPress = UILongPressGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleLongPress(_:)))
        longPress.minimumPressDuration = 0.4
        longPress.allowableMovement = 18

        scrollView.addGestureRecognizer(singleTap)
        scrollView.addGestureRecognizer(doubleTap)
        scrollView.addGestureRecognizer(longPress)

        // Pan waits for tap/long-press to resolve.
        scrollView.panGestureRecognizer.require(toFail: singleTap)
        scrollView.panGestureRecognizer.require(toFail: doubleTap)
        scrollView.panGestureRecognizer.require(toFail: longPress)

        return scrollView
    }

    func updateUIView(_ scrollView: UIScrollView, context: Context) {
        scrollView.isScrollEnabled = isScrollEnabled
        context.coordinator.onScroll           = onScroll
        context.coordinator.onSingleTap        = onSingleTap
        context.coordinator.onDoubleTap        = onDoubleTap
        context.coordinator.onLongPressBegan   = onLongPressBegan
        context.coordinator.onLongPressChanged = onLongPressChanged
        context.coordinator.onLongPressEnded   = onLongPressEnded
        context.coordinator.onLongPressCancelled = onLongPressCancelled

        // Replace rootView only when entries, order, or layout-affecting
        // values change. Day-to-day re-renders (new bytes in a mirror,
        // etc.) are handled by @Environment(AppState.self) auto-update —
        // no need to destroy and recreate the hosted SwiftUI tree.
        if GestureAwareRootRefreshPolicy.shouldReplaceRoot(
            lastFingerprint: context.coordinator.lastFingerprint,
            nextFingerprint: contentFingerprint
        ) {
            context.coordinator.lastFingerprint = contentFingerprint
            UIView.performWithoutAnimation {
                context.coordinator.hostingController?.rootView = content()
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        var hostingController: UIHostingController<Content>?
        var lastFingerprint: Int?

        var onScroll: ((CGPoint) -> Void)?
        var onSingleTap: ((CGPoint) -> Void)?
        var onDoubleTap: ((CGPoint) -> Void)?
        var onLongPressBegan:     ((CGPoint, CGPoint) -> Void)?
        var onLongPressChanged:   ((CGPoint) -> Void)?
        var onLongPressEnded:     ((CGPoint) -> Void)?
        var onLongPressCancelled: (() -> Void)?

        private var longPressAnchorScreen: CGPoint = .zero

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            onScroll?(scrollView.contentOffset)
        }

        @objc func handleSingleTap(_ gesture: UITapGestureRecognizer) {
            guard let sv = gesture.view as? UIScrollView else { return }
            onSingleTap?(
                GestureAwareScrollPointMapper.contentPoint(
                    locationInScrollView: gesture.location(in: sv),
                    contentOffset: sv.contentOffset
                )
            )
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard let sv = gesture.view as? UIScrollView else { return }
            onDoubleTap?(
                GestureAwareScrollPointMapper.contentPoint(
                    locationInScrollView: gesture.location(in: sv),
                    contentOffset: sv.contentOffset
                )
            )
        }

        @objc func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
            guard let sv = gesture.view as? UIScrollView else { return }
            let screenPt = sv.convert(gesture.location(in: sv), to: nil)
            switch gesture.state {
            case .began:
                longPressAnchorScreen = screenPt
                onLongPressBegan?(longPressAnchorScreen, screenPt)
            case .changed:
                onLongPressChanged?(screenPt)
            case .ended:
                onLongPressEnded?(screenPt)
            case .cancelled, .failed:
                if GestureAwareLongPressStatePolicy.shouldCancelVoiceOverlay(for: gesture.state) {
                    onLongPressCancelled?()
                }
            default:
                break
            }
        }
    }
}
