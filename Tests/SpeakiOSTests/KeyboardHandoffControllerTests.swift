#if IOS_KEYBOARD_FEATURE
import Foundation
import SpeakCore
import XCTest

#if os(iOS) && DEBUG && targetEnvironment(simulator)
import UIKit
@testable import SpeakiOSLib
#endif

/// Exercise keyboard lifecycle callbacks against independent app/extension
/// store roles. App finalisation is driven explicitly to reproduce suspension
/// at each boundary without using a microphone or a provider.
@MainActor
final class KeyboardHandoffControllerTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var app: KeyboardHandoffStore!
    private var keyboard: KeyboardHandoffStore!
    private var instant: KeyboardInstantDictationStore!
    private var controller: KeyboardHandoffController!
    private var inserted: [String] = []
    private let documentID = UUID()

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "KeyboardHandoffControllerTests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        app = KeyboardHandoffStore(defaults: defaults, role: .containingApp)
        keyboard = KeyboardHandoffStore(defaults: defaults, role: .keyboardExtension)
        instant = KeyboardInstantDictationStore(defaults: defaults)
        _ = instant.start(enabling: true)
        controller = makeController()
        inserted = []
    }

    override func tearDown() async throws {
        controller.deactivate()
        controller = nil
        defaults.removePersistentDomain(forName: suiteName)
        try await super.tearDown()
    }

    func testStopThenDismissBeforeAppHandlesFinish_preservesRequestAndInsertsOnceOnReturn() async throws {
        let requestID = try startRecording()
        controller.finish()
        controller.deactivate()

        XCTAssertEqual(app.record(matching: requestID)?.phase, .finishRequested)
        _ = try app.markTranscribing(requestID: requestID)
        _ = try app.complete(requestID: requestID, transcript: "finished after dismissal")
        // Allow an incorrectly retained poll task to attempt insertion.
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertTrue(inserted.isEmpty)
        XCTAssertEqual(keyboard.record(matching: requestID)?.phase, .completed)

        activate()
        XCTAssertEqual(inserted, ["finished after dismissal"])
        XCTAssertEqual(controller.presentation, .inserted)
        XCTAssertNil(keyboard.activeRecord())
        activate()
        XCTAssertEqual(inserted.count, 1)
    }

    func testDismissDuringTranscribing_keepsFinishingUIOnReturnWithoutEarlyInsertion() async throws {
        let requestID = try startRecording()
        controller.finish()
        _ = try app.markTranscribing(requestID: requestID)
        controller.deactivate()
        try await Task.sleep(for: .milliseconds(250))

        XCTAssertEqual(app.record(matching: requestID)?.phase, .transcribing)
        XCTAssertTrue(inserted.isEmpty)
        activate()
        XCTAssertEqual(controller.presentation, .transcribing)
        XCTAssertTrue(inserted.isEmpty)
        _ = try app.complete(requestID: requestID, transcript: "polished result")
        activate()
        XCTAssertEqual(inserted, ["polished result"])
    }

    func testDeactivate_releasesTheInactiveInsertionCallback() throws {
        let requestID = try startRecording()
        controller.finish()
        var callbackOwner: NSObject? = NSObject()
        weak var retainedOwner = callbackOwner
        activate(insert: { [owner = callbackOwner!] _ in _ = owner.description })
        callbackOwner = nil
        XCTAssertNotNil(retainedOwner)

        controller.deactivate()

        XCTAssertNil(retainedOwner)
        XCTAssertEqual(app.record(matching: requestID)?.phase, .finishRequested)
    }

    func testCompletedWhileInactive_recreatedControllerRecoversMatchingResult() throws {
        let requestID = try startRecording()
        controller.finish()
        controller.deactivate()
        controller = nil

        _ = try app.markTranscribing(requestID: requestID)
        _ = try app.complete(requestID: requestID, transcript: "recover me")
        XCTAssertTrue(inserted.isEmpty)
        XCTAssertEqual(keyboard.record(matching: requestID)?.phase, .completed)
        controller = makeController()

        activate()
        XCTAssertEqual(inserted, ["recover me"])
        XCTAssertNil(app.activeRecord())
    }

    func testCompletedBeforeDismissal_retainedControllerRecoversMatchingResult() throws {
        let requestID = try startRecording()
        controller.finish()
        _ = try app.markTranscribing(requestID: requestID)
        _ = try app.complete(requestID: requestID, transcript: "already complete")
        controller.deactivate()

        activate()
        XCTAssertEqual(inserted, ["already complete"])
        XCTAssertNil(app.activeRecord())
    }

    func testSameDocumentCaretChanges_preserveEveryInFlightPhaseAndInsertAtCurrentCaret() throws {
        var before = "prefix suffix"
        var after = ""
        activate(insert: { before += $0 })
        controller.start()
        let requestID = try XCTUnwrap(keyboard.activeRecord()?.requestID)
        controller.updateDocumentContext(documentIdentifier: documentID, selectionChanged: true)
        XCTAssertEqual(app.record(matching: requestID)?.phase, .requested)
        _ = try app.markRecording(requestID: requestID)
        controller.updateDocumentContext(documentIdentifier: documentID, selectionChanged: true)
        XCTAssertEqual(app.record(matching: requestID)?.phase, .recording)
        controller.finish()
        controller.updateDocumentContext(documentIdentifier: documentID, selectionChanged: true)
        XCTAssertEqual(app.record(matching: requestID)?.phase, .finishRequested)
        _ = try app.markTranscribing(requestID: requestID)
        before = "prefix "
        after = " suffix"
        controller.updateDocumentContext(documentIdentifier: documentID, selectionChanged: true)
        XCTAssertEqual(app.record(matching: requestID)?.phase, .transcribing)
        _ = try app.complete(requestID: requestID, transcript: "dictated")

        activate(insert: { before += $0 })
        XCTAssertEqual(before + after, "prefix dictated suffix")
        XCTAssertNil(app.activeRecord())
    }

    func testDifferentDocumentWhileFinishing_cancelsWithoutDeliveringOldText() throws {
        let requestID = try startRecording()
        controller.finish()
        controller.updateDocumentContext(documentIdentifier: UUID(), selectionChanged: false)

        XCTAssertEqual(app.record(matching: requestID)?.phase, .cancelled)
        XCTAssertEqual(controller.presentation, .targetChanged)
        XCTAssertThrowsError(try app.markTranscribing(requestID: requestID))
        XCTAssertTrue(inserted.isEmpty)
    }

    func testReturnToDifferentDocumentWhileTranscribing_cancelsWithoutInsertion() throws {
        let requestID = try startRecording()
        controller.finish()
        controller.deactivate()
        _ = try app.markTranscribing(requestID: requestID)

        activate(document: UUID())
        XCTAssertEqual(app.record(matching: requestID)?.phase, .cancelled)
        XCTAssertEqual(controller.presentation, .targetChanged)
        XCTAssertTrue(inserted.isEmpty)
    }

    func testCompletedResult_differentDocumentCannotConsumeIt() throws {
        let requestID = try startRecording()
        controller.finish()
        controller.deactivate()
        _ = try app.markTranscribing(requestID: requestID)
        _ = try app.complete(requestID: requestID, transcript: "original field only")

        activate(document: UUID())
        XCTAssertTrue(inserted.isEmpty)
        XCTAssertEqual(controller.presentation, .targetChanged)
        XCTAssertEqual(app.record(matching: requestID)?.phase, .completed)
        activate()
        XCTAssertEqual(inserted, ["original field only"])
    }

    func testExplicitCancellationAfterStop_stillPreventsDelivery() throws {
        let requestID = try startRecording()
        controller.finish()
        _ = try app.markTranscribing(requestID: requestID)
        controller.cancel()
        controller.deactivate()

        XCTAssertThrowsError(try app.complete(requestID: requestID, transcript: "cancelled"))
        activate()
        XCTAssertTrue(inserted.isEmpty)
        XCTAssertEqual(controller.presentation, .cancelled)
    }

    func testSupersedingNonce_cannotBeConsumedByReturningOldController() throws {
        let oldID = try startRecording()
        controller.finish()
        controller.deactivate()
        keyboard.clear(requestID: oldID)
        let replacement = try keyboard.createRequest(targetDocumentIdentifier: documentID)
        _ = try app.markRecording(requestID: replacement.requestID)
        _ = try keyboard.requestFinish(requestID: replacement.requestID)
        _ = try app.markTranscribing(requestID: replacement.requestID)
        _ = try app.complete(requestID: replacement.requestID, transcript: "new session")

        activate()
        XCTAssertTrue(inserted.isEmpty)
        XCTAssertEqual(app.activeRecord()?.requestID, replacement.requestID)
        XCTAssertThrowsError(try app.complete(requestID: oldID, transcript: "old session"))
    }

    func testDismissBeforeStop_cancelsRequestedAndRecordingPhases() throws {
        activate()
        controller.start()
        let requestedID = try XCTUnwrap(keyboard.activeRecord()?.requestID)
        controller.deactivate()
        XCTAssertEqual(app.record(matching: requestedID)?.phase, .cancelled)

        let recordingID = try startRecording()
        controller.deactivate()
        XCTAssertEqual(app.record(matching: recordingID)?.phase, .cancelled)
        XCTAssertTrue(inserted.isEmpty)
    }

    private func makeController() -> KeyboardHandoffController {
        KeyboardHandoffController(store: keyboard, instantSessionStore: instant)
    }

    private func activate(document: UUID? = nil, insert: ((String) -> Void)? = nil) {
        controller.activate(
            documentIdentifier: document ?? documentID,
            profile: KeyboardDictationProfileCatalog.selection(
                for: KeyboardAppProfileConfiguration(
                    transcriptionMode: .batch,
                    transcriptionModelIdentifier: "openai/gpt-transcribe",
                    languageIdentifier: "en-GB",
                    postProcessingEnabled: false,
                    postProcessingModelIdentifier: nil
                )
            ).selectedProfile,
            isSecureField: false,
            insertText: insert ?? { [weak self] in self?.inserted.append($0) }
        )
    }

    private func startRecording() throws -> UUID {
        activate()
        controller.start()
        let requestID = try XCTUnwrap(keyboard.activeRecord()?.requestID)
        _ = try app.markRecording(requestID: requestID)
        return requestID
    }
}

#if os(iOS) && DEBUG && targetEnvironment(simulator)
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
        controller.start()
        let first = try admitKeyboardRequest(harness)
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
        let second = try admitKeyboardRequest(harness)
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

    private func admitKeyboardRequest(_ harness: KeyboardFinalisationHarness) throws -> UUID {
        let request = try XCTUnwrap(harness.keyboard.activeRecord())
        XCTAssertEqual(request.phase, .requested)
        XCTAssertTrue(harness.coordinator.handoffDidBeginRecording(request.requestID))
        try harness.app.markRecording(requestID: request.requestID)
        harness.coordinator.handoff.claimRecording(for: request)
        harness.running = true
        return request.requestID
    }
}
#endif
#endif
