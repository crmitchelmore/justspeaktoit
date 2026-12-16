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
        if !context.environment.isEnabled { button.endPress() }
        button.isEnabled = context.environment.isEnabled
        button.setTitle(title, for: .normal)
        button.titleLabel?.font = .preferredFont(forTextStyle: modifier ? .callout : .title3,
                                                 compatibleWith: button.traitCollection)
        button.accessibilityLabel = label
        button.accessibilityIdentifier = identifier
        button.accessibilityTraits = selected ? [.keyboardKey, .selected] : [.keyboardKey]
        button.configureCap(modifier: modifier, selected: selected)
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
    private var restColor: UIColor = .secondarySystemGroupedBackground
    private var heldColor: UIColor = .systemGray3
    private static let selectedHeldColor = UIColor { traits in
        traits.userInterfaceStyle == .dark ? .lightGray : .darkGray
    }

    func configureCap(modifier: Bool, selected: Bool) {
        let rest: UIColor = selected ? .label : (modifier ? .systemGray4 : .secondarySystemGroupedBackground)
        let held: UIColor = selected ? Self.selectedHeldColor : .systemGray3
        setTitleColor(selected ? .systemBackground : .label, for: .normal)
        guard rest != restColor || held != heldColor else { return }
        restColor = rest
        heldColor = held
        layer.removeAnimation(forKey: "backgroundColor")
        backgroundColor = isHighlighted ? held : rest
    }

    private var repeatTimer: Timer?
    private var didRepeat = false
    private var pressedAction: (() -> Void)?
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
    required init?(coder: NSCoder) { nil }

    override var isHighlighted: Bool {
        didSet {
            guard oldValue != isHighlighted else { return }
            titleLabel?.transform = isHighlighted ? CGAffineTransform(translationX: 0, y: 2) : .identity
            if isHighlighted {
                layer.removeAllAnimations()
                backgroundColor = heldColor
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
        // SwiftUI can reconfigure a key between touch-down and release.
        // Never redirect the remainder of this press into a different target.
        pressedAction = action
        guard repeats else { return }
        began = Date()
        scheduleRepeat(after: DeleteRepeat.initialDelay)
    }

    private func scheduleRepeat(after delay: TimeInterval) {
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.window != nil, self.isTracking, self.isTouchInside else { return }
                self.didRepeat = true
                self.pressedAction?()
                guard self.pressedAction != nil else { return }
                self.scheduleRepeat(after: DeleteRepeat.interval(heldFor: Date().timeIntervalSince(self.began)))
            }
        }
        repeatTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    @objc private func commitPress() {
        let commit = didRepeat ? nil : pressedAction
        endPress()
        if isEnabled { commit?() }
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
        pressedAction = nil
        didRepeat = false
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { endPress() }
    }
}
