#if os(iOS)
import AVFoundation
import Combine
import Foundation
import os
import SpeakCore
import UIKit

@MainActor
protocol KeyboardReadinessAudio: AnyObject {
    var hasLiveInput: Bool { get }
    var isRunning: Bool { get }
    func startAndVerify() async throws
    func lendRunningEngine() -> LiveCaptureInput.EngineLease?
    func stop(deactivateAudioSession: Bool)
}

extension KeyboardReadinessAudio {
    func requireLiveInput() throws {
        guard hasLiveInput else { throw KeyboardReadinessAudioError.noInput }
    }
}

extension TranscriptionRecordingService {
    func waitForReturningKeyboardBorrower(after startup: Task<Void, Never>?) async {
        await startup?.value
        guard !Task.isCancelled, borrowedKeyboardEngine, state != .idle else { return }
        // The engine can return before the provider drains. The caller keeps publishing
        // the recovery heartbeat until the borrower settles or its session expires.
        for await phase in $state.values {
            if phase == .idle || !borrowedKeyboardEngine || Task.isCancelled { return }
        }
    }
}

/// Distinguishes a recorder relinquishing its claim from actually deactivating shared audio.
@MainActor
final class RecordingAudioSessionEvents {
    static let shared = RecordingAudioSessionEvents()
    let changes = PassthroughSubject<Void, Never>()
    private(set) var deactivationCount: UInt64 = 0

    func didDeactivate() {
        deactivationCount &+= 1
        changes.send()
    }
}

/// Holds an explicit foreground-started recording session open while discarding
/// idle buffers. This keeps iOS from suspending the containing app while
/// Instant Dictation is enabled, without sending or saving idle audio.
@MainActor
final class KeyboardReadinessAudioSession: KeyboardReadinessAudio {
    typealias InstallTap = (AVAudioEngine, @escaping @Sendable () -> Void) throws -> Void
    private let makeEngine: () -> AVAudioEngine
    private lazy var engine = makeEngine()
    private let installTap: InstallTap
    private let removeTap: (AVAudioEngine) -> Void
    private let isForeground: @MainActor () -> Bool

    /// Both recorders claim ownership before provider or audio startup can suspend.
    enum Recorder { case none, keyboardBorrower, other }

    static func currentRecorder(for service: TranscriptionRecordingService) -> Recorder {
        if ForegroundRecordingOwnership.shared.isOwned { return .other }
        guard service.state != .idle else { return .none }
        return service.borrowedKeyboardEngine ? .keyboardBorrower : .other
    }

    static func hasMicrophoneAccess() async -> Bool {
        let manager = AudioSessionManager()
        if manager.hasMicrophonePermission() { return true }
        return await manager.requestMicrophonePermission()
    }

    private let audioEvents: RecordingAudioSessionEvents
    private var pendingRelease: AnyCancellable?
    private let verificationNow: () -> ContinuousClock.Instant
    private let recorder: @MainActor () -> Recorder
    private let deactivateSession: @MainActor () -> Void

    init(
        makeEngine: @escaping () -> AVAudioEngine = { AVAudioEngine() },
        installTap: @escaping InstallTap = { engine, received in
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            try input.installTapSafely(onBus: 0, bufferSize: 4_096, format: format) { buffer, _ in
                if buffer.frameLength > 0 { received() }
            }
        },
        removeTap: @escaping (AVAudioEngine) -> Void = { $0.inputNode.removeTap(onBus: 0) },
        isForeground: @escaping @MainActor () -> Bool = { UIApplication.shared.applicationState == .active },
        audioEvents: RecordingAudioSessionEvents = .shared,
        verificationNow: @escaping () -> ContinuousClock.Instant = { .now },
        recorder: @escaping @MainActor () -> Recorder = { KeyboardReadinessAudioSession.currentRecorder(for: .shared) },
        deactivateSession: @escaping @MainActor () -> Void = {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    ) {
        self.makeEngine = makeEngine
        self.installTap = installTap
        self.removeTap = removeTap
        self.isForeground = isForeground
        self.audioEvents = audioEvents
        self.verificationNow = verificationNow
        self.recorder = recorder
        self.deactivateSession = deactivateSession
    }

    private var tapInstalled = false
    private var isLent = false
    private var deactivationsAtAcquisition: UInt64?
    private var deactivateOnReturn = false
    // Each tap owns its clock, so a late callback from an old input route
    // cannot make a replacement route look healthy.
    private var lastBuffer = OSAllocatedUnfairLock<ContinuousClock.Instant?>(initialState: nil)

    var hasLiveInput: Bool {
        engine.isRunning && !isLent && tapInstalled && lastBuffer.withLock {
            guard let last = $0 else { return false }
            return last.duration(to: .now) < .seconds(2)
        }
    }

    func startAndVerify() async throws {
        guard recorder() == .none else { throw KeyboardReadinessAudioError.noInput }
        guard !isLent else { throw KeyboardReadinessAudioError.noInput }
        pendingRelease = nil
        if engine.isRunning, deactivationsAtAcquisition == nil {
            deactivationsAtAcquisition = audioEvents.deactivationCount
        }
        if hasLiveInput { return }
        if engine.isRunning, !tapInstalled {
            // A lease may return on an invalid route. Repair it only after a foreground retry.
            guard isForeground() else { throw KeyboardReadinessAudioError.noInput }
            try installDiscardTap()
        } else {
            if engine.isRunning, lastBuffer.withLock({ $0 != nil }) {
                guard isForeground() else { throw KeyboardReadinessAudioError.noInput }
                stop(deactivateAudioSession: true)
            }
            try start()
        }
        try await verifyFirstBuffer()
    }

    private func verifyFirstBuffer() async throws {
        let deadline = verificationNow() + .seconds(3)
        while true {
            try Task.checkCancellation()
            guard engine.isRunning, verificationNow() < deadline, recorder() == .none else {
                // stop checks the current owner even if the deadline was the first condition to fail.
                if !isLent { stop(deactivateAudioSession: true) }
                throw KeyboardReadinessAudioError.noInput
            }
            if hasLiveInput { return }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    var isRunning: Bool {
        engine.isRunning
    }

    private func start() throws {
        guard !engine.isRunning else { return }
        guard isForeground() else { throw KeyboardReadinessAudioError.noInput }
        let session = AVAudioSession.sharedInstance()
        // Same category, mode and options as a background recording start,
        // so a keyboard hand-off never reconfigures this active session from
        // the background (issue #1469).
        try session.setCategory(
            .playAndRecord,
            mode: .measurement,
            options: AudioSessionManager.mixableRecordingOptions
        )
        try session.setActive(true)
        deactivationsAtAcquisition = audioEvents.deactivationCount

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0 else {
            stop(deactivateAudioSession: true)
            throw KeyboardReadinessAudioError.noInput
        }
        do {
            if !tapInstalled, !isLent {
                try installDiscardTap()
            }
            engine.prepare()
            try engine.start()
        } catch {
            stop(deactivateAudioSession: true)
            throw error
        }
    }

    /// Lends the running engine to one background dictation.
    ///
    /// iOS lets a background app keep a recording going but refuses to start a
    /// new one (`AVAudioSession.ErrorCode.cannotStartRecording`), so a keyboard
    /// hand-off records on this already-running engine instead of starting its
    /// own. The idle discard tap is removed so the dictation can install its
    /// tap on the same input bus; it is put back when the engine is returned.
    func lendRunningEngine() -> LiveCaptureInput.EngineLease? {
        guard hasLiveInput, !isLent else { return nil }
        if tapInstalled {
            removeTap(engine)
            tapInstalled = false
        }
        isLent = true
        return LiveCaptureInput.EngineLease(engine: engine) { [weak self] in
            self?.takeBackEngine()
        }
    }

    private func takeBackEngine() {
        isLent = false
        if deactivateOnReturn {
            deactivateOnReturn = false
            releaseAudioSession()
            return
        }
        guard engine.isRunning, !tapInstalled else { return }
        try? installDiscardTap()
    }

    private func installDiscardTap() throws {
        let clock = OSAllocatedUnfairLock<ContinuousClock.Instant?>(initialState: nil)
        lastBuffer = clock
        try installTap(engine) { clock.withLock { $0 = .now } }
        tapInstalled = true
    }

    func stop(deactivateAudioSession: Bool) {
        engine.stop()
        if tapInstalled {
            removeTap(engine)
            tapInstalled = false
        }
        guard deactivateAudioSession else { return }
        if isLent {
            deactivateOnReturn = true
        } else {
            releaseAudioSession()
        }
    }

    private func releaseAudioSession() {
        guard let count = deactivationsAtAcquisition else { return }
        let stillActive = count == audioEvents.deactivationCount
        if stillActive, recorder() == .other {
            // The competing recorder can fail before it ever touches AVAudioSession.
            // Recheck only when a claim settles or a real deactivation occurs.
            if pendingRelease == nil {
                pendingRelease = audioEvents.changes.sink { [weak self] in self?.releaseAudioSession() }
            }
            return
        }
        pendingRelease = nil
        deactivationsAtAcquisition = nil
        if stillActive { deactivateSession() }
    }
}

enum KeyboardReadinessAudioError: LocalizedError {
    case noInput

    var errorDescription: String? {
        "No microphone input is available."
    }
}
#endif
