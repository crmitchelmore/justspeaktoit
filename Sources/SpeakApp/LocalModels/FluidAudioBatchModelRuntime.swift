@preconcurrency import CoreML
import FluidAudio
import Foundation
import SpeakCore

/// Runs downloaded FluidAudio Core ML batch models (Parakeet TDT v2/v3) on macOS.
@MainActor
final class FluidAudioBatchModelRuntime {
    private struct Marker: Codable {
        let version: Int
        let modelID: String
    }

    private let root: URL
    private let fileManager: FileManager
    private let cache = MacFluidAudioASRCache()

    init(
        root: URL = LocalModelsDirectory.root().appendingPathComponent("FluidAudioBatch", isDirectory: true),
        fileManager: FileManager = .default
    ) {
        self.root = root
        self.fileManager = fileManager
    }

    func isInstalled(_ model: LocalTranscriptionModel) -> Bool {
        guard FluidAudioLocalModels.kind(for: model.id) != nil else { return false }
        return fileManager.fileExists(atPath: markerURL(for: model).path)
    }

    func hasDownload(_ model: LocalTranscriptionModel) -> Bool {
        fileManager.fileExists(atPath: slot(for: model).path)
    }

    func install(_ model: LocalTranscriptionModel) async throws {
        guard let kind = FluidAudioLocalModels.kind(for: model.id) else {
            throw LocalModelError.unknownModel(model.id)
        }
        let dir = slot(for: model)
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        switch kind {
        case .parakeetTDTv2, .parakeetTDTv3:
            let version: AsrModelVersion = kind == .parakeetTDTv2 ? .v2 : .v3
            let downloaded = try await AsrModels.download(to: dir, version: version)
            try Task.checkCancellation()
            _ = try await AsrModels.load(from: downloaded, version: version)
        case .cohereTranscribe:
            try await ModelHub.download(.cohereTranscribeCoreml, to: dir)
            try Task.checkCancellation()
            let modelDir = dir.appendingPathComponent(Repo.cohereTranscribeCoreml.folderName, isDirectory: true)
            _ = try await CoherePipeline.loadModels(
                encoderDir: modelDir,
                decoderDir: modelDir,
                vocabDir: modelDir
            )
        }
        try Task.checkCancellation()
        let data = try JSONEncoder().encode(Marker(version: 1, modelID: model.id))
        try data.write(to: markerURL(for: model), options: .atomic)
    }

    func delete(_ model: LocalTranscriptionModel) throws {
        Task { await cache.evict(modelID: model.id) }
        let dir = slot(for: model)
        guard fileManager.fileExists(atPath: dir.path) else { return }
        try? fileManager.removeItem(at: markerURL(for: model))
        try fileManager.removeItem(at: dir)
    }

    func transcribe(
        fileAt url: URL,
        model: LocalTranscriptionModel,
        language: String?
    ) async throws -> TranscriptionResult {
        guard let kind = FluidAudioLocalModels.kind(for: model.id) else {
            throw LocalModelError.unknownModel(model.id)
        }
        guard isInstalled(model) else {
            throw LocalModelError.notInstalled(model.displayName)
        }
        let start = Date()
        let dir = slot(for: model)
        let text: String
        switch kind {
        case .parakeetTDTv2, .parakeetTDTv3:
            text = try await transcribeParakeet(
                fileAt: url,
                model: model,
                dir: dir,
                version: kind == .parakeetTDTv2 ? .v2 : .v3
            )
        case .cohereTranscribe:
            text = try await transcribeCohere(fileAt: url, model: model, dir: dir, language: language)
        }
        guard !text.isEmpty else {
            throw LocalModelError.emptyTranscript(model.displayName)
        }
        return TranscriptionResult(
            text: text,
            segments: [],
            confidence: nil,
            duration: Date().timeIntervalSince(start),
            modelIdentifier: model.id,
            cost: nil,
            rawPayload: nil,
            debugInfo: nil
        )
    }

    private func transcribeParakeet(
        fileAt url: URL,
        model: LocalTranscriptionModel,
        dir: URL,
        version: AsrModelVersion
    ) async throws -> String {
        let manager = try await cache.parakeetManager(for: model.id) {
            let models = try await AsrModels.load(from: dir, version: version)
            let manager = AsrManager(config: .default)
            try await manager.loadModels(models)
            return manager
        }
        try Task.checkCancellation()
        var decoderState = try TdtDecoderState(decoderLayers: 2)
        let result = try await manager.transcribe(url, decoderState: &decoderState)
        return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func transcribeCohere(
        fileAt url: URL,
        model: LocalTranscriptionModel,
        dir: URL,
        language: String?
    ) async throws -> String {
        let modelDir = dir.appendingPathComponent(Repo.cohereTranscribeCoreml.folderName, isDirectory: true)
        let loaded = try await cache.cohereModels(for: model.id) {
            try await CoherePipeline.loadModels(
                encoderDir: modelDir,
                decoderDir: modelDir,
                vocabDir: modelDir
            )
        }
        try Task.checkCancellation()
        let samples = try AudioConverter().resampleAudioFile(url)
        let code = FluidAudioLocalModels.resolvedCohereLanguageCode(for: language)
        let cohereLanguage = CohereAsrConfig.Language(rawValue: code) ?? .english
        let result = try await CoherePipeline().transcribeLong(
            audio: samples,
            models: loaded,
            language: cohereLanguage
        )
        return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func slot(for model: LocalTranscriptionModel) -> URL {
        root.appendingPathComponent(model.modelName, isDirectory: true)
    }

    private func markerURL(for model: LocalTranscriptionModel) -> URL {
        slot(for: model).appendingPathComponent("installed.json")
    }
}

private actor MacFluidAudioASRCache {
    private var parakeetManagers: [String: AsrManager] = [:]
    private var cohereLoaded: [String: CoherePipeline.LoadedModels] = [:]

    func parakeetManager(
        for modelID: String,
        loader: () async throws -> AsrManager
    ) async throws -> AsrManager {
        if let existing = parakeetManagers[modelID] {
            return existing
        }
        let loaded = try await loader()
        parakeetManagers[modelID] = loaded
        return loaded
    }

    func cohereModels(
        for modelID: String,
        loader: () async throws -> CoherePipeline.LoadedModels
    ) async throws -> CoherePipeline.LoadedModels {
        if let existing = cohereLoaded[modelID] {
            return existing
        }
        let loaded = try await loader()
        cohereLoaded[modelID] = loaded
        return loaded
    }

    func evict(modelID: String) async {
        cohereLoaded.removeValue(forKey: modelID)
        if let manager = parakeetManagers.removeValue(forKey: modelID) {
            await manager.cleanup()
        }
    }
}
