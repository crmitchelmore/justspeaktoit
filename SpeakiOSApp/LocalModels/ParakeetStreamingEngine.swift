@preconcurrency import AVFoundation
@preconcurrency import CoreML
import FluidAudio
import Foundation
import SpeakCore
import SpeakiOSLib

/// The 320 ms Parakeet EOU export has its own encoder and decoder. None of
/// the batch TDT weights are interchangeable with this streaming model.
final class ParakeetStreamingEngine: IOSLocalStreamingEngine, Sendable {
    private static let repo = Repo.parakeetEou320
    private let root: URL
    private let runtime = ParakeetStreamingRuntime()

    init(root: URL = IOSLocalModelsDirectory.root().appendingPathComponent("FluidAudio", isDirectory: true)) {
        self.root = root
    }

    private var directory: URL { root.appendingPathComponent(Self.repo.folderName, isDirectory: true) }
    private var marker: URL { directory.appendingPathComponent("installed.json") }

    func isInstalled(_ model: LocalTranscriptionModel) -> Bool {
        guard model.id == FluidAudioLocalModels.parakeetEOUID,
              let data = try? Data(contentsOf: marker) else { return false }
        return data == Data(model.id.utf8)
    }

    func installedSizeBytes(_ model: LocalTranscriptionModel) -> Int64? {
        guard isInstalled(model) else { return nil }
        return bytesOnDisk()
    }

    private func bytesOnDisk() -> Int64 {
        guard let files = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]
        ) else { return 0 }
        var bytes: Int64 = 0
        for case let file as URL in files {
            if let info = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
               info.isRegularFile == true {
                bytes += Int64(info.fileSize ?? 0)
            }
        }
        return bytes
    }

    func isRecommendedOnThisDevice(_ model: LocalTranscriptionModel) -> Bool { true }

    func install(_ model: LocalTranscriptionModel, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard model.id == FluidAudioLocalModels.parakeetEOUID else {
            throw IOSLocalTranscriptionError.unknownModel(model.id)
        }
        try IOSLocalModelsDirectory.prepare(root)
        let remaining = max(0, Int64(model.approximateSizeMB) * 1_000_000 - bytesOnDisk()) + 64 * 1_048_576
        let capacity = try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let free = capacity?.volumeAvailableCapacityForImportantUsage, free < remaining {
            throw IOSLocalTranscriptionError.insufficientSpace(neededMB: Int(remaining / 1_000_000))
        }
        // ModelHub uses the first half for transfer and the second for
        // compilation. Preparation happens separately when Use is tapped.
        try await ModelHub.download(
            Self.repo, to: root, config: DownloadConfig(timeout: 120, minStallBytes: 32_768, stallWindow: 45),
            progressHandler: { progress(min(1, $0.fractionCompleted * 2)) }
        )
        try Task.checkCancellation()
        do {
            try Self.validate(directory)
        } catch {
            // Preserve SDK range-resume data on transfer interruption. Only
            // invalidate a completed transfer that failed the integrity check.
            ModelHub.clearCache(for: Self.repo, directory: root)
            throw error
        }
        try Task.checkCancellation()
        try Data(model.id.utf8).write(to: marker, options: .atomic)
        progress(1)
    }

    private static func validate(_ directory: URL) throws {
        do {
            for name in ModelNames.ParakeetEOU.requiredModels where name.hasSuffix(".mlmodelc") {
                try IOSCohereModelFiles.validateBundle(directory.appendingPathComponent(name))
            }
            // FluidAudio's Tokenizer force-casts the vocabulary to a string
            // dictionary. Reject malformed or truncated files before loading.
            let file = directory.appendingPathComponent(ModelNames.ParakeetEOU.vocab)
            let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard (1...1_048_576).contains(size) else { throw StreamingModelError.damaged }
            let tokens = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: file))
            guard tokens.count == 1026, tokens["1024"] == "<EOU>", tokens["1025"] == "<EOB>",
                  (0..<tokens.count).allSatisfy({ tokens[String($0)] != nil }) else {
                throw StreamingModelError.damaged
            }
        } catch {
            throw StreamingModelError.damaged
        }
    }

    func prepare(_ model: LocalTranscriptionModel) async throws {
        guard isInstalled(model) else { throw IOSLocalTranscriptionError.notDownloaded(model.displayName) }
        try Self.validate(directory)
        try await runtime.prepare(directory)
    }

    func unload() async { await runtime.unload() }

    func remove(_ model: LocalTranscriptionModel) throws {
        guard model.id == FluidAudioLocalModels.parakeetEOUID else {
            throw IOSLocalTranscriptionError.unknownModel(model.id)
        }
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        try? FileManager.default.removeItem(at: marker)
        try FileManager.default.removeItem(at: directory)
    }

    func makeStream(for model: LocalTranscriptionModel) async throws -> any IOSLocalStreamingSession {
        guard isInstalled(model) else { throw IOSLocalTranscriptionError.notDownloaded(model.displayName) }
        return try await runtime.start()
    }

    /// A recovered audio file must stay on the same local route as the live take.
    func transcribe(fileAt url: URL, model: LocalTranscriptionModel, language: String?) async throws -> String {
        let stream = try await makeStream(for: model)
        do {
            let samples = try AudioConverter().resampleAudioFile(url)
            for start in stride(from: 0, to: samples.count, by: StreamingChunkSize.ms320.shiftSamples) {
                try Task.checkCancellation()
                let end = min(start + StreamingChunkSize.ms320.shiftSamples, samples.count)
                _ = try await stream.append(Array(samples[start..<end]))
            }
            return try await stream.finish()
        } catch {
            await stream.cancel()
            throw error
        }
    }
}

private enum StreamingModelError: LocalizedError {
    case damaged
    case busy
    case notReady
    case invalidBuffer

    var errorDescription: String? {
        switch self {
        case .damaged: return "The Parakeet Realtime download is damaged. Remove it and download it again."
        case .busy: return "Parakeet Realtime is busy. Finish the current recording first."
        case .notReady: return "Parakeet Realtime needs to load. Choose Use in Local streaming settings."
        case .invalidBuffer: return "Parakeet Realtime could not read the recording audio."
        }
    }
}

/// The SDK manager contains both the loaded weights and mutable decoder
/// state. A lease ID prevents a stale cancellation from resetting a new take.
private actor ParakeetStreamingRuntime {
    private var manager: StreamingEouAsrManager?
    private var preparing = false
    private var current: UUID?
    private var operation: Task<String, Error>?
    private var retiring: Task<Void, Never>?
    private var buffered: [Float] = []
    private var previous = ""

    func prepare(_ directory: URL) async throws {
        if manager != nil { return }
        guard !preparing else { throw StreamingModelError.busy }
        preparing = true
        defer { preparing = false }
        let config = MLModelConfiguration()
        config.computeUnits = .cpuAndNeuralEngine
        let decoder = StreamingEouAsrManager(configuration: config, chunkSize: .ms320)
        // File-only load. Never invoke an SDK download while recording.
        try await decoder.loadModels(from: directory)
        try Task.checkCancellation()
        await decoder.injectSilence(0.64)
        try await decoder.processBufferedAudio()
        await decoder.reset()
        try Task.checkCancellation()
        manager = decoder
    }

    func unload() async {
        if let current { await retire(current) }
        let decoder = manager
        manager = nil
        await decoder?.cleanup()
    }

    func start() throws -> ParakeetStreamingSession {
        guard manager != nil else { throw StreamingModelError.notReady }
        guard current == nil else { throw StreamingModelError.busy }
        let id = UUID()
        current = id
        return ParakeetStreamingSession(runtime: self, id: id)
    }

    func process(_ samples: [Float], id: UUID, final: Bool) async throws -> String {
        guard id == current, retiring == nil, let manager else { throw CancellationError() }
        guard operation == nil else { throw StreamingModelError.busy }
        try Task.checkCancellation()
        buffered.append(contentsOf: samples)
        // The SDK emits only once per 320 ms shift. Avoid repeatedly decoding
        // the entire token history for small microphone callbacks.
        guard final || buffered.count >= StreamingChunkSize.ms320.shiftSamples else { return "" }
        let input = buffered
        buffered.removeAll(keepingCapacity: false)
        let task = Task { try await Self.decode(input, using: manager, final: final) }
        operation = task
        do {
            let text = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            try Task.checkCancellation()
            guard id == current, retiring == nil else { throw CancellationError() }
            operation = nil
            if final {
                await retire(id)
                return text
            }
            guard text != previous else { return "" }
            previous = text
            return text
        } catch {
            await retire(id)
            throw error
        }
    }

    func retire(_ id: UUID) async {
        guard current == id else { return }
        if let retiring {
            await retiring.value
            return
        }
        let task = Task { [operation, manager] in
            operation?.cancel()
            _ = try? await operation?.value
            if let manager { await manager.reset() }
        }
        retiring = task
        await task.value
        operation = nil
        retiring = nil
        current = nil
        buffered.removeAll()
        previous = ""
    }

    private static func decode(
        _ samples: [Float], using manager: StreamingEouAsrManager, final: Bool
    ) async throws -> String {
        try Task.checkCancellation()
        if !samples.isEmpty {
            guard let count = AVAudioFrameCount(exactly: samples.count),
                  let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count),
                  let channel = buffer.floatChannelData?[0] else { throw StreamingModelError.invalidBuffer }
            buffer.frameLength = count
            samples.withUnsafeBufferPointer { source in
                if let base = source.baseAddress { channel.update(from: base, count: samples.count) }
            }
            try await manager.appendAudio(buffer)
            try await drain(manager)
        }
        if !final { return await manager.getPartialTranscript() }
        // Padding for the encoder lookahead can itself confirm a boundary.
        // Replay any speech after that boundary before finish clears the tail.
        await manager.injectSilence(0.64)
        try await drain(manager)
        return try await manager.finish()
    }

    private static func drain(_ manager: StreamingEouAsrManager) async throws {
        try await manager.processBufferedAudio()
        if await manager.eouDetected { try await manager.rearm(keepTranscript: true) }
    }
}

private final class ParakeetStreamingSession: IOSLocalStreamingSession {
    private let runtime: ParakeetStreamingRuntime
    private let id: UUID

    init(runtime: ParakeetStreamingRuntime, id: UUID) {
        self.runtime = runtime
        self.id = id
    }

    deinit {
        Task { [runtime, id] in await runtime.retire(id) }
    }

    func append(_ samples: [Float]) async throws -> String {
        try await runtime.process(samples, id: id, final: false)
    }

    func finish() async throws -> String {
        try await runtime.process([], id: id, final: true)
    }

    func cancel() async { await runtime.retire(id) }
}
