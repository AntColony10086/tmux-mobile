import UIKit
import SwiftTerm

/// `inputAccessoryView` for the soft keyboard while a terminal is focused.
///
/// Provides keys the iOS keyboard doesn't natively offer:
/// `Esc | Tab | Ctrl | ← ↓ ↑ → | ⌃C | ⌃D | ⌃Z`.
///
/// `Ctrl` is a sticky modifier — tap to arm, then type any letter on the soft
/// keyboard to send it as `Ctrl+<letter>`. SwiftTerm auto-resets the modifier
/// after one keystroke and posts `terminalViewControlModifierReset`, which
/// this view observes to clear the visual highlight.
final class TerminalAccessoryBar: UIInputView {
    weak var terminalView: TerminalView? {
        didSet { updateCtrlButton() }
    }

    private let ctrlButton = UIButton(type: .system)

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: 48),
                   inputViewStyle: .keyboard)
        translatesAutoresizingMaskIntoConstraints = false

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceHorizontal = true
        addSubview(scroll)

        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = 6
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)

        let buttons: [UIButton] = [
            makeButton("Esc")  { [weak self] in self?.send([0x1b]) },
            makeButton("Tab")  { [weak self] in self?.send([0x09]) },
            ctrlButton,
            makeButton("←")    { [weak self] in self?.send([0x1b, 0x5b, 0x44]) },
            makeButton("↓")    { [weak self] in self?.send([0x1b, 0x5b, 0x42]) },
            makeButton("↑")    { [weak self] in self?.send([0x1b, 0x5b, 0x41]) },
            makeButton("→")    { [weak self] in self?.send([0x1b, 0x5b, 0x43]) },
            makeButton("⌃C")  { [weak self] in self?.send([0x03]) },
            makeButton("⌃D")  { [weak self] in self?.send([0x04]) },
            makeButton("⌃Z")  { [weak self] in self?.send([0x1a]) },
        ]

        styleButton(ctrlButton, title: "Ctrl")
        ctrlButton.addAction(UIAction { [weak self] _ in
            guard let self, let tv = self.terminalView else { return }
            tv.controlModifier.toggle()
            self.updateCtrlButton()
        }, for: .touchUpInside)

        for b in buttons {
            stack.addArrangedSubview(b)
        }

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),

            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 6),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -6),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -10),
            stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor, constant: -12),
        ])

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(ctrlReset),
            name: .terminalViewControlModifierReset,
            object: nil
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Helpers

    private func send(_ bytes: [UInt8]) {
        terminalView?.send(data: bytes[...])
    }

    private func makeButton(_ title: String, action: @escaping () -> Void) -> UIButton {
        let b = UIButton(type: .system)
        styleButton(b, title: title)
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return b
    }

    private func styleButton(_ b: UIButton, title: String) {
        var config = UIButton.Configuration.gray()
        config.title = title
        config.cornerStyle = .medium
        config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12)
        config.baseForegroundColor = .label
        b.configuration = config
        b.translatesAutoresizingMaskIntoConstraints = false
    }

    private func updateCtrlButton() {
        let armed = terminalView?.controlModifier ?? false
        var config = UIButton.Configuration.gray()
        if armed {
            config = UIButton.Configuration.filled()
            config.baseBackgroundColor = .systemBlue
            config.baseForegroundColor = .white
        } else {
            config.baseForegroundColor = .label
        }
        config.title = "Ctrl"
        config.cornerStyle = .medium
        config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12)
        ctrlButton.configuration = config
    }

    @objc private func ctrlReset() {
        updateCtrlButton()
    }
}
