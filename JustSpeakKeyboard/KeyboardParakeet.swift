#if IOS_KEYBOARD_WEB_CAPTURE
import AVFoundation
import CoreML
import FluidAudio
import Foundation
import SpeakCore

/// One model and at most one load or decode for the entire extension process.
/// Preparation completes before microphone capture starts. A cancelled Core ML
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
        let cancel: @Sendable () -> Void
        let drain: @Sendable () async -> Void
    }

    private var loaded: Loaded?
    private var running: Operation?
    private var cleanup: Task<Void, Never>?
    private var generation = UUID()

    private init() {}

    func isReady(modelID: String) -> Bool {
        loaded?.modelID == modelID && running == nil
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
        loaded = try await perform(modelID: modelID, failure: .load) {
            guard Self.published(directory, modelID) else { throw KeyboardParakeetError.unavailable }
            guard KeyboardParakeetMemory.hasLoadHeadroom else { throw KeyboardParakeetError.memory }
            try await KeyboardParakeetMemory.checkDevice(in: directory)
            try Task.checkCancellation()
            let models = try autoreleasepool {
                let configuration = MLModelConfiguration()
                configuration.computeUnits = .cpuAndNeuralEngine
                // loadLocal uses the exact local directory and keeps the
                // preprocessor on CPU. It cannot repair or fetch any files.
                return try AsrModels.loadLocal(from: directory, version: version, configuration: configuration)
            }
            try Task.checkCancellation()
            try KeyboardParakeetMemory.checkLoadedEncoder()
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
            // The recorder stops at 60 seconds. Allow for its final buffer.
            guard file.processingFormat.channelCount == 1, (8_000...48_000).contains(rate),
                  file.length > 0, Double(file.length) <= 61 * rate else { throw KeyboardParakeetError.recording }
            try KeyboardParakeetMemory.checkRecording(seconds: Double(file.length) / rate)
            try Task.checkCancellation()
            var decoder = try TdtDecoderState()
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
        // Core ML can finish a prediction after cancellation. Keep the
        // manager intact until it returns, then drop weights off the UI thread.
        let operation = running
        cleanup = Task.detached {
            await operation?.drain()
            await manager.cleanup()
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
        defer {
            defaults.removeObject(forKey: key)
            running = nil
        }
        let token = generation
        let priorCleanup = cleanup
        let worker = Task.detached(priority: .userInitiated) {
            await priorCleanup?.value
            try Task.checkCancellation()
            let value = try await operation()
            try Task.checkCancellation()
            return value
        }
        running = Operation(cancel: { worker.cancel() }, drain: { _ = await worker.result })
        let result = await withTaskCancellationHandler {
            await worker.result
        } onCancel: {
            worker.cancel()
        }
        try Task.checkCancellation()
        guard generation == token else { throw CancellationError() }
        switch result {
        case .success(let value): return value
        case .failure(let error as KeyboardParakeetError): throw error
        case .failure(is CancellationError): throw CancellationError()
        case .failure: throw failure
        }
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
        case .recording: return "Record up to one minute with Parakeet in the keyboard."
        case .recognition: return "Parakeet couldn’t transcribe this recording."
        }
    }
}
#endif
