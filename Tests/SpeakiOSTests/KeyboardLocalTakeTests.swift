#if IOS_KEYBOARD_FEATURE
import Foundation
import SpeakCore
import XCTest

@MainActor
final class KeyboardLocalTakeTests: XCTestCase {
    private var file: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("keyboard-\(UUID()).wav")
    }

    func testEarlyAppleFinal_preservesEarlierWordsAndIgnoresOldCallbacks() {
        var segments = KeyboardAppleSegments()
        let first = segments.begin()
        XCTAssertEqual(segments.receive("one", final: false, from: first), "one")
        XCTAssertTrue(segments.confirmed.isEmpty)
        XCTAssertEqual(segments.receive("One.", final: true, from: first), "One.")
        XCTAssertNil(segments.active)
        let second = segments.begin()
        XCTAssertNil(segments.receive("late", final: true, from: first))
        XCTAssertEqual(segments.receive("more", final: false, from: second), "One. more")
        XCTAssertEqual(segments.confirmed, "One.")
        XCTAssertEqual(segments.receive("More.", final: true, from: second), "One. More.")
        XCTAssertNil(segments.receive("duplicate", final: true, from: second))
        XCTAssertEqual(segments.confirmed, "One. More.")
    }

    func testDualPass_sendsIdenticalAudioToAppleAndTheParakeetFile() async throws {
        let take = KeyboardLocalTake(preferred: .parakeetV2)
        let url = file
        defer { take.discard() }
        take.begin(rate: 16_000, file: url, apple: true)
        var preview: [Int16] = []
        for chunk: [Int16] in [[-32_768, 0], [100, 32_767]] {
            take.accept(chunk) { preview += chunk; return true }
        }
        let result = try await take.finish(confirmedApple: "Apple's wording") { wav in
            let data = try Data(contentsOf: wav)
            XCTAssertEqual(data.dropFirst(44), preview.withUnsafeBytes { Data($0) })
            return "  Parakeet final  "
        }
        XCTAssertEqual(preview, [-32_768, 0, 100, 32_767])
        XCTAssertEqual(result, .init(text: "Parakeet final", model: .parakeetV2, fallback: nil))
        take.discard()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testFailedEmptyOrSlowParakeet_usesConfirmedAppleResult() async throws {
        for failure in 0...2 {
            let take = KeyboardLocalTake(preferred: .parakeetV3)
            defer { take.discard() }
            take.begin(rate: 48_000, file: file, apple: true)
            take.accept([1, 2, 3]) { true }
            let result = try await take.finish(confirmedApple: "  Apple final  ") { _ in
                if failure == 0 { throw CocoaError(.fileReadUnknown) }
                return failure == 1 ? "" : nil
            }
            XCTAssertEqual(result.text, "Apple final")
            XCTAssertEqual(result.model, .apple)
            XCTAssertEqual(result.fallback, .unavailable)
        }
    }

    func testMemoryWarning_retiresParakeetAndKeepsFeedingApple() async throws {
        let url = file
        let take = KeyboardLocalTake(preferred: .parakeetV2)
        defer { take.discard() }
        take.begin(rate: 16_000, file: url, apple: true)
        take.accept([1, 2]) { true }
        take.dropParakeet(.memory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        var fed = false
        take.accept([3, 4]) { fed = true; return true }
        XCTAssertTrue(fed)
        let result = try await take.finish(confirmedApple: "Still here") { _ in
            XCTFail("Cannot restart a released model")
            return nil
        }
        XCTAssertEqual(result, .init(text: "Still here", model: .apple, fallback: .memory))
    }

    func testMemoryRecovery_stopsAsSoonAsHeadroomReturnsAndIsBounded() async {
        var polls = 0
        await KeyboardMemoryBudget.waitForRecovery(ready: { polls >= 3 }, sleep: { polls += 1 })
        XCTAssertEqual(polls, 3)
        polls = 0
        await KeyboardMemoryBudget.waitForRecovery(ready: { false }, sleep: { polls += 1 })
        XCTAssertEqual(polls, 10)
    }

    func testLongParakeetTakes_keepEverySampleWithAndWithoutApplePreview() async throws {
        for apple in [true, false] {
            let take = KeyboardLocalTake(preferred: apple ? .parakeetV2 : .parakeetV3)
            let url = file
            defer { take.discard() }
            take.begin(rate: 16_000, file: url, apple: apple)
            XCTAssertNil(take.appleOnlyLimit)
            let second = [Int16](repeating: 1, count: 16_000)
            for _ in 0..<151 { take.accept(second) { true } }
            take.accept([42]) { true }
            XCTAssertTrue(take.usesParakeet)
            XCTAssertEqual(take.appleLive, apple)
            XCTAssertEqual(take.extraDecodeSeconds, 30)
            let result = try await take.finish(confirmedApple: apple ? "Apple" : nil) { wav in
                let data = try Data(contentsOf: wav)
                XCTAssertEqual(data.count, 44 + (151 * 16_000 + 1) * 2)
                XCTAssertEqual(Array(data.suffix(2)), [42, 0])
                return "Whole recording"
            }
            XCTAssertEqual(result.model, apple ? .parakeetV2 : .parakeetV3)
            XCTAssertNil(result.fallback)
        }
    }

    func testAppleOnlyKeepsItsOwnLimit() {
        let take = KeyboardLocalTake(preferred: .apple)
        XCTAssertEqual(take.appleOnlyLimit, 120)
        XCTAssertEqual(take.extraDecodeSeconds, 0)
    }

    func testMidRecordingFallbackUsesElapsedAudioForAppleOnlyStop() {
        let take = KeyboardLocalTake(preferred: .parakeetV2)
        defer { take.discard() }
        take.begin(rate: 8_000, file: file, apple: true)
        let audio = [Int16](repeating: 1, count: 8_000)
        for _ in 0..<120 { take.accept(audio) { true } }
        XCTAssertFalse(take.appleLimitReached)
        take.dropParakeet(.memory)
        XCTAssertTrue(take.appleLimitReached)
    }

    func testPreviewFailure_canStillReturnParakeet() async throws {
        let take = KeyboardLocalTake(preferred: .parakeetV3)
        defer { take.discard() }
        take.begin(rate: 16_000, file: file, apple: true)
        take.accept([1]) { false }
        XCTAssertFalse(take.appleLive)
        XCTAssertTrue(take.canRecord)
        let result = try await take.finish(confirmedApple: nil) { _ in "Finished" }
        XCTAssertEqual(result.model, .parakeetV3)
    }

    func testAppleFailureAfterOneMinute_keepsRecordingForParakeet() async throws {
        let take = KeyboardLocalTake(preferred: .parakeetV2)
        let url = file
        defer { take.discard() }
        take.begin(rate: 16_000, file: url, apple: true)
        take.accept([Int16](repeating: 1, count: 959_000)) { true }
        take.accept([Int16](repeating: 2, count: 1_024)) { false }
        XCTAssertFalse(take.appleLive)
        XCTAssertNil(take.appleOnlyLimit)
        take.accept([Int16](repeating: 3, count: 8_000)) { false }
        XCTAssertTrue(take.usesParakeet)
        let result = try await take.finish(confirmedApple: nil) { file in
            XCTAssertEqual(file, url)
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
            return "All the words"
        }
        XCTAssertEqual(result.model, .parakeetV2)
        XCTAssertEqual(result.text, "All the words")
    }

    func testBothPassesFail_doNotPromoteAnUnconfirmedDraft() async {
        let take = KeyboardLocalTake(preferred: .parakeetV2)
        defer { take.discard() }
        take.begin(rate: 16_000, file: file, apple: true)
        take.accept([1]) { true }
        do {
            _ = try await take.finish(confirmedApple: nil) { _ in nil }
            XCTFail("There is no confirmed transcript")
        } catch {
            XCTAssertFalse(error is CancellationError)
        }
    }

    func testCancelDuringFinalisation_discardsBothResults() async {
        let take = KeyboardLocalTake(preferred: .parakeetV2)
        take.begin(rate: 16_000, file: file, apple: true)
        take.accept([1]) { true }
        do {
            _ = try await take.finish(confirmedApple: "Apple") { _ in
                take.discard()
                return "late"
            }
            XCTFail("A cancelled result escaped")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }
}
#endif
