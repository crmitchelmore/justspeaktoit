#if os(iOS)
import AVFoundation
import XCTest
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

    func testClaim_withoutLenderUsesOwnEngine() async throws {
        let input = makeInput()
        try await input.claimAudioSession()
        XCTAssertFalse(input.isUsingLentEngine)
        XCTAssertFalse(input.engine === lentEngine)
        input.releaseAudioSession()
        XCTAssertEqual(returns, 0)
    }
}
#endif
