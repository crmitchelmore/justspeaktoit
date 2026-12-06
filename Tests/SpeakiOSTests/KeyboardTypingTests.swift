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
            let host = UIHostingController(rootView: Panel(field: field))
            host.view.frame = CGRect(x: 0, y: 0, width: width, height: 200)
            host.view.layoutIfNeeded()
            let space = try XCTUnwrap(button("keyboardSpace", in: host.view))
            XCTAssertGreaterThan(space.bounds.width, CGFloat(width) / 2)
            for x in [CGFloat(3), space.bounds.maxX - 3] {
                let point = space.convert(CGPoint(x: x, y: space.bounds.midY), to: host.view)
                let hit = try XCTUnwrap(host.view.hitTest(point, with: nil) as? UIButton)
                XCTAssertTrue(hit === space)
                hit.sendActions(for: .touchUpInside)
            }
            XCTAssertEqual(field.text, "  ")
            let delete = try XCTUnwrap(button("keyboardDeleteButton", in: host.view))
            XCTAssertTrue(delete.accessibilityActivate())
            let enter = try XCTUnwrap(button("keyboardReturnButton", in: host.view))
            XCTAssertTrue(enter.accessibilityActivate())
            XCTAssertEqual(field.text, " \n")
        }
    }

    func testPressChangesTheCapAndCancellationLeavesTheHostUntouched() throws {
        let field = UITextView()
        let host = UIHostingController(rootView: Panel(field: field))
        host.view.frame = CGRect(x: 0, y: 0, width: 402, height: 200)
        host.view.layoutIfNeeded()
        let key = try XCTUnwrap(button("keyboardKey-q", in: host.view))
        let normalColor = key.backgroundColor
        key.isHighlighted = true
        XCTAssertNotEqual(key.backgroundColor, normalColor)
        key.sendActions(for: .touchCancel)
        key.isHighlighted = false
        XCTAssertEqual(field.text, "")
        XCTAssertEqual(key.backgroundColor, normalColor)
        key.sendActions(for: .touchUpInside)
        XCTAssertEqual(field.text, "q")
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
