@preconcurrency import CoreML
import FluidAudio
import Foundation
import SpeakCore
import SpeakiOSLib

/// Runs downloaded FluidAudio Core ML models (Parakeet and Cohere) in process
/// on iOS. FluidAudio is compiled into the app; only model weights (data) are
/// downloaded, never executable code (App Store Review Guideline 2.5.2).
final class FluidAudioLocalTranscriptionEngine: IOSLocalModelPreparing, @unchecked Sendable {
    private struct Marker: Codable {
        let version: Int
        let modelID: String
    }

    private let root: URL
    private let fileManager: FileManager
    private let cache = FluidAudioASRCache()

    init(
        root: URL = IOSLocalModelsDirectory.root().appendingPathComponent("FluidAudio", isDirectory: true),
        fileManager: FileManager = .default
    ) {
        self.root = root
        self.fileManager = fileManager
    }

    func isInstalled(_ model: LocalTranscriptionModel) -> Bool {
        guard FluidAudioLocalModels.kind(for: model.id) != nil else { return false }
        guard let data = try? Data(contentsOf: markerURL(for: model)),
              let marker = try? JSONDecoder().decode(Marker.self, from: data) else { return false }
        return marker.version == 1 && marker.modelID == model.id
    }

    func installedSizeBytes(_ model: LocalTranscriptionModel) -> Int64? {
        guard isInstalled(model) else { return nil }
        return weightBytes(for: model)
    }

    private func weightsDirectory(for model: LocalTranscriptionModel) -> URL {
        switch FluidAudioLocalModels.kind(for: model.id) {
        case .parakeetTDTv2: return root.appendingPathComponent(Repo.parakeetV2.folderName)
        case .parakeetTDTv3: return root.appendingPathComponent(Repo.parakeetV3.folderName)
        case .cohereTranscribe, .cohereTranscribeNano, nil: return slot(for: model)
        }
    }

    private func weightBytes(for model: LocalTranscriptionModel) -> Int64? {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        guard let enumerator = fileManager.enumerator(
            at: weightsDirectory(for: model), includingPropertiesForKeys: keys, options: []
        ) else { return nil }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else {
                continue
            }
            total += Int64(values.totalFileAllocatedSize ?? 0)
        }
        return total
    }

    func isRecommendedOnThisDevice(_ model: LocalTranscriptionModel) -> Bool {
        if FluidAudioLocalModels.kind(for: model.id) == .cohereTranscribe {
            // 2B INT8 hybrid model runs best on 6 GB+ devices (iPhone 15 Pro / newer iPads).
            return ProcessInfo.processInfo.physicalMemory >= 5_500_000_000
        }
        // Nano and Parakeet TDT have similarly sized Core ML downloads.
        return ProcessInfo.processInfo.physicalMemory >= 3_500_000_000
    }

    func install(_ model: LocalTranscriptionModel, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let kind = FluidAudioLocalModels.kind(for: model.id) else {
            throw IOSLocalTranscriptionError.unknownModel(model.id)
        }
        let dir = try prepareSlot(for: model)
        let installedMB = Int((weightBytes(for: model) ?? 0) / 1_048_576)
        let neededMB = max(0, model.approximateSizeMB - installedMB) + 64
        let space = try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let available = space?.volumeAvailableCapacityForImportantUsage, available < Int64(neededMB) * 1_048_576 {
            throw IOSLocalTranscriptionError.insufficientSpace(neededMB: neededMB)
        }
        switch kind {
        case .parakeetTDTv2, .parakeetTDTv3:
            let version: AsrModelVersion = kind == .parakeetTDTv2 ? .v2 : .v3
            _ = try await AsrModels.download(
                to: dir,
                version: version,
                progressHandler: { progress(min(max($0.fractionCompleted, 0), 1)) }
            )
            try Task.checkCancellation()
            // download already warms each component. Avoid loading a second
            // copy of the entire ensemble into the Settings process.
            guard AsrModels.modelsExist(at: dir, version: version) else {
                throw IOSLocalTranscriptionError.notDownloaded(model.displayName)
            }
        case .cohereTranscribe, .cohereTranscribeNano:
            try await CohereCheckpoint(kind: kind, slot: dir).download(progress)
        }
        try Task.checkCancellation()
        try writeMarker(Marker(version: 1, modelID: model.id), for: model)
        progress(1)
    }

    func remove(_ model: LocalTranscriptionModel) throws {
        Task { await cache.evict(modelID: model.id) }
        let dir = slot(for: model)
        try? fileManager.removeItem(at: markerURL(for: model))
        // Parakeet stores weights beside the slot under the SDK's repo name.
        let weights = weightsDirectory(for: model)
        if weights != dir, fileManager.fileExists(atPath: weights.path) {
            try fileManager.removeItem(at: weights)
        }
        if fileManager.fileExists(atPath: dir.path) { try fileManager.removeItem(at: dir) }
    }

    func prepare(_ model: LocalTranscriptionModel) async throws {
        _ = try await load(model)
    }

    func unload() async {
        await cache.evictAll()
    }

    private func load(_ model: LocalTranscriptionModel) async throws -> FluidAudioASRCache.Loaded {
        guard let kind = FluidAudioLocalModels.kind(for: model.id) else {
            throw IOSLocalTranscriptionError.unknownModel(model.id)
        }
        guard isInstalled(model) else {
            throw IOSLocalTranscriptionError.notDownloaded(model.displayName)
        }
        let dir = slot(for: model)
        return try await cache.load(model.id) {
            switch kind {
            case .parakeetTDTv2, .parakeetTDTv3:
                let version: AsrModelVersion = kind == .parakeetTDTv2 ? .v2 : .v3
                let models = try await AsrModels.load(from: dir, version: version)
                let manager = AsrManager(config: .default)
                try await manager.loadModels(models)
                return .parakeet(manager)
            case .cohereTranscribe, .cohereTranscribeNano:
                return .cohere(try await CohereCheckpoint(kind: kind, slot: dir).prepare())
            }
        }
    }

    func transcribe(fileAt url: URL, model: LocalTranscriptionModel, language: String?) async throws -> String {
        let runtime = try await load(model)
        try Task.checkCancellation()
        switch runtime {
        case let .parakeet(manager):
            var decoderState = try TdtDecoderState(decoderLayers: 2)
            let result = try await manager.transcribe(url, decoderState: &decoderState)
            return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        case let .cohere(loaded):
            let samples = try AudioConverter().resampleAudioFile(url)
            let code = FluidAudioLocalModels.supportedCohereLanguageCode(for: language)
            let cohereLanguage = code.flatMap(CohereAsrConfig.Language.init(rawValue:))
                ?? (loaded.model.detectsLanguage ? nil : .english)
            let result = try await CoherePipeline().transcribeLong(
                audio: samples,
                models: loaded,
                language: cohereLanguage
            )
            return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private func slot(for model: LocalTranscriptionModel) -> URL {
        root.appendingPathComponent(model.modelName, isDirectory: true)
    }

    private func markerURL(for model: LocalTranscriptionModel) -> URL {
        slot(for: model).appendingPathComponent("installed.json")
    }

    private func prepareSlot(for model: LocalTranscriptionModel) throws -> URL {
        try IOSLocalModelsDirectory.prepare(root, fileManager: fileManager)
        let dir = slot(for: model)
        try IOSLocalModelsDirectory.prepare(dir, fileManager: fileManager)
        return dir
    }

    private func writeMarker(_ marker: Marker, for model: LocalTranscriptionModel) throws {
        let data = try JSONEncoder().encode(marker)
        try data.write(to: markerURL(for: model), options: .atomic)
    }
}

/// Keep the checkpoint, its on-disk location and its validated files together.
/// The March export stores its vocabulary at the repo root. Nano uses q8 throughout.
private struct CohereCheckpoint {
    let checkpoint: CohereAsrConfig.Model
    let slot: URL

    init(kind: FluidAudioLocalModels.ModelKind, slot: URL) throws {
        if kind == .cohereTranscribeNano {
            checkpoint = .transcribe2Nano
        } else {
            guard #available(iOS 18, *) else { throw CoherePreparationError.unsupportedOS }
            checkpoint = .transcribeMarch2026
        }
        self.slot = slot
    }

    private var folder: URL { slot.appendingPathComponent(checkpoint.repo.folderName, isDirectory: true) }

    private var required: Set<String> {
        guard checkpoint == .transcribe2Nano else { return ModelNames.CohereTranscribe.requiredModels }
        return [
            ModelNames.CohereTranscribe.encoderV3CompiledFile,
            ModelNames.CohereTranscribe.decoderCacheExternalV4CompiledFile,
            ModelNames.CohereTranscribe.vocab
        ]
    }

    func download(_ progress: @escaping @Sendable (Double) -> Void) async throws {
        let config = DownloadConfig(timeout: 90, minStallBytes: 32_768, stallWindow: 45)
        if checkpoint == .transcribe2Nano {
            // The SDK's full Nano download includes unused word alignment models.
            // Its older "base" exports can misdecode on the Neural Engine. Fetch
            // only the corrected encoder, decoder and vocabulary, with range resume.
            let files = required
            try await ModelHub.download(
                checkpoint.repo, subdirectory: "q8", to: folder.deletingLastPathComponent(), config: config,
                progressHandler: { progress(min(max($0.fractionCompleted, 0), 1)) },
                shouldSkip: { path in
                    !files.contains { path == "q8/" + $0 || path.hasPrefix("q8/" + $0 + "/") }
                }
            )
        } else {
            // Full repo downloads reserve the second half for compilation.
            try await ModelHub.download(
                checkpoint.repo, to: slot, config: config,
                progressHandler: { progress(min(max($0.fractionCompleted * 2, 0), 1)) }
            )
        }
        try Task.checkCancellation()
        do {
            try IOSCohereModelFiles.validate(in: folder, required: required)
        } catch {
            // A completed but invalid transfer is not a resumable partial.
            ModelHub.clearCache(for: checkpoint.repo, directory: slot)
            throw error
        }
    }

    func prepare() async throws -> CoherePipeline.LoadedModels {
        // Recheck previous installations before Core ML sees either bundle.
        try IOSCohereModelFiles.validate(in: folder, required: required)
        try Task.checkCancellation()
        do {
            let models = try await CoherePipeline.loadModels(
                encoderDir: folder, decoderDir: folder, vocabDir: folder,
                model: checkpoint, computeUnits: .cpuAndNeuralEngine, wordTimestamps: false
            )
            try Task.checkCancellation()
            // Core ML may defer compilation until prediction. Exercise the
            // encoder and decoder once without using a microphone or saving text.
            _ = try await CoherePipeline().transcribe(
                audio: [Float](repeating: 0, count: CohereAsrConfig.sampleRate),
                models: models, language: .english, maxNewTokens: 1
            )
            try Task.checkCancellation()
            return models
        } catch {
            try Task.checkCancellation()
            throw CoherePreparationError.loadFailed((error as NSError).code)
        }
    }
}

private enum CoherePreparationError: LocalizedError {
    case unsupportedOS
    case loadFailed(Int)

    var errorDescription: String? {
        switch self {
        case .unsupportedOS:
            return "Cohere 2B needs iOS 18 or later. Choose Cohere Nano or Whisper Tiny."
        case .loadFailed(let code):
            return "Cohere couldn’t run its on-device test (error \(code)). "
                + "Close other apps and retry, or choose Whisper Tiny. The download is still here."
        }
    }
}

private actor FluidAudioASRCache {
    enum Loaded: @unchecked Sendable {
        case parakeet(AsrManager)
        case cohere(CoherePipeline.LoadedModels)
    }

    private var active: (id: String, value: Loaded)?
    private var loading: (id: String, task: Task<Loaded, Error>)?

    func load(_ id: String, loader: @escaping @Sendable () async throws -> Loaded) async throws -> Loaded {
        if let active, active.id == id { return active.value }
        if let loading {
            guard loading.id == id else { throw IOSLocalTranscriptionError.modelInUse(loading.id) }
            return try await loading.task.value
        }
        let previous = active?.value
        active = nil
        let task = Task {
            if case let .parakeet(manager) = previous { await manager.cleanup() }
            try Task.checkCancellation()
            return try await loader()
        }
        loading = (id, task)
        defer { loading = nil }
        let loaded = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
        try Task.checkCancellation()
        active = (id, loaded)
        return loaded
    }

    func evict(modelID: String) async {
        if active?.id == modelID { await evictAll() }
    }

    func evictAll() async {
        let previous = active?.value
        active = nil
        if case let .parakeet(manager) = previous { await manager.cleanup() }
    }
}
