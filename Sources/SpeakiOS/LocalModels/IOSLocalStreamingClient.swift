#if os(iOS)
import Foundation
import SpeakCore

/// One client per take. The capture queue hands off PCM synchronously to a
/// single decoder task. A task per buffer would both reorder chunks and let
/// inference latency turn into an unbounded queue of microphone data.
final class IOSLocalStreamingClient: FinalizingStreamingTranscriptionClient, Sendable {
    static let sampleRate = 16_000
    let finalShape = TranscriptFinalShape.cumulativeTranscript
    private static let finishBudget: TimeInterval = 25
    var finalisationBudget: TimeInterval? { Self.finishBudget }
    private let input: AsyncStream<Data>.Continuation
    private let worker: Task<String?, Never>
    private let events: Events

    init(
        session: any IOSLocalStreamingSession,
        bufferLimit: Int = 64,
        release: @escaping @MainActor @Sendable (Failure?) -> Void = { _ in }
    ) {
        let (audio, input) = AsyncStream.makeStream(of: Data.self, bufferingPolicy: .bufferingOldest(bufferLimit))
        let events = Events()
        let cancellation = Cancellation(session)
        self.input = input
        self.events = events
        worker = Task.detached(priority: .userInitiated) {
            do {
                let text = try await withTaskCancellationHandler {
                    try await Self.decode(audio, session: session, events: events)
                } onCancel: {
                    Task { await cancellation.abort() }
                }
                await release(nil)
                return text.isEmpty ? nil : text
            } catch {
                if !Task.isCancelled { events.fail(error as? Failure ?? .decoding) }
                await cancellation.abort()
                await release(events.failure)
                return nil
            }
        }
    }

    deinit { cancel() }

    func start(onTranscript: @escaping (String, Bool) -> Void, onError: @escaping (Error) -> Void) {
        events.bind(onTranscript: onTranscript, onError: onError)
    }

    func sendAudio(_ audioData: Data) {
        guard !audioData.isEmpty else { return }
        if case .dropped = input.yield(audioData) {
            // The safety recording still receives every captured buffer.
            // Never allow an incomplete stream to look like a successful take.
            events.fail(.overloaded)
            cancel()
        }
    }

    func finishAndWait() async -> String? {
        input.finish()
        return await withTaskCancellationHandler {
            let result = try? await CaptureDeadline.result(
                of: { [worker] in await worker.value ?? "" },
                orNilAfter: Self.finishBudget
            )
            guard let result else {
                events.fail(.timedOut)
                cancel()
                return nil
            }
            return Task.isCancelled || result.isEmpty ? nil : result
        } onCancel: {
            cancel()
        }
    }

    func stop() { cancel() }

    func cancel() {
        events.close()
        worker.cancel()
        input.finish()
    }

    func awaitCancellationSettled() async {
        _ = await worker.value
    }

    private static func decode(
        _ audio: AsyncStream<Data>, session: any IOSLocalStreamingSession, events: Events
    ) async throws -> String {
        var previous = ""
        for await chunk in audio {
            try Task.checkCancellation()
            guard chunk.count.isMultiple(of: 2) else { throw Failure.decoding }
            let samples = chunk.withUnsafeBytes { bytes in
                stride(from: 0, to: bytes.count, by: 2).map { offset in
                    let sample = bytes.loadUnaligned(fromByteOffset: offset, as: Int16.self)
                    return Float(Int16(littleEndian: sample)) / 32_768
                }
            }
            let text = try await session.append(samples)
            try Task.checkCancellation()
            if !text.isEmpty, text != previous {
                previous = text
                events.publish(text)
            }
        }
        try Task.checkCancellation()
        let final = try await session.finish().trimmingCharacters(in: .whitespacesAndNewlines)
        try Task.checkCancellation()
        // The shared client normally keeps an interim when there's no final.
        // Here finish is authoritative; an unconfirmed draft isn't deliverable.
        if final.isEmpty, !previous.isEmpty { throw Failure.missingFinal }
        return final
    }
}

extension IOSLocalStreamingClient {
    enum Failure: LocalizedError {
        case overloaded, decoding, timedOut, missingFinal

        var errorDescription: String? {
            switch self {
            case .overloaded: return "On-device transcription couldn’t keep up. Try a smaller batch model."
            case .decoding: return "On-device streaming stopped. Reload the model in Settings and try again."
            case .timedOut: return "On-device streaming took too long to finish. Check Recordings for the audio."
            case .missingFinal: return "The model couldn’t confirm the transcript. Check Recordings for the audio."
            }
        }
    }

    /// Both the cancellation handler and the worker's error path may request
    /// abort. Wait for the same cleanup before releasing the model.
    private actor Cancellation {
        private let session: any IOSLocalStreamingSession
        private var task: Task<Void, Never>?

        init(_ session: any IOSLocalStreamingSession) { self.session = session }

        func abort() async {
            if let task { return await task.value }
            let task = Task { await session.cancel() }
            self.task = task
            await task.value
        }
    }

    /// Callback registration, cancellation and bounded-queue failure can
    /// race the decoder. Invoke the host outside the lock. Its own transcript
    /// state checks that the originating capture is still current.
    private final class Events: @unchecked Sendable {
        private let lock = NSLock()
        private var onTranscript: ((String, Bool) -> Void)?
        private var onError: ((Error) -> Void)?
        private var terminal: Failure?
        private var closed = false

        var failure: Failure? { lock.withLock { terminal } }

        func bind(onTranscript: @escaping (String, Bool) -> Void, onError: @escaping (Error) -> Void) {
            lock.withLock {
                guard !closed else { return }
                self.onTranscript = onTranscript
                self.onError = onError
            }
        }

        func publish(_ text: String) {
            let callback = lock.withLock { closed ? nil : onTranscript }
            callback?(text, false)
        }

        func fail(_ error: Failure) {
            let callback = lock.withLock { () -> ((Error) -> Void)? in
                guard !closed else { return nil }
                closed = true
                terminal = error
                return onError
            }
            callback?(error)
        }

        func close() {
            lock.withLock {
                closed = true
                onTranscript = nil
                onError = nil
            }
        }
    }
}
#endif
