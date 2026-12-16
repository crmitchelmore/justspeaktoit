#if IOS_KEYBOARD_FEATURE
import Foundation
import XCTest

@MainActor
final class KeyboardContinuationAudioTests: XCTestCase {
    private final class Microphone: KeyboardPCMSource {
        var onStarted: ((Double) -> Void)?
        var onPCM: (([Int16], Double) -> Void)?
        var onError: (() -> Void)?
        var onStopped: (() -> Void)?
        var starts = 0
        var stops = 0
        var cancellations = 0

        func start(id _: UUID, voiceIsolation _: Bool) {
            starts += 1
            onStarted?(16_000)
        }

        func stop() { stops += 1 }
        func cancel() { cancellations += 1 }
        func emit(_ samples: Int16...) { onPCM?(samples, 16_000) }
    }

    private func split(_ audio: KeyboardContinuationAudio) {
        audio.continueAfterStop()
        audio.stop()
    }

    func testSuccessiveSplits_captureOnceAndReplayOnlyNewSamplesBeforeReady() {
        let mic = Microphone()
        let audio = KeyboardContinuationAudio(source: mic)
        var messages: [[Int16]] = []
        var readiness: [[Int16]] = []
        var preRoll: [Int] = []
        var finalized = 0
        audio.onStarted = { rate, seconds in
            XCTAssertEqual(rate, 16_000)
            messages.append([])
            preRoll.append(seconds)
        }
        audio.onPCM = { samples, _ in messages[messages.count - 1].append(contentsOf: samples) }
        audio.onReady = { readiness.append(messages.last ?? []) }
        audio.onStopped = { finalized += 1 }

        XCTAssertTrue(audio.prepare())
        audio.start(id: UUID(), voiceIsolation: false)
        mic.emit(1)
        for index in [Int16(2), Int16(7)] {
            split(audio)
            mic.emit(index, index + 1)
            XCTAssertTrue(audio.holdForRestart { XCTFail("Unexpected expiry") })
            mic.emit(index + 2)
            XCTAssertTrue(audio.prepare())
            mic.emit(index + 3)
            audio.start(id: UUID(), voiceIsolation: false)
            mic.emit(index + 4)
        }
        XCTAssertEqual(messages, [[1], [2, 3, 4, 5, 6], [7, 8, 9, 10, 11]])
        XCTAssertEqual(readiness, [[], [2, 3, 4, 5], [7, 8, 9, 10]])
        XCTAssertEqual(preRoll, [0, 1, 1])
        XCTAssertEqual(mic.starts, 1)
        XCTAssertEqual(mic.stops, 0)
        XCTAssertEqual(mic.cancellations, 0)
        XCTAssertEqual(finalized, 2)
        audio.stop()
        XCTAssertEqual(mic.stops, 1)
        mic.emit(12)
        XCTAssertEqual(messages.last?.last, 12)
        mic.onStopped?()
        XCTAssertEqual(finalized, 3)
        XCTAssertFalse(audio.holdForRestart { XCTFail("Normal stop cannot resume") })
        audio.cancel()
    }

    func testBufferOverflowDuringFinal_closesMicAndRejectsTruncatedNextTake() {
        let mic = Microphone()
        let audio = KeyboardContinuationAudio(source: mic)
        audio.onPCM = { _, _ in XCTFail("Leaked into the outgoing segment") }
        audio.onError = { XCTFail("Already captured audio should finish") }
        audio.start(id: UUID(), voiceIsolation: true)
        split(audio)
        for _ in 0..<125 { mic.onPCM?([Int16](repeating: 1, count: 1_024), 16_000) }
        XCTAssertEqual(mic.cancellations, 0)
        mic.emit(2)
        XCTAssertEqual(mic.cancellations, 1)
        XCTAssertTrue(audio.holdForRestart { XCTFail("Unexpected expiry") })
        XCTAssertFalse(audio.prepare())
        audio.cancel()
        XCTAssertEqual(mic.cancellations, 1)
    }

    func testExpiryWithoutRestart_cutsOffMicAndRejectsLateAdmission() async {
        let mic = Microphone()
        let audio = KeyboardContinuationAudio(source: mic)
        audio.start(id: UUID(), voiceIsolation: false)
        split(audio)
        await withCheckedContinuation { done in
            let holding = audio.holdForRestart(grace: .zero) { done.resume() }
            if !holding { XCTFail("Expected a continuation"); done.resume() }
        }
        XCTAssertEqual(mic.cancellations, 1)
        XCTAssertFalse(audio.prepare())
        audio.cancel()
    }

    func testDiscardDuringWait_rejectsStaleFramesAndErrorsAfterStartingFresh() {
        let mic = Microphone()
        let audio = KeyboardContinuationAudio(source: mic)
        var accepted: [Int16] = []
        audio.onPCM = { samples, _ in accepted.append(contentsOf: samples) }
        audio.onError = { XCTFail("Stale error") }
        audio.start(id: UUID(), voiceIsolation: false)
        let lateFrame = mic.onPCM
        let lateError = mic.onError
        split(audio)
        mic.emit(1)
        XCTAssertTrue(audio.holdForRestart { XCTFail("Unexpected expiry") })
        audio.discardContinuation()
        XCTAssertEqual(mic.cancellations, 1)
        XCTAssertTrue(audio.prepare())
        audio.start(id: UUID(), voiceIsolation: true)
        lateFrame?([2], 16_000)
        lateError?()
        mic.emit(3)
        XCTAssertEqual(accepted, [3])
        XCTAssertEqual(mic.starts, 2)
        audio.cancel()
    }

    func testLossDuringPreparation_failsTheNewTakeExactlyOnce() {
        for cause in 0..<4 {
            let mic = Microphone()
            let audio = KeyboardContinuationAudio(source: mic)
            var interruptions = 0
            audio.onInterruption = { interruptions += 1; audio.cancel() }
            audio.start(id: UUID(), voiceIsolation: false)
            split(audio)
            XCTAssertTrue(audio.holdForRestart { XCTFail("Unexpected expiry") })
            XCTAssertTrue(audio.prepare())
            switch cause {
            case 0: mic.onError?()
            case 1: mic.onPCM?([1], 48_000)
            case 2: audio.interruptIfBuffering()
            default: audio.discardContinuation()
            }
            mic.onError?()
            XCTAssertEqual(interruptions, 1)
            XCTAssertEqual(mic.cancellations, 1)
            audio.onInterruption = nil
        }
    }

    func testCancellationDuringReplay_dropsRemainingFramesAndNeverAnnouncesReady() {
        let mic = Microphone()
        let audio = KeyboardContinuationAudio(source: mic)
        audio.start(id: UUID(), voiceIsolation: false)
        split(audio)
        mic.emit(1)
        mic.emit(2)
        XCTAssertTrue(audio.holdForRestart { XCTFail("Unexpected expiry") })
        XCTAssertTrue(audio.prepare())
        var accepted: [Int16] = []
        audio.onPCM = { samples, _ in accepted += samples; audio.cancel() }
        audio.onReady = { XCTFail("Cancelled during replay") }
        audio.start(id: UUID(), voiceIsolation: false)
        audio.onPCM = nil
        XCTAssertEqual(accepted, [1])
        XCTAssertEqual(mic.cancellations, 1)
    }
}
#endif
