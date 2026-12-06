#if os(iOS)
import AVFoundation
import XCTest
import SpeakCore
@testable import SpeakiOSLib

@MainActor
final class LiveCaptureEngineLeaseTests: XCTestCase {
    private var returns = 0
    private let lentEngine = AVAudioEngine()

    private func makeInput() -> LiveCaptureInput {
        let manager = AudioSessionManager()
        manager.configureRecording = {}
        manager.deactivateRecording = {}
        return LiveCaptureInput(audioSessionManager: manager)
    }

    private func claimBorrowedInput(_ input: LiveCaptureInput) async throws {
        let lend: @MainActor @Sendable () -> LiveCaptureInput.EngineLease? = { [unowned self] in
            LiveCaptureInput.EngineLease(engine: lentEngine) { [unowned self] in returns += 1 }
        }
        try await LiveCaptureInput.$engineLender.withValue(lend) {
            try await input.claimAudioSession()
        }
    }

    func testClaim_recordsOnLentReadinessEngineAndHaltGivesItBackOnce() async throws {
        let manager = AudioSessionManager()
        manager.configureRecording = { XCTFail("Borrowing must not activate the microphone again") }
        manager.deactivateRecording = { XCTFail("The borrower cannot release the owner’s session") }
        let input = LiveCaptureInput(audioSessionManager: manager)
        try await claimBorrowedInput(input)
        XCTAssertTrue(input.isUsingLentEngine)
        XCTAssertTrue(input.engine === lentEngine)

        input.halt()
        input.releaseAudioSession()

        XCTAssertEqual(returns, 1)
        XCTAssertFalse(input.isUsingLentEngine)
        XCTAssertFalse(input.engine === lentEngine)
    }

    func testRelease_withoutHaltStillGivesLentEngineBack() async throws {
        let input = makeInput()
        try await claimBorrowedInput(input)
        input.releaseAudioSession()
        XCTAssertEqual(returns, 1)
    }

    func testForegroundRetryAfterFailedTapReturnRequiresANewBuffer() async throws {
        let engine = RunningEngine()
        var installs = 0
        var foreground = true
        var oldBuffer: (@Sendable () -> Void)?
        var recoveredBuffer: (@Sendable () -> Void)?
        let installed = expectation(description: "Installed on the recovered route")
        let audio = KeyboardReadinessAudioSession(
            makeEngine: { engine },
            installTap: { _, receive in
                installs += 1
                switch installs {
                case 1:
                    oldBuffer = receive
                    receive()
                case 2:
                    throw KeyboardReadinessAudioError.noInput
                default:
                    recoveredBuffer = receive
                    installed.fulfill()
                }
            },
            removeTap: { _ in },
            isForeground: { foreground }
        )
        try await audio.startAndVerify()
        let lease = try XCTUnwrap(audio.lendRunningEngine())
        foreground = false
        lease.giveBack()
        XCTAssertFalse(audio.hasLiveInput)
        do {
            try await audio.startAndVerify()
            XCTFail("A failed return needs foreground repair")
        } catch KeyboardReadinessAudioError.noInput {}
        XCTAssertEqual(installs, 2)

        foreground = true
        let repair = Task { try await audio.startAndVerify() }
        await fulfillment(of: [installed], timeout: 2)
        oldBuffer?()
        XCTAssertFalse(audio.hasLiveInput)
        recoveredBuffer?()
        try await repair.value
        XCTAssertTrue(audio.hasLiveInput)
        XCTAssertEqual(installs, 3)
    }

    func testFirstBufferTimeoutPreservesStartingForegroundRecorder() async throws {
        let engine = RunningEngine()
        let tapped = expectation(description: "Waiting for first buffer")
        var removed = 0
        var deactivated = 0
        var clock = ContinuousClock.now
        let events = RecordingAudioSessionEvents()
        let owner = ForegroundRecordingOwnership()
        let run = UUID()
        let audio = KeyboardReadinessAudioSession(
            makeEngine: { engine }, installTap: { _, _ in tapped.fulfill() },
            removeTap: { _ in removed += 1 }, isForeground: { true },
            audioEvents: events, verificationNow: { clock }, recorder: { owner.isOwned ? .other : .none },
            deactivateSession: { deactivated += 1 }
        )
        let recovery = Task { try await audio.startAndVerify() }
        await fulfillment(of: [tapped], timeout: 2)
        XCTAssertTrue(owner.claim(run))
        clock += .seconds(4)
        do {
            try await recovery.value
            XCTFail("A competing recording owns the microphone")
        } catch KeyboardReadinessAudioError.noInput {}
        XCTAssertEqual(removed, 1)
        XCTAssertEqual(engine.stopCount, 1)
        XCTAssertEqual(deactivated, 0)
        owner.release(run) // Startup failed before acquiring audio.
        events.changes.send()
        XCTAssertEqual(deactivated, 1)
        audio.stop(deactivateAudioSession: true)
        XCTAssertEqual(deactivated, 1)
    }

    func testCompetingRecorderThatDeactivatedDoesNotReleaseTwice() async throws {
        let events = RecordingAudioSessionEvents()
        var recorder = KeyboardReadinessAudioSession.Recorder.none
        var releases = 0
        let audio = KeyboardReadinessAudioSession(
            makeEngine: { RunningEngine() }, installTap: { _, receive in receive() },
            removeTap: { _ in }, isForeground: { true }, audioEvents: events, recorder: { recorder },
            deactivateSession: { releases += 1 }
        )
        try await audio.startAndVerify()
        recorder = .other
        audio.stop(deactivateAudioSession: true)
        events.changes.send() // A separate claim settled; the competing recorder is still active.
        XCTAssertEqual(releases, 0)
        events.didDeactivate()
        recorder = .none
        events.changes.send()
        XCTAssertEqual(releases, 0)
    }

    func testEndingReadinessSettlesBorrowedAudioSessionExactlyOnce() async throws {
        for returnFirst in [false, true] {
            for competing in [false, true] {
                var recorder = KeyboardReadinessAudioSession.Recorder.none
                var deactivations = 0
                let audio = KeyboardReadinessAudioSession(
                    makeEngine: { RunningEngine() }, installTap: { _, received in received() },
                    removeTap: { _ in }, isForeground: { true }, recorder: { recorder },
                    deactivateSession: { deactivations += 1 }
                )
                try await audio.startAndVerify()
                let loan = try XCTUnwrap(audio.lendRunningEngine())
                recorder = .keyboardBorrower
                if returnFirst { loan.giveBack() }
                if competing { recorder = .other }
                audio.stop(deactivateAudioSession: true)
                if !returnFirst {
                    XCTAssertEqual(deactivations, 0, "Wait for the borrower to remove its own tap")
                    loan.giveBack()
                }
                audio.stop(deactivateAudioSession: true)
                XCTAssertEqual(deactivations, competing ? 0 : 1)
            }
        }
    }

    func testClaim_withoutLenderUsesOwnEngine() async throws {
        let input = makeInput()
        try await input.claimAudioSession()
        XCTAssertFalse(input.isUsingLentEngine)
        XCTAssertFalse(input.engine === lentEngine)
        input.releaseAudioSession()
        XCTAssertEqual(returns, 0)
    }
}
private final class RunningEngine: AVAudioEngine {
    private var reportsRunning = true
    var stopCount = 0
    override var isRunning: Bool { reportsRunning }
    override func stop() {
        reportsRunning = false
        stopCount += 1
    }
}
#endif
