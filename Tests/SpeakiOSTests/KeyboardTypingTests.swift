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
            for x in [CGFloat(3), space.bounds.maxX - 3] {
                let point = space.convert(CGPoint(x: x, y: space.bounds.midY), to: panel)
                let hit = try XCTUnwrap(panel.hitTest(point, with: nil) as? UIButton, "Panel \(panel.bounds), space \(space.bounds), point \(point)")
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
