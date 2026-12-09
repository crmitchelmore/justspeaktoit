@preconcurrency import CoreML
import FluidAudio
import Foundation
import SpeakCore
import SpeakiOSLib
import UIKit

/// Runs downloaded FluidAudio Core ML models (Parakeet TDT v2 / v3) in process
/// on iOS. FluidAudio is compiled into the app; only model weights (data) are
/// downloaded, never executable code (App Store Review Guideline 2.5.2).
final class FluidAudioLocalTranscriptionEngine: IOSLocalTranscriptionEngine, @unchecked Sendable {
    private struct Marker: Codable {
        let version: Int
        let modelID: String
    }

    private let root: URL
    private let fileManager: FileManager
    private let cache = FluidAudioASRCache()
    private var memoryWarningObserver: NSObjectProtocol?

    init(
        root: URL = IOSLocalModelsDirectory.root().appendingPathComponent("FluidAudio", isDirectory: true),
        fileManager: FileManager = .default
    ) {
        self.root = root
        self.fileManager = fileManager
        let cache = cache
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil
        ) { _ in
            Task { await cache.evictAll() }
        }
    }

    deinit {
        if let memoryWarningObserver { NotificationCenter.default.removeObserver(memoryWarningObserver) }
    }

    func isInstalled(_ model: LocalTranscriptionModel) -> Bool {
        guard FluidAudioLocalModels.kind(for: model.id) != nil else { return false }
        return fileManager.fileExists(atPath: markerURL(for: model).path)
    }

    func installedSizeBytes(_ model: LocalTranscriptionModel) -> Int64? {
        guard isInstalled(model) else { return nil }
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        guard let enumerator = fileManager.enumerator(
            at: slot(for: model), includingPropertiesForKeys: keys, options: []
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
        // Parakeet TDT models run well on all modern Apple Neural Engine iPhones/iPads.
        return ProcessInfo.processInfo.physicalMemory >= 3_500_000_000
    }

    func install(_ model: LocalTranscriptionModel, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let kind = FluidAudioLocalModels.kind(for: model.id) else {
            throw IOSLocalTranscriptionError.unknownModel(model.id)
        }
        let dir = try prepareSlot(for: model)
        switch kind {
        case .parakeetTDTv2, .parakeetTDTv3:
            let version: AsrModelVersion = kind == .parakeetTDTv2 ? .v2 : .v3
            let downloaded = try await AsrModels.download(
                to: dir,
                version: version,
                progressHandler: { progress(min(max($0.fractionCompleted, 0), 1)) }
            )
            try Task.checkCancellation()
            // Compile and validate the Core ML ensemble once at install time.
            _ = try await AsrModels.load(from: downloaded, version: version)
        case .cohereTranscribe:
            try await ModelHub.download(
                .cohereTranscribeCoreml,
                to: dir,
                progressHandler: { progress(min(max($0.fractionCompleted, 0), 1)) }
            )
            try Task.checkCancellation()
            let modelDir = dir.appendingPathComponent(Repo.cohereTranscribeCoreml.folderName, isDirectory: true)
            _ = try await CoherePipeline.loadModels(
                encoderDir: modelDir,
                decoderDir: modelDir,
                vocabDir: modelDir
            )
        }
        try Task.checkCancellation()
        try writeMarker(Marker(version: 1, modelID: model.id), for: model)
        progress(1)
    }

    func remove(_ model: LocalTranscriptionModel) throws {
        Task { await cache.evict(modelID: model.id) }
        let dir = slot(for: model)
        guard fileManager.fileExists(atPath: dir.path) else { return }
        try? fileManager.removeItem(at: markerURL(for: model))
        try fileManager.removeItem(at: dir)
    }

    func transcribe(fileAt url: URL, model: LocalTranscriptionModel, language: String?) async throws -> String {
        guard let kind = FluidAudioLocalModels.kind(for: model.id) else {
            throw IOSLocalTranscriptionError.unknownModel(model.id)
        }
        guard isInstalled(model) else {
            throw IOSLocalTranscriptionError.notDownloaded(model.displayName)
        }
        let dir = slot(for: model)
        switch kind {
        case .parakeetTDTv2, .parakeetTDTv3:
            let version: AsrModelVersion = kind == .parakeetTDTv2 ? .v2 : .v3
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
        case .cohereTranscribe:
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

private actor FluidAudioASRCache {
    private var parakeetManagers: [String: AsrManager] = [:]
    private var cohereLoaded: [String: CoherePipeline.LoadedModels] = [:]

    func parakeetManager(
        for modelID: String,
        loader: () async throws -> AsrManager
    ) async throws -> AsrManager {
        if let existing = parakeetManagers[modelID] {
            return existing
        }
        // Keep only one heavy Core ML ASR model resident in memory on iOS.
        await evictAll()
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
        await evictAll()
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

    func evictAll() async {
        cohereLoaded.removeAll()
        let managers = parakeetManagers.values
        parakeetManagers.removeAll()
        for manager in managers {
            await manager.cleanup()
        }
    }
}
