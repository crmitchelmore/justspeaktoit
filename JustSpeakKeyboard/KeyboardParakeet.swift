#if IOS_KEYBOARD_WEB_CAPTURE
import AVFoundation
import CoreML
import FluidAudio
import Foundation
import SpeakCore

/// One model and at most one load or decode for the entire extension process.
/// Apple can capture and finish a take while Core ML prepares. A cancelled
/// call keeps its slot until it drains, including when a second scene opens.
@available(iOS 26, *)
@MainActor
final class KeyboardParakeet {
    static let shared = KeyboardParakeet()
    static var hasLoadHeadroom: Bool { KeyboardParakeetMemory.hasLoadHeadroom }

    private struct Loaded: Sendable {
        let modelID: String
        let directory: URL
        let manager: AsrManager
    }

    private struct Operation: Sendable {
        let preparing: String?
        let worker: Task<Void, Never>
        let cancel: @Sendable () -> Void
    }

    private var loaded: Loaded?
    private var running: Operation?
    private var preparationWaiters: [UUID: AsyncStream<Void>.Continuation] = [:]
    private var cleanup: Task<Void, Never>?
    private var generation = UUID()

    private init() {}

    func isReady(modelID: String) -> Bool {
        loaded?.modelID == modelID && running == nil
    }

    func isPreparing(modelID: String) -> Bool {
        running?.preparing == modelID && running?.worker.isCancelled == false
    }

    /// A second window can wait for the same load. Cancelling its deadline
    /// ends just that wait. Recheck isReady after success, failure or release.
    func waitUntilPrepared(modelID: String) async {
        guard !Task.isCancelled, isPreparing(modelID: modelID) else { return }
        let id = UUID()
        let (completion, waiter) = AsyncStream<Void>.makeStream()
        preparationWaiters[id] = waiter
        var iterator = completion.makeAsyncIterator()
        _ = await iterator.next()
        preparationWaiters[id] = nil
    }

    func prepare(modelID: String, directory: URL) async throws {
        try Task.checkCancellation()
        guard running == nil else { throw KeyboardParakeetError.busy }
        if isReady(modelID: modelID), loaded?.directory == directory, Self.published(directory, modelID) {
            try KeyboardParakeetMemory.checkRecording(seconds: 0)
            return
        }
        unload()
        let version: AsrModelVersion
        switch modelID {
        case FluidAudioLocalModels.parakeetTDTv2ID: version = .v2
        case FluidAudioLocalModels.parakeetTDTv3ID: version = .v3
        default: throw KeyboardParakeetError.unavailable
        }
        defer {
            // Publish the new manager before waking other scenes.
            for waiter in preparationWaiters.values { waiter.finish() }
            preparationWaiters.removeAll()
        }
        loaded = try await perform(modelID: modelID, failure: .load) {
            guard Self.published(directory, modelID) else { throw KeyboardParakeetError.unavailable }
            guard KeyboardParakeetMemory.hasLoadHeadroom else { throw KeyboardParakeetError.memory }
            let baseline = try await KeyboardParakeetMemory.checkDevice(in: directory)
            try Task.checkCancellation()
            let models = try autoreleasepool {
                let configuration = MLModelConfiguration()
                configuration.computeUnits = .cpuAndNeuralEngine
                // loadLocal uses the exact local directory and keeps the
                // preprocessor on CPU. It cannot repair or fetch any files.
                return try AsrModels.loadLocal(from: directory, version: version, configuration: configuration)
            }
            try Task.checkCancellation()
            try KeyboardParakeetMemory.checkLoadedEncoder(baseline: baseline)
            try KeyboardParakeetMemory.checkRecording(seconds: 0)
            guard Self.published(directory, modelID) else { throw KeyboardParakeetError.unavailable }
            let config = ASRConfig(
                tdtConfig: TdtConfig(blankId: version.blankId),
                parallelChunkConcurrency: 1, streamingThreshold: 240_000
            )
            return Loaded(modelID: modelID, directory: directory, manager: AsrManager(config: config, models: models))
        }
    }

    func transcribe(fileURL: URL, modelID: String) async throws -> String {
        guard let loaded, loaded.modelID == modelID else { throw KeyboardParakeetError.unavailable }
        return try await perform(modelID: modelID, failure: .recognition) {
            guard Self.published(loaded.directory, modelID) else { throw KeyboardParakeetError.unavailable }
            guard fileURL.isFileURL else { throw KeyboardParakeetError.recording }
            let file = try AVAudioFile(forReading: fileURL)
            let rate = file.processingFormat.sampleRate
            guard file.processingFormat.channelCount == 1, (8_000...48_000).contains(rate),
                  file.length > 0 else { throw KeyboardParakeetError.recording }
            let duration = Double(file.length) / rate
            try KeyboardParakeetMemory.checkRecording(seconds: duration)
            try Task.checkCancellation()
            var decoder = try TdtDecoderState()
            // Decode long takes in overlapping windows. The URL stays on disk
            // and FluidAudio merges the windows into one transcript.
            if duration > KeyboardParakeetMemory.windowSeconds {
                let result = try await loaded.manager.transcribeDiskBacked(fileURL, decoderState: &decoder)
                return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let result = try await loaded.manager.transcribe(fileURL, decoderState: &decoder)
            return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    func release() {
        generation = UUID()
        running?.cancel()
        unload()
    }

    private func unload() {
        guard let manager = loaded?.manager else { return }
        loaded = nil
        retire(manager)
    }

    private func retire(_ manager: AsrManager) {
        // Core ML can finish a prediction after cancellation. Keep the
        // manager intact until it returns, then drop weights off the UI thread.
        let worker = running?.worker
        cleanup = Task.detached {
            await worker?.value
            let retiring = KeyboardParakeetMemory.encoderFootprint
            await manager.cleanup()
            await KeyboardParakeetMemory.waitForEncoderRelease(from: retiring)
        }
    }

    private nonisolated static func published(_ directory: URL, _ modelID: String) -> Bool {
        guard directory.isFileURL else { return false }
        let marker = directory.appendingPathComponent("installed.id")
        return (try? Data(contentsOf: marker)) == Data(modelID.utf8)
    }

    private func perform<Value: Sendable>(
        modelID: String, failure: KeyboardParakeetError,
        operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        try Task.checkCancellation()
        guard running == nil else { throw KeyboardParakeetError.busy }

        // If iOS terminated this extension mid-operation, avoid repeating
        // it every time the keyboard appears. Ordinary failures retry at once.
        let key = "keyboard.parakeet.inFlight.\(modelID)"
        let defaults = UserDefaults.standard
        if let start = defaults.object(forKey: key) as? Date, (0..<300).contains(-start.timeIntervalSinceNow) {
            throw KeyboardParakeetError.interrupted
        }
        defaults.set(Date(), forKey: key)
        let token = generation
        let priorCleanup = cleanup
        // Waiting on worker.value directly would make Apple fallback wait
        // for a synchronous Core ML load or prediction, even on cancellation.
        let (results, output) = AsyncStream<Result<Value, Error>>.makeStream()
        let worker = Task.detached(priority: .userInitiated) {
            defer { output.finish() }
            do {
                await priorCleanup?.value
                try Task.checkCancellation()
                let value = try await operation()
                try Task.checkCancellation()
                output.yield(.success(value))
            } catch {
                output.yield(.failure(error))
            }
        }
        running = Operation(preparing: failure == .load ? modelID : nil, worker: worker) {
            worker.cancel()
            output.finish()
        }
        var iterator = results.makeAsyncIterator()
        guard let result = await iterator.next() else {
            // Caller cancelled or release() stopped the wait. Keep both
            // exclusion and the interruption marker until Core ML returns.
            worker.cancel()
            Task {
                await worker.value
                endOperation(key)
            }
            throw CancellationError()
        }
        endOperation(key)
        guard !Task.isCancelled, generation == token else {
            if case .success(let stale as Loaded) = result { retire(stale.manager) }
            throw CancellationError()
        }
        switch result {
        case .success(let value): return value
        case .failure(let error as KeyboardParakeetError): throw error
        case .failure(is CancellationError): throw CancellationError()
        case .failure: throw failure
        }
    }

    private func endOperation(_ key: String) {
        UserDefaults.standard.removeObject(forKey: key)
        running = nil
    }
}

enum KeyboardParakeetError: LocalizedError {
    case unavailable, memory, accelerator, load, interrupted, busy, recording, recognition

    var errorDescription: String? {
        switch self {
        case .unavailable: return "Prepare the selected Parakeet model in Just Speak."
        case .memory: return "Parakeet needs more keyboard memory. Start a session in Just Speak."
        case .accelerator: return "Parakeet needs the Neural Engine here. Start a session in Just Speak."
        case .load: return "The keyboard couldn’t load Parakeet. Check the download in Just Speak."
        case .interrupted: return "Parakeet was interrupted. Try again in five minutes or start a session."
        case .busy: return "Parakeet is still finishing the previous request."
        case .recording: return "Parakeet couldn’t read the recording. Try again."
        case .recognition: return "Parakeet couldn’t transcribe this recording."
        }
    }
}
#endif
