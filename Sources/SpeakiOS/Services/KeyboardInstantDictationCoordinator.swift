#if os(iOS)
import Combine
import Foundation
import SpeakCore
import UIKit

/// Owns the containing app's foreground-started Instant Dictation microphone
/// session: its consent, its liveness heartbeat and bounds, and routing each
/// keyboard request to ``KeyboardHandoffRecording``. A foreground action opens a five-minute
/// window. A recording admitted during that window can finish afterward.
///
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
    private lazy var recordingService = TranscriptionRecordingService.shared
    private let readinessAudio: any KeyboardReadinessAudio
    private let now: () -> ContinuousClock.Instant
    private let isForeground: @MainActor () -> Bool
    private(set) var recoveryTask: Task<Void, Never>?
    /// The keyboard hand-off currently being dictated, if any.
    let handoff: KeyboardHandoffRecording

    private var signalObservation: KeyboardHandoffSignalObservation?
    private var heartbeatTask: Task<Void, Never>?
    private(set) var requestTask: Task<Void, Never>?
    private var startTask: Task<Void, Never>?
    /// The bounds this readiness session runs to (issue #995). Every rule —
    /// the window, the resume back-off and the attempt budget that stops an
    /// auto-resume looping — lives in SpeakCore and is proved on the host.
    private var bounds = InstantDictationReadinessMonitor()
    /// When the readiness session the bounds belong to started. Cleared with
    /// the session, so a retired session's tick can never act.
    private var boundsStartedAt: ContinuousClock.Instant?

    /// Makes the bounded microphone session visible and stoppable in Status.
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
        readinessAudio: (any KeyboardReadinessAudio)? = nil,
        now: @escaping () -> ContinuousClock.Instant = { .now },
        isForeground: @escaping @MainActor () -> Bool = { UIApplication.shared.applicationState == .active }
    ) {
        self.readinessAudio = readinessAudio ?? KeyboardReadinessAudioSession()
        self.now = now
        self.isForeground = isForeground
        self.sessionStore = sessionStore
        self.handoffStore = handoffStore
        handoff = KeyboardHandoffRecording(handoffStore: handoffStore)
        handoff.host = self
    }

    public var isReady: Bool {
        session?.phase == .ready && sessionStore.activeSession(clearingStaleRecord: true) != nil
    }

    public var isEnabled: Bool {
        boundsStartedAt != nil
    }

    public var isRecording: Bool {
        session?.phase == .recording
    }

    public func activate() {
        ensureSignalObservation()
        // Keep the keyboard's quick-switch chips in sync with the app's spoken
        // language and post-processing preferences on every foreground
        // activation.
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
        guard !recordingService.isRunning else {
            errorMessage = "Finish the current recording before enabling Instant Dictation."
            return
        }

        let audioSessionManager = AudioSessionManager()
        var hasMicrophonePermission = audioSessionManager.hasMicrophonePermission()
        if !hasMicrophonePermission {
            hasMicrophonePermission = await audioSessionManager.requestMicrophonePermission()
        }
        guard hasMicrophonePermission else {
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

    /// Finishes the keyboard's in-flight dictation on behalf of a hardware
    /// trigger (issue #1002), so a physical press lands the transcript in the
    /// field the keyboard opened it for instead of colliding with it.
    ///
    /// Nothing about the destination changes: the result travels the existing
    /// nonce-scoped hand-off, which refuses to insert unless the keyboard is
    /// still in the same document.
    @discardableResult
    public func finishKeyboardSession(requestID: UUID) -> Bool {
        guard handoff.activeRequestID == requestID || handoffStore.activeRecord()?.requestID == requestID else {
            return false
        }
        // `requestFinish` is idempotent, so a second press while the app is
        // already finalising is a safe no-op rather than a second stop.
        guard (try? handoffStore.requestFinish(requestID: requestID)) != nil else { return false }
        KeyboardHandoffSignal.postRequestChanged()
        handleRequestChange()
        return true
    }

    public func endSession(disable: Bool = true) {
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
        bounds = InstantDictationReadinessMonitor()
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
        if updated.phase != .recording, !windowIsOpen {
            finishReadiness(.sessionWindowElapsed)
            return false
        }
        if recoveryTask == nil {
            let health: InstantDictationReadinessHealth = updated.phase == .recording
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
        handleRequestChange()
        return true
    }

    /// Keep the App Group heartbeat alive through the backoff and first-buffer wait.
    /// Recheck ownership after each suspension before touching the microphone or phase.
    private func scheduleRecovery(after delay: TimeInterval) {
        guard let start = boundsStartedAt, recoveryTask == nil,
              handoff.activeRequestID == nil else { return }
        guard windowIsOpen else {
            finishReadiness(.sessionWindowElapsed)
            return
        }
        session = sessionStore.heartbeat(phase: .recovering)
        recoveryTask = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard let self, !Task.isCancelled, self.boundsStartedAt == start else { return }
            defer { if !Task.isCancelled, self.boundsStartedAt == start { self.recoveryTask = nil } }
            guard self.ownsRecovery(start) else { return }
            guard self.readinessAudio.isRunning || self.isForeground() else {
                self.finishReadiness(.audioUnavailable)
                return
            }
            do {
                try await self.readinessAudio.startAndVerify()
                guard self.ownsRecovery(start) else { return }
                self.session = self.sessionStore.heartbeat(phase: .ready)
                self.bounds.noteResume(succeeded: true, atSeconds: self.elapsedSeconds)
            } catch {
                guard self.ownsRecovery(start) else { return }
                self.bounds.noteResume(succeeded: false, atSeconds: self.elapsedSeconds)
            }
        }
    }

    private func ownsRecovery(_ start: ContinuousClock.Instant) -> Bool {
        guard !Task.isCancelled, boundsStartedAt == start else { return false }
        guard windowIsOpen else {
            finishReadiness(.sessionWindowElapsed)
            return false
        }
        return handoff.activeRequestID == nil && !recordingService.isRunning
    }

    /// Ends the bounded session and records the recovery reason.
    ///
    /// The reason goes into the App Group as well as the app's own error
    /// message: the keyboard is a separate process and never sees the latter,
    /// so without the record it can only offer a generic reconnect prompt.
    private func finishReadiness(_ reason: InstantDictationReadinessEndReason) {
        errorMessage = reason.readinessMessage
        SpeakLogger.transcription.info(
            "Instant Dictation readiness ended: \(reason.rawValue, privacy: .public)"
        )
        endSession(disable: true)
        sessionStore.recordEndReason(reason)
    }

    func handleRequestChange() {
        guard requestTask == nil else { return }
        guard sessionStore.activeSession(clearingStaleRecord: true) != nil,
              let record = handoffStore.activeRecord() else { return }

        switch record.phase {
        case .requested:
            guard admitRequest(record.requestID) else { return }
            // The containing app begins handling the request here — before
            // credential loading and before readiness teardown — so this is
            // the earliest app-code entry the keyboard path can observe
            // (issue #972).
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
        case .cancelled:
            handoff.cancelRecording(for: record.requestID)
        case .recording, .transcribing, .completed, .failed:
            break
        }
    }
}

extension KeyboardInstantDictationCoordinator: KeyboardHandoffReadinessHost {
    var isReadinessRunning: Bool { readinessAudio.isRunning }

    func lendReadinessEngine() -> LiveCaptureInput.EngineLease? {
        readinessAudio.lendRunningEngine()
    }

    private func admitRequest(_ id: UUID) -> Bool {
        guard windowIsOpen, recoveryTask == nil, readinessAudio.hasLiveInput else {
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
        scheduleRecovery(after: 0)
    }

}

#endif
