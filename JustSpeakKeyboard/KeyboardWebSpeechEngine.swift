#if IOS_KEYBOARD_WEB_CAPTURE
@preconcurrency import AVFoundation
import Foundation
import SpeakCore
import UIKit

/// The model is pinned before opening the mic. A failed load returns the
/// keyboard to the session route without acquiring or uploading any audio.
@available(iOS 26, *)
@MainActor
final class KeyboardWebSpeechEngine: KeyboardLocalRoute {
    typealias Model = KeyboardLocalDictation.Model
    var onEvent: ((UUID, KeyboardDictationMachine.Event) -> Void)?
    var onPreview: ((String) -> Void)?
    private(set) var failureNotice: String?
    private(set) var canRetryInKeyboard = false

    // An idle controller in a second window must not evict a running
    // controller's model or open a second microphone.
    private static weak var owner: KeyboardWebSpeechEngine?
    private let capture = KeyboardWebAudioCapture()
    private let parakeet = KeyboardParakeet.shared
    private var chosen: KeyboardDictationProfileOption?
    private var activeRunID: UUID?
    private var liveSession: AppleSpeechAnalyzerLiveSession?
    private var converter: AVAudioConverter?
    private var converterInputRate: Double = 0
    private var writer: KeyboardPCM16WAVWriter?
    private var isStopping = false
    private var task: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var permitted: () -> Bool = { false }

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
        let ready = parakeet.isReady(modelID: profile.transcriptionModelIdentifier)
        let needsModel = model != nil && model != .apple
        let hasRoom = needsModel && !ready ? KeyboardParakeet.hasLoadHeadroom
            : KeyboardMemoryBudget.hasDirectCaptureHeadroom
        let decision = KeyboardLocalDictation.decide(
            profile: profile, preferences: KeyboardLocalDictation.currentPreferences,
            hasSession: hasSession, hasMemory: hasRoom,
            modelInstalled: model.map(KeyboardLocalDictation.isPublished) ?? false
        )
        if Self.owner == nil, !decision.recordsHere || !needsModel { parakeet.release() }
        chosen = decision.recordsHere ? profile : nil
        return decision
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
        bindCapture(id: runID, model: model)
        expire(runID, after: model == .apple ? 12 : 90)
        task = Task { [weak self] in
            guard let self else { return }
            do {
                if model == .apple {
                    try await self.prepareApple(id: runID, locale: localeIdentifier, profile: chosen)
                } else {
                    guard let folder = KeyboardLocalDictation.directory(for: model) else {
                        throw CocoaError(.fileNoSuchFile)
                    }
                    try await self.parakeet.prepare(modelID: model.identifier, directory: folder)
                }
                try Task.checkCancellation()
                guard self.activeRunID == runID else { return }
                self.deadline?.cancel()
                guard KeyboardMemoryBudget.hasDirectCaptureHeadroom else {
                    self.failureNotice = KeyboardLocalDictation.Decision.memory.instruction
                    self.fail(.speechRecognitionUnavailable, id: runID)
                    return
                }
                guard self.permitted(), KeyboardInstantDictationStore.shared.activeSession() == nil else {
                    self.fail(.microphoneUnavailable, id: runID)
                    return
                }
                let audio = KeyboardDictationPreferencesStore.shared.audioPreferences()
                self.capture.start(id: runID, voiceIsolation: audio.voiceIsolationEnabled)
            } catch {
                self.modelFailed(error, id: runID)
            }
        }
    }

    private func modelFailed(_ error: Error, id: UUID) {
        guard activeRunID == id else { return }
        if let error = error as? KeyboardParakeetError {
            if case .busy = error { canRetryInKeyboard = true }
            failureNotice = error.errorDescription
        } else if let chosen, Model(profile: chosen) == .apple {
            failureNotice = "Prepare Apple Speech in Just Speak or start a session."
        }
        fail(.speechRecognitionUnavailable, id: id)
    }

    private func prepareApple(id: UUID, locale: String, profile: KeyboardDictationProfileOption) async throws {
        let modelID = profile.route == .directAppleSpeech
            ? AppleLocalModels.dictationTranscriberModelID : profile.transcriptionModelIdentifier
        let session = try await AppleSpeechAnalyzerLiveSession(
            localeIdentifier: locale.isEmpty ? nil : locale,
            engine: AppleSpeechAnalyzerEngine(modelID: modelID),
            assetPolicy: .installedOnly
        ) { [weak self] update in
            Task { @MainActor in
                guard let self, self.activeRunID == id, !self.isStopping else { return }
                // Only the final result edits the host, even if the user
                // switches fields or dismisses a keyboard mid-hypothesis.
                self.onPreview?(update.text)
            }
        }
        guard activeRunID == id, !Task.isCancelled else {
            await session.cancel()
            throw CancellationError()
        }
        if profile.route == .appHandoff, session.modelIdentifier != modelID {
            await session.cancel()
            throw AppleLocalModelError.localeUnsupported(locale)
        }
        liveSession = session
    }

    private func bindCapture(id: UUID, model: Model) {
        capture.onStarted = { [weak self] rate in
            guard let self, self.activeRunID == id else { return }
            if model != .apple {
                guard rate <= 48_000 else { self.fail(.microphoneUnavailable, id: id); return }
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("take-\(id.uuidString).wav")
                do {
                    self.writer = try KeyboardPCM16WAVWriter(url: url, sampleRate: Int(rate.rounded()))
                } catch {
                    self.fail(.speechRecognitionUnavailable, id: id)
                    return
                }
            }
            self.boundDuration(id: id, seconds: model == .apple ? 120 : 60)
            self.onEvent?(id, .captureStarted)
        }
        capture.onPCM = { [weak self] samples, rate in
            guard let self, self.activeRunID == id else { return }
            self.accept(samples, rate: rate, id: id)
        }
        capture.onError = { [weak self] in self?.fail(.microphoneUnavailable, id: id) }
        capture.onStopped = { [weak self] in
            guard let self, self.activeRunID == id, self.isStopping else { return }
            self.finish(id, model: model)
        }
    }

    private func accept(_ samples: [Int16], rate: Double, id: UUID) {
        if let writer {
            let expected = writer.sampleCount + samples.count
            writer.append(samples: samples)
            guard writer.sampleCount == expected else { fail(.speechRecognitionUnavailable, id: id); return }
            if !isStopping, writer.sampleCount >= writer.sampleRate * 60 {
                onEvent?(id, .stopTapped)
            }
        } else if let session = liveSession, let buffer = makeAnalyzerBuffer(
            samples: samples, sampleRate: rate, targetFormat: session.audioFormat
        ) {
            session.send(buffer)
        } else {
            fail(.speechRecognitionUnavailable, id: id)
        }
    }

    func stop(runID: UUID) {
        guard activeRunID == runID, !isStopping else { return }
        isStopping = true
        expire(runID, after: 25)
        capture.stop()
    }

    func cancel(runID: UUID) {
        if activeRunID == runID { teardown() }
    }

    private func finish(_ id: UUID, model: Model) {
        task = Task { [weak self] in
            guard let self, self.activeRunID == id else { return }
            do {
                let text: String
                if let writer = self.writer, writer.finalize() > 0 {
                    text = try await self.parakeet.transcribe(fileURL: writer.url, modelID: model.identifier)
                } else if let session = self.liveSession {
                    text = try await session.finish().text
                } else {
                    text = ""
                }
                guard self.activeRunID == id, self.permitted() else {
                    self.fail(.targetChanged, id: id)
                    return
                }
                self.teardown()
                self.onEvent?(id, .finalized(text.trimmingCharacters(in: .whitespacesAndNewlines)))
            } catch {
                self.modelFailed(error, id: id)
            }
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
        parakeet.release()
        onEvent?(id, .captureFailed(failure))
    }

    func releaseResources() {
        teardown()
        if Self.owner == nil { parakeet.release() }
    }

    func memoryWarning() {
        if let id = activeRunID { fail(.speechRecognitionUnavailable, id: id) }
        releaseResources()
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
        writer?.discard()
        writer = nil
        converter = nil
        converterInputRate = 0
        if let session = liveSession {
            liveSession = nil
            Task { await session.cancel() }
        }
    }

    private func makeAnalyzerBuffer(
        samples: [Int16],
        sampleRate: Double,
        targetFormat: AVAudioFormat
    ) -> AVAudioPCMBuffer? {
        guard !samples.isEmpty,
              let inputFormat = AVAudioFormat(
                  commonFormat: .pcmFormatInt16,
                  sampleRate: sampleRate,
                  channels: 1,
                  interleaved: true
              ),
              let inputBuffer = AVAudioPCMBuffer(
                  pcmFormat: inputFormat,
                  frameCapacity: AVAudioFrameCount(samples.count)
              ) else {
            return nil
        }
        inputBuffer.frameLength = AVAudioFrameCount(samples.count)
        if let channelData = inputBuffer.int16ChannelData {
            samples.withUnsafeBufferPointer { source in
                guard let base = source.baseAddress else { return }
                channelData[0].update(from: base, count: samples.count)
            }
        }
        if inputFormat == targetFormat {
            return inputBuffer
        }
        if converter == nil || converterInputRate != sampleRate {
            converter = AVAudioConverter(from: inputFormat, to: targetFormat)
            converterInputRate = sampleRate
        }
        guard let converter else { return nil }
        let ratio = targetFormat.sampleRate / sampleRate
        let outCapacity = AVAudioFrameCount(max(1, Int(ceil(Double(samples.count) * ratio)) + 16))
        guard let outputBuffer = AVAudioPCMBuffer(
            pcmFormat: targetFormat,
            frameCapacity: outCapacity
        ) else {
            return nil
        }
        var consumed = false
        var error: NSError?
        converter.convert(to: outputBuffer, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return inputBuffer
        }
        guard error == nil, outputBuffer.frameLength > 0 else { return nil }
        return outputBuffer
    }
}
#endif
