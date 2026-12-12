#if os(iOS)
import Combine
import Foundation
import SpeakCore
import UIKit

@MainActor
final class KeyboardRecordingDelivery {
    private var acknowledgement: (@MainActor () -> Void)?
    var canDeliver: Bool { acknowledgement != nil }

    func prepare(_ action: @escaping @MainActor () -> Void) {
        acknowledgement = action
    }

    func acknowledgeSave() {
        let action = acknowledgement
        acknowledgement = nil
        action?()
    }
}

/// What a keyboard hand-off recording needs from the Instant Dictation
/// readiness session that holds the microphone between dictations.
@MainActor
protocol KeyboardHandoffReadinessHost: AnyObject {
    var isReadinessRunning: Bool { get }
    /// Lends the running readiness engine to a background dictation, or nil.
    func lendReadinessEngine() -> LiveCaptureInput.EngineLease?
    /// Records that the readiness session is now recording.
    func handoffDidBeginRecording(_ id: UUID) -> Bool
    func resumeReadinessAfterRequest()
}

/// The containing app's side of one keyboard hand-off at a time.
///
/// It claims the nonce-scoped request, starts the dictation, mirrors its
/// interim text into the App Group, then finishes, polishes, saves or cancels
/// it. Every completion re-checks the active request and its hand-off phase,
/// so a cancelled or replaced request never receives another's result.
@MainActor
final class KeyboardHandoffRecording {
    weak var host: KeyboardHandoffReadinessHost?
    private let handoffStore: KeyboardHandoffStore
    private let deliveryStore: KeyboardDeliveryStore
    private let service: @MainActor () -> TranscriptionRecordingService
    private var recordingService: TranscriptionRecordingService { service() }
    private(set) var activeRequestID: UUID?
    private var captureAdmission: CaptureConfigurationRequest?
    private var activeProfile: KeyboardDictationProfileOption?
    private var finalisingRequestIDs: Set<UUID> = []
    private var partialTranscriptObservation: AnyCancellable?

    /// Injectable effects keep hand-off ordering tests independent of microphones and providers.
    struct FinalisationOperations {
        var isRunning: @MainActor () -> Bool
        var partialText: @MainActor () -> String
        var stop: @MainActor (KeyboardRecordingDelivery) async -> TranscriptionResult
        var cancel: @MainActor () -> Void
        var polish: @MainActor (String, KeyboardDictationProfileOption) async throws -> String
        var save: @MainActor (String, TranscriptionResult) async -> Bool
        var resumeReadiness: @MainActor () -> Void
    }

    lazy var finalisation = FinalisationOperations(
        isRunning: { [unowned self] in self.ownsServiceRun && self.recordingService.isRunning },
        partialText: { [unowned self] in self.recordingService.partialText },
        stop: { [unowned self] delivery in
            await self.recordingService.stopRecording(
                selection: CaptureDestinationSelection(destination: .historyOnly, origin: .keyboardProfile),
                saveToHistory: false,
                primedActivityMessage: "Keyboard ready",
                // The keyboard's own result travels the nonce-scoped hand-off
                // record; publishing a second copy as a pickup offer would
                // insert it twice.
                keyboardDeliverySource: nil, keyboardDelivery: delivery
            )
        },
        cancel: { [unowned self] in self.cancelOwnedRun() },
        polish: { try await KeyboardHandoffProfileSupport.polish($0, with: $1) },
        save: { await KeyboardHandoffProfileSupport.saveToHistory($0, result: $1) },
        resumeReadiness: { [unowned self] in self.host?.resumeReadinessAfterRequest() }
    )

    init(
        handoffStore: KeyboardHandoffStore, deliveryStore: KeyboardDeliveryStore,
        service: @escaping @MainActor () -> TranscriptionRecordingService
    ) {
        self.handoffStore = handoffStore
        self.deliveryStore = deliveryStore
        self.service = service
    }

    func claimRecording(for record: KeyboardHandoffRecord) {
        activeRequestID = record.requestID
        activeProfile = record.profile
    }

    func finishIfTargetExpired(at wallTime: Date) {
        guard let requestID = activeRequestID,
              let record = handoffStore.record(matching: requestID, now: wallTime),
              record.phase == .recording, let target = record.targetDocumentIdentifier,
              wallTime.timeIntervalSince(record.createdAt) >= KeyboardTargetRecord.lifetime else { return }
        if deliveryStore.openTarget(now: wallTime)?.documentIdentifier != target {
            _ = try? handoffStore.requestFinish(requestID: requestID, now: wallTime)
        } else if KeyboardHandoffStore.statusExpiryNeedsRefresh(expiresAt: record.expiresAt, now: wallTime) {
            // Batch models produce no interim words to extend the status lease.
            _ = try? handoffStore.updateInterim(
                requestID: requestID, transcript: record.interimTranscript ?? "", now: wallTime
            )
        }
    }

    /// Abandons the active request when readiness ends: the dictation is
    /// cancelled and the keyboard sees its request cancelled.
    func abandon() {
        partialTranscriptObservation = nil
        if let activeRequestID {
            finalisation.cancel()
            _ = try? handoffStore.cancel(requestID: activeRequestID)
        }
        clearActiveRequest()
    }

    private func clearActiveRequest() {
        activeRequestID = nil
        activeProfile = nil
        captureAdmission = nil
    }

    private var ownsServiceRun: Bool {
        guard let id = captureAdmission?.admittedRunID else { return false }
        return recordingService.currentRunID == id
    }

    private func cancelOwnedRun() {
        if ownsServiceRun { recordingService.cancelRecording() }
    }

    func beginRecording(for record: KeyboardHandoffRecord, requestedAt: Date) async {
        let requestID = record.requestID
        guard activeRequestID == nil, !recordingService.isRunning else {
            failStart(requestID: requestID, stage: .busy)
            return
        }
        let settings = recordingService.settings
        await recordingService.ensureKeysLoaded()
        if let profile = record.profile {
            do {
                try settings.requireAvailableCredentials(
                    for: profile.transcriptionModelIdentifier,
                    purpose: profile.transcriptionMode == .batch ? .batchTranscription : .liveTranscription
                )
            } catch {
                failStart(requestID: requestID, stage: .credentials, error: error)
                return
            }
        }
        guard let profile = record.profile, KeyboardHandoffProfileSupport.isAvailable(profile, in: settings) else {
            failStart(requestID: requestID, stage: .profile)
            return
        }

        // Mark the audio mode transition before stopping the readiness engine.
        // Provider setup can take longer than one heartbeat; without this the
        // liveness loop would mistake a healthy engine swap for interruption.
        guard !Task.isCancelled, handoffStore.record(matching: requestID)?.phase == .requested else { return }
        guard host?.handoffDidBeginRecording(requestID) == true else { return }
        claimRecording(for: record)
        let admission = CaptureConfigurationRequest()
        captureAdmission = admission
        do {
            try await startOnReadinessEngine(
                profile: profile, requestID: requestID, requestedAt: requestedAt, admission: admission
            )
            guard ownsServiceRun else { throw KeyboardReadinessAudioError.noInput }
            try await waitForInput(requestID: requestID)
            try handoffStore.markRecording(requestID: requestID)
            observePartialTranscript(for: requestID)
        } catch {
            guard activeRequestID == requestID else { return }
            partialTranscriptObservation = nil
            cancelOwnedRun()
            failStart(requestID: requestID, stage: .recording, error: error)
            clearActiveRequest()
            host?.resumeReadinessAfterRequest()
        }
    }

    private func startOnReadinessEngine(
        profile: KeyboardDictationProfileOption, requestID: UUID, requestedAt: Date,
        admission: CaptureConfigurationRequest
    ) async throws {
        AudioSessionManager.activeSessionHold = { [weak host] in host?.isReadinessRunning ?? false }
        let lender: @MainActor @Sendable () -> LiveCaptureInput.EngineLease? = { [weak host] in
            host?.lendReadinessEngine()
        }
        try await LiveCaptureInput.$engineLender.withValue(lender) {
            try await recordingService.startRecording(
                retainBatchRecording: false,
                sharesLiveTranscript: false,
                requiresLiveActivity: false,
                keyboardProfile: profile,
                destination: .historyOnly,
                entry: StartupEntry(origin: .keyboardHandoff, observedAt: requestedAt),
                configurationRequest: admission,
                onCaptureDisruption: { [weak self] in await self?.finishRecording(for: requestID) }
            )
        }
    }

    /// "Listening" acknowledges both a started provider and the first real
    /// buffer from this capture. A running engine alone cannot prove input.
    private func waitForInput(requestID: UUID) async throws {
        let deadline = ContinuousClock.now + .seconds(6)
        while !recordingService.presentation.isPresentingCapture {
            guard activeRequestID == requestID, ownsServiceRun, recordingService.isRunning,
                  handoffStore.record(matching: requestID)?.phase == .requested,
                  ContinuousClock.now < deadline else { throw KeyboardReadinessAudioError.noInput }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Fails a hand-off start with the code that says what actually went
    /// wrong, and logs a privacy-safe line naming the stage, app state and
    /// audio error so a device report is diagnosable (issue #1469).
    private func failStart(
        requestID: UUID,
        stage: KeyboardHandoffStartDiagnosis.Stage,
        error: Error? = nil
    ) {
        let cause = error.map(Self.audioCause(of:))
        let inForeground = UIApplication.shared.applicationState == .active
        let summary = KeyboardHandoffStartDiagnosis.diagnosticSummary(
            stage: stage, error: cause, applicationIsInForeground: inForeground
        )
        SpeakLogger.transcription.error("Keyboard hand-off start failed: \(summary, privacy: .public)")
        _ = try? handoffStore.fail(
            requestID: requestID,
            code: KeyboardHandoffStartDiagnosis.failureCode(
                stage: stage, error: cause, applicationIsInForeground: inForeground
            )
        )
    }

    /// The `AVAudioSession` error behind a wrapped transcriber start failure.
    static func audioCause(of error: Error) -> Error {
        var cause = error
        if case let iOSTranscriptionError.audioSessionFailed(inner) = cause {
            cause = inner
        }
        if let configuration = cause as? AudioSessionConfigurationError {
            return configuration.underlying
        }
        return cause
    }

}

extension KeyboardHandoffRecording {
    func finishRecording(for requestID: UUID) async {
        // Claim before the running guard: stop() clears isRunning while its provider drains.
        // A queued keyboard Finish must preserve the disruption's outcome, never write invalidRequest.
        guard finalisingRequestIDs.insert(requestID).inserted else { return }
        defer { finalisingRequestIDs.remove(requestID) }
        guard activeRequestID == requestID, finalisation.isRunning() else {
            _ = try? handoffStore.fail(requestID: requestID, code: .invalidRequest)
            return
        }
        defer { releaseRecording(for: requestID) }

        partialTranscriptObservation = nil
        _ = try? handoffStore.updateInterim(requestID: requestID, transcript: finalisation.partialText())
        do {
            try handoffStore.markTranscribing(requestID: requestID)
        } catch {
            finalisation.cancel()
            _ = try? handoffStore.fail(requestID: requestID, code: .invalidRequest)
            return
        }

        let profile = activeProfile
        let delivery = KeyboardRecordingDelivery()
        let result = await finalisation.stop(delivery)
        guard canComplete(requestID) else { return }
        guard delivery.canDeliver else {
            // Keep the failure readable by older keyboards. A provider error isn't silence.
            _ = try? handoffStore.fail(requestID: requestID, code: .unknown)
            return
        }
        var transcript = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let profile, profile.polishes, !transcript.isEmpty {
            do {
                transcript = try await finalisation.polish(transcript, profile)
            } catch {
                if canComplete(requestID) {
                    await saveAndComplete(
                        result.text, result: result, requestID: requestID, delivery: delivery, failedPolish: true
                    )
                }
                return
            }
        }
        guard canComplete(requestID) else { return }
        if transcript.isEmpty {
            _ = try? handoffStore.fail(requestID: requestID, code: .noSpeech)
        } else {
            await saveAndComplete(transcript, result: result, requestID: requestID, delivery: delivery)
        }
    }

    private func saveAndComplete(
        _ transcript: String, result: TranscriptionResult, requestID: UUID,
        delivery: KeyboardRecordingDelivery, failedPolish: Bool = false
    ) async {
        let saved = await finalisation.save(transcript, result)
        // Persisting suspends; a cancelled/replaced request must not receive this result.
        guard canComplete(requestID) else { return }
        guard saved else {
            _ = try? handoffStore.failHistoryWrite(requestID: requestID)
            return
        }
        delivery.acknowledgeSave()
        if failedPolish {
            _ = try? handoffStore.fail(requestID: requestID, code: .profileUnavailable)
        } else {
            _ = try? handoffStore.complete(requestID: requestID, transcript: transcript)
        }
    }

    private func canComplete(_ requestID: UUID) -> Bool {
        !Task.isCancelled && activeRequestID == requestID
            && handoffStore.record(matching: requestID)?.phase == .transcribing
    }

    private func releaseRecording(for requestID: UUID) {
        guard activeRequestID == requestID else { return }
        clearActiveRequest()
        finalisation.resumeReadiness()
    }

    func cancelRecording(for requestID: UUID) {
        guard activeRequestID == requestID else { return }
        partialTranscriptObservation = nil
        // Startup also belongs to this nonce before it publishes isRunning.
        // A finaliser already owns its drain, and can no longer publish for a retired nonce.
        if !finalisingRequestIDs.contains(requestID) { finalisation.cancel() }
        clearActiveRequest()
        finalisation.resumeReadiness()
    }

    private func observePartialTranscript(for requestID: UUID) {
        partialTranscriptObservation = recordingService.$partialText
            .removeDuplicates()
            .throttle(for: .milliseconds(120), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] text in
                guard self?.activeRequestID == requestID else { return }
                _ = try? self?.handoffStore.updateInterim(
                    requestID: requestID,
                    transcript: text
                )
            }
    }
}
#endif
