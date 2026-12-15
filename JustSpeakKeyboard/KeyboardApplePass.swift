#if IOS_KEYBOARD_WEB_CAPTURE
@preconcurrency import AVFoundation
import Foundation
import SpeakCore
@preconcurrency import Speech

/// Both Apple paths consume the keyboard's existing PCM stream. Only use
/// the older recognizer when permission is already granted and the requested
/// language explicitly supports offline recognition.
@available(iOS 26, *)
@MainActor
final class KeyboardApplePass {
    let audioFormat: AVAudioFormat
    private let analyzer: AppleSpeechAnalyzerLiveSession?
    private var recognizer: SFSpeechRecognizer?
    private var preview: (@MainActor (String) -> Void)?
    private var segments = KeyboardAppleSegments()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var observation: Task<Void, Never>?
    private var terminal: Result<String, Error>?
    private var waiting: CheckedContinuation<String, Error>?
    private var finishing = false
    private var cancelled = false

    init(analyzer: AppleSpeechAnalyzerLiveSession) {
        self.analyzer = analyzer
        audioFormat = analyzer.audioFormat
        observation = Task { [weak self] in
            do {
                try await analyzer.waitForRecognitionToEnd()
            } catch {
                guard let self, !self.cancelled, !self.finishing, !Task.isCancelled else { return }
                self.complete(.failure(error))
            }
        }
    }

    init?(offlineLocale: String, preview: @escaping @MainActor (String) -> Void) {
        let locale = offlineLocale.isEmpty ? Locale.current : Locale(identifier: offlineLocale)
        guard SFSpeechRecognizer.authorizationStatus() == .authorized,
              let recognizer = SFSpeechRecognizer(locale: locale),
              recognizer.supportsOnDeviceRecognition, recognizer.isAvailable,
              let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)
        else { return nil }
        self.recognizer = recognizer
        analyzer = nil
        audioFormat = format
        self.preview = preview
    }

    private func beginRequest(_ recognizer: SFSpeechRecognizer) {
        let id = segments.begin()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.taskHint = .dictation
        request.shouldReportPartialResults = true
        self.request = request
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let final = result?.isFinal == true
            let failed = error != nil
            Task { @MainActor in
                guard let self, !self.cancelled, self.terminal == nil, self.segments.active == id else { return }
                if failed && !final {
                    self.complete(.failure(AppleLocalModelError.speechTranscriberUnavailable))
                    return
                }
                guard let text, let words = self.segments.receive(text, final: final, from: id) else { return }
                if final {
                    self.request = nil
                    self.task = nil
                    if self.finishing { self.complete(.success(words)) }
                }
                if !self.finishing { self.preview?(words) }
            }
        }
    }

    func send(_ buffer: AVAudioPCMBuffer) -> Bool {
        guard !cancelled, !finishing, terminal == nil else { return false }
        if let analyzer {
            analyzer.send(buffer)
            return true
        }
        if request == nil {
            guard let recognizer, recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else { return false }
            beginRequest(recognizer)
        }
        guard let request else { return false }
        request.append(buffer)
        return true
    }

    func finish() async throws -> String {
        guard !cancelled, !finishing else { throw CancellationError() }
        finishing = true
        if let analyzer { return try await analyzer.finish().text }
        if let terminal { return try terminal.get() }
        guard let request else { return segments.confirmed }
        request.endAudio()
        task?.finish()
        return try await withCheckedThrowingContinuation { waiting = $0 }
    }

    func cancel() {
        guard !cancelled else { return }
        cancelled = true
        if let analyzer { Task { await analyzer.cancel() } }
        observation?.cancel()
        observation = nil
        task?.cancel()
        request = nil
        task = nil
        recognizer = nil
        preview = nil
        complete(.failure(CancellationError()))
    }

    private func complete(_ result: Result<String, Error>) {
        guard terminal == nil else { return }
        terminal = result
        waiting?.resume(with: result)
        waiting = nil
    }
}
#endif
