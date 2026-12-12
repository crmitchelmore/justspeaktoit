#if IOS_KEYBOARD_FEATURE && os(iOS) && DEBUG && targetEnvironment(simulator)
import SpeakCore
import UIKit
import XCTest
@testable import SpeakiOSLib

extension KeyboardHandoffControllerTests {
    func testBackgroundCancelThenRepeatDeliversOnceWithinOriginalWindow() async throws {
        let dependencies = try DependencyHarness()
        defer { dependencies.cleanUp() }
        let service = dependencies.makeService()
        let harness = try KeyboardFinalisationHarness(recordingService: { service }, isForeground: { false })
        defer { harness.cleanUp() }
        controller = KeyboardHandoffController(store: harness.keyboard, instantSessionStore: harness.sessions)
        let field = UITextField()
        let activateField = { self.activate(insert: { field.insertText($0) }) }
        let owner = harness.coordinator
        harness.audio.hasLiveInput = true
        harness.audio.gate.release()
        harness.clock.advance(by: .seconds(290))
        activateField()
        // This fixture has no automatic heartbeat. Cold UITextField setup
        // can outlast the four-second lease before the first mic tap.
        XCTAssertTrue(owner.heartbeatTick())
        controller.refresh()
        controller.start()
        let first = try admitKeyboardRequest(harness, stage: "initial tap")
        service.borrowedKeyboardEngine = true
        service.state = .stopping
        owner.handoff.finalisation.resumeReadiness = { [weak owner] in owner?.resumeReadinessAfterRequest() }
        controller.cancel()
        controller.start() // Both keyboard commands arrive before the app's next wake.
        let queued = try XCTUnwrap(harness.keyboard.activeRecord())
        XCTAssertNotEqual(queued.requestID, first)
        owner.handleRequestChange()
        let recovery = try XCTUnwrap(owner.recoveryTask)
        XCTAssertFalse(harness.running)
        XCTAssertNil(owner.handoff.activeRequestID)
        XCTAssertTrue(owner.heartbeatTick())
        controller.refresh()
        XCTAssertEqual(harness.app.record(matching: queued.requestID)?.phase, .requested)
        XCTAssertTrue((field.text ?? "").isEmpty)
        service.state = .idle
        await recovery.value
        let second = try admitKeyboardRequest(harness, stage: "after recovery")
        XCTAssertNotEqual(first, second)
        controller.finish()
        harness.drain.release()
        owner.handleRequestChange()
        await owner.requestTask?.value
        activateField()
        activateField()
        XCTAssertEqual(field.text, "Captured words")
        XCTAssertEqual(harness.savedTexts, ["Captured words"])
        await owner.recoveryTask?.value
        harness.clock.advance(by: .seconds(10))
        XCTAssertFalse(owner.heartbeatTick())
        XCTAssertEqual(harness.sessions.lastEndReason, .sessionWindowElapsed)
    }

    func testCancelledStartupBeforeEngineLoanRetriesThroughRecordingService() async throws {
        for expire in [false, true] { try await checkRetryDuringStartup(expire: expire) }
    }

    private func checkRetryDuringStartup(expire: Bool) async throws {
        let dependencies = try DependencyHarness()
        defer { dependencies.cleanUp() }
        let gate = DependencyKeyLoadGate(entered: expectation(description: "First startup reached credentials"))
        var credentialLoads = 0
        let service = dependencies.makeService(ensureKeysLoaded: {
            credentialLoads += 1
            if credentialLoads == 2 { await gate.wait() } // Inside the service, after handoff preflight.
        })
        dependencies.defaults.set("Fresh retry", forKey: "simulatorValidationTranscript")
        let harness = try KeyboardFinalisationHarness(
            usesProductionHandoff: true, recordingService: { service }, isForeground: { false }
        )
        defer { harness.cleanUp(); gate.release() }
        let owner = harness.coordinator
        harness.saveFinishedHandoffToTestHistory()
        harness.audio.hasLiveInput = true
        harness.audio.gate.release()
        harness.clock.advance(by: .seconds(290))
        controller.deactivate()
        controller = KeyboardHandoffController(store: harness.keyboard, instantSessionStore: harness.sessions)
        let field = UITextField()
        let profile = KeyboardDictationProfileCatalog.selection(for: KeyboardAppProfileConfiguration(
            transcriptionMode: .streaming, transcriptionModelIdentifier: AppleLocalModels.legacySpeechModelID,
            languageIdentifier: "en", postProcessingEnabled: false, postProcessingModelIdentifier: nil
        )).selectedProfile
        controller.activate(documentIdentifier: documentID, profile: profile, isSecureField: false, insertText: {
            field.insertText($0)
        })
        controller.start()
        owner.handleRequestChange()
        await fulfillment(of: [gate.entered], timeout: 3)
        XCTAssertEqual(service.state, .starting)
        XCTAssertFalse(service.borrowedKeyboardEngine)
        controller.cancel()
        controller.start()
        owner.handleRequestChange()
        let recovery = try XCTUnwrap(owner.recoveryTask)
        await Task { @MainActor in }.value
        XCTAssertTrue(owner.heartbeatTick())
        XCTAssertEqual(harness.sessions.activeSession()?.isRecovering, true)
        if expire { harness.clock.advance(by: .seconds(10)); XCTAssertFalse(owner.heartbeatTick()) }
        gate.release()
        await recovery.value
        await owner.requestTask?.value
        XCTAssertFalse(service.isRunning)
        if !expire { try await finishRetry(in: field, harness: harness, service: service) }
        XCTAssertEqual(harness.sessions.lastEndReason, .sessionWindowElapsed)
    }

    private func finishRetry(
        in field: UITextField, harness: KeyboardFinalisationHarness, service: TranscriptionRecordingService
    ) async throws {
        let owner = harness.coordinator
        XCTAssertTrue(owner.heartbeatTick())
        await owner.requestTask?.value
        XCTAssertTrue(service.isRunning)
        XCTAssertEqual(harness.keyboard.activeRecord()?.phase, .recording)
        controller.finish()
        owner.handleRequestChange()
        await owner.requestTask?.value
        controller.refresh()
        controller.refresh()
        XCTAssertEqual(field.text, "Fresh retry")
        XCTAssertEqual(harness.history.items.map(\.transcription), ["Fresh retry"])
        await owner.recoveryTask?.value
        harness.clock.advance(by: .seconds(10))
        XCTAssertFalse(owner.heartbeatTick())
    }

    private func admitKeyboardRequest(_ harness: KeyboardFinalisationHarness, stage: String) throws -> UUID {
        let request = try XCTUnwrap(harness.keyboard.activeRecord(), "\(stage): \(controller.presentation)")
        XCTAssertEqual(request.phase, .requested)
        XCTAssertTrue(harness.coordinator.handoffDidBeginRecording(request.requestID))
        try harness.app.markRecording(requestID: request.requestID)
        harness.coordinator.handoff.claimRecording(for: request)
        harness.running = true
        return request.requestID
    }
}
#endif
