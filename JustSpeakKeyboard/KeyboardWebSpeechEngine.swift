#if IOS_KEYBOARD_WEB_CAPTURE
@preconcurrency import AVFoundation
import Foundation
import SpeakCore
import UIKit

/// One WebKit microphone feeds the on-device Apple preview and the local
/// Parakeet recording. Only a confirmed final can reach the document.
@available(iOS 26, *)
@MainActor
final class KeyboardWebSpeechEngine: KeyboardLocalRoute {
    typealias Model = KeyboardLocalDictation.Model
    var onEvent: ((UUID, KeyboardDictationMachine.Event) -> Void)?
    var onPreview: ((String) -> Void)?
    var skipPolishHere = false
    var onRecognitionChange: ((KeyboardRecognition?) -> Void)?
    private(set) var failureNotice: String?
    private(set) var canRetryInKeyboard = false

    private static weak var owner: KeyboardWebSpeechEngine?
    private let capture = KeyboardWebAudioCapture()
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
    private var warming: Task<Void, Never>?
    private var warmingModel: Model?
    private var warmingID: UUID?

    func attach(to host: UIView, allowed: @escaping () -> Bool) {
        permitted = allowed
        capture.attach(to: host) {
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

    /// Preparing weights is independent of the microphone and of any single
    /// recording. A short Apple-only first take can leave the next one warm.
    private func warm(_ model: Model) {
        guard warmingModel != model, !parakeet.isReady(modelID: model.identifier) else { return }
        let joining = parakeet.isPreparing(modelID: model.identifier)
        let replacing = Model.allCases.contains { $0 != .apple && $0 != model && parakeet.isReady(modelID: $0.identifier) }
        if warmingModel != nil || replacing { releaseModel() }
        guard joining || replacing || KeyboardParakeet.hasLoadHeadroom, KeyboardLocalDictation.isPublished(model),
              let directory = KeyboardLocalDictation.directory(for: model) else { return }
        let token = UUID()
        warmingModel = model
        warmingID = token
        warming = Task { [weak self, parakeet] in
            await Task.yield()
            guard !Task.isCancelled else { return }
            do {
                if parakeet.isPreparing(modelID: model.identifier) {
                    await parakeet.waitUntilPrepared(modelID: model.identifier)
                    guard parakeet.isReady(modelID: model.identifier) else { throw KeyboardParakeetError.unavailable }
                } else {
                    try await parakeet.prepare(modelID: model.identifier, directory: directory)
                }
            } catch {
                guard self?.warmingID == token else { return }
                if let take = self?.take, take.preferred == model {
                    switch error as? KeyboardParakeetError {
                    case .memory: take.dropParakeet(.memory)
                    case .busy: take.dropParakeet(.busy)
                    default: take.dropParakeet(.unavailable)
                    }
                }
            }
            guard let self, self.warmingID == token else { return }
            self.warmingModel = nil
            self.warmingID = nil
            self.warming = nil
            self.publishRecognition()
        }
    }

    private func releaseModel() {
        warmingID = nil
        if Self.owner == nil || Self.owner === self {
            warming?.cancel()
            parakeet.release()
        }
        warming = nil
        warmingModel = nil
    }

    func start(runID: UUID, localeIdentifier: String) {
        canRetryInKeyboard = false
        failureNotice = nil
        guard activeRunID == nil, permitted(), let chosen, let model = Model(profile: chosen) else {
            onEvent?(runID, .captureFailed(.microphoneUnavailable))
            return
        }
        guard Self.owner == nil else {
            canRetryInKeyboard = true
            failureNotice = "Finish dictating in the other keyboard, then tap Speak."
            onEvent?(runID, .captureFailed(.microphoneUnavailable))
            return
        }
        Self.owner = self
        activeRunID = runID
        isStopping = false
        let take = KeyboardLocalTake(preferred: model)
        self.take = take
        if model != .apple {
            if KeyboardLocalDictation.isPublished(model) {
                warm(model)
                if !canUseOrWarm(model) { take.dropParakeet(.memory) }
            } else {
                take.dropParakeet(.missing)
            }
        }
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
                await self.warming?.value
            }
            guard self.activeRunID == runID, !Task.isCancelled else { return }
            self.openMic(id: runID, take: take)
        }
    }

    private func canUseOrWarm(_ model: Model) -> Bool {
        warmingModel == model || parakeet.isPreparing(modelID: model.identifier)
            || parakeet.isReady(modelID: model.identifier)
    }

    private func openMic(id: UUID, take: KeyboardLocalTake) {
        deadline?.cancel()
        if !KeyboardMemoryBudget.hasDirectCaptureHeadroom, liveSession != nil {
            take.dropParakeet(.memory)
            releaseModel()
        }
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

    private func bindCapture(id: UUID) {
        capture.onStarted = { [weak self] rate in
            guard let self, self.activeRunID == id, let take = self.take else { return }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("take-\(id.uuidString).wav")
            take.begin(rate: rate, file: url, apple: self.liveSession != nil)
            guard take.canRecord else { self.fail(.speechRecognitionUnavailable, id: id); return }
            self.boundDuration(id: id, seconds: take.appleLive ? 120 : 60)
            self.onEvent?(id, .captureStarted)
            self.publishRecognition()
        }
        capture.onPCM = { [weak self] samples, rate in
            guard let self, self.activeRunID == id, let take = self.take else { return }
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
            if take.shouldStop && !self.isStopping { self.onEvent?(id, .stopTapped) }
        }
        capture.onError = { [weak self] in self?.fail(.microphoneUnavailable, id: id) }
        capture.onStopped = { [weak self] in
            guard let self, self.activeRunID == id, self.isStopping else { return }
            self.finish(id)
        }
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

    func stop(runID: UUID) {
        guard activeRunID == runID, !isStopping else { return }
        isStopping = true
        publishRecognition()
        expire(runID, after: 28)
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
                self.teardown()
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
        if !parakeet.isReady(modelID: model.identifier), let warming {
            _ = try await CaptureDeadline.result(of: { await warming.value }, orNilAfter: hasApple ? 0.6 : 6)
        }
        guard activeRunID == id, !Task.isCancelled, take.usesParakeet else { throw CancellationError() }
        guard parakeet.isReady(modelID: model.identifier) else {
            take.dropParakeet(canUseOrWarm(model) ? .loading : .unavailable)
            return nil
        }
        publishRecognition()
        do {
            return try await CaptureDeadline.result(of: { [weak self] in
                guard let self, self.activeRunID == id else { throw CancellationError() }
                return try await self.parakeet.transcribe(fileURL: file, modelID: model.identifier)
            }, orNilAfter: hasApple ? 5 : 15)
        } catch KeyboardParakeetError.memory {
            take.dropParakeet(.memory)
            return nil
        }
    }

    private func boundDuration(id: UUID, seconds: Int) {
        deadline?.cancel()
        deadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.activeRunID == id, !self.isStopping else { return }
            self.onEvent?(id, .stopTapped)
        }
    }

    private func expire(_ id: UUID, after seconds: Int) {
        deadline?.cancel()
        deadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.fail(.speechRecognitionUnavailable, id: id)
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

    private func teardown() {
        if Self.owner === self { Self.owner = nil }
        activeRunID = nil
        isStopping = false
        deadline?.cancel()
        deadline = nil
        task?.cancel()
        task = nil
        capture.cancel()
        take?.discard()
        take = nil
        closeApple()
    }
}
#endif
