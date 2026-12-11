import SpeakCore
import XCTest

final class KeyboardUndoTrackerTests: XCTestCase {
    func testRecordAndUndo_matchingContext_returnsInsertedCharacterCount() {
        var tracker = KeyboardUndoTracker()
        let docID = UUID()

        tracker.recordInsertion(" hello world", in: docID)
        XCTAssertTrue(tracker.canUndo(in: docID, contextBeforeInput: "Prefix hello world"))

        let count = tracker.consumeUndoDeleteCount(in: docID, contextBeforeInput: "Prefix hello world")
        XCTAssertEqual(count, " hello world".count)
        XCTAssertNil(tracker.pending)
        XCTAssertFalse(tracker.canUndo(in: docID, contextBeforeInput: "Prefix"))
    }

    func testCanUndo_differentDocument_returnsFalse() {
        var tracker = KeyboardUndoTracker()
        tracker.recordInsertion("hello", in: UUID())

        XCTAssertFalse(tracker.canUndo(in: UUID(), contextBeforeInput: "hello"))
    }

    func testCanUndo_userEditedAfterInsertion_returnsFalse() {
        var tracker = KeyboardUndoTracker()
        let docID = UUID()
        tracker.recordInsertion("hello", in: docID)

        XCTAssertFalse(tracker.canUndo(in: docID, contextBeforeInput: "hello there"))
        XCTAssertNil(tracker.consumeUndoDeleteCount(in: docID, contextBeforeInput: "hello there"))
    }

    func testCanUndo_truncatedHostContextMatchingTail_returnsTrue() {
        var tracker = KeyboardUndoTracker()
        let docID = UUID()
        let longText = "This is a much longer dictated sentence that exceeds host context"
        tracker.recordInsertion(longText, in: docID)

        XCTAssertTrue(tracker.canUndo(in: docID, contextBeforeInput: "exceeds host context"))
        XCTAssertEqual(
            tracker.consumeUndoDeleteCount(in: docID, contextBeforeInput: "exceeds host context"),
            longText.count
        )
    }

    func testRecordInsertion_whitespaceOnly_isIgnored() {
        var tracker = KeyboardUndoTracker()
        tracker.recordInsertion("   \n ", in: UUID())
        XCTAssertNil(tracker.pending)
    }
}
