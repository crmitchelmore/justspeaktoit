import Foundation
import SpeakCore
import SpeakDesktop
import SpeakWindowsPlatform

// Synthetic effects for the executable's text output self-test only. None of
// them reaches a microphone, credential store, network, clipboard or field.

struct SelfTestOutput: Equatable {
    let clipboard: Bool
    let text: String
    /// Nil while the output is held.
    var delivered: Bool?
}

final class SyntheticEffects: WindowsControllerEffects, @unchecked Sendable {
    static let batchText = "Synthetic batch transcript"
    static let liveText = "Synthetic live transcript"
    static let samples: [Int16] = (0..<1_600).map { Int16(($0 % 32) * 256 - 4_000) }
    let transcription = SelfTestGate(open: true)
    let liveFinish = SelfTestGate(open: true)
    let delivery = SelfTestSwitch()
    private let lock = NSLock()
    private var outputs: [SelfTestOutput] = []
    private var clipboard: WindowsClipboardOutput?
    private var failWrite = false
    private var requests: [WindowsTranscriptionRequest] = []
    private var scripted: [Result<String, WindowsNativeError>] = []
    private var syntheticAPIKey: String? = "synthetic-self-test-credential"
    private var liveClient: SyntheticLiveClient?
    private var nextLiveDraft: String?

    var lastOutput: SelfTestOutput? { lock.withLock { outputs.last } }
    var completedOutputs: Int { lock.withLock { outputs.filter { $0.delivered != nil }.count } }
    var heldOutputs: Int { lock.withLock { outputs.filter { $0.delivered == nil }.count } }
    var lastClipboard: WindowsClipboardOutput? { lock.withLock { clipboard } }
    /// Every batch request that reached transcription, oldest first.
    var transcriptionRequests: [WindowsTranscriptionRequest] { lock.withLock { requests } }

    func failNextSettingsWrite() { lock.withLock { failWrite = true } }
    func setSyntheticAPIKey(_ value: String?) { lock.withLock { syntheticAPIKey = value } }

    func seedNextLiveDraft(_ text: String) { lock.withLock { nextLiveDraft = text } }

    func emitLiveTranscript(_ text: String, displayText: String? = nil) {
        let client = lock.withLock { liveClient }
        client?.emit(text, displayText: displayText)
    }

    /// The next transcription returns `text` instead of `batchText`.
    func scriptNextTranscription(_ text: String) { lock.withLock { scripted.append(.success(text)) } }

    /// The next transcription fails with `message`, as a provider or runtime would.
    func failNextTranscription(_ message: String) {
        lock.withLock { scripted.append(.failure(WindowsNativeError(message: message))) }
    }

    func releaseAll() {
        transcription.open()
        liveFinish.open()
        delivery.open()
    }

    static func wave() throws -> Data {
        let pcm = samples.withUnsafeBytes { Data($0) }
        guard let wave = PCMWaveWriter.wavData(pcm: pcm, sampleRate: 16_000) else {
            throw selfTestFailure("the import fixture could not be written")
        }
        return wave
    }

    func apiKey(name: String) throws -> String {
        try lock.withLock {
            guard let syntheticAPIKey else { throw selfTestFailure("synthetic credential read failure") }
            return syntheticAPIKey
        }
    }

    func makeCapture(
        context: WindowsCaptureContext, deviceID: String, sampleRate: Int, frameMilliseconds: Int
    ) throws -> any WindowsRecordingCapture { SyntheticCapture(context: context) }

    func makeLiveClient(
        model: String, key: String, language: String?, azureEndpoint: String
    ) -> (any FinalizingStreamingTranscriptionClient)? {
        lock.withLock {
            let client = SyntheticLiveClient(finish: liveFinish, startupDraft: nextLiveDraft)
            nextLiveDraft = nil
            liveClient = client
            return client
        }
    }

    func transcribe(
        _ request: WindowsTranscriptionRequest, with controller: WindowsAppController
    ) async throws -> TranscriptionResult {
        await transcription.pass()
        try Task.checkCancellation()
        let outcome = lock.withLock { () -> Result<String, WindowsNativeError> in
            requests.append(request)
            return scripted.isEmpty ? .success(Self.batchText) : scripted.removeFirst()
        }
        let text = try outcome.get()
        return TranscriptionResult(
            text: text, segments: [], confidence: nil, duration: request.duration,
            modelIdentifier: request.model, cost: nil, rawPayload: nil, debugInfo: nil
        )
    }

    /// Holds the output like a slow target application until released or
    /// cancelled. Never touches the clipboard or a field.
    func perform(_ job: WindowsOutputJob, text: String) -> DesktopTextOutputResult {
        let index = lock.withLock { () -> Int in
            var copies = false
            if case .clipboard(let output) = job {
                clipboard = output
                copies = true
            }
            outputs.append(SelfTestOutput(clipboard: copies, text: text, delivered: nil))
            return outputs.count - 1
        }
        let deadline = Date().addingTimeInterval(10)
        while !Task.isCancelled, !delivery.isOpen, Date() < deadline { Thread.sleep(forTimeInterval: 0.002) }
        let delivered = !Task.isCancelled && delivery.isOpen
        lock.withLock { outputs[index].delivered = delivered }
        return DesktopTextOutputResult(
            delivered ? .confirmedInsertion : .cancelled,
            status: delivered ? "Synthetic output delivered." : "Synthetic output cancelled."
        )
    }

    func writeSettings(_ data: Data, to url: URL) throws {
        // Side indexes such as tracked API keys must not consume the failure
        // aimed at the settings file.
        let fail = url.lastPathComponent == "settings.json" && lock.withLock { () -> Bool in
            let fail = failWrite
            failWrite = false
            return fail
        }
        if fail { throw selfTestFailure("synthetic settings write failure") }
        try data.write(to: url, options: .atomic)
    }
}

/// Signal-bearing PCM through the production capture callback, so the
/// recording file and any live session receive it as they would from WASAPI.
final class SyntheticCapture: WindowsRecordingCapture {
    private let context: WindowsCaptureContext

    init(context: WindowsCaptureContext) { self.context = context }

    func start() throws {
        SyntheticEffects.samples.withUnsafeBufferPointer { samples in
            NativeCallbackContext.withScoped(context) { captureAudio(samples.baseAddress, samples.count, $0) }
        }
    }

    func stop() throws {}

    func destroy() {}
}

final class SyntheticLiveClient: FinalizingStreamingTranscriptionClient, StreamingTranscriptSnapshotProviding {
    let finalShape = TranscriptFinalShape.standaloneSegments
    private let finish: SelfTestGate
    private let startupDraft: String?
    private let lock = NSLock()
    private var onTranscript: ((String, Bool) -> Void)?
    private var displayText: String?

    init(finish: SelfTestGate, startupDraft: String?) {
        self.finish = finish
        self.startupDraft = startupDraft
    }

    func start(onTranscript: @escaping (String, Bool) -> Void, onError: @escaping (Error) -> Void) {
        lock.withLock { self.onTranscript = onTranscript }
        if let startupDraft { onTranscript(startupDraft, false) }
    }

    func emit(_ text: String, displayText: String?) {
        let receiver = lock.withLock {
            self.displayText = displayText
            return onTranscript
        }
        receiver?(text, false)
    }

    func transcriptSnapshot(captureDuration: TimeInterval) -> StreamingTranscriptSnapshot {
        lock.withLock { StreamingTranscriptSnapshot(displayText: displayText) }
    }

    func sendAudio(_ audioData: Data) {}

    func stop() { lock.withLock { onTranscript = nil } }

    func finishAndWait() async -> String? {
        await finish.pass()
        lock.withLock { displayText = nil }
        return SyntheticEffects.liveText
    }
}

/// Suspends asynchronous callers while closed and counts arrivals.
final class SelfTestGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen: Bool
    private var count = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(open: Bool = false) { isOpen = open }

    var arrivals: Int { lock.withLock { count } }

    func pass() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let proceed = lock.withLock { () -> Bool in
                count += 1
                if isOpen { return true }
                waiters.append(continuation)
                return false
            }
            if proceed { continuation.resume() }
        }
    }

    func open() {
        let pending = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            isOpen = true
            let pending = waiters
            waiters.removeAll()
            return pending
        }
        pending.forEach { $0.resume() }
    }

    func close() { lock.withLock { isOpen = false } }
}

final class SelfTestSwitch: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isOpen: Bool { lock.withLock { value } }

    func open() { lock.withLock { value = true } }

    func close() { lock.withLock { value = false } }
}

func selfTestFailure(_ message: String) -> WindowsNativeError {
    WindowsNativeError(message: "Text output self-test: \(message).")
}

func requireMetadataOnlyStartReply(_ response: AutomationResponse) throws {
    guard response.ok, let frame = AutomationWireExchange.responseFrame(for: response) else {
        throw selfTestFailure("automation start did not return a successful result")
    }
    let payload = Data(frame.dropFirst(AutomationFraming.prefixLength))
    guard let envelope = try JSONSerialization.jsonObject(with: payload) as? [String: Any],
          let result = envelope["result"] as? [String: Any],
          result["sessionActive"] as? Bool == true, result["source"] as? String == "mic" else {
        throw selfTestFailure("automation start did not acknowledge microphone capture")
    }
    guard result["liveText"] == nil, result["text"] == nil else {
        throw selfTestFailure("automation start serialized transcript text")
    }
}
