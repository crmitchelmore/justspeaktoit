#if os(iOS)
import SpeakCore
import XCTest
@testable import SpeakiOSLib

@MainActor
final class KeyboardHandoffRecoveryTests: XCTestCase {
    func testLapsedKeyboardTarget_finishesOnceWithoutDismissalCallback() async throws {
        let harness = try KeyboardFinalisationHarness()
        defer { harness.cleanUp() }
        let document = UUID()
        let past = Date().addingTimeInterval(-KeyboardTargetRecord.lifetime - 1)
        let request = try harness.startRequest(targetDocumentIdentifier: document, now: past)
        harness.delivery.publishTarget(documentIdentifier: document, now: past)
        _ = harness.sessions.heartbeat(phase: .recording)
        harness.drain.release()
        XCTAssertTrue(harness.coordinator.heartbeatTick())
        XCTAssertTrue(harness.coordinator.heartbeatTick())
        await harness.coordinator.requestTask?.value
        harness.assertCompleted(request.requestID, text: "Captured words", documentIdentifier: document)
    }

    func testRefreshedKeyboardTarget_keepsRecording() throws {
        let harness = try KeyboardFinalisationHarness()
        defer { harness.cleanUp() }
        let document = UUID()
        let past = Date().addingTimeInterval(-KeyboardTargetRecord.lifetime - 1)
        _ = try harness.startRequest(targetDocumentIdentifier: document, now: past)
        harness.delivery.publishTarget(documentIdentifier: document)
        _ = harness.sessions.heartbeat(phase: .recording)
        XCTAssertTrue(harness.coordinator.heartbeatTick())
        XCTAssertEqual(harness.app.activeRecord()?.phase, .recording)
        XCTAssertNil(harness.coordinator.requestTask)
        XCTAssertEqual(harness.stops, 0)
    }

    func testFailedHistoryWriteNeverHandsOutAnUnprotectedTranscript() async throws {
        let harness = try KeyboardFinalisationHarness(unwritableHistory: true)
        defer { harness.cleanUp() }
        let request = try harness.startRequest()
        harness.drain.release()
        await harness.coordinator.handoff.finishRecording(for: request.requestID)
        XCTAssertEqual(harness.app.activeRecord()?.phase, .failed)
        XCTAssertEqual(harness.app.activeRecord()?.historyWriteFailed, true)
        XCTAssertEqual(harness.acknowledgements, 0)
        XCTAssertNil(harness.keyboard.consumeResult(requestID: request.requestID))
        // History can retain an in-memory row even when its file write fails.
        XCTAssertFalse(FileManager.default.fileExists(atPath: harness.historyFile.path))
    }

    func testProviderFailure_neverInsertsPartialTextOrReportsSilence() async throws {
        for text in ["", "Partial words"] {
            let harness = try KeyboardFinalisationHarness()
            defer { harness.cleanUp() }
            harness.providerFailed = true
            harness.resultText = text
            let request = try harness.startRequest(polishes: true)
            harness.drain.release()
            harness.polish.release()
            await harness.coordinator.handoff.finishRecording(for: request.requestID)
            let failure = try XCTUnwrap(harness.app.activeRecord())
            XCTAssertEqual(failure.phase, .failed)
            XCTAssertEqual(failure.failureCode, .unknown)
            XCTAssertNil(failure.historyWriteFailed)
            XCTAssertNil(failure.interimTranscript)
            XCTAssertNil(harness.keyboard.consumeResult(requestID: request.requestID))
            XCTAssertEqual(harness.polishes, 0)
            XCTAssertTrue(harness.history.items.isEmpty)
            XCTAssertEqual(harness.acknowledgements, 0)
            XCTAssertEqual(harness.resumptions, 1)
        }
    }
}
#endif
