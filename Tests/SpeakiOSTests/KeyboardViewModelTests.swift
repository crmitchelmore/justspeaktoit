#if IOS_KEYBOARD_FEATURE
import Foundation
import SpeakCore
import XCTest
import SwiftUI
import UIKit

// swiftlint:disable file_length

@MainActor
// swiftlint:disable:next type_body_length
final class KeyboardViewModelTests: XCTestCase {
    private class FakeEngine: KeyboardDictationEngineProtocol {
        var onEvent: ((UUID, KeyboardDictationMachine.Event) -> Void)?
        private(set) var startedRunIDs: [UUID] = []
        private(set) var stoppedRunIDs: [UUID] = []
        private(set) var cancelledRunIDs: [UUID] = []

        func start(runID: UUID, localeIdentifier _: String) {
            startedRunIDs.append(runID)
        }

        func stop(runID: UUID) {
            stoppedRunIDs.append(runID)
        }

        func cancel(runID: UUID) {
            cancelledRunIDs.append(runID)
        }

        func emit(_ event: KeyboardDictationMachine.Event, for runID: UUID) {
            onEvent?(runID, event)
        }
    }

    private final class LocalEngine: FakeEngine, KeyboardSegmenting {
        var splits = 0
        var discards = 0
        func continueAfterStop() { splits += 1 }
        func discardContinuation() { discards += 1 }
        var onPreview: ((String) -> Void)?
        var onRecognitionChange: ((KeyboardRecognition?) -> Void)?
        var hasMemory = true
        var skipPolishHere = false
        var canRetryInKeyboard = false
        var installed = true
        var releases = 0

        func choose(
            _ profile: KeyboardDictationProfileOption, hasSession: Bool
        ) -> KeyboardLocalDictation.Decision {
            KeyboardLocalDictation.decide(
                profile: profile,
                preferences: .init(sessionsOnly: false, microphoneGranted: true, skipPolish: skipPolishHere),
                hasSession: hasSession, hasMemory: hasMemory, modelInstalled: installed
            )
        }

        func memoryWarning() { hasMemory = false }
        func releaseResources() { releases += 1 }
    }

    private final class DocumentProxy {
        var before: String
        var after: String
        var offersSend = false
        var sent: [String] = []
        var selected: String?
        var deletesScalars = false
        var contextLimit: Int?

        init(before: String, after: String = "") {
            self.before = before
            self.after = after
        }

        var text: String { before + after }

        var contextBeforeInput: String {
            guard let contextLimit else { return before }
            return String(before.suffix(contextLimit))
        }

        func insertText(_ text: String) {
            selected = nil
            if text == "\n", offersSend {
                sent.append(before + after)
                before = ""
                after = ""
                return
            }
            before += text
        }

        func deleteBackward() {
            guard !before.isEmpty else { return }
            if deletesScalars {
                var scalars = before.unicodeScalars
                scalars.removeLast()
                before = String(scalars)
            } else {
                before.removeLast()
            }
        }

        func moveCursor(characterOffset: Int) {
            let text = self.text
            let index = text.index(text.startIndex, offsetBy: characterOffset)
            before = String(text[..<index])
            after = String(text[index...])
        }
    }

    private struct Harness {
        let model: KeyboardViewModel
        let handoffStore: KeyboardHandoffStore
        let instantStore: KeyboardInstantDictationStore
        let preferences: KeyboardDictationPreferencesStore
        let deliveryStore: KeyboardDeliveryStore
    }

    private func makeLocalHarness(_ engine: LocalEngine, warm: Bool = false) -> Harness {
        makeHarness(engine: engine, configurePreferences: { preferences in
            preferences.publishAppProfileSelection(configuration: .init(
                transcriptionMode: .batch, transcriptionModelIdentifier: FluidAudioLocalModels.parakeetTDTv2ID,
                languageIdentifier: "en-GB", postProcessingEnabled: false, postProcessingModelIdentifier: nil
            ))
            preferences.publishGesturePreferences(.init(autoStartOnSwitch: true))
        }, instantReady: warm)
    }

    func testSkipPolishOnKeyboard_isTemporaryAndDoesNotActivateTheMic() {
        let engine = LocalEngine()
        let harness = makeHarness(engine: engine, configurePreferences: { preferences in
            preferences.publishAppProfileSelection(configuration: .init(
                transcriptionMode: .batch, transcriptionModelIdentifier: FluidAudioLocalModels.parakeetTDTv2ID,
                languageIdentifier: "en-GB", postProcessingEnabled: true, postProcessingModelIdentifier: "openai/test"
            ))
        })
        let document = DocumentProxy(before: "")
        activate(harness.model, document: document)
        XCTAssertEqual(harness.model.localDecision, .polish)
        harness.model.skipPolishForThisKeyboard()
        XCTAssertEqual(harness.model.mode, .direct)
        XCTAssertTrue(harness.model.surface.stripText.contains("No polish"))
        harness.model.selectProfile(harness.model.selectedProfileIdentifier)
        XCTAssertTrue(engine.skipPolishHere)
        XCTAssertEqual(harness.model.mode, .direct)
        XCTAssertTrue(engine.startedRunIDs.isEmpty)
        XCTAssertTrue(harness.preferences.profileSelection().selectedProfile.polishes)
        harness.model.deactivate()
        activate(harness.model, document: document)
        XCTAssertEqual(harness.model.localDecision, .polish)
        harness.model.deactivate()
    }

    func testLocalBatch_startsOnlyOnTapAndInsertsOnlyConfirmedText() throws {
        let engine = LocalEngine()
        let harness = makeLocalHarness(engine)
        let model = harness.model
        let document = DocumentProxy(before: "Host")
        activate(model, document: document)
        XCTAssertEqual(model.mode, .direct)
        XCTAssertTrue(engine.startedRunIDs.isEmpty)
        XCTAssertTrue(model.surface.stripText.contains("Parakeet"))
        model.micTapped()
        let id = try XCTUnwrap(engine.startedRunIDs.last)
        engine.emit(.captureStarted, for: id)
        engine.onRecognitionChange?(.init(model: .parakeetV2, appleLive: true, stage: .listening, fallback: nil))
        engine.onPreview?("draft")
        XCTAssertEqual(model.surface.stripText, "draft")
        XCTAssertEqual(model.surface.recognitionLabel, "Apple live · Parakeet TDT v2 final")
        XCTAssertEqual(document.text, "Host")
        model.micTapped()
        XCTAssertEqual(model.surface.stripText, "draft")
        XCTAssertTrue(model.surface.showsCancel)
        engine.onRecognitionChange?(.init(model: .parakeetV2, appleLive: true, stage: .inserted, fallback: nil))
        engine.emit(.finalized("finished"), for: id)
        XCTAssertEqual(model.surface.recognitionLabel, "Final · Parakeet TDT v2")
        XCTAssertEqual(document.text, "Host finished")
        XCTAssertNil(harness.handoffStore.activeRecord())
        model.deactivate()
        XCTAssertEqual(engine.releases, 1)
    }

    func testAppleFallback_namesTheActualFinalAndKeepsParakeetSelected() throws {
        let engine = LocalEngine()
        let harness = makeLocalHarness(engine)
        let document = DocumentProxy(before: "")
        activate(harness.model, document: document)
        defer { harness.model.deactivate() }
        harness.model.micTapped()
        let id = try XCTUnwrap(engine.startedRunIDs.first)
        engine.emit(.captureStarted, for: id)
        engine.onPreview?("draft")
        engine.onRecognitionChange?(.init(model: .apple, appleLive: true, stage: .listening, fallback: .memory))
        XCTAssertEqual(harness.model.surface.recognitionLabel, "Apple live · Low memory")
        XCTAssertEqual(document.text, "")
        harness.model.micTapped()
        engine.onRecognitionChange?(.init(model: .apple, appleLive: true, stage: .inserted, fallback: .memory))
        engine.emit(.finalized("Final words"), for: id)
        XCTAssertEqual(document.text, "Final words")
        XCTAssertEqual(harness.model.surface.recognitionLabel, "Apple final · Low memory")
        let choice = harness.model.selectedProfile.transcriptionModelIdentifier
        XCTAssertEqual(choice, FluidAudioLocalModels.parakeetTDTv2ID)
        XCTAssertNil(harness.handoffStore.activeRecord())
    }

    func testFinalEditWithMovedCaret_neverReportsInsertionOrHandsBack() throws {
        for interim in [false, true] {
            let engine = LocalEngine()
            let harness = makeLocalHarness(engine)
            let document = DocumentProxy(before: "Original")
            var handBacks = 0
            activate(harness.model, document: document, activeInputModeCount: 2, handBack: { handBacks += 1 })
            harness.model.micTapped()
            let id = try XCTUnwrap(engine.startedRunIDs.last)
            engine.emit(.captureStarted, for: id)
            if interim { engine.emit(.hypothesis("draft"), for: id) }
            harness.model.micTapped()
            document.before = "Host edit"
            engine.emit(.finalized("finished"), for: id)
            XCTAssertEqual(document.text, "Host edit")
            XCTAssertEqual(harness.model.directState, .failed(.targetChanged))
            XCTAssertFalse(harness.model.canUndoLastDictation)
            XCTAssertEqual(handBacks, 0)
            harness.model.deactivate()
        }
    }

    func testExpiredSession_replansBeforeTheNextTake() throws {
        let engine = LocalEngine()
        let harness = makeLocalHarness(engine, warm: true)
        harness.preferences.publishGesturePreferences(.init())
        activate(harness.model, document: DocumentProxy(before: "Host"))
        defer { harness.model.deactivate() }
        XCTAssertEqual(harness.model.mode, .handoff)
        harness.instantStore.end()
        harness.model.micTapped()
        XCTAssertEqual(harness.model.mode, .direct)
        XCTAssertEqual(engine.startedRunIDs.count, 1)
        XCTAssertNil(harness.handoffStore.activeRecord())
    }

    func testBusyDecoder_keepsAnExplicitLocalRetryAvailable() throws {
        let engine = LocalEngine()
        let harness = makeLocalHarness(engine)
        activate(harness.model, document: DocumentProxy(before: "Host"))
        defer { harness.model.deactivate() }
        harness.model.micTapped()
        let id = try XCTUnwrap(engine.startedRunIDs.last)
        engine.canRetryInKeyboard = true
        engine.emit(.captureFailed(.speechRecognitionUnavailable), for: id)
        XCTAssertEqual(harness.model.mode, .direct)
        XCTAssertFalse(harness.model.isBusy)
        engine.canRetryInKeyboard = false
        harness.model.micTapped()
        XCTAssertEqual(engine.startedRunIDs.count, 2)
        XCTAssertNil(harness.handoffStore.activeRecord())
    }

    func testLocalBatch_existingSessionKeepsTheOriginalHandoff() {
        let engine = LocalEngine()
        let harness = makeLocalHarness(engine, warm: true)
        harness.preferences.publishGesturePreferences(.init())
        activate(harness.model, document: DocumentProxy(before: "Host"))
        XCTAssertEqual(harness.model.mode, .handoff)
        harness.model.micTapped()
        XCTAssertTrue(engine.startedRunIDs.isEmpty)
        XCTAssertEqual(harness.handoffStore.activeRecord()?.profile?.transcriptionModelIdentifier,
                       FluidAudioLocalModels.parakeetTDTv2ID)
        harness.model.deactivate()
    }

    func testWebCaptureFailure_offersSessionAndDoesNotStartAnotherRecording() throws {
        let engine = LocalEngine()
        let harness = makeLocalHarness(engine)
        activate(harness.model, document: DocumentProxy(before: ""))
        defer { harness.model.deactivate() }
        harness.model.micTapped()
        let id = try XCTUnwrap(engine.startedRunIDs.first)
        engine.emit(.captureFailed(.microphoneUnavailable), for: id)
        XCTAssertEqual(harness.model.mode, .handoff)
        XCTAssertEqual(harness.model.localDecision, .captureFailed)
        XCTAssertTrue(harness.model.surface.micConnectsApp)
        harness.model.micTapped()
        XCTAssertNil(harness.handoffStore.activeRecord())
        XCTAssertEqual(engine.startedRunIDs.count, 1)
    }

    func testLowMemory_blocksLocalAttemptAndASetupTapNeverStartsCapture() {
        let engine = LocalEngine()
        engine.hasMemory = false
        let harness = makeLocalHarness(engine)
        activate(harness.model, document: DocumentProxy(before: ""))
        XCTAssertEqual(harness.model.localDecision, .memory)
        XCTAssertEqual(harness.model.mode, .handoff)
        engine.hasMemory = true
        harness.model.micTapped()
        XCTAssertEqual(harness.model.mode, .direct)
        XCTAssertTrue(engine.startedRunIDs.isEmpty)
        harness.model.deactivate()
    }

    func testMissingParakeet_usesAppleAndRechecksPublicationWithoutSetup() {
        let engine = LocalEngine()
        engine.installed = false
        let harness = makeLocalHarness(engine)
        activate(harness.model, document: DocumentProxy(before: ""))
        defer { harness.model.deactivate() }
        XCTAssertEqual(harness.model.localDecision, .keyboard(.apple))
        XCTAssertEqual(harness.model.mode, .direct)
        XCTAssertTrue(harness.model.surface.stripText.contains("Apple Speech"))
        engine.installed = true
        harness.model.handoff.onIdleStatusChange?()
        XCTAssertEqual(harness.model.localDecision, .keyboard(.parakeetV2))
        XCTAssertEqual(harness.model.mode, .direct)
        XCTAssertEqual(harness.model.surface.micCaption, "Speak")
        XCTAssertTrue(engine.startedRunIDs.isEmpty)
    }

    func testLocalBatch_holdsTheSelectedModelUntilStopThenRefreshes() throws {
        let engine = LocalEngine()
        let harness = makeLocalHarness(engine)
        activate(harness.model, document: DocumentProxy(before: ""))
        harness.model.micTapped()
        let id = try XCTUnwrap(engine.startedRunIDs.first)
        engine.emit(.captureStarted, for: id)
        Self.publishProfileCatalogue(harness.preferences)
        harness.model.micTapped()
        XCTAssertEqual(engine.stoppedRunIDs, [id])
        engine.emit(.finalized("done"), for: id)
        harness.model.micTapped()
        XCTAssertEqual(harness.model.mode, .handoff)
        XCTAssertEqual(engine.startedRunIDs, [id])
        harness.model.deactivate()
    }

    func testDisabledDirectCapture_plansHandoffWithoutReadingPermissions() {
        let engine = FakeEngine()
        let document = DocumentProxy(before: "Host")
        var capabilityReads = 0
        let model = makeModel(
            engine: engine,
            policy: .disabled,
            capabilities: {
                capabilityReads += 1
                return Self.availableCapabilities
            }
        )

        activate(model, document: document)

        XCTAssertEqual(model.mode, .handoff)
        XCTAssertEqual(capabilityReads, 0)
        XCTAssertTrue(engine.startedRunIDs.isEmpty)
        model.deactivate()
    }

    func testDisabledDirectCapture_localProfileHandsOffExactSnapshotWithoutCapabilityReads() throws {
        let engine = FakeEngine()
        let document = DocumentProxy(before: "Host")
        var capabilityReads = 0
        let harness = makeHarness(
            engine: engine,
            policy: .disabled,
            capabilities: {
                capabilityReads += 1
                return Self.availableCapabilities
            },
            configurePreferences: { preferences in
                Self.publishProfileCatalogue(preferences)
                preferences.selectProfile(KeyboardDictationProfileCatalog.directIdentifier)
            },
            instantReady: true
        )
        let expectedProfile = harness.preferences.profileSelection().selectedProfile

        activate(harness.model, document: document)

        XCTAssertEqual(harness.model.mode, .handoff)
        XCTAssertEqual(capabilityReads, 0)
        harness.model.micTapped()
        XCTAssertEqual(try XCTUnwrap(harness.handoffStore.activeRecord()).profile, expectedProfile)
        XCTAssertTrue(engine.startedRunIDs.isEmpty)
        harness.model.deactivate()
    }

    func testAppProfile_handsOffExactSnapshotRegardlessOfDirectCapturePolicy() throws {
        for policy: KeyboardCapturePlanner.DirectCapturePolicy in [.disabled, .enabled] {
            let engine = FakeEngine()
            let document = DocumentProxy(before: "Host")
            var capabilityReads = 0
            let harness = makeHarness(
                engine: engine,
                policy: policy,
                capabilities: {
                    capabilityReads += 1
                    return Self.availableCapabilities
                },
                configurePreferences: Self.publishProfileCatalogue,
                instantReady: true
            )
            let expectedProfile = harness.preferences.profileSelection().selectedProfile

            activate(harness.model, document: document)

            XCTAssertEqual(harness.model.mode, .handoff)
            XCTAssertEqual(capabilityReads, 0)
            harness.model.micTapped()
        XCTAssertEqual(try XCTUnwrap(harness.handoffStore.activeRecord()).profile, expectedProfile)
            XCTAssertTrue(engine.startedRunIDs.isEmpty)
            harness.model.deactivate()
        }
    }

    func testEnabledDirectCapture_localProfileUsesRunScopedDocumentSession() throws {
        let engine = FakeEngine()
        let document = DocumentProxy(before: "Host", after: " tail")
        let harness = makeHarness(
            engine: engine,
            configurePreferences: { preferences in
                Self.publishProfileCatalogue(preferences)
                preferences.selectProfile(KeyboardDictationProfileCatalog.directIdentifier)
            }
        )

        activate(harness.model, document: document)
        harness.model.micTapped()
        let runID = try XCTUnwrap(engine.startedRunIDs.last)
        engine.emit(.captureStarted, for: runID)
        engine.emit(.hypothesis("dictated words"), for: runID)

        XCTAssertEqual(harness.model.mode, .direct)
        XCTAssertEqual(document.text, "Host dictated words tail")
        XCTAssertNil(harness.handoffStore.activeRecord())
        harness.model.deactivate()
    }

    func testIdleProfileAndLanguageSwitch_reconfiguresHandoffWithoutAutoStart() throws {
        let engine = FakeEngine()
        let document = DocumentProxy(before: "Host")
        var capabilityReads = 0
        let harness = makeHarness(
            engine: engine,
            policy: .disabled,
            capabilities: {
                capabilityReads += 1
                return Self.availableCapabilities
            },
            configurePreferences: Self.publishProfileCatalogue
        )

        activate(harness.model, document: document)
        harness.model.selectProfile(KeyboardDictationProfileCatalog.directIdentifier)
        _ = harness.instantStore.start(enabling: true)
        harness.model.cycleLanguage()

        XCTAssertEqual(harness.model.mode, .handoff)
        XCTAssertTrue(harness.model.showsLanguageChip)
        XCTAssertEqual(harness.model.languageChipLabel, "EN-GB")
        XCTAssertEqual(harness.model.handoff.presentation, .idle)
        XCTAssertNil(harness.handoffStore.activeRecord())
        XCTAssertEqual(capabilityReads, 0)

        harness.model.micTapped()
        let request = try XCTUnwrap(harness.handoffStore.activeRecord())
        XCTAssertEqual(request.profile?.id, KeyboardDictationProfileCatalog.directIdentifier)
        XCTAssertEqual(request.profile?.languageIdentifier, "en-GB")
        harness.model.deactivate()
    }

    func testMountedKeyboard_usesLatestAppModelForNextTake() throws {
        let harness = makeHarness(
            engine: FakeEngine(), policy: .disabled,
            configurePreferences: Self.publishProfileCatalogue, instantReady: true
        )
        let document = DocumentProxy(before: "Host")
        activate(harness.model, document: document)
        let local = try XCTUnwrap(ModelCatalog.iOSLocalTranscription.first)
        harness.preferences.publishAppProfileSelection(configuration: .init(
            transcriptionMode: .batch, transcriptionModelIdentifier: local.id,
            languageIdentifier: "en-GB", postProcessingEnabled: false, postProcessingModelIdentifier: nil
        ))
        harness.model.micTapped()
        let request = try XCTUnwrap(harness.handoffStore.activeRecord())
        XCTAssertEqual(request.profile?.transcriptionModelIdentifier, local.id)
        XCTAssertEqual(request.profile?.transcriptionMode, .batch)
        XCTAssertEqual(request.profile?.postProcessingEnabled, false)
        harness.model.deactivate()
    }

    func testReactivatedKeyboard_keepsCloudStatusUntilTheOriginalTakeFinishes() throws {
        let harness = makeHarness(
            engine: FakeEngine(), policy: .disabled,
            configurePreferences: Self.publishProfileCatalogue, instantReady: true
        )
        let model = harness.model
        let document = DocumentProxy(before: "Host")
        activate(model, document: document)
        model.micTapped()
        let request = try XCTUnwrap(harness.handoffStore.activeRecord())
        try harness.handoffStore.markRecording(requestID: request.requestID)
        model.handoff.refresh()
        model.micTapped()
        try harness.handoffStore.markTranscribing(requestID: request.requestID)
        model.deactivate()

        let local = FluidAudioLocalModels.parakeetTDTv3
        harness.preferences.publishAppProfileSelection(configuration: .init(
            transcriptionMode: .batch, transcriptionModelIdentifier: local.id,
            languageIdentifier: "en-GB", postProcessingEnabled: false, postProcessingModelIdentifier: nil
        ))
        activate(model, document: document)
        defer { model.deactivate() }
        XCTAssertEqual(model.selectedProfile.transcriptionModelIdentifier, local.id)
        XCTAssertEqual(model.handoff.presentation, .transcribing)
        XCTAssertEqual(model.surface.profile, request.profile)
        XCTAssertFalse(model.surface.stripText.contains("on device"))

        try harness.handoffStore.complete(requestID: request.requestID, transcript: "finished")
        model.handoff.refresh()
        XCTAssertEqual(document.text, "Host finished")
        model.deactivate()
        activate(model, document: document)
        XCTAssertEqual(model.handoff.presentation, .idle)
        XCTAssertEqual(model.surface.profile, model.selectedProfile)
        XCTAssertTrue(model.surface.stripText.contains(local.displayName))
    }

    func testSetupTap_whenOtherPaneBecomesReady_doesNotStartRecording() {
        let harness = makeHarness(engine: FakeEngine(), policy: .disabled)
        activate(harness.model, document: DocumentProxy(before: "Field"))
        XCTAssertEqual(harness.model.handoff.presentation, .waitingForApp)
        _ = harness.instantStore.start(enabling: true)
        harness.model.micTapped()
        XCTAssertNil(harness.handoffStore.activeRecord())
        XCTAssertEqual(harness.model.handoff.presentation, .idle)
        harness.model.deactivate()
    }

    func testSetupTouch_whileSessionBecomesReady_neverStartsOrRequestsSetup() {
        let harness = makeHarness(engine: FakeEngine(), policy: .disabled)
        activate(harness.model, document: DocumentProxy(before: "Field"))
        defer { harness.model.deactivate() }
        harness.model.micTouchDown(at: 0)
        _ = harness.instantStore.start(enabling: true)
        harness.model.handoff.refresh()
        harness.model.micTouchUp(at: 0.1)
        XCTAssertNil(harness.handoffStore.activeRecord())
        XCTAssertFalse(harness.instantStore.consumeSetupRequest())
        XCTAssertEqual(harness.model.handoff.presentation, .idle)
    }

    func testRecoveringSession_reusesTheMicWithoutAnotherSetupRequest() throws {
        let harness = makeHarness(
            engine: FakeEngine(), policy: .disabled,
            configurePreferences: Self.publishProfileCatalogue, instantReady: true
        )
        _ = try XCTUnwrap(harness.instantStore.beginAudioRecovery())
        activate(harness.model, document: DocumentProxy(before: "Field"))
        defer { harness.model.deactivate() }
        XCTAssertEqual(harness.model.handoff.presentation, .reconnecting)
        XCTAssertTrue(harness.model.surface.micDisabled)
        harness.model.micTapped()
        XCTAssertFalse(harness.instantStore.consumeSetupRequest())
        XCTAssertNil(harness.handoffStore.activeRecord())

        _ = try XCTUnwrap(harness.instantStore.heartbeat(phase: .ready))
        harness.model.handoff.refresh()
        XCTAssertEqual(harness.model.handoff.presentation, .idle)
        XCTAssertEqual(harness.model.profileChipLabel, "Model")
        harness.model.micTapped()
        XCTAssertEqual(harness.handoffStore.activeRecord()?.profile?.id, "app-current-mode")
        XCTAssertFalse(harness.instantStore.consumeSetupRequest())
    }

    func testSecondPane_cannotOverwriteOrWithdrawRecordingHeartbeat() throws {
        let harness = makeHarness(engine: FakeEngine(), policy: .disabled, instantReady: true)
        let second = KeyboardDeliveryCoordinator(store: harness.deliveryStore, handoff: harness.handoffStore)
        second.context = {
            KeyboardDeliveryContext(
                isBlocked: false, documentIdentifier: Self.otherDocumentID, isSecureField: false,
                captureInFlight: false, activeInputModeCount: 2, insertText: nil, handBack: nil
            )
        }
        second.beginAppearance()
        second.refresh()
        activate(harness.model, document: DocumentProxy(before: "Host"))
        harness.model.micTapped()
        let request = try XCTUnwrap(harness.handoffStore.activeRecord())
        _ = try harness.handoffStore.markRecording(requestID: request.requestID)
        second.refresh()
        XCTAssertEqual(harness.deliveryStore.openTarget()?.documentIdentifier, Self.documentID)
        second.deactivate()
        XCTAssertEqual(harness.deliveryStore.openTarget()?.documentIdentifier, Self.documentID)
        harness.model.deactivate()
    }

    func testColdSetupAndReturnRequireExplicitMicTap() throws {
        let harness = makeHarness(engine: FakeEngine(), policy: .disabled)
        let document = DocumentProxy(before: "Host")
        activate(harness.model, document: document)
        harness.model.micTapped()
        XCTAssertEqual(harness.model.handoff.presentation, .openAppManually)
        harness.model.deactivate()
        _ = harness.instantStore.start(enabling: true)
        activate(harness.model, document: document)
        XCTAssertNil(harness.handoffStore.activeRecord())
        harness.model.micTapped()
        let id = try XCTUnwrap(harness.handoffStore.activeRecord()?.requestID)
        try harness.handoffStore.markRecording(requestID: id)
        harness.model.handoff.refresh()
        harness.model.micTapped()
        try harness.handoffStore.markTranscribing(requestID: id)
        try harness.handoffStore.complete(requestID: id, transcript: "dictated")
        harness.model.handoff.refresh()
        harness.model.handoff.refresh()
        XCTAssertEqual(document.text, "Host dictated")
        harness.model.deactivate()
    }

    func testDelayedCallbacks_fromPreviousRunCannotReachNewRun() throws {
        let engine = FakeEngine()
        let document = DocumentProxy(before: "Host")
        let model = makeModel(engine: engine)
        activate(model, document: document)

        model.micTapped()
        let runA = try XCTUnwrap(engine.startedRunIDs.last)
        engine.emit(.captureStarted, for: runA)
        engine.emit(.hypothesis("first"), for: runA)
        model.cancelTapped()

        model.micTapped()
        let runB = try XCTUnwrap(engine.startedRunIDs.last)
        XCTAssertNotEqual(runA, runB)
        let beforeDelayedCallbacks = document.text

        engine.emit(.hypothesis("stale revision"), for: runA)
        engine.emit(.finalized("stale final"), for: runA)
        engine.emit(.captureFailed(.audioInterrupted), for: runA)

        XCTAssertEqual(document.text, beforeDelayedCallbacks)
        XCTAssertEqual(model.directState, .starting)
        XCTAssertFalse(engine.cancelledRunIDs.contains(runB))

        engine.emit(.captureStarted, for: runB)
        engine.emit(.hypothesis("second"), for: runB)
        XCTAssertEqual(document.text, "Host first second")
    }

    func testSameFieldCaretMove_pausesBeforeRevisingUnrelatedText() throws {
        let engine = FakeEngine()
        let document = DocumentProxy(before: "prefix suffix")
        let model = makeModel(engine: engine)
        activate(model, document: document)
        model.micTapped()
        let runID = try XCTUnwrap(engine.startedRunIDs.last)
        engine.emit(.captureStarted, for: runID)
        engine.emit(.hypothesis("alpha beta"), for: runID)

        document.moveCursor(characterOffset: 3)
        let textAtMutation = document.text
        model.updateDocumentContext(documentIdentifier: Self.documentID, selectionChanged: true, isSecureField: false)
        engine.emit(.hypothesis("revised words"), for: runID)

        XCTAssertEqual(model.directState, .finished)
        XCTAssertEqual(document.text, textAtMutation)
        XCTAssertTrue(engine.cancelledRunIDs.contains(runID))
    }

    func testSameFieldHostEdit_invalidatesReplacementAnchor() throws {
        let engine = FakeEngine()
        let document = DocumentProxy(before: "Host")
        let model = makeModel(engine: engine)
        activate(model, document: document)
        model.micTapped()
        let runID = try XCTUnwrap(engine.startedRunIDs.last)
        engine.emit(.captureStarted, for: runID)
        engine.emit(.hypothesis("alpha beta"), for: runID)

        document.after = " external text"
        let textAtMutation = document.text
        model.updateDocumentContext(documentIdentifier: Self.documentID, selectionChanged: false, isSecureField: false)
        engine.emit(.hypothesis("revised words"), for: runID)

        XCTAssertEqual(document.text, textAtMutation)
        XCTAssertTrue(engine.cancelledRunIDs.contains(runID))
    }

    func testEmptyOrFailedCapture_leavesHostFieldUnchanged() throws {
        let engine = FakeEngine()
        let document = DocumentProxy(before: "Host")
        let model = makeModel(engine: engine)
        activate(model, document: document)

        model.micTapped()
        let failedRun = try XCTUnwrap(engine.startedRunIDs.last)
        engine.emit(.captureFailed(.microphoneUnavailable), for: failedRun)
        XCTAssertEqual(document.text, "Host")

        // Reactivate direct mode after the permission-style fallback to model a
        // fresh build/run whose capture starts but produces no speech.
        model.deactivate()
        activate(model, document: document)
        model.micTapped()
        let emptyRun = try XCTUnwrap(engine.startedRunIDs.last)
        engine.emit(.captureStarted, for: emptyRun)
        engine.emit(.finalized(""), for: emptyRun)

        XCTAssertEqual(document.text, "Host")
        XCTAssertEqual(model.directState, .failed(.noSpeech))
    }

    func testComposedTailRevision_preservesHostTextWithScalarDeletingProxy() throws {
        let engine = FakeEngine()
        let document = DocumentProxy(before: "Host")
        document.deletesScalars = true
        let model = makeModel(engine: engine)
        activate(model, document: document)
        model.micTapped()
        let runID = try XCTUnwrap(engine.startedRunIDs.last)
        engine.emit(.captureStarted, for: runID)
        engine.emit(.hypothesis("👨‍👩‍👧‍👦"), for: runID)
        engine.emit(.hypothesis("🎉"), for: runID)

        XCTAssertEqual(document.text, "Host 🎉")
        XCTAssertEqual(model.directState, .recording)
    }

    func testBoundedContext_tailRevisionAppliesWithoutLosingAnchor() throws {
        let engine = FakeEngine()
        let document = DocumentProxy(before: "0123456789")
        document.contextLimit = 5
        let model = makeModel(engine: engine)
        activate(model, document: document)
        model.micTapped()
        let runID = try XCTUnwrap(engine.startedRunIDs.last)
        engine.emit(.captureStarted, for: runID)
        engine.emit(.hypothesis("alpha"), for: runID)

        engine.emit(.hypothesis("beta"), for: runID)

        XCTAssertEqual(document.text, "0123456789 beta")
        XCTAssertEqual(model.directState, .recording)
    }

    func testEditExceedingAuthoredText_isRejectedBeforeDeleting() {
        let document = DocumentProxy(before: "Host")
        let session = KeyboardDocumentSession(
            insertText: document.insertText,
            deleteBackward: document.deleteBackward,
            contextBeforeInput: { document.contextBeforeInput },
            contextAfterInput: { document.after }
        )
        session.begin()
        XCTAssertEqual(
            session.apply(KeyboardTranscriptEdit(deleteCount: 0, insertion: "dictated")),
            .applied
        )

        let result = session.apply(KeyboardTranscriptEdit(deleteCount: 9, insertion: "replacement"))

        XCTAssertEqual(result, .anchorLost)
        XCTAssertEqual(document.text, "Host dictated")
    }

    func testCanonicallyEquivalentHostMutation_doesNotProveReplacementAnchor() {
        let document = DocumentProxy(before: "Host é")
        let session = KeyboardDocumentSession(
            insertText: document.insertText,
            deleteBackward: document.deleteBackward,
            contextBeforeInput: { document.before },
            contextAfterInput: { document.after }
        )
        session.begin()
        document.before = "Host e\u{301}"

        let result = session.apply(KeyboardTranscriptEdit(deleteCount: 1, insertion: "x"))

        XCTAssertEqual(result, .anchorLost)
        XCTAssertEqual(
            document.before.unicodeScalars.map(\.value),
            "Host e\u{301}".unicodeScalars.map(\.value)
        )
    }

    func testWhitespaceOnlyHypothesis_leavesNoStraySpaceWhenAudioIsInterrupted() throws {
        let engine = FakeEngine()
        let document = DocumentProxy(before: "Host")
        let model = makeModel(engine: engine)
        activate(model, document: document)
        model.micTapped()
        let runID = try XCTUnwrap(engine.startedRunIDs.last)
        engine.emit(.captureStarted, for: runID)
        engine.emit(.hypothesis(" "), for: runID)
        XCTAssertNotEqual(document.text, "Host", "The session must own a separator to remove")

        engine.emit(.interrupted, for: runID)

        XCTAssertEqual(document.text, "Host")
        XCTAssertEqual(model.directState, .failed(.audioInterrupted))
    }

    func testWhitespaceOnlyHypothesis_removalKeepsHostTextWhenTheAnchorIsLost() {
        let document = DocumentProxy(before: "Host")
        let session = KeyboardDocumentSession(
            insertText: document.insertText,
            deleteBackward: document.deleteBackward,
            contextBeforeInput: { document.contextBeforeInput },
            contextAfterInput: { document.after }
        )
        session.begin()
        XCTAssertEqual(
            session.apply(KeyboardTranscriptEdit(deleteCount: 0, insertion: " ")),
            .applied
        )
        XCTAssertEqual(document.before, "Host ")
        document.after = " external text"
        let textBeforeRemoval = document.text

        XCTAssertEqual(session.removeSeparatorIfTranscriptIsEmpty(), .anchorLost)
        XCTAssertEqual(document.text, textBeforeRemoval)
    }

    func testFieldChange_neverRemovesSeparatorWhitespaceFromTheNewField() throws {
        let engine = FakeEngine()
        // The new field reports a context identical to the old one, the only
        // case where the ownership guards alone could not tell them apart.
        let document = DocumentProxy(before: "Host")
        let model = makeModel(engine: engine)
        activate(model, document: document)
        model.micTapped()
        let runID = try XCTUnwrap(engine.startedRunIDs.last)
        engine.emit(.captureStarted, for: runID)
        engine.emit(.hypothesis(" "), for: runID)
        let textAtFieldChange = document.text

        model.updateDocumentContext(
            documentIdentifier: Self.otherDocumentID,
            selectionChanged: false,
            isSecureField: false
        )

        XCTAssertEqual(document.text, textAtFieldChange)
        XCTAssertEqual(model.directState, .failed(.targetChanged))
    }

    private static let documentID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
    private static let otherDocumentID = UUID(uuidString: "BBBBBBBB-CCCC-DDDD-EEEE-FFFFFFFFFFFF")!
    private static let availableCapabilities = KeyboardViewModel.DirectCaptureCapabilities(
        microphonePermission: .granted,
        speechRecognitionPermission: .granted,
        speechRecognizerAvailable: { _ in true }
    )

    private static func publishProfileCatalogue(_ preferences: KeyboardDictationPreferencesStore) {
        preferences.mirrorAppPreference(selectedIdentifier: "en-GB")
        preferences.mirrorAppPreference(selectedIdentifier: "fr-FR")
        preferences.publishAppProfileSelection(
            configuration: KeyboardAppProfileConfiguration(
                transcriptionMode: .batch,
                transcriptionModelIdentifier: "openai/gpt-transcribe",
                languageIdentifier: "fr-FR",
                postProcessingEnabled: true,
                postProcessingModelIdentifier: "openrouter/openai/gpt-5-mini"
            )
        )
    }

    // MARK: - Delivery into the field (issues #1002, #1003, #1005)

    func testKeyboardAppearance_advertisesItsOpenFieldAndWithdrawsItOnDismissal() {
        let harness = makeHarness(engine: FakeEngine(), policy: .disabled)
        let document = DocumentProxy(before: "Host")

        activate(harness.model, document: document)
        XCTAssertEqual(harness.deliveryStore.openTarget()?.documentIdentifier, Self.documentID)

        harness.model.deactivate()
        XCTAssertNil(harness.deliveryStore.openTarget())
    }

    func testMicInSecureFieldDoesNotStartDirectCapture() {
        let engine = FakeEngine()
        let harness = makeHarness(engine: engine, policy: .enabled)
        let document = DocumentProxy(before: "Host")
        activate(harness.model, document: document, isSecureField: true)
        XCTAssertEqual(harness.model.mode, .direct)

        harness.model.micTapped()

        XCTAssertTrue(engine.startedRunIDs.isEmpty)
        XCTAssertEqual(document.text, "Host")
        harness.model.deactivate()
    }

    func testSecureField_isNeverAdvertisedAsADeliveryTarget() {
        let harness = makeHarness(engine: FakeEngine(), policy: .disabled)
        let document = DocumentProxy(before: "")

        activate(harness.model, document: document, isSecureField: true)
        XCTAssertNil(harness.deliveryStore.openTarget())
    }

    /// The dangerous case is not "the keyboard appeared in a password field",
    /// it is "focus moved into one while the keyboard stayed up". Nothing may
    /// survive that transition: no advertisement, no chip, no auto-insert.
    func testFocusMovingIntoASecureField_withdrawsTheTargetAndDropsTheOffer() {
        let harness = makeHarness(engine: FakeEngine(), policy: .disabled)
        let document = DocumentProxy(before: "")
        activate(harness.model, document: document)
        harness.deliveryStore.publishOffer(offer(mode: .latePickup, origin: nil, text: "hunter2"))
        harness.model.updateDocumentContext(
            documentIdentifier: Self.documentID,
            selectionChanged: false,
            isSecureField: false
        )
        guard case .chip = harness.model.pickupOffering else {
            return XCTFail("a late pickup should wait as a chip in a normal field")
        }

        harness.model.updateDocumentContext(
            documentIdentifier: Self.otherDocumentID,
            selectionChanged: false,
            isSecureField: true
        )

        XCTAssertNil(harness.deliveryStore.openTarget())
        XCTAssertEqual(harness.model.pickupOffering, KeyboardPickupPolicy.Offering.none)
        XCTAssertEqual(document.text, "")
    }

    /// A targeted offer aimed at this very document still must not auto-insert
    /// once the document has turned into a secure field.
    func testTargetedInsert_isRefusedOnceTheFieldTurnsSecure() {
        let harness = makeHarness(engine: FakeEngine(), policy: .disabled)
        let document = DocumentProxy(before: "")
        activate(harness.model, document: document)
        harness.deliveryStore.publishOffer(
            offer(mode: .targetedInsert, origin: Self.documentID, text: "secret words")
        )

        harness.model.updateDocumentContext(
            documentIdentifier: Self.documentID,
            selectionChanged: false,
            isSecureField: true
        )

        XCTAssertEqual(document.text, "")
        XCTAssertNil(harness.deliveryStore.claim())
        XCTAssertNil(harness.deliveryStore.openTarget())
    }

    /// Dropping the Darwin observation does not unschedule a wake-up already
    /// on the main actor. Such a callback must not put the advertisement back,
    /// or the app would treat a dismissed keyboard as a live target and route
    /// a targeted insert at a document nobody is looking at.
    func testCallbacksArrivingAfterDismissal_cannotReAdvertiseTheKeyboard() {
        let harness = makeHarness(engine: FakeEngine(), policy: .disabled)
        let document = DocumentProxy(before: "")
        activate(harness.model, document: document)
        XCTAssertNotNil(harness.deliveryStore.openTarget())

        harness.model.deactivate()
        XCTAssertNil(harness.deliveryStore.openTarget())

        harness.deliveryStore.publishOffer(
            offer(mode: .targetedInsert, origin: Self.documentID, text: "too late")
        )
        // A host callback (or a queued status wake-up) from the appearance
        // that has already ended.
        harness.model.updateDocumentContext(
            documentIdentifier: Self.documentID,
            selectionChanged: false,
            isSecureField: false
        )

        XCTAssertNil(harness.deliveryStore.openTarget())
        XCTAssertEqual(harness.model.pickupOffering, KeyboardPickupPolicy.Offering.none)
        XCTAssertEqual(document.text, "", "a dismissed keyboard inserts nothing")
        XCTAssertNil(harness.deliveryStore.claim())
    }

    func testTargetedInsert_landsInTheFieldItWasAimedAtAndIsClaimedOnce() {
        let harness = makeHarness(engine: FakeEngine(), policy: .disabled)
        let document = DocumentProxy(before: "Hi ")
        activate(harness.model, document: document)
        harness.deliveryStore.publishOffer(
            offer(mode: .targetedInsert, origin: Self.documentID, text: "there")
        )

        harness.model.updateDocumentContext(
            documentIdentifier: Self.documentID,
            selectionChanged: false,
            isSecureField: false
        )

        XCTAssertEqual(document.text, "Hi there")
        XCTAssertEqual(harness.deliveryStore.claim()?.offerID, harness.deliveryStore.pendingOffer()?.offerID)
        // A second pass must not insert it again.
        harness.model.updateDocumentContext(
            documentIdentifier: Self.documentID,
            selectionChanged: false,
            isSecureField: false
        )
        XCTAssertEqual(document.text, "Hi there")
    }

    func testTargetedInsert_neverReachesADifferentField() {
        let harness = makeHarness(engine: FakeEngine(), policy: .disabled)
        let document = DocumentProxy(before: "Other field")
        activate(harness.model, document: document, documentIdentifier: UUID())
        harness.deliveryStore.publishOffer(
            offer(mode: .targetedInsert, origin: Self.documentID, text: "not for you")
        )

        harness.model.updateDocumentContext(documentIdentifier: UUID(), selectionChanged: false, isSecureField: false)

        XCTAssertEqual(document.text, "Other field")
        XCTAssertEqual(harness.model.pickupOffering, KeyboardPickupPolicy.Offering.none)
        XCTAssertNil(harness.deliveryStore.claim())
    }

    func testLatePickup_waitsAsAChipAndOnlyInsertsWhenTapped() {
        let harness = makeHarness(engine: FakeEngine(), policy: .disabled)
        let document = DocumentProxy(before: "")
        activate(harness.model, document: document)
        harness.deliveryStore.publishOffer(offer(mode: .latePickup, origin: nil, text: "Remind Sam"))

        harness.model.updateDocumentContext(
            documentIdentifier: Self.documentID,
            selectionChanged: false,
            isSecureField: false
        )

        guard case .chip = harness.model.pickupOffering else {
            return XCTFail("a late pickup should wait as a chip")
        }
        XCTAssertEqual(document.text, "", "nothing may be inserted without the user asking")

        harness.model.insertPendingPickup()
        XCTAssertEqual(document.text, "Remind Sam")
        XCTAssertEqual(harness.model.pickupOffering, KeyboardPickupPolicy.Offering.none)
    }

    func testDismissingTheChip_claimsItSoItDoesNotComeBack() {
        let harness = makeHarness(engine: FakeEngine(), policy: .disabled)
        let document = DocumentProxy(before: "")
        activate(harness.model, document: document)
        let published = harness.deliveryStore.publishOffer(offer(mode: .latePickup, origin: nil))
        harness.model.updateDocumentContext(
            documentIdentifier: Self.documentID,
            selectionChanged: false,
            isSecureField: false
        )

        harness.model.dismissPendingPickup()

        XCTAssertEqual(harness.deliveryStore.claim()?.offerID, published?.offerID)
        harness.model.updateDocumentContext(
            documentIdentifier: Self.documentID,
            selectionChanged: false,
            isSecureField: false
        )
        XCTAssertEqual(harness.model.pickupOffering, KeyboardPickupPolicy.Offering.none)
        XCTAssertEqual(document.text, "")
    }

    func testWithoutFullAccess_nothingIsAdvertisedAndNoChipAppears() {
        let harness = makeHarness(engine: FakeEngine(), policy: .disabled)
        let document = DocumentProxy(before: "")
        harness.deliveryStore.publishOffer(offer(mode: .latePickup, origin: nil))

        harness.model.activate(
            hasFullAccess: false,
            documentIdentifier: Self.documentID,
            isSecureField: false,
            insertText: document.insertText,
            deleteBackward: document.deleteBackward,
            contextBeforeInput: { document.contextBeforeInput },
            contextAfterInput: { document.after }
        )

        XCTAssertEqual(harness.model.mode, .blocked(.fullAccessRequired))
        XCTAssertEqual(harness.model.pickupOffering, KeyboardPickupPolicy.Offering.none)
        XCTAssertNil(harness.deliveryStore.openTarget())
        XCTAssertEqual(document.text, "")
    }

    func testHandBack_firesAfterAnInsertOnlyWithExactlyTwoKeyboards() {
        for (count, expected) in [(2, 1), (3, 0)] {
            let harness = makeHarness(engine: FakeEngine(), policy: .disabled)
            let document = DocumentProxy(before: "")
            var handBacks = 0
            activate(
                harness.model,
                document: document,
                activeInputModeCount: count,
                handBack: { handBacks += 1 }
            )
            harness.deliveryStore.publishOffer(
                offer(mode: .targetedInsert, origin: Self.documentID, text: "done")
            )

            harness.model.updateDocumentContext(
                documentIdentifier: Self.documentID,
                selectionChanged: false,
                isSecureField: false
            )

            XCTAssertEqual(document.text, "done")
            XCTAssertEqual(handBacks, expected, "with \(count) keyboards enabled")
        }
    }

    private func offer(
        mode: KeyboardPickupOffer.Mode,
        origin: UUID?,
        text: String = "pending words"
    ) -> KeyboardPickupOffer {
        let now = Date()
        return KeyboardPickupOffer(
            text: text,
            source: .hardwareTrigger,
            mode: mode,
            createdAt: now,
            expiresAt: now.addingTimeInterval(KeyboardPickupOffer.latePickupLifetime),
            originDocumentIdentifier: origin
        )
    }

    private func makeModel(
        engine: FakeEngine,
        policy: KeyboardCapturePlanner.DirectCapturePolicy = .enabled,
        capabilities: (@MainActor () -> KeyboardViewModel.DirectCaptureCapabilities)? = nil
    ) -> KeyboardViewModel {
        makeHarness(engine: engine, policy: policy, capabilities: capabilities).model
    }

    private func makeHarness(
        engine: FakeEngine,
        policy: KeyboardCapturePlanner.DirectCapturePolicy = .enabled,
        capabilities: (@MainActor () -> KeyboardViewModel.DirectCaptureCapabilities)? = nil,
        configurePreferences: (KeyboardDictationPreferencesStore) -> Void = { _ in },
        instantReady: Bool = false
    ) -> Harness {
        let suiteName = "KeyboardViewModelTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let handoffStore = KeyboardHandoffStore(defaults: defaults)
        let instantStore = KeyboardInstantDictationStore(defaults: defaults)
        let preferences = KeyboardDictationPreferencesStore(defaults: defaults)
        let deliveryStore = KeyboardDeliveryStore(defaults: defaults)
        configurePreferences(preferences)
        if instantReady {
            _ = instantStore.start(enabling: true)
        }
        let model = KeyboardViewModel(
            engine: engine,
            handoff: KeyboardHandoffController(store: handoffStore, instantSessionStore: instantStore),
            handoffStore: handoffStore,
            preferences: preferences,
            deliveryStore: deliveryStore,
            directCapturePolicy: policy,
            directCaptureCapabilities: capabilities ?? { Self.availableCapabilities }
        )
        return Harness(
            model: model,
            handoffStore: handoffStore,
            instantStore: instantStore,
            preferences: preferences,
            deliveryStore: deliveryStore
        )
    }

    private func activate(
        _ model: KeyboardViewModel,
        document: DocumentProxy,
        documentIdentifier: UUID? = nil,
        isSecureField: Bool = false,
        activeInputModeCount: Int = 0,
        handBack: (() -> Void)? = nil
    ) {
        model.activate(
            hasFullAccess: true,
            documentIdentifier: documentIdentifier ?? Self.documentID,
            isSecureField: isSecureField,
            activeInputModeCount: activeInputModeCount,
            handBack: handBack,
            insertText: document.insertText,
            deleteBackward: document.deleteBackward,
            contextBeforeInput: { document.contextBeforeInput },
            contextAfterInput: { document.after },
            selectedText: { document.selected },
            fieldTraits: {
                KeyboardFieldTraits(document: documentIdentifier ?? Self.documentID,
                                    offersSend: document.offersSend, hasText: !document.text.isEmpty)
            }
        )
    }
}

extension KeyboardViewModelTests {
    func testEditingLivePreviewSurvivesParakeetFinalWithoutProvisionalInsertion() throws {
        let engine = LocalEngine()
        let model = makeLocalHarness(engine).model
        let document = DocumentProxy(before: "")
        activate(model, document: document)
        defer { model.deactivate() }
        model.micTapped()
        let id = try XCTUnwrap(engine.startedRunIDs.last)
        engine.emit(.captureStarted, for: id)
        engine.onPreview?("See you over their")
        model.selectPreview(at: 15, in: model.liveText)
        let choice = try XCTUnwrap(model.composer.choices.first { $0.word == "there" })
        engine.onPreview?("See you over their today")
        model.chooseWord(choice)
        XCTAssertEqual(model.liveText, "See you over there today")
        XCTAssertEqual(document.text, "")
        model.micTapped()
        engine.emit(.finalized("See you over their today."), for: id)
        XCTAssertEqual(document.text, "See you over there today.")
    }

    func testDeleteSpaceAndCaretAffectPreviewOnlyAndCancelErasesChanges() throws {
        let engine = LocalEngine()
        let model = makeLocalHarness(engine).model
        let document = DocumentProxy(before: "original")
        activate(model, document: document)
        defer { model.deactivate() }
        model.micTapped()
        let id = try XCTUnwrap(engine.startedRunIDs.last)
        engine.emit(.captureStarted, for: id)
        engine.onPreview?("note book 🌼")
        model.editPreview(delete: true)
        XCTAssertEqual(model.liveText, "note book ")
        model.selectPreview(at: 5, in: model.liveText, caret: true)
        model.editPreview(delete: true)
        XCTAssertEqual(model.liveText, "notebook ")
        model.editPreview(delete: false)
        XCTAssertEqual(model.liveText, "note book ")
        model.cancelTapped()
        XCTAssertEqual(model.liveText, "")
        XCTAssertFalse(model.composer.draft.hasEdits)
        XCTAssertEqual(document.text, "original")
    }

    func testExplicitSendOnceRestartsSameFieldAndNormalStopDoesNotSend() async throws {
        let engine = LocalEngine()
        let model = makeLocalHarness(engine).model
        let document = DocumentProxy(before: "Hello")
        document.offersSend = true
        activate(model, document: document)
        defer { model.deactivate() }
        model.micTapped()
        let first = try XCTUnwrap(engine.startedRunIDs.last)
        engine.emit(.captureStarted, for: first)
        engine.onPreview?("there")
        model.finishPart(send: true)
        model.finishPart(send: true)
        XCTAssertEqual(engine.splits, 1)
        XCTAssertEqual(document.text, "Hello")
        engine.emit(.finalized("There"), for: first)
        for _ in 0..<60 where engine.startedRunIDs.count < 2 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(document.sent, ["Hello there"])
        XCTAssertEqual(engine.startedRunIDs.count, 2)
        let second = try XCTUnwrap(engine.startedRunIDs.last)
        XCTAssertNotEqual(first, second)
        engine.emit(.captureStarted, for: second)
        engine.emit(.finalized("late"), for: first)
        engine.onPreview?("next")
        model.micTapped()
        engine.emit(.finalized("Next"), for: second)
        XCTAssertEqual(document.sent, ["Hello there"])
        XCTAssertEqual(document.text, "Next")
    }

    func testInsertAndContinueNeverPressesReturnInAnOrdinaryField() async throws {
        let engine = LocalEngine()
        let model = makeLocalHarness(engine).model
        let document = DocumentProxy(before: "")
        activate(model, document: document)
        defer { model.deactivate() }
        model.micTapped()
        let id = try XCTUnwrap(engine.startedRunIDs.last)
        engine.emit(.captureStarted, for: id)
        engine.onPreview?("One")
        model.finishPart(send: true)
        XCTAssertEqual(engine.splits, 0)
        model.finishPart(send: false)
        engine.emit(.finalized("One"), for: id)
        for _ in 0..<50 where engine.startedRunIDs.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(document.text, "One")
        XCTAssertTrue(document.sent.isEmpty)
        XCTAssertEqual(engine.startedRunIDs.count, 2)
        let second = try XCTUnwrap(engine.startedRunIDs.last)
        engine.emit(.captureStarted, for: second)
        engine.onPreview?("next part")
        document.before = ""
        model.updateDocumentContext(documentIdentifier: Self.documentID, selectionChanged: false, isSecureField: false)
        XCTAssertEqual(model.directState, .recording)
        model.micTapped()
        engine.emit(.finalized("Second"), for: second)
        XCTAssertEqual(document.text, "Second")
        XCTAssertTrue(document.sent.isEmpty)
    }

    func testCancelledOrFailedSegmentNeverSendsOrRestarts() async throws {
        for finish in ["cancel", "switch", "secure", "silence", "dismiss", "failed"] {
            let engine = LocalEngine()
            let model = makeLocalHarness(engine).model
            let document = DocumentProxy(before: "Keep")
            document.offersSend = true
            activate(model, document: document)
            defer { model.deactivate() }
            model.micTapped()
            let id = try XCTUnwrap(engine.startedRunIDs.last)
            engine.emit(.captureStarted, for: id)
            engine.onPreview?("draft")
            model.finishPart(send: true)
            switch finish {
            case "cancel": model.cancelTapped()
            case "switch": model.updateDocumentContext(documentIdentifier: UUID(), selectionChanged: true,
                                                        isSecureField: false)
            case "secure": model.updateDocumentContext(documentIdentifier: Self.documentID, selectionChanged: false,
                                                        isSecureField: true)
            case "dismiss": model.deactivate()
            case "failed": engine.emit(.captureFailed(.audioInterrupted), for: id)
            default: break
            }
            engine.emit(.finalized(finish == "silence" ? "" : "Late"), for: id)
            await Task.yield()
            XCTAssertEqual(document.text, "Keep", finish)
            XCTAssertTrue(document.sent.isEmpty, finish)
            XCTAssertEqual(engine.startedRunIDs.count, 1, finish)
            XCTAssertNil(model.continuing, finish)
            XCTAssertEqual(engine.discards, 1, finish)
        }
    }

    func testHostSelectionOffersReplacementsOnlyInTheSameNonsecureContext() throws {
        let engine = LocalEngine()
        let model = makeLocalHarness(engine).model
        let document = DocumentProxy(before: "Over ")
        document.selected = "their"
        activate(model, document: document)
        defer { model.deactivate() }
        let choice = try XCTUnwrap(model.composer.choices.first { $0.word == "there" })
        document.before = "Elsewhere "
        model.chooseWord(choice)
        XCTAssertEqual(document.before, "Elsewhere ")
        model.updateDocumentContext(documentIdentifier: Self.documentID, selectionChanged: true, isSecureField: false)
        model.chooseWord(try XCTUnwrap(model.composer.choices.first { $0.word == "there" }))
        XCTAssertEqual(document.before, "Elsewhere there")
        document.selected = "their"
        model.updateDocumentContext(documentIdentifier: Self.documentID, selectionChanged: true, isSecureField: true)
        XCTAssertTrue(model.composer.choices.isEmpty)
    }
}

extension KeyboardViewModelTests {
    func testEditingSurfaceFitsCompactAndStandardKeyboards() throws {
        let engine = LocalEngine()
        let model = makeLocalHarness(engine).model
        let document = DocumentProxy(before: "")
        document.offersSend = true
        activate(model, document: document)
        defer { model.deactivate() }
        model.micTapped()
        let id = try XCTUnwrap(engine.startedRunIDs.first)
        engine.emit(.captureStarted, for: id)
        engine.onRecognitionChange?(.init(model: .parakeetV2, appleLive: true, stage: .listening, fallback: nil))
        engine.onPreview?("I left the parcel over their by the front door.")
        model.selectPreview(at: 25, in: model.liveText)
        XCTAssertFalse(model.composer.choices.isEmpty)
        for size in [CGSize(width: 320, height: 222), CGSize(width: 393, height: 222),
                     CGSize(width: 690, height: 202)] {
            let root = KeyboardRootView(model: model, showsInputModeSwitch: true, insertText: { _ in },
                                        deleteBackward: {}, showInputModeList: { _, _ in }, setTypingHeight: { _ in })
            let scheme: ColorScheme = size.width == 393 ? .dark : .light
            let host = UIHostingController(rootView: root.environment(\.colorScheme, scheme))
            // Measure the area inside the input view, with no simulated
            // phone status bar or home indicator inside the keyboard.
            host.safeAreaRegions = []
            let window = UIWindow(frame: CGRect(origin: .zero, size: size))
            window.rootViewController = host
            window.overrideUserInterfaceStyle = size.width == 393 ? .dark : .light
            window.isHidden = false
            defer { window.isHidden = true }
            let bounds = CGRect(origin: .zero, size: size)
            host.view.frame = bounds
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            let fitting = host.sizeThatFits(in: size)
            XCTAssertLessThanOrEqual(fitting.width, size.width + 1)
            XCTAssertLessThanOrEqual(fitting.height, size.height + 1)
            let image = UIGraphicsImageRenderer(size: size).image { _ in
                host.view.drawHierarchy(in: bounds, afterScreenUpdates: true)
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = "keyboard-edit-\(Int(size.width))"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }
}

extension KeyboardViewModelTests {
    func testSendRequiresVisibleFinalAndNeverRetriesReturn() throws {
        let field = KeyboardFieldTraits(document: Self.documentID, offersSend: true, hasText: true)
        func read(_ prefix: String, word: String? = nil) -> KeyboardDocumentReads {
            .init(documentIdentifier: Self.documentID, isSecureField: false, before: prefix, selected: word, after: "")
        }
        XCTAssertNil(KeyboardPartDelivery(target: field, start: read("")))
        let start = read("First ")
        let part = try XCTUnwrap(KeyboardPartDelivery(target: field, start: start))
        XCTAssertEqual(part.next(inserted: "one", field: field, reads: start), .wait)
        XCTAssertEqual(part.next(inserted: "one", field: field, reads: read("First one")), .requestSend)
        let hidden = KeyboardDocumentReads(documentIdentifier: Self.documentID, isSecureField: false,
                                           before: nil, after: nil)
        XCTAssertEqual(part.next(inserted: "one", field: field, reads: hidden), .wait)
        XCTAssertEqual(part.next(inserted: "one", field: field, reads: read("First one")), .wait)
        XCTAssertEqual(part.next(inserted: "one", field: field, reads: read("First one\n")), .stop)
        XCTAssertEqual(part.next(inserted: "one", field: field, reads: read("")), .stop)
        for invalid in [read("one"), read("Another one"), read("First one", word: "selected"), read("First")] {
            let changed = try XCTUnwrap(KeyboardPartDelivery(target: field, start: start))
            XCTAssertEqual(changed.next(inserted: "one", field: field, reads: invalid), .stop)
        }
        let changed = try XCTUnwrap(KeyboardPartDelivery(target: field, start: start))
        XCTAssertEqual(changed.next(inserted: "one", field: nil, reads: read("First one")), .stop)
    }

    func testSelectionChangeWithoutMovingSurroundingTextCancelsPendingSend() throws {
        let engine = LocalEngine()
        let model = makeLocalHarness(engine).model
        let document = DocumentProxy(before: "Hello ")
        document.offersSend = true
        activate(model, document: document)
        defer { model.deactivate() }
        model.micTapped()
        let id = try XCTUnwrap(engine.startedRunIDs.last)
        engine.emit(.captureStarted, for: id)
        engine.onPreview?("there")
        model.finishPart(send: true)
        document.selected = "changed"
        engine.emit(.finalized("there"), for: id)
        XCTAssertEqual(document.text, "Hello ")
        XCTAssertTrue(document.sent.isEmpty)
        XCTAssertNil(model.continuing)
    }

    func testOriginalPreviewWordIsOfferedForHostSelectionButNotAfterFieldChange() throws {
        var composer = KeyboardComposer()
        composer.update("Bring the orchid tomorrow")
        composer.finish(final: "Bring the package tomorrow")
        let selection = KeyboardDocumentReads(documentIdentifier: Self.documentID, isSecureField: false,
                                               before: "Bring the ", selected: "package", after: " tomorrow")
        composer.observeHost(selection, language: "en-GB")
        let original = try XCTUnwrap(composer.choices.first)
        XCTAssertEqual(original.word, "orchid")
        let different = KeyboardDocumentReads(documentIdentifier: UUID(), isSecureField: false,
                                               before: "Bring the ", selected: "package", after: " tomorrow")
        XCTAssertNil(composer.replacement(original, in: different))
        let cleared = KeyboardDocumentReads(documentIdentifier: Self.documentID, isSecureField: false,
                                             before: nil, after: nil)
        composer.observeHost(cleared, language: "en-GB")
        composer.observeHost(selection, language: "en-GB")
        XCTAssertFalse(composer.choices.contains { $0.word == "orchid" })
    }
}

extension KeyboardViewModelTests {
    func testSendIsUnavailableUntilHostSelectionIsResolved() throws {
        let engine = LocalEngine()
        let model = makeLocalHarness(engine).model
        let document = DocumentProxy(before: "Current ")
        document.offersSend = true
        document.selected = "selection"
        activate(model, document: document)
        defer { model.deactivate() }
        model.micTapped()
        engine.emit(.captureStarted, for: try XCTUnwrap(engine.startedRunIDs.first))
        engine.onPreview?("replacement")
        XCTAssertFalse(model.canFinishPart)
        XCTAssertEqual(model.partHint, "Use Stop in this field")
        model.finishPart(send: true)
        XCTAssertEqual(engine.splits, 0)
        XCTAssertTrue(document.sent.isEmpty)
    }

    func testEditingSpokenPunctuationHappensBeforeFormatting() throws {
        let engine = LocalEngine()
        let harness = makeLocalHarness(engine)
        let model = harness.model
        let document = DocumentProxy(before: "")
        harness.preferences.publishSpokenFormattingOptions(.init(enabled: true, spokenPunctuation: true))
        activate(model, document: document)
        defer { model.deactivate() }
        model.micTapped()
        let id = try XCTUnwrap(engine.startedRunIDs.first)
        engine.emit(.captureStarted, for: id)
        engine.onPreview?("hello comma world")
        model.selectPreview(at: 8, in: model.liveText)
        model.editPreview(delete: true)
        model.micTapped()
        engine.emit(.finalized("hello comma world"), for: id)
        XCTAssertEqual(document.text.lowercased(), "hello world")
    }

    func testWordSelectionHonoursLocalBoundariesAndConnectors() throws {
        var composer = KeyboardComposer()
        composer.update("今日は雨です")
        composer.select(offset: 3, language: "ja-JP")
        XCTAssertEqual(composer.selection, NSRange(location: 3, length: 1))
        composer.deleteBackward()
        XCTAssertEqual(composer.draft.text, "今日はです")
        let text = "there’s a well-known test"
        for (word, offset) in [("there’s", 1), ("well-known", 15)] {
            XCTAssertEqual(KeyboardComposer.wordRange(at: offset, in: text), (text as NSString).range(of: word))
        }
        let preview = KeyboardPreviewText.Transcript()
        preview.render("café here", selection: nil)
        preview.render("cafe\u{301} here", selection: nil)
        XCTAssertEqual(preview.text.utf16.count, 10)
    }

    func testOldEditingCallbacksAreInvalidImmediatelyWhenFocusChanges() {
        let model = makeLocalHarness(LocalEngine()).model
        let document = DocumentProxy(before: "Host")
        activate(model, document: document)
        defer { model.deactivate() }
        let target = model.activeDocumentIdentifier
        XCTAssertTrue(model.canEditHost(target))
        model.updateDocumentContext(documentIdentifier: UUID(), selectionChanged: true, isSecureField: false)
        XCTAssertFalse(model.canEditHost(target))
    }
}
#endif
