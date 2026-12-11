import SwiftUI
import UIKit

/// A native key owns its entire cell, including the visually empty space around the cap.
struct KeyboardTypingKey: UIViewRepresentable {
    let title: String
    let label: String
    let identifier: String
    var modifier = false
    var selected = false
    var repeats = false
    let action: () -> Void

    func makeUIView(context: Context) -> TypingButton { TypingButton(type: .custom) }

    func updateUIView(_ button: TypingButton, context: Context) {
        button.setTitle(title, for: .normal)
        button.titleLabel?.font = .preferredFont(forTextStyle: modifier ? .callout : .title3,
                                                 compatibleWith: button.traitCollection)
        button.accessibilityLabel = label
        button.accessibilityIdentifier = identifier
        button.accessibilityTraits = selected ? [.keyboardKey, .selected] : [.keyboardKey]
        button.restColor = selected ? .systemBlue : (modifier ? .systemGray4 : .secondarySystemGroupedBackground)
        button.setTitleColor(selected ? .white : .label, for: .normal)
        button.repeats = repeats
        button.action = action
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: TypingButton, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 34, height: proposal.height ?? 44)
    }

    static func dismantleUIView(_ button: TypingButton, coordinator: ()) { button.endPress() }
}

final class TypingButton: UIButton {
    var action: (() -> Void)?
    var repeats = false
    var restColor: UIColor = .secondarySystemGroupedBackground {
        didSet { if oldValue != restColor, !isHighlighted { backgroundColor = restColor } }
    }

    private var repeatTimer: Timer?
    private var didRepeat = false
    private var began = Date()

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 5
        backgroundColor = restColor
        titleLabel?.adjustsFontForContentSizeCategory = true
        maximumContentSizeCategory = .accessibilityMedium
        titleLabel?.adjustsFontSizeToFitWidth = true
        titleLabel?.minimumScaleFactor = 0.72
        addTarget(self, action: #selector(startPress), for: .touchDown)
        addTarget(self, action: #selector(commitPress), for: .touchUpInside)
        addTarget(self, action: #selector(endPress), for: [.touchUpOutside, .touchCancel])
        addTarget(self, action: #selector(stopRepeat), for: .touchDragExit)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isHighlighted: Bool {
        didSet {
            guard oldValue != isHighlighted else { return }
            if isHighlighted {
                layer.removeAllAnimations()
                backgroundColor = .systemGray
            } else {
                // A short fade keeps fast taps visible without moving adjacent keys.
                UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.14,
                               delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
                    self.backgroundColor = self.restColor
                }
            }
        }
    }

    @objc private func startPress() {
        endPress()
        guard repeats else { return }
        began = Date()
        scheduleRepeat(after: DeleteRepeat.initialDelay)
    }

    private func scheduleRepeat(after delay: TimeInterval) {
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.window != nil, self.isTracking, self.isTouchInside else { return }
                self.didRepeat = true
                self.action?()
                self.scheduleRepeat(after: DeleteRepeat.interval(heldFor: Date().timeIntervalSince(self.began)))
            }
        }
        repeatTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    @objc private func commitPress() {
        let commit = !didRepeat
        endPress()
        if commit { action?() }
    }

    override func accessibilityActivate() -> Bool {
        guard isEnabled, let action else { return false }
        action()
        return true
    }

    @objc private func stopRepeat() {
        repeatTimer?.invalidate()
        repeatTimer = nil
    }

    @objc func endPress() {
        stopRepeat()
        didRepeat = false
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { endPress() }
    }
}
