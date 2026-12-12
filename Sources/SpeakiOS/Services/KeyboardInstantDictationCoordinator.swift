#if os(iOS)
import Combine
import Foundation
import SpeakCore
import UIKit

/// A foreground action opens a five-minute microphone session. A recording
/// admitted during that window can finish afterward.
/// Idle buffers are discarded immediately. They are never persisted, sent to a
/// transcription provider, or placed in the App Group. Actual transcription
/// starts only after the keyboard creates a nonce-scoped handoff request.
@MainActor
public final class KeyboardInstantDictationCoordinator: ObservableObject {
    public static let shared = KeyboardInstantDictationCoordinator()

    @Published public private(set) var session: KeyboardInstantDictationSession?
    @Published public private(set) var errorMessage: String?

    private let sessionStore: KeyboardInstantDictationStore
    private let handoffStore: KeyboardHandoffStore
    private let recordingService: @MainActor () -> TranscriptionRecordingService
    private let readinessAudio: any KeyboardReadinessAudio
    private let now: () -> ContinuousClock.Instant
    private let isForeground: @MainActor () -> Bool
    private(set) var recoveryTask: Task<Void, Never>?
    let handoff: KeyboardHandoffRecording

    private var signalObservation: KeyboardHandoffSignalObservation?
    private var heartbeatTask: Task<Void, Never>?
    private(set) var requestTask: Task<Void, Never>?
    private var startTask: Task<Void, Never>?
    private var bounds = InstantDictationReadinessMonitor()
    private var boundsStartedAt: ContinuousClock.Instant?
    private var readinessHold: SystemResourceToken?

    private func holdReadinessMicrophone() {
        guard readinessHold == nil else { return }
        readinessHold = SystemResourceRegistry.shared.acquire(
            kind: .microphone, title: "Instant Dictation",
            reason: "Keeps the microphone ready for the Just Speak keyboard. Idle audio is discarded, "
                + "never saved or sent. Ends after five minutes or when you stop it.",
            owner: "KeyboardInstantDictationCoordinator", releaseTitle: "Turn off",
            release: { [weak self] in await MainActor.run { self?.endSession(disable: true) } }
        )
    }

    private convenience init() {
        self.init(sessionStore: .shared, handoffStore: .shared)
    }

    init(
        sessionStore: KeyboardInstantDictationStore, handoffStore: KeyboardHandoffStore,
        deliveryStore: KeyboardDeliveryStore = .shared,
        readinessAudio: (any KeyboardReadinessAudio)? = nil,
        recordingService: @escaping @MainActor () -> TranscriptionRecordingService = { .shared },
        now: @escaping () -> ContinuousClock.Instant = { .now },
        isForeground: @escaping @MainActor () -> Bool = { UIApplication.shared.applicationState == .active }
    ) {
        self.recordingService = recordingService
        self.readinessAudio = readinessAudio ?? KeyboardReadinessAudioSession()
        self.now = now
        self.isForeground = isForeground
        self.sessionStore = sessionStore
        self.handoffStore = handoffStore
        handoff = .init(handoffStore: handoffStore, deliveryStore: deliveryStore, service: recordingService)
        handoff.host = self
    }

    public var isReady: Bool {
        session?.phase == .ready && sessionStore.activeSession(clearingStaleRecord: true) != nil
    }

    public var isEnabled: Bool { boundsStartedAt != nil }

    public var isRecording: Bool { session?.phase == .recording && session?.isRecovering == false }

    public func activate() {
        ensureSignalObservation()
        // Mirror the app's language and profile preferences on foreground activation.
        KeyboardDictationPreferencesStore.shared.mirrorAppPreference(
            selectedIdentifier: AppSettings.shared.preferredLocaleIdentifier
        )
        AppSettings.shared.publishKeyboardProfileSelection()
        // A stored heartbeat can outlive its process. A new process owns no
        // engine or provider task and cannot resume an old recording.
        if boundsStartedAt == nil, startTask == nil {
            if let orphan = handoffStore.activeRecord(),
               [.requested, .recording, .finishRequested, .transcribing].contains(orphan.phase) {
                _ = try? handoffStore.fail(requestID: orphan.requestID, code: .appUnavailable)
            }
            if sessionStore.isEnabled {
                sessionStore.setEnabled(false)
            } else {
                sessionStore.end()
            }
            session = nil
        }
    }

    private func ensureSignalObservation() {
        if signalObservation == nil {
            signalObservation = KeyboardHandoffSignal.observeRequestChanges { [weak self] in
                Task { @MainActor in
                    self?.handleRequestChange()
                }
            }
        }
    }

    /// Coalesce repeated taps, including while the permission prompt is up.
    public func startSession() async {
        if let startTask { await startTask.value; return }
        let task = Task<Void, Never> { [weak self] in await self?.startForegroundSession() }
        startTask = task
        await task.value
        if startTask == task { startTask = nil }
    }

    private func startForegroundSession() async {
        ensureSignalObservation()
        errorMessage = nil

        if boundsStartedAt != nil,
           let active = sessionStore.activeSession(clearingStaleRecord: true) {
            session = active
            holdReadinessMicrophone()
            return
        }

        guard isForeground() else {
            errorMessage = "Open Just Speak once to reconnect Instant Dictation."
            return
        }
        guard KeyboardReadinessAudioSession.currentRecorder(for: recordingService()) == .none else {
            errorMessage = "Finish the current recording before enabling Instant Dictation."
            return
        }

        guard await KeyboardReadinessAudioSession.hasMicrophoneAccess() else {
            errorMessage = "Microphone access is required for Instant Dictation."
            return
        }

        guard !Task.isCancelled, isForeground() else { return }
        do {
            try await readinessAudio.startAndVerify()
            guard !Task.isCancelled, isForeground() else {
                if !Task.isCancelled { readinessAudio.stop(deactivateAudioSession: true) }
                return
            }
            guard let started = sessionStore.startTemporarySession() else {
                readinessAudio.stop(deactivateAudioSession: true)
                errorMessage = "Instant Dictation could not access the shared keyboard container."
                return
            }
            session = started
            holdReadinessMicrophone()
            armReadinessBounds()
            startHeartbeat()
            handleRequestChange()
        } catch {
            guard !Task.isCancelled else { return }
            readinessAudio.stop(deactivateAudioSession: true)
            sessionStore.end()
            session = nil
            errorMessage = "Instant Dictation could not start the microphone: \(error.localizedDescription)"
        }
    }

    /// A hardware press finishes the same nonce-scoped request in its original field.
    @discardableResult
    public func finishKeyboardSession(requestID: UUID) -> Bool {
        guard handoff.activeRequestID == requestID || handoffStore.activeRecord()?.requestID == requestID else {
            return false
        }
        // A repeated Finish is idempotent while finalisation is in flight.
        guard (try? handoffStore.requestFinish(requestID: requestID)) != nil else { return false }
        KeyboardHandoffSignal.postRequestChanged()
        handleRequestChange()
        return true
    }

    public func endSession(disable: Bool = true) {
        if let queued = handoffStore.activeRecord(), queued.phase == .requested {
            _ = try? handoffStore.fail(requestID: queued.requestID, code: .appUnavailable)
        }
        recoveryTask?.cancel()
        recoveryTask = nil
        startTask?.cancel()
        startTask = nil
        requestTask?.cancel()
        requestTask = nil
        handoff.abandon()
        heartbeatTask?.cancel()
        heartbeatTask = nil
        readinessAudio.stop(deactivateAudioSession: true)
        sessionStore.end()
        if disable {
            sessionStore.setEnabled(false)
        }
        bounds.retire()
        boundsStartedAt = nil
        session = nil
        readinessHold?.end()
        readinessHold = nil
    }
}

extension KeyboardInstantDictationCoordinator {
    func armReadinessBounds() {
        let configured = KeyboardDictationPreferencesStore.shared.audioPreferences().warmMicDuration.timeInterval
        let window = configured > 0 ? configured : InstantDictationReadinessPolicy.sessionWindowSeconds
        bounds = InstantDictationReadinessMonitor(window: window)
        boundsStartedAt = now()
        sessionStore.recordEndReason(nil)
    }

    private var elapsedSeconds: TimeInterval {
        guard let start = boundsStartedAt else { return .infinity }
        let duration = start.duration(to: now()).components
        return Double(duration.seconds) + Double(duration.attoseconds) / 1e18
    }

    private var windowIsOpen: Bool {
        elapsedSeconds < InstantDictationReadinessPolicy.sessionWindowSeconds
    }

    private func startHeartbeat() {
        heartbeatTask?.cancel()
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                guard self?.heartbeatTick() == true else { return }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    @discardableResult
    func heartbeatTick(at wallTime: Date = Date()) -> Bool {
        guard boundsStartedAt != nil else { return false }
        guard let updated = sessionStore.heartbeat(now: wallTime) else {
            finishReadiness(.storeUnavailable)
            return false
        }
        session = updated
        let recording = updated.phase == .recording && !updated.isRecovering
        if !recording, !windowIsOpen {
            finishReadiness(.sessionWindowElapsed)
            return false
        }
        if recoveryTask == nil {
            let health: InstantDictationReadinessHealth = recording
                ? .recording : (updated.phase == .ready && readinessAudio.hasLiveInput ? .running : .stopped)
            if health == .stopped, !isForeground() {
                finishReadiness(.audioUnavailable)
                return false
            }
            switch bounds.observe(health, atSeconds: elapsedSeconds) {
            case .idle: break
            case .end(let reason):
                finishReadiness(reason)
                return false
            case .resume(let delay, _):
                scheduleRecovery(after: delay)
            }
        }
        if recording { handoff.finishIfTargetExpired(at: wallTime) }
        handleRequestChange()
        return true
    }

    /// Keep the App Group heartbeat alive through the backoff and first-buffer wait.
    private func scheduleRecovery(after delay: TimeInterval, retiringStartup: Task<Void, Never>? = nil) {
        guard let start = boundsStartedAt, recoveryTask == nil,
              handoff.activeRequestID == nil else { return }
        guard windowIsOpen else {
            finishReadiness(.sessionWindowElapsed)
            return
        }
        session = sessionStore.beginAudioRecovery()
        recoveryTask = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard let self, !Task.isCancelled, self.boundsStartedAt == start else { return }
            defer { if !Task.isCancelled, self.boundsStartedAt == start { self.recoveryTask = nil } }
            await self.recordingService().waitForReturningKeyboardBorrower(after: retiringStartup)
            guard self.ownsRecovery(start, refundIfBusy: delay > 0) else { return }
            guard self.readinessAudio.isRunning || self.isForeground() else {
                self.finishReadiness(.audioUnavailable)
                return
            }
            do {
                try await self.readinessAudio.startAndVerify()
                guard self.ownsRecovery(start) else { return }
                try self.readinessAudio.requireLiveInput()
                self.session = self.sessionStore.heartbeat(phase: .ready)
                self.bounds.noteResume(succeeded: true, atSeconds: self.elapsedSeconds)
            } catch {
                guard self.ownsRecovery(start) else { return }
                self.bounds.noteResume(succeeded: false, atSeconds: self.elapsedSeconds)
            }
        }
    }

    private func ownsRecovery(_ start: ContinuousClock.Instant, refundIfBusy: Bool = false) -> Bool {
        guard !Task.isCancelled, boundsStartedAt == start else { return false }
        guard windowIsOpen else {
            finishReadiness(.sessionWindowElapsed)
            return false
        }
        guard handoff.activeRequestID == nil,
              KeyboardReadinessAudioSession.currentRecorder(for: recordingService()) == .none else {
            if refundIfBusy { bounds.refundUnattemptedResume() }
            return false
        }
        return true
    }

    private func finishReadiness(_ reason: InstantDictationReadinessEndReason) {
        errorMessage = reason.readinessMessage
        SpeakLogger.transcription.info(
            "Instant Dictation readiness ended: \(reason.rawValue, privacy: .public)"
        )
        endSession(disable: true)
        sessionStore.recordEndReason(reason)
    }

    func handleRequestChange() {
        // Setup in the other pane may show the consent sheet, never open the mic.
        if isForeground(), sessionStore.consumeSetupRequest(), session == nil {
            DeepLinkRouter.shared.showsKeyboardConnect = true
        }
        guard sessionStore.activeSession(clearingStaleRecord: true) != nil,
              let record = handoffStore.activeRecord() else { return }
        // Darwin wakes may coalesce. A replacement nonce also retires the old
        // capture, even when the app never saw its intervening Cancel command.
        if let owned = handoff.activeRequestID, owned != record.requestID || record.phase == .cancelled {
            handoff.cancelRecording(for: owned)
        }
        guard requestTask == nil else { return }
        switch record.phase {
        case .requested:
            guard recoveryTask == nil, admitRequest(record.requestID) else { return }
            // Measure startup from the first app-side handling of this request (#972).
            let requestedAt = Date()
            requestTask = Task { [weak self] in
                await self?.handoff.beginRecording(for: record, requestedAt: requestedAt)
                guard !Task.isCancelled else { return }
                self?.requestTask = nil
                self?.handleRequestChange()
            }
        case .finishRequested:
            requestTask = Task { [weak self] in
                await self?.handoff.finishRecording(for: record.requestID)
                guard !Task.isCancelled else { return }
                self?.requestTask = nil
                self?.handleRequestChange()
            }
        case .recording, .transcribing, .completed, .cancelled, .failed:
            break
        }
    }
}

extension KeyboardInstantDictationCoordinator: KeyboardHandoffReadinessHost {
    var isReadinessRunning: Bool { readinessAudio.isRunning }

    func lendReadinessEngine() -> LiveCaptureInput.EngineLease? {
        guard let lease = readinessAudio.lendRunningEngine() else { return nil }
        recordingService().borrowedKeyboardEngine = true
        return lease
    }

    private func admitRequest(_ id: UUID) -> Bool {
        guard windowIsOpen, recoveryTask == nil, session?.isRecovering != true, readinessAudio.hasLiveInput else {
            _ = try? handoffStore.fail(requestID: id, code: .appUnavailable)
            if !windowIsOpen, handoff.activeRequestID == nil { finishReadiness(.sessionWindowElapsed) }
            return false
        }
        return true
    }

    func handoffDidBeginRecording(_ id: UUID) -> Bool {
        guard admitRequest(id) else { return false }
        guard let recording = sessionStore.heartbeat(phase: .recording) else {
            _ = try? handoffStore.fail(requestID: id, code: .appUnavailable)
            finishReadiness(.storeUnavailable)
            return false
        }
        session = recording
        return true
    }

    func resumeReadinessAfterRequest() {
        // A cancelled keyboard startup can still be unwinding before it ever borrowed the engine.
        let retiringStartup = recordingService().state == .starting ? requestTask : nil
        scheduleRecovery(after: 0, retiringStartup: retiringStartup)
    }
}
#endif
