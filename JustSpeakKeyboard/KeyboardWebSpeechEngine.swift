#if IOS_KEYBOARD_WEB_CAPTURE
@preconcurrency import AVFoundation
import Foundation
import SpeakCore
import UIKit

extension KeyboardWebAudioCapture: KeyboardPCMSource {}

/// One WebKit microphone feeds the on-device Apple preview and the local
/// Parakeet recording. Only a confirmed final can reach the document.
@available(iOS 26, *)
@MainActor
final class KeyboardWebSpeechEngine: KeyboardSegmenting {
    typealias Model = KeyboardLocalDictation.Model
    var onEvent: ((UUID, KeyboardDictationMachine.Event) -> Void)?
    var onPreview: ((String) -> Void)?
    var skipPolishHere = false
    var onRecognitionChange: ((KeyboardRecognition?) -> Void)?
    private(set) var failureNotice: String?
    private(set) var canRetryInKeyboard = false

    private static weak var owner: KeyboardWebSpeechEngine?
    private let microphone = KeyboardWebAudioCapture()
    private lazy var capture = KeyboardContinuationAudio(source: microphone)
    private let parakeet = KeyboardParakeet.shared
    private var chosen: KeyboardDictationProfileOption?
    private var activeRunID: UUID?
    private var take: KeyboardLocalTake?
    private var liveSession: KeyboardApplePass?
    private var converter = KeyboardSpeechConverter()
    private var isStopping = false
    private var task: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var permitted: () -> Bool = { false }
    private let warmup = KeyboardParakeetWarmup()

    func attach(to host: UIView, allowed: @escaping () -> Bool) {
        permitted = allowed
        microphone.attach(to: host) {
            allowed() && !KeyboardLocalDictation.sessionsOnly && KeyboardLocalDictation.microphoneGranted
                && KeyboardInstantDictationStore.shared.activeSession() == nil
        }
    }

    func choose(
        _ profile: KeyboardDictationProfileOption, hasSession: Bool
    ) -> KeyboardLocalDictation.Decision {
        let model = Model(profile: profile)
        let decision = KeyboardLocalDictation.decide(
            profile: profile, preferences: KeyboardLocalDictation.currentPreferences.allowingSkip(skipPolishHere),
            hasSession: hasSession, hasMemory: KeyboardMemoryBudget.hasDirectCaptureHeadroom,
            modelInstalled: model.map(KeyboardLocalDictation.isPublished) ?? false
        )
        chosen = decision.recordsHere ? profile : nil
        guard Self.owner == nil else { return decision }
        if case let .keyboard(target) = decision, target != .apple {
            warm(target)
        } else {
            releaseModel()
        }
        return decision
    }

    private func warm(_ model: Model) {
        warmup.start(model) { [weak self] reason in
            guard let self, let take = self.take, take.preferred == model else { return }
            if let reason { take.dropParakeet(reason) }
            self.publishRecognition()
        }
    }

    private func releaseModel() {
        warmup.release(retireRuntime: Self.owner == nil || Self.owner === self)
    }

    func start(runID: UUID, localeIdentifier: String) {
        canRetryInKeyboard = false
        failureNotice = nil
        guard activeRunID == nil, permitted(), let chosen, let model = Model(profile: chosen) else {
            if activeRunID == nil { discardContinuation() }
            onEvent?(runID, .captureFailed(.microphoneUnavailable))
            return
        }
        guard Self.owner == nil || (Self.owner === self && capture.waitingForNextRun) else {
            discardContinuation()
            canRetryInKeyboard = true
            failureNotice = "Finish dictating in the other keyboard, then tap Speak."
            onEvent?(runID, .captureFailed(.microphoneUnavailable))
            return
        }
        Self.owner = self
        activeRunID = runID
        guard capture.prepare() else { continuationFailed(id: runID); return }
        isStopping = false
        let take = KeyboardLocalTake(preferred: model)
        self.take = take
        prepareParakeet(take)
        bindCapture(id: runID)
        expire(runID, after: 40)
        task = Task { [weak self] in
            guard let self else { return }
            await self.prepareApple(id: runID, locale: localeIdentifier, profile: chosen)
            guard self.activeRunID == runID, !Task.isCancelled else { return }
            // With missing Apple assets, keep the selected local final if
            // available. Never wait for a cold load when Apple is ready.
            if self.liveSession == nil, take.usesParakeet {
                self.onRecognitionChange?(.init(model: model, appleLive: false, stage: .listening, fallback: nil))
                await self.warmup.task?.value
            }
            guard self.activeRunID == runID, !Task.isCancelled else { return }
            await self.openMic(id: runID, take: take)
        }
    }

    private func prepareParakeet(_ take: KeyboardLocalTake) {
        let model = take.preferred
        guard model != .apple else { return }
        guard KeyboardLocalDictation.isPublished(model) else { take.dropParakeet(.missing); return }
        warm(model)
        if !warmup.isPendingOrReady(model) { take.dropParakeet(.memory) }
    }

    private func openMic(id: UUID, take: KeyboardLocalTake) async {
        deadline?.cancel()
        if !KeyboardMemoryBudget.hasDirectCaptureHeadroom, liveSession != nil {
            take.dropParakeet(.memory)
            releaseModel()
            // Core ML releases its buffers off the main actor. Give the
            // Apple path a bounded chance to recover the required headroom.
            await KeyboardMemoryBudget.waitForRecovery()
        }
        guard activeRunID == id, !Task.isCancelled else { return }
        guard KeyboardMemoryBudget.hasDirectCaptureHeadroom else {
            failureNotice = KeyboardLocalDictation.Decision.memory.instruction
            fail(.speechRecognitionUnavailable, id: id)
            return
        }
        guard liveSession != nil || (take.usesParakeet && parakeet.isReady(modelID: take.preferred.identifier)) else {
            canRetryInKeyboard = take.fallback == .busy
            failureNotice = canRetryInKeyboard ? "Parakeet is busy. Tap Speak again shortly."
                : "Prepare Apple Speech in Just Speak or start a session."
            fail(.speechRecognitionUnavailable, id: id)
            return
        }
        guard permitted(), KeyboardInstantDictationStore.shared.activeSession() == nil else {
            fail(.microphoneUnavailable, id: id)
            return
        }
        let preferences = KeyboardDictationPreferencesStore.shared.audioPreferences()
        capture.start(id: id, voiceIsolation: preferences.voiceIsolationEnabled)
    }

    private func prepareApple(id: UUID, locale: String, profile: KeyboardDictationProfileOption) async {
        let exactApple = profile.route == .appHandoff && Model(profile: profile) == .apple
        let engines: [AppleSpeechAnalyzerEngine] = exactApple
            ? [AppleSpeechAnalyzerEngine(modelID: profile.transcriptionModelIdentifier)]
            : [.dictationTranscriber, .speechTranscriber]
        for engine in engines {
            guard activeRunID == id, !Task.isCancelled else { return }
            let session = try? await CaptureDeadline.result(of: { [weak self] in
                let session = try await AppleSpeechAnalyzerLiveSession(
                    localeIdentifier: locale.isEmpty ? nil : locale, engine: engine, assetPolicy: .installedOnly
                ) { [weak self] update in
                    Task { @MainActor in
                        guard let self, self.activeRunID == id, !self.isStopping,
                              self.take?.appleLive == true else { return }
                        self.onPreview?(update.text)
                    }
                }
                guard !Task.isCancelled, self?.activeRunID == id,
                      !exactApple || session.modelIdentifier == engine.modelID else {
                    await session.cancel()
                    throw CancellationError()
                }
                return session
            }, orNilAfter: 4)
            if let session {
                guard activeRunID == id, !Task.isCancelled else { await session.cancel(); return }
                liveSession = KeyboardApplePass(analyzer: session)
                return
            }
        }
        guard !exactApple, activeRunID == id, !Task.isCancelled else { return }
        liveSession = KeyboardApplePass(offlineLocale: locale) { [weak self] text in
            guard let self, self.activeRunID == id, self.take?.appleLive == true, !self.isStopping else { return }
            self.onPreview?(text)
        }
    }

}

// MARK: - Capture, finalization and cancellation

@available(iOS 26, *)
extension KeyboardWebSpeechEngine {
    private func bindCapture(id: UUID) {
        capture.onStarted = { [weak self] rate, bufferedSeconds in
            guard let self, self.activeRunID == id, let take = self.take else { return }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("take-\(id.uuidString).wav")
            take.begin(rate: rate, file: url, apple: self.liveSession != nil)
            guard take.canRecord else { self.fail(.speechRecognitionUnavailable, id: id); return }
            if let limit = take.appleOnlyLimit {
                self.expire(id, after: limit - bufferedSeconds, stop: true)
            }
        }
        capture.onReady = { [weak self] in
            guard let self, self.activeRunID == id else { return }
            self.onEvent?(id, .captureStarted)
            self.publishRecognition()
        }
        capture.onPCM = { [weak self] samples, rate in
            guard let self, self.activeRunID == id, let take = self.take else { return }
            self.feed(samples, rate: rate, into: take, id: id)
        }
        capture.onError = { [weak self] in self?.fail(.microphoneUnavailable, id: id) }
        capture.onInterruption = { [weak self] in self?.continuationFailed(id: id) }
        capture.onStopped = { [weak self] in
            guard let self, self.activeRunID == id, self.isStopping else { return }
            self.finish(id)
        }
    }

    private func feed(_ samples: [Int16], rate: Double, into take: KeyboardLocalTake, id: UUID) {
        let wasWriting = take.usesParakeet
        let wasLive = take.appleLive
        take.accept(samples) {
            guard let session = self.liveSession, let buffer = self.converter.makeAnalyzerBuffer(
                samples: samples, sampleRate: rate, targetFormat: session.audioFormat
            ) else { return false }
            return session.send(buffer)
        }
        if wasLive && !take.appleLive { self.closeApple() }
        if wasWriting != take.usesParakeet || wasLive != take.appleLive { self.publishRecognition() }
        guard take.canRecord else { self.fail(.speechRecognitionUnavailable, id: id); return }
        if take.appleLimitReached, !self.isStopping { self.onEvent?(id, .stopTapped) }
    }

    private func publishRecognition() {
        guard let take, take.started else { return }
        let loading = take.usesParakeet && !parakeet.isReady(modelID: take.preferred.identifier)
        let fallback = take.fallback ?? (loading && take.appleLive ? .loading : nil)
        onRecognitionChange?(.init(
            model: fallback == nil ? take.preferred : .apple, appleLive: take.appleLive,
            stage: isStopping ? .finishing : .listening, fallback: fallback
        ))
    }

    func continueAfterStop() { capture.continueAfterStop() }

    func discardContinuation() {
        capture.discardContinuation()
        if activeRunID == nil, Self.owner === self { Self.owner = nil }
    }

    private func continuationFailed(id: UUID) {
        canRetryInKeyboard = true
        failureNotice = "Listening was interrupted. Tap Speak and repeat the next message."
        fail(.audioInterrupted, id: id)
    }

    func stop(runID: UUID) {
        guard activeRunID == runID, !isStopping else { return }
        isStopping = true
        publishRecognition()
        expire(runID, after: 28 + (take?.extraDecodeSeconds ?? 0))
        capture.stop()
    }

    func cancel(runID: UUID) {
        guard activeRunID == runID else { return }
        if isStopping { releaseModel() }
        teardown()
    }

    private func finish(_ id: UUID) {
        guard let take else { return }
        task = Task { [weak self] in
            guard let self, self.activeRunID == id else { return }
            let apple = await self.confirmApple(take: take)
            guard self.activeRunID == id, !Task.isCancelled else { return }
            do {
                let result = try await take.finish(confirmedApple: apple) { file in
                    try await self.readParakeet(id: id, take: take, file: file, hasApple: apple?.isEmpty == false)
                }
                guard self.activeRunID == id, self.permitted() else {
                    self.fail(.targetChanged, id: id)
                    return
                }
                let status = KeyboardRecognition(
                    model: result.model, appleLive: take.appleLive, stage: .inserted, fallback: result.fallback
                )
                self.teardown(allowContinuation: !result.text.isEmpty)
                self.onRecognitionChange?(status)
                self.onEvent?(id, .finalized(result.text))
            } catch {
                self.fail(.speechRecognitionUnavailable, id: id)
            }
        }
    }

    private func confirmApple(take: KeyboardLocalTake) async -> String? {
        guard let session = liveSession, take.appleLive else { return nil }
        let result = try? await CaptureDeadline.result(of: { try await session.finish() }, orNilAfter: 5)
        if liveSession === session { closeApple() }
        return result
    }

    private func readParakeet(id: UUID, take: KeyboardLocalTake, file: URL, hasApple: Bool) async throws -> String? {
        let model = take.preferred
        if !parakeet.isReady(modelID: model.identifier), let warming = warmup.task {
            _ = try await CaptureDeadline.result(of: { await warming.value }, orNilAfter: hasApple ? 0.6 : 6)
        }
        guard activeRunID == id, !Task.isCancelled, take.usesParakeet else { throw CancellationError() }
        guard parakeet.isReady(modelID: model.identifier) else {
            take.dropParakeet(warmup.isPendingOrReady(model) ? .loading : .unavailable)
            return nil
        }
        publishRecognition()
        do {
            return try await CaptureDeadline.result(of: { [weak self] in
                guard let self, self.activeRunID == id else { throw CancellationError() }
                return try await self.parakeet.transcribe(fileURL: file, modelID: model.identifier)
            }, orNilAfter: Double(take.extraDecodeSeconds + (hasApple ? 5 : 15)))
        } catch KeyboardParakeetError.memory {
            take.dropParakeet(.memory)
            return nil
        }
    }

    private func expire(_ id: UUID, after seconds: Int, stop: Bool = false) {
        deadline?.cancel()
        deadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.activeRunID == id else { return }
            if stop { self.onEvent?(id, .stopTapped) } else { self.fail(.speechRecognitionUnavailable, id: id) }
        }
    }

    private func fail(_ failure: KeyboardDictationMachine.Failure, id: UUID) {
        guard activeRunID == id else { return }
        teardown()
        releaseModel()
        onEvent?(id, .captureFailed(failure))
    }

    func releaseResources() {
        teardown()
        releaseModel()
    }

    func memoryWarning() {
        capture.interruptIfBuffering()
        if let id = activeRunID, let take {
            guard liveSession != nil || (isStopping && take.appleLive) else {
                failureNotice = "Low keyboard memory. Start a session in Just Speak."
                fail(.speechRecognitionUnavailable, id: id)
                return
            }
            take.dropParakeet(.memory)
            publishRecognition()
        }
        releaseModel()
    }

    private func closeApple() {
        if let session = liveSession {
            liveSession = nil
            session.cancel()
        }
        converter = KeyboardSpeechConverter()
    }

    private func teardown(allowContinuation: Bool = false) {
        let retaining = allowContinuation && capture.holdForRestart { [weak self] in
            if Self.owner === self { Self.owner = nil }
        }
        if !retaining {
            if Self.owner === self { Self.owner = nil }
            capture.cancel()
        }
        activeRunID = nil
        isStopping = false
        deadline?.cancel()
        deadline = nil
        task?.cancel()
        task = nil
        take?.discard()
        take = nil
        closeApple()
    }
}
#endif
