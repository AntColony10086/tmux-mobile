import SwiftUI
import UIKit

/// A zero-size view used as `inputView` on the text view so the soft
/// keyboard takes no screen space while the text view stays first
/// responder. Lets the caret remain visible and tap-positionable without
/// the system keyboard showing.
final class HiddenKeyboardInputView: UIView {
    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 0, height: 0))
        backgroundColor = .clear
        autoresizingMask = []
        translatesAutoresizingMaskIntoConstraints = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override var intrinsicContentSize: CGSize { .zero }
}

/// UITextView subclass that reports only a height (never a width) via
/// `intrinsicContentSize`. The default UITextView lets text widen the
/// view's intrinsic width too, which in our SwiftUI HStack would stretch
/// the whole input bar horizontally as the user types past the visible
/// width. We want the view's width to be whatever SwiftUI gives it (the
/// HStack's flexible slot), and only its height to follow content.
final class AutoResizingTextView: UITextView {
    var maxAutoHeight: CGFloat = 120
    /// Floor on the reported intrinsic height. Set to the surrounding
    /// button-row height (40pt) so single-line text never causes the
    /// frame to grow past the buttons, eliminating the trailing-button
    /// jostle when the user types into an empty field.
    var minAutoHeight: CGFloat = 40

    override var intrinsicContentSize: CGSize {
        if isScrollEnabled {
            return CGSize(width: UIView.noIntrinsicMetric, height: UIView.noIntrinsicMetric)
        }
        let width = bounds.width
        guard width > 0 else {
            return CGSize(width: UIView.noIntrinsicMetric, height: UIView.noIntrinsicMetric)
        }
        let needed = sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let clamped = min(max(minAutoHeight, needed), maxAutoHeight)
        return CGSize(width: UIView.noIntrinsicMetric, height: clamped)
    }

    override var bounds: CGRect {
        didSet {
            if !isScrollEnabled && oldValue.width != bounds.width {
                invalidateIntrinsicContentSize()
            }
        }
    }
}

/// SwiftUI wrapper around UITextView that decouples first-responder state
/// from soft-keyboard visibility:
///   - Always first responder when `isActive`, so the caret is visible
///     and tappable to move the insertion point.
///   - `keyboardVisible` controls whether the system keyboard appears
///     (inputView=nil) or is suppressed (inputView=HiddenKeyboardInputView).
///   - `cursorPosition` is exported so callers (the mic button) can insert
///     transcribed text at the caret instead of always appending.
///   - `interceptKey` lets the caller short-circuit a keystroke before it
///     reaches the text — used for the Ctrl sticky modifier (tap Ctrl,
///     then the next letter is sent as Ctrl+letter directly to the PTY
///     and never appears in the text field).
struct InputTextView: UIViewRepresentable {
    @Binding var text: String
    @Binding var cursorPosition: Int
    let isActive: Bool
    let keyboardVisible: Bool
    /// Maximum height (in points) the field can grow to. Once the content
    /// would exceed this, scrolling is enabled so the field's frame stays
    /// bounded and SwiftUI's outer .frame(maxHeight:) is respected.
    let maxHeight: CGFloat
    let onSubmit: () -> Void
    let interceptKey: (String) -> Bool

    func makeUIView(context: Context) -> UITextView {
        let tv = AutoResizingTextView()
        tv.maxAutoHeight = maxHeight
        tv.delegate = context.coordinator
        tv.font = UIFont.preferredFont(forTextStyle: .body)
        tv.adjustsFontForContentSizeCategory = true
        tv.backgroundColor = .clear
        // Top inset bumped to 30pt to clear the 22×22 ⛶ expand overlay
        // (22pt icon + 6pt leading padding + 2pt breathing room) that sits
        // at the top-left corner of the text field. Left inset shifted right
        // to 36pt so the first-line cursor clears the button width too.
        tv.textContainerInset = UIEdgeInsets(top: 30, left: 36, bottom: 8, right: 12)
        tv.textContainer.lineFragmentPadding = 0
        tv.textContainer.widthTracksTextView = true
        tv.returnKeyType = .send
        tv.text = text
        tv.isScrollEnabled = false
        tv.autocapitalizationType = .sentences
        tv.autocorrectionType = .yes
        tv.smartDashesType = .no
        tv.smartQuotesType = .no
        tv.smartInsertDeleteType = .no
        tv.inputAccessoryView = nil
        // Don't let UITextView fight SwiftUI for horizontal sizing — its
        // intrinsicContentSize already reports noIntrinsicMetric for width,
        // and these priorities make sure SwiftUI's parent layout decides.
        tv.setContentHuggingPriority(.defaultLow, for: .horizontal)
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        applyInputView(to: tv)

        if isActive {
            DispatchQueue.main.async {
                _ = tv.becomeFirstResponder()
            }
        }
        return tv
    }

    func updateUIView(_ tv: UITextView, context: Context) {
        // Refresh coordinator's snapshot of the View struct so its delegate
        // callbacks see the latest closures / bindings.
        context.coordinator.parent = self
        if let atv = tv as? AutoResizingTextView {
            atv.maxAutoHeight = maxHeight
        }

        if tv.text != text {
            tv.text = text
            let clamped = min(cursorPosition, (tv.text as NSString).length)
            tv.selectedRange = NSRange(location: clamped, length: 0)
        }

        applyInputView(to: tv)
        applyAutoSize(to: tv)

        if isActive {
            if !tv.isFirstResponder {
                DispatchQueue.main.async {
                    _ = tv.becomeFirstResponder()
                }
            }
        } else {
            if tv.isFirstResponder {
                tv.resignFirstResponder()
            }
        }
    }

    /// Toggle UITextView's scroll mode based on content height. While the
    /// content fits within `maxHeight`, isScrollEnabled = false so the view
    /// auto-sizes via intrinsicContentSize and SwiftUI's layout fits the
    /// content. Once content exceeds maxHeight, isScrollEnabled = true so
    /// the view stops growing and scrolls internally — outer SwiftUI
    /// .frame(maxHeight:) then clamps cleanly.
    private func applyAutoSize(to tv: UITextView) {
        let width = tv.bounds.width
        guard width > 0 else { return }
        let needed = tv.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let shouldScroll = needed > maxHeight
        if tv.isScrollEnabled != shouldScroll {
            tv.isScrollEnabled = shouldScroll
            tv.invalidateIntrinsicContentSize()
        }
    }

    private func applyInputView(to tv: UITextView) {
        let wantHidden = !keyboardVisible
        let isHidden = tv.inputView is HiddenKeyboardInputView
        if wantHidden != isHidden {
            tv.inputView = wantHidden ? HiddenKeyboardInputView() : nil
            if tv.isFirstResponder {
                tv.reloadInputViews()
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: InputTextView
        init(parent: InputTextView) { self.parent = parent }

        func textViewDidChange(_ tv: UITextView) {
            parent.text = tv.text
            parent.cursorPosition = tv.selectedRange.location
            // Re-evaluate scroll-vs-grow now that content height changed.
            // SwiftUI will pick up the new intrinsicContentSize on the
            // next layout pass.
            let width = tv.bounds.width
            guard width > 0 else { return }
            let needed = tv.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
            let shouldScroll = needed > parent.maxHeight
            if tv.isScrollEnabled != shouldScroll {
                tv.isScrollEnabled = shouldScroll
                tv.invalidateIntrinsicContentSize()
            }
        }

        func textViewDidChangeSelection(_ tv: UITextView) {
            parent.cursorPosition = tv.selectedRange.location
        }

        func textView(_ tv: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            if text == "\n" {
                parent.onSubmit()
                return false
            }
            if parent.interceptKey(text) {
                return false
            }
            return true
        }
    }
}
