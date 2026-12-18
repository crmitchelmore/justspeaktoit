import SpeakCore
import XCTest

final class HistoryRecoveryTests: XCTestCase {
    func testCleanupReview_PreservesPunctuationSpacingAndUnicode() {
        let diff = HistoryCleanupDiff(original: "Hi, Zoë!", polished: "Hi Zoë?")
        XCTAssertEqual(diff.changes.map(\.before), [",", "!"])
        XCTAssertEqual(diff.changes.map(\.after), ["", "?"])
        XCTAssertEqual(diff.changes.map(\.position), [3, 8])
        XCTAssertTrue(diff.caption(at: 1).contains("Change 2 of 2"))
        XCTAssertTrue(HistoryCleanupDiff(original: "Same", polished: "Same").changes.isEmpty)
        let insert = HistoryCleanupDiff(original: "One", polished: "One more.")
        XCTAssertEqual(insert.changes.map(\.after), [" more."])
    }

    func testRecovery_PrefersSurvivingTextAndDoesNotInferFailureFromMissingEvidence() {
        let uncertain = HistoryRecovery.summary(audio: .unavailable, hasText: true, final: nil)
        XCTAssertTrue(uncertain.hasPrefix("Copy the saved text first."))
        XCTAssertTrue(uncertain.contains("Final status unknown"))
        XCTAssertTrue(uncertain.contains("Delivery not verified"))
        let audio = HistoryRecovery.summary(audio: .available, hasText: false, final: nil)
        XCTAssertTrue(audio.hasPrefix("Listen before retrying."))
        let partial = HistoryRecovery.summary(audio: .synced, hasText: true, final: false, delivery: "Copied")
        XCTAssertTrue(partial.contains("Partial text saved"))
        XCTAssertTrue(partial.hasSuffix("Copied"))
    }
}
