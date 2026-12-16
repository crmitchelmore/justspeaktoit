#if IOS_KEYBOARD_FEATURE
import SwiftUI
import UIKit
import XCTest

@MainActor
final class KeyboardTypingTests: XCTestCase {
    private struct Panel: View {
        let field: UITextView
        @State var page: KeyboardTypingPage = .letters

        var body: some View {
            VStack {
                KeyboardTypingRows(page: $page, insert: field.insertText, delete: field.deleteBackward)
                KeyboardTypingBottomRow(page: $page, insert: field.insertText)
            }
        }
    }

    func testSpaceAcceptsBothEndsOfTheVisibleBarAtCompactAndExpandedWidths() throws {
        for width in [320, 402, 700] {
            let field = UITextView()
            let window = render(field: field, width: CGFloat(width))
            let panel = try XCTUnwrap(window.rootViewController?.view)
            let space = try XCTUnwrap(button("keyboardSpace", in: panel))
            XCTAssertGreaterThan(space.bounds.width, CGFloat(width) / 2)
            for offset in [CGFloat(3), space.bounds.maxX - 3] {
                let point = space.convert(CGPoint(x: offset, y: space.bounds.midY), to: panel)
                let hit = try XCTUnwrap(panel.hitTest(point, with: nil) as? UIButton)
                XCTAssertTrue(hit === space)
                XCTAssertTrue(hit.accessibilityActivate())
            }
            XCTAssertEqual(field.text, "  ")
            let delete = try XCTUnwrap(button("keyboardDeleteButton", in: window))
            XCTAssertTrue(delete.accessibilityActivate())
            let enter = try XCTUnwrap(button("keyboardReturnButton", in: window))
            XCTAssertTrue(enter.accessibilityActivate())
            XCTAssertEqual(field.text, " \n")
        }
    }

    func testPressChangesTheCapAndCancellationLeavesTheHostUntouched() throws {
        let field = UITextView()
        let window = render(field: field, width: 402)
        let key = try XCTUnwrap(button("keyboardKey-q", in: window))
        let normalColor = key.backgroundColor
        key.isHighlighted = true
        XCTAssertNotEqual(key.backgroundColor, normalColor)
        key.sendActions(for: .touchCancel)
        key.isHighlighted = false
        XCTAssertEqual(field.text, "")
        XCTAssertEqual(key.backgroundColor, normalColor)
        XCTAssertTrue(key.accessibilityActivate())
        XCTAssertEqual(field.text, "q")
    }

    func testDeletePressCannotBeRedirectedToAnotherTarget() {
        let key = TypingButton(type: .custom)
        var draft = 0
        var host = 0
        key.repeats = true
        key.action = { draft += 1 }
        key.sendActions(for: .touchDown)
        key.action = { host += 1 }
        key.sendActions(for: .touchUpInside)
        XCTAssertEqual(draft, 1)
        XCTAssertEqual(host, 0)
        key.sendActions(for: .touchDown)
        key.endPress()
        key.sendActions(for: .touchUpInside)
        XCTAssertEqual(host, 0)
    }

    func testKeyTitlesMeetContrastAtRestAndWhileHeld() throws {
        let key = TypingButton(type: .custom)
        key.setTitle("A", for: .normal)
        for style in [UIUserInterfaceStyle.light, .dark] {
            for contrast in [UIAccessibilityContrast.normal, .high] {
                let traits = UITraitCollection {
                    $0.userInterfaceStyle = style
                    $0.accessibilityContrast = contrast
                }
                for (modifier, selected) in [(false, false), (true, false), (true, true)] {
                    key.configureCap(modifier: modifier, selected: selected)
                    let restingFill = try XCTUnwrap(key.backgroundColor)
                    for held in [false, true] {
                        key.isHighlighted = held
                        let fill = try XCTUnwrap(key.backgroundColor)
                        let ink = try luminance(key.currentTitleColor, traits: traits)
                        let cap = try luminance(fill, traits: traits)
                        XCTAssertGreaterThanOrEqual(
                            (max(ink, cap) + 0.05) / (min(ink, cap) + 0.05), 4.5,
                            "style=\(style) contrast=\(contrast) modifier=\(modifier) selected=\(selected) held=\(held)"
                        )
                        if held {
                            XCTAssertNotEqual(fill.resolvedColor(with: traits), restingFill.resolvedColor(with: traits))
                        }
                    }
                    key.isHighlighted = false
                    XCTAssertEqual(key.backgroundColor, restingFill)
                }
            }
        }
    }

    private func luminance(_ color: UIColor, traits: UITraitCollection) throws -> CGFloat {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let rgb = try XCTUnwrap(color.resolvedColor(with: traits).cgColor.converted(
            to: space, intent: .relativeColorimetric, options: nil
        ))
        let channels = try XCTUnwrap(rgb.components)
        XCTAssertEqual(rgb.alpha, 1)
        let linear = channels.prefix(3).map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
    }

    private func render(field: UITextView, width: CGFloat) -> UIWindow {
        let host = UIHostingController(rootView: Panel(field: field).frame(width: width, height: 200))
        host.safeAreaRegions = []
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: 200))
        window.rootViewController = host
        host.view.frame = CGRect(x: 0, y: 0, width: width, height: 200)
        window.isHidden = false
        host.beginAppearanceTransition(true, animated: false)
        host.endAppearanceTransition()
        window.layoutIfNeeded()
        host.view.layoutIfNeeded()
        return window
    }

    private func button(_ identifier: String, in view: UIView) -> TypingButton? {
        if let key = view as? TypingButton, key.accessibilityIdentifier == identifier { return key }
        for child in view.subviews {
            if let found = button(identifier, in: child) { return found }
        }
        return nil
    }
}
#endif
