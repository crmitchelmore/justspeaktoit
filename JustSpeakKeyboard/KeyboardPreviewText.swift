import SwiftUI
import UIKit

/// Keep the other app's field focused. The preview is a scrollable display,
/// never a text entry responder, and all edits stay in the keyboard draft.
struct KeyboardPreviewText: UIViewRepresentable {
    let text: String
    let selection: NSRange?
    let choose: (Int, Bool) -> Void

    func makeUIView(context: Context) -> Transcript {
        let view = Transcript()
        view.isEditable = false
        view.isSelectable = false
        view.textContainerInset = UIEdgeInsets(top: 2, left: 1, bottom: 2, right: 2)
        view.textContainer.lineFragmentPadding = 0
        view.backgroundColor = .clear
        view.maximumContentSizeCategory = .accessibilityMedium
        view.accessibilityIdentifier = "keyboardLiveTranscript"
        view.isAccessibilityElement = true
        view.accessibilityTraits = [.adjustable, .updatesFrequently]
        view.accessibilityHint = "Swipe up or down to select a word for alternatives."
        view.addGestureRecognizer(UITapGestureRecognizer(target: view, action: #selector(Transcript.tapped)))
        return view
    }

    func updateUIView(_ view: Transcript, context: Context) {
        view.choose = choose
        view.render(text, selection: selection)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Transcript, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 200, height: proposal.height ?? 46)
    }

    final class Transcript: UITextView {
        var choose: ((Int, Bool) -> Void)?
        private var selected: NSRange?
        private let marker = UIView()
        private var followEnd = true
        private var scrollTarget: NSRange?
        override var canBecomeFirstResponder: Bool { false }

        func render(_ content: String, selection: NSRange?) {
            guard !content.utf16.elementsEqual((text ?? "").utf16) || selection != selected else { return }
            let hasSelectionChange = selection != selected
            let nearBottom = contentSize.height - contentOffset.y <= bounds.height + 10
            followEnd = selection == nil && (hasSelectionChange || nearBottom)
            selected = selection
            let display = NSMutableAttributedString(string: content, attributes: [
                .font: UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection),
                .foregroundColor: UIColor.label
            ])
            if let selection, NSMaxRange(selection) <= display.length {
                display.addAttribute(.backgroundColor, value: UIColor.systemBlue.withAlphaComponent(0.25),
                                     range: selection)
            }
            attributedText = display
            accessibilityLabel = content
            accessibilityValue = selection.map { (content as NSString).substring(with: $0) }
            if hasSelectionChange || followEnd {
                scrollTarget = selection ?? NSRange(location: display.length, length: 0)
            }
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            if let target = scrollTarget, NSMaxRange(target) <= text.utf16.count, !isDragging, !isDecelerating {
                scrollTarget = nil
                scrollRangeToVisible(target)
            }
            marker.isHidden = true
            if let selected, selected.length == 0,
               let position = position(from: beginningOfDocument, offset: selected.location) {
                if marker.superview == nil { addSubview(marker) }
                marker.isUserInteractionEnabled = false
                marker.backgroundColor = .systemBlue
                marker.frame = caretRect(for: position)
                marker.isHidden = false
            }
        }

        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            let point = gesture.location(in: self)
            guard let position = closestPosition(to: point) else { return }
            let caret = offset(from: beginningOfDocument, to: position)
            let hit = characterRange(at: point).map { offset(from: beginningOfDocument, to: $0.start) } ?? caret
            let word = KeyboardComposer.wordRange(at: hit, in: text)
            if word == nil || word == selected {
                choose?(caret, true)
            } else {
                choose?(hit, false)
            }
        }

        override func accessibilityIncrement() {
            seek(from: selected.map(NSMaxRange) ?? 0, step: 1)
        }

        override func accessibilityDecrement() {
            seek(from: (selected?.location ?? text.utf16.count) - 1, step: -1)
        }

        private func seek(from start: Int, step: Int) {
            var offset = start
            while offset >= 0, offset < text.utf16.count {
                if let word = KeyboardComposer.wordRange(at: offset, in: text) {
                    choose?(word.location, false)
                    return
                }
                offset += step
            }
        }
    }
}
