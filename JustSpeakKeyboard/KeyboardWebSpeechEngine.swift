#if IOS_KEYBOARD_WEB_CAPTURE
import AVFoundation
import Foundation
import SpeakCore

/// In-keyboard dictation engine for iOS 26+ that pairs hidden `WKWebView`
/// `getUserMedia` capture (`KeyboardWebAudioCapture`) with out-of-process
/// Apple `SpeechAnalyzer` (`AppleSpeechAnalyzerLiveSession`).
///
/// Works cold without opening the containing app and without requiring a warm
/// Instant Dictation session. If WebKit cannot open the microphone or the
/// SpeechAnalyzer asset is not ready, it reports `.microphoneUnavailable` or
/// `.speechRecognitionUnavailable` so `KeyboardViewModel` falls back to
/// app-owned handoff seamlessly.
@available(macOS 26.0, iOS 26.0, *)
@MainActor
final class KeyboardWebSpeechEngine: KeyboardDictationEngineProtocol {
    var onEvent: ((UUID, KeyboardDictationMachine.Event) -> Void)?

    /// Optional hook receiving every captured PCM16 chunk so interrupted
    /// recordings can be persisted to the App Group WAV and/or transcribed by
    /// a second-pass local model (e.g. Parakeet / Cohere).
    var onPCMChunk: (([Int16], Double) -> Void)?

    /// Optional hook invoked right before `cancel`/`dismiss` tears down the
    /// capture when audio was already recorded.
    var onInterruptedCapture: ((UUID) -> Void)?

    /// Optional final-pass transcriber override (used by Parakeet/Cohere when
    /// installed and memory headroom permits).
    var finalPassTranscriber: (@Sendable (URL, String) async -> String?)?

    var voiceIsolationEnabled: Bool = false

    #if canImport(UIKit) && canImport(WebKit)
    private let capture: KeyboardWebAudioCapture
    #endif
    private var liveSession: AppleSpeechAnalyzerLiveSession?
    private var converter: AVAudioConverter?
    private var converterInputRate: Double = 0
    private var activeRunID: UUID?
    private var activeLocaleIdentifier = ""
    private var lastHypothesis = ""
    private var isStopping = false
    private var receivedAudio = false
    private var pendingChunks: [([Int16], Double)] = []
    private var startupTask: Task<Void, Never>?
    private var finalizationTask: Task<Void, Never>?

    #if canImport(UIKit) && canImport(WebKit)
    init(capture: KeyboardWebAudioCapture = .shared) {
        self.capture = capture
    }
    #else
    init() {}
    #endif

    func start(runID: UUID, localeIdentifier: String) {
        guard activeRunID == nil else { return }
        guard KeyboardMemoryBudget.hasDirectCaptureHeadroom else {
            onEvent?(runID, .captureFailed(.microphoneUnavailable))
            return
        }

        activeRunID = runID
        activeLocaleIdentifier = localeIdentifier
        lastHypothesis = ""
        isStopping = false
        receivedAudio = false
        pendingChunks.removeAll()
        converter = nil
        converterInputRate = 0

        #if canImport(UIKit) && canImport(WebKit)
        capture.onStarted = { [weak self, runID] _ in
            guard let self, self.activeRunID == runID else { return }
            self.onEvent?(runID, .captureStarted)
        }
        capture.onPCM = { [weak self, runID] samples, rate, _ in
            guard let self, self.activeRunID == runID else { return }
            self.receivedAudio = true
            self.onPCMChunk?(samples, rate)
            self.feedToAnalyzer(samples: samples, sampleRate: rate)
        }
        capture.onError = { [weak self, runID] _ in
            guard let self, self.activeRunID == runID else { return }
            self.fail(.microphoneUnavailable, runID: runID)
        }
        capture.onStopped = { [weak self, runID] in
            guard let self, self.activeRunID == runID, self.isStopping else { return }
            self.finishAnalyzer(runID: runID)
        }

        // Start WebKit capture immediately (touch-down pre-roll) while
        // SpeechAnalyzer warms up in parallel; early chunks buffer in memory
        // until the live session is ready.
        capture.start(voiceIsolation: voiceIsolationEnabled)
        startupTask = Task { [weak self, runID] in
            await self?.prepareAnalyzer(runID: runID, localeIdentifier: localeIdentifier)
        }
        #else
        onEvent?(runID, .captureFailed(.microphoneUnavailable))
        #endif
    }

    func stop(runID: UUID) {
        guard activeRunID == runID, !isStopping else { return }
        isStopping = true
        #if canImport(UIKit) && canImport(WebKit)
        capture.stop(discardBuffer: false)
        #else
        finishAnalyzer(runID: runID)
        #endif
    }

    func cancel(runID: UUID) {
        guard activeRunID == runID else { return }
        if receivedAudio && !isStopping {
            onInterruptedCapture?(runID)
        }
        teardown(discardBuffer: true)
    }

    // MARK: - SpeechAnalyzer bridge

    private func prepareAnalyzer(runID: UUID, localeIdentifier: String) async {
        do {
            let locale = localeIdentifier.isEmpty ? nil : localeIdentifier
            let session = try await AppleSpeechAnalyzerLiveSession(
                localeIdentifier: locale,
                engine: .speechTranscriber,
                assetPolicy: .useInstalledOnly
            ) { [weak self, runID] update in
                Task { @MainActor in
                    guard let self, self.activeRunID == runID else { return }
                    let trimmed = update.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    self.lastHypothesis = trimmed
                    self.onEvent?(runID, .hypothesis(trimmed))
                }
            }
            guard activeRunID == runID else {
                await session.cancel()
                return
            }
            liveSession = session
            let buffered = pendingChunks
            pendingChunks.removeAll()
            for (samples, rate) in buffered {
                feedToAnalyzer(samples: samples, sampleRate: rate)
            }
        } catch {
            guard activeRunID == runID else { return }
            fail(.speechRecognitionUnavailable, runID: runID)
        }
    }

    private func feedToAnalyzer(samples: [Int16], sampleRate: Double) {
        guard let liveSession else {
            if pendingChunks.count < 60 {
                pendingChunks.append((samples, sampleRate))
            }
            return
        }
        guard let buffer = makeAnalyzerBuffer(
            samples: samples,
            sampleRate: sampleRate,
            targetFormat: liveSession.audioFormat
        ) else {
            return
        }
        liveSession.send(buffer)
    }

    private func finishAnalyzer(runID: UUID) {
        finalizationTask?.cancel()
        finalizationTask = Task { [weak self, runID] in
            guard let self else { return }
            await self.startupTask?.value
            guard self.activeRunID == runID else { return }
            var finalText = self.lastHypothesis
            if let session = self.liveSession {
                do {
                    let result = try await session.finish()
                    let trimmed = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        finalText = trimmed
                    }
                } catch {
                    // Keep best live hypothesis if SpeechAnalyzer fails on tail.
                }
            }
            guard self.activeRunID == runID else { return }
            self.teardown(discardBuffer: false)
            self.onEvent?(runID, .finalized(finalText))
        }
    }

    private func fail(_ failure: KeyboardDictationMachine.Failure, runID: UUID) {
        guard activeRunID == runID else { return }
        teardown(discardBuffer: true)
        onEvent?(runID, .captureFailed(failure))
    }

    private func teardown(discardBuffer: Bool) {
        startupTask?.cancel()
        startupTask = nil
        finalizationTask?.cancel()
        finalizationTask = nil
        let session = liveSession
        liveSession = nil
        if let session {
            Task { await session.cancel() }
        }
        #if canImport(UIKit) && canImport(WebKit)
        capture.onStarted = nil
        capture.onPCM = nil
        capture.onStopped = nil
        capture.onError = nil
        if discardBuffer {
            capture.stop(discardBuffer: true)
        }
        #endif
        converter = nil
        converterInputRate = 0
        pendingChunks.removeAll()
        activeRunID = nil
        isStopping = false
        receivedAudio = false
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
