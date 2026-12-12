#if os(iOS)
import SpeakCore
import XCTest
@testable import SpeakiOSLib

@MainActor
final class KeyboardInstantFinalisationTests: XCTestCase {
    func testRecordingFinishesPastDeadlineWithoutRearmingOrLosingItsResult() async throws {
        let harness = try KeyboardFinalisationHarness()
        defer { harness.cleanUp() }
        let request = try harness.startRequest()
        let coordinator = harness.coordinator
        coordinator.handoff.finalisation.resumeReadiness = { [weak coordinator] in
            coordinator?.resumeReadinessAfterRequest()
        }
        harness.clock.advance(by: .seconds(310))
        harness.drain.release()
        await harness.coordinator.handoff.finishRecording(for: request.requestID)
        XCTAssertNil(harness.sessions.activeSession())
        XCTAssertEqual(harness.sessions.lastEndReason, .sessionWindowElapsed)
        XCTAssertEqual(harness.audio.starts, 0)
        XCTAssertEqual(harness.keyboard.consumeResult(requestID: request.requestID), "Captured words")
    }

    func testCancelledRecoveryCannotOverwriteReplacementRecording() async throws {
        let harness = try KeyboardFinalisationHarness()
        defer { harness.cleanUp() }
        let verifying = expectation(description: "Old audio recovery suspended")
        harness.audio.gate.onWait = { verifying.fulfill() }
        harness.coordinator.resumeReadinessAfterRequest()
        let oldRecovery = try XCTUnwrap(harness.coordinator.recoveryTask)
        await fulfillment(of: [verifying], timeout: 2)
        harness.coordinator.endSession()
        harness.clock.advance(by: .seconds(1))
        _ = harness.sessions.startTemporarySession()
        harness.coordinator.armReadinessBounds()
        harness.audio.hasLiveInput = true
        let request = try harness.keyboard.createRequest()
        XCTAssertTrue(harness.coordinator.handoffDidBeginRecording(request.requestID))
        harness.audio.gate.release()
        await oldRecovery.value
        XCTAssertEqual(harness.sessions.activeSession()?.phase, .recording)
    }

    func testLateRequestBetweenHeartbeatTicksCannotStartRecording() throws {
        let harness = try KeyboardFinalisationHarness()
        defer { harness.cleanUp() }
        let request = try harness.keyboard.createRequest()
        harness.clock.advance(by: .seconds(300))
        harness.coordinator.handleRequestChange()
        XCTAssertNil(harness.coordinator.requestTask)
        XCTAssertEqual(harness.app.record(matching: request.requestID)?.failureCode, .appUnavailable)
        XCTAssertEqual(harness.sessions.lastEndReason, .sessionWindowElapsed)
    }

    func testHeartbeatDuringBackoffAndSlowInputReturnsToReadyOnce() async throws {
        let harness = try KeyboardFinalisationHarness()
        defer { harness.cleanUp() }
        let verifying = expectation(description: "Recovery reached input verification")
        harness.audio.gate.onWait = { verifying.fulfill() }
        XCTAssertTrue(harness.coordinator.heartbeatTick())
        let recovery = try XCTUnwrap(harness.coordinator.recoveryTask)
        await fulfillment(of: [verifying], timeout: 2)
        let time = Date().addingTimeInterval(6)
        harness.clock.advance(by: .seconds(6))
        XCTAssertTrue(harness.coordinator.heartbeatTick(at: time))
        XCTAssertEqual(harness.sessions.activeSession(now: time)?.isRecovering, true)
        harness.audio.gate.release()
        await recovery.value
        XCTAssertEqual(harness.sessions.activeSession()?.phase, .ready)
        XCTAssertEqual(harness.audio.starts, 1)
    }

    func testHeartbeatContinuesWhileWaitingForAudioAndExpiryWinsOverLateBuffer() async throws {
        let harness = try KeyboardFinalisationHarness()
        defer { harness.cleanUp() }
        let verifying = expectation(description: "Waiting for a real buffer")
        harness.audio.gate.onWait = { verifying.fulfill() }
        harness.coordinator.resumeReadinessAfterRequest()
        let recovery = try XCTUnwrap(harness.coordinator.recoveryTask)
        await fulfillment(of: [verifying], timeout: 2)
        let later = Date().addingTimeInterval(6)
        harness.clock.advance(by: .seconds(6))
        XCTAssertTrue(harness.coordinator.heartbeatTick(at: later))
        let live = try XCTUnwrap(harness.sessions.activeSession(now: later))
        XCTAssertTrue(live.isRecovering)
        XCTAssertEqual(live.lastHeartbeatAt.timeIntervalSince(later), 0, accuracy: 0.001)
        XCTAssertEqual(harness.audio.starts, 1)
        harness.clock.advance(by: .seconds(294))
        harness.audio.gate.release()
        await recovery.value
        XCTAssertNil(harness.sessions.activeSession())
        XCTAssertEqual(harness.sessions.lastEndReason, .sessionWindowElapsed)
    }

    func testQueuedFinish_disruptionClaimsFirstAndCompletesOnce() async throws {
        let harness = try KeyboardFinalisationHarness()
        defer { harness.cleanUp() }
        let request = try harness.startRequest()
        try harness.keyboard.requestFinish(requestID: request.requestID)
        let draining = expectation(description: "Disruption drain started")
        harness.drain.onWait = { draining.fulfill() }
        let disruption = Task { @MainActor in
            // Queue the keyboard Finish, then enter the disruption callback before that task runs.
            harness.coordinator.handleRequestChange()
            await harness.coordinator.handoff.finishRecording(for: request.requestID)
        }
        await fulfillment(of: [draining], timeout: 2)
        await harness.coordinator.requestTask?.value
        XCTAssertFalse(harness.running)
        XCTAssertEqual(harness.app.activeRecord()?.phase, .transcribing)
        XCTAssertNil(harness.app.activeRecord()?.failureCode)
        await harness.coordinator.handoff.finishRecording(for: request.requestID)
        harness.drain.release()
        await disruption.value
        await harness.coordinator.handoff.finishRecording(for: request.requestID)
        harness.assertCompleted(request.requestID, text: "Captured words")
    }

    func testKeyboardFinishFirst_duplicateDisruptionDuringDrainAndPolishCompletesOnce() async throws {
        let harness = try KeyboardFinalisationHarness()
        defer { harness.cleanUp() }
        let request = try harness.startRequest(polishes: true)
        try harness.keyboard.requestFinish(requestID: request.requestID)
        let draining = expectation(description: "Keyboard drain started")
        let polishing = expectation(description: "Polish started")
        harness.drain.onWait = { draining.fulfill() }
        harness.polish.onWait = { polishing.fulfill() }
        harness.coordinator.handleRequestChange()
        let keyboardFinish = harness.coordinator.requestTask
        await fulfillment(of: [draining], timeout: 2)
        await harness.coordinator.handoff.finishRecording(for: request.requestID)
        harness.drain.release()
        await fulfillment(of: [polishing], timeout: 2)
        await harness.coordinator.handoff.finishRecording(for: request.requestID)
        XCTAssertEqual(harness.app.activeRecord()?.phase, .transcribing)
        XCTAssertTrue(harness.history.items.isEmpty)
        harness.polish.release()
        await keyboardFinish?.value
        harness.assertCompleted(request.requestID, text: "Polished words")
        XCTAssertEqual(harness.polishes, 1)
    }

    func testDuplicateDuringPolishFailure_preservesRawHistoryAndRealFailure() async throws {
        let harness = try KeyboardFinalisationHarness()
        defer { harness.cleanUp() }
        let request = try harness.startRequest(polishes: true)
        harness.polishFails = true
        let polishing = expectation(description: "Polish started")
        harness.polish.onWait = { polishing.fulfill() }
        harness.drain.release()
        let finish = Task { await harness.coordinator.handoff.finishRecording(for: request.requestID) }
        await fulfillment(of: [polishing], timeout: 2)
        await harness.coordinator.handoff.finishRecording(for: request.requestID)
        harness.polish.release()
        await finish.value
        XCTAssertEqual(harness.app.activeRecord()?.phase, .failed)
        XCTAssertEqual(harness.app.activeRecord()?.failureCode, .profileUnavailable)
        XCTAssertEqual(harness.history.items.count, 1)
        XCTAssertEqual(harness.savedTexts, ["Captured words"])
        XCTAssertEqual(harness.acknowledgements, 1)
        XCTAssertEqual(harness.stops, 1)
        XCTAssertEqual(harness.resumptions, 1)
    }

    func testEmptyFinalResult_duplicateFinishKeepsNoSpeechFailure() async throws {
        let harness = try KeyboardFinalisationHarness()
        defer { harness.cleanUp() }
        let request = try harness.startRequest()
        harness.resultText = ""
        let draining = expectation(description: "Drain started")
        harness.drain.onWait = { draining.fulfill() }
        let finish = Task { await harness.coordinator.handoff.finishRecording(for: request.requestID) }
        await fulfillment(of: [draining], timeout: 2)
        await harness.coordinator.handoff.finishRecording(for: request.requestID)
        harness.drain.release()
        await finish.value
        XCTAssertEqual(harness.app.activeRecord()?.failureCode, .noSpeech)
        XCTAssertTrue(harness.history.items.isEmpty)
        XCTAssertEqual(harness.stops, 1)
        XCTAssertEqual(harness.resumptions, 1)
    }

    func testCancelDuringDrain_lateResultCannotCompleteOrResumeTwice() async throws {
        let harness = try KeyboardFinalisationHarness()
        defer { harness.cleanUp() }
        let request = try harness.startRequest()
        let draining = expectation(description: "Drain started")
        harness.drain.onWait = { draining.fulfill() }
        let finish = Task { await harness.coordinator.handoff.finishRecording(for: request.requestID) }
        await fulfillment(of: [draining], timeout: 2)
        try harness.keyboard.cancel(requestID: request.requestID)
        harness.coordinator.handoff.cancelRecording(for: request.requestID)
        await harness.coordinator.handoff.finishRecording(for: request.requestID)
        harness.drain.release()
        await finish.value
        await Task { @MainActor in }.value
        XCTAssertEqual(harness.app.activeRecord()?.phase, .cancelled)
        XCTAssertTrue(harness.history.items.isEmpty)
        XCTAssertEqual(harness.acknowledgements, 0)
        XCTAssertEqual(harness.stops, 1)
        XCTAssertEqual(harness.resumptions, 1)
    }

    func testCancelDuringPolish_lateResultCannotComplete() async throws {
        let harness = try KeyboardFinalisationHarness()
        defer { harness.cleanUp() }
        let request = try harness.startRequest(polishes: true)
        let polishing = expectation(description: "Polish started")
        harness.polish.onWait = { polishing.fulfill() }
        harness.drain.release()
        let finish = Task { await harness.coordinator.handoff.finishRecording(for: request.requestID) }
        await fulfillment(of: [polishing], timeout: 2)
        try harness.keyboard.cancel(requestID: request.requestID)
        harness.polish.release()
        await finish.value
        XCTAssertEqual(harness.app.activeRecord()?.phase, .cancelled)
        XCTAssertTrue(harness.history.items.isEmpty)
        XCTAssertEqual(harness.acknowledgements, 0)
        XCTAssertEqual(harness.resumptions, 1)
    }

    func testReplacementRequest_oldDrainCannotClearNewOwnerOrItsClaim() async throws {
        let harness = try KeyboardFinalisationHarness()
        defer { harness.cleanUp() }
        let first = try harness.startRequest()
        let oldDrain = harness.drain
        let oldStarted = expectation(description: "Old drain started")
        oldDrain.onWait = { oldStarted.fulfill() }
        let oldFinish = Task { await harness.coordinator.handoff.finishRecording(for: first.requestID) }
        await fulfillment(of: [oldStarted], timeout: 2)
        try harness.keyboard.cancel(requestID: first.requestID)
        harness.coordinator.handoff.cancelRecording(for: first.requestID)
        await Task { @MainActor in }.value
        harness.drain = KeyboardFinalisationHarness.Gate()
        harness.resultText = "Replacement words"
        let second = try harness.startRequest()
        let newStarted = expectation(description: "New drain started")
        harness.drain.onWait = { newStarted.fulfill() }
        let newFinish = Task { await harness.coordinator.handoff.finishRecording(for: second.requestID) }
        await fulfillment(of: [newStarted], timeout: 2)
        oldDrain.release()
        await oldFinish.value
        await harness.coordinator.handoff.finishRecording(for: first.requestID)
        await harness.coordinator.handoff.finishRecording(for: second.requestID)
        XCTAssertEqual(harness.app.activeRecord()?.requestID, second.requestID)
        XCTAssertEqual(harness.app.activeRecord()?.phase, .transcribing)
        XCTAssertTrue(harness.history.items.isEmpty)
        harness.drain.release()
        await newFinish.value
        XCTAssertEqual(harness.app.activeRecord()?.phase, .completed)
        XCTAssertEqual(harness.savedTexts, ["Replacement words"])
        XCTAssertEqual(harness.app.readyResult(requestID: second.requestID), "Replacement words")
        XCTAssertEqual(harness.stops, 2)
        XCTAssertEqual(harness.resumptions, 2)
    }
}

extension KeyboardInstantFinalisationTests {
    func testRecordingWithoutInterims_staysLiveOnlyWhileOriginalFieldIsPresent() throws {
        let harness = try KeyboardFinalisationHarness()
        defer { harness.cleanUp() }
        let document = UUID()
        let now = Date()
        let request = try harness.startRequest(targetDocumentIdentifier: document, now: now)
        for seconds in [70.0, 140, 210] {
            let time = now.addingTimeInterval(seconds)
            harness.delivery.publishTarget(documentIdentifier: document, now: time)
            harness.coordinator.handoff.finishIfTargetExpired(at: time)
            XCTAssertEqual(harness.app.record(matching: request.requestID, now: time)?.phase, .recording)
        }
        let lost = now.addingTimeInterval(230)
        harness.coordinator.handoff.finishIfTargetExpired(at: lost)
        XCTAssertEqual(harness.app.record(matching: request.requestID, now: lost)?.phase, .finishRequested)
    }
}

#if DEBUG && targetEnvironment(simulator)
extension KeyboardInstantFinalisationTests {
    func testForegroundClaimDuringHandoffPreflightKeepsRecordingStateAndActivity() async throws {
        let deps = try DependencyHarness()
        defer { deps.cleanUp() }
        let credentials = DependencyKeyLoadGate(entered: expectation(description: "Handoff preflight suspended"))
        var activityEnds = 0
        let activity = RecordingServiceActivity(
            start: { _, _ in true }, update: { _, _, _, _ in }, endActivity: { activityEnds += 1 },
            reportError: { _ in }, complete: { _, _, _, _, _, _, _ in }
        )
        let service = deps.makeService(ensureKeysLoaded: { await credentials.wait() }, activity: activity)
        let harness = try KeyboardFinalisationHarness(
            usesProductionHandoff: true, recordingService: { service }, isForeground: { false }
        )
        defer { harness.cleanUp(); credentials.release() }
        let profile = KeyboardDictationProfileCatalog.selection(for: KeyboardAppProfileConfiguration(
            transcriptionMode: .streaming, transcriptionModelIdentifier: AppleLocalModels.legacySpeechModelID,
            languageIdentifier: "en", postProcessingEnabled: false, postProcessingModelIdentifier: nil
        )).selectedProfile
        let request = try harness.keyboard.createRequest(profile: profile)
        harness.audio.hasLiveInput = true
        harness.coordinator.handleRequestChange()
        await fulfillment(of: [credentials.entered], timeout: 3)
        let foregroundRun = UUID()
        XCTAssertTrue(service.foregroundOwnership.claim(foregroundRun))
        defer { service.foregroundOwnership.release(foregroundRun) }
        service.sharedState.isRecording = true
        let started = Date(timeIntervalSince1970: 100)
        service.sharedState.recordingStartTime = started
        credentials.release()
        await harness.coordinator.requestTask?.value
        await harness.coordinator.recoveryTask?.value
        XCTAssertEqual(harness.app.record(matching: request.requestID)?.phase, .failed)
        XCTAssertNil(harness.coordinator.handoff.activeRequestID)
        XCTAssertNil(service.currentRunID)
        XCTAssertTrue(service.foregroundOwnership.isOwned)
        XCTAssertTrue(service.sharedState.isRecording)
        XCTAssertEqual(service.sharedState.recordingStartTime, started)
        XCTAssertEqual(activityEnds, 0)
    }

    func testBackgroundReadinessWaitsForKeyboardBorrowerToFinishDraining() async throws {
        for expire in [false, true] {
            let serviceHarness = try DependencyHarness()
            defer { serviceHarness.cleanUp() }
            let service = serviceHarness.makeService()
            service.borrowedKeyboardEngine = true
            service.state = .stopping
            let waiting = expectation(description: "Recovery checked the returning borrower")
            var checked = false
            let harness = try KeyboardFinalisationHarness(recordingService: {
                if !checked { checked = true; waiting.fulfill() }
                return service
            }, isForeground: { false })
            defer { harness.cleanUp() }
            harness.audio.gate.release()
            harness.coordinator.resumeReadinessAfterRequest()
            let recovery = try XCTUnwrap(harness.coordinator.recoveryTask)
            await fulfillment(of: [waiting], timeout: 2)
            XCTAssertTrue(harness.coordinator.heartbeatTick())
            XCTAssertEqual(harness.sessions.activeSession()?.isRecovering, true)
            XCTAssertEqual(harness.audio.starts, 0)
            if expire {
                harness.clock.advance(by: .seconds(301))
                XCTAssertFalse(harness.coordinator.heartbeatTick())
            }
            service.state = .idle
            await recovery.value
            if expire {
                XCTAssertNil(harness.sessions.activeSession())
                XCTAssertEqual(harness.audio.starts, 0)
            } else {
                XCTAssertEqual(harness.sessions.activeSession()?.phase, .ready)
                XCTAssertEqual(harness.audio.starts, 1)
            }
        }
    }
}
#endif

#endif
