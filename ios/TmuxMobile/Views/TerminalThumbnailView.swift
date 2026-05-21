import SwiftUI
import UIKit

/// Renders the supplied text in a tight monospaced grid at 4pt for
/// cold tmux session cards in the home grid (§ 8). The text comes
/// from `tmux capture-pane -p`, polled by TmuxPreviewPoller.
///
/// ANSI escape sequences may show through as artifacts — acceptable
/// for tiny pattern-recognition thumbnails.
struct TerminalThumbnailView: UIViewRepresentable {
    let text: String
    let foreground: UIColor
    let background: UIColor

    init(text: String,
         foreground: UIColor = .white,
         background: UIColor = .black) {
        self.text = text
        self.foreground = foreground
        self.background = background
    }

    func makeUIView(context: Context) -> ThumbnailLabel {
        let v = ThumbnailLabel()
        v.backgroundColor = background
        v.foregroundColor = foreground
        return v
    }

    func updateUIView(_ uiView: ThumbnailLabel, context: Context) {
        uiView.foregroundColor = foreground
        uiView.backgroundColor = background
        uiView.update(text: text)
    }
}

/// UIView that draws the supplied text in 4pt Menlo. Internal to
/// TerminalThumbnailView; not for general use.
final class ThumbnailLabel: UIView {
    var foregroundColor: UIColor = .white
    private var text: String = ""

    private static let font: UIFont =
        UIFont(name: "Menlo-Regular", size: 4)
        ?? UIFont.monospacedSystemFont(ofSize: 4, weight: .regular)

    func update(text: String) {
        self.text = text
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.setFillColor(backgroundColor?.cgColor ?? UIColor.black.cgColor)
        ctx.fill(rect)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: Self.font,
            .foregroundColor: foregroundColor.withAlphaComponent(0.85)
        ]
        let attributed = NSAttributedString(string: text, attributes: attrs)
        attributed.draw(in: rect.insetBy(dx: 2, dy: 2))
    }
}
