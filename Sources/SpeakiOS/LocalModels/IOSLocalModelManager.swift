#if os(iOS)
import Foundation
import SpeakCore

/// Download, prepare and remove state for one downloaded model.
public enum IOSLocalModelInstallState: Equatable, Sendable {
    case notInstalled
    case downloading(Double)
    case installed
    case failed(String)
}

/// Limit progress delivery before hopping to the main actor. A multi-GB model
/// can generate hundreds of thousands of callbacks, including concurrent ones.
final class IOSDownloadProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var last = 0.0

    func advance(_ fraction: Double) -> Bool {
        guard fraction.isFinite else { return false }
        return lock.withLock {
            guard last < 1, fraction >= 1 || fraction - last >= 0.005 else { return false }
            last = fraction
            return true
        }
    }
}

/// Settings' view of the downloaded transcription models: the iOS catalogue
/// projection plus imports, each with its install state.
@MainActor
public final class IOSLocalModelManager: ObservableObject {
    public static let shared = IOSLocalModelManager()

    @Published public private(set) var importedModels: [LocalTranscriptionModel]
    @Published public private(set) var states: [String: IOSLocalModelInstallState] = [:]

    private let store: IOSImportedLocalModelStore
    private let engineProvider: () -> IOSLocalTranscriptionEngine?
    private let freeSpaceBytes: () -> Int64?
    private var downloads: [String: Task<Void, Never>] = [:]
    private var activeProgress: IOSDownloadProgress?
    private var sizes: [String: Int64] = [:]
    private var recommendations: [String: Bool] = [:]

    public init(
        store: IOSImportedLocalModelStore = .shared,
        engine: @escaping () -> IOSLocalTranscriptionEngine? = { IOSLocalTranscriptionEngines.current },
        freeSpaceBytes: @escaping () -> Int64? = {
            try? FileManager.default.temporaryDirectory.resourceValues(
                forKeys: [.volumeAvailableCapacityForImportantUsageKey]
            ).volumeAvailableCapacityForImportantUsage
        }
    ) {
        self.store = store
        engineProvider = engine
        self.freeSpaceBytes = freeSpaceBytes
        importedModels = store.load()
        refresh()
    }

    public var engineAvailable: Bool { engineProvider() != nil }

    public var catalogueModels: [LocalTranscriptionModel] {
        ModelCatalog.iOSStreamingDownloads + ModelCatalog.iOSLocalTranscription
    }

    /// Only models with an implemented iOS stream belong in Streaming.
    /// WhisperKit imports use the batch adapter even when desktop supports live decoding.
    func models(for mode: IOSTranscriptionMode) -> [LocalTranscriptionModel] {
        models.filter { IOSLocalTranscriptionModels.mode(for: $0.id) == mode }
    }

    public var models: [LocalTranscriptionModel] {
        IOSLocalTranscriptionModels.all(imported: importedModels)
    }

    public func state(for model: LocalTranscriptionModel) -> IOSLocalModelInstallState {
        states[model.id] ?? .notInstalled
    }

    public func installedSizeBytes(_ model: LocalTranscriptionModel) -> Int64? {
        guard state(for: model) == .installed else { return nil }
        // Don't walk every installed Core ML bundle on every progress tick.
        if let bytes = sizes[model.id] { return bytes }
        let bytes = engineProvider()?.installedSizeBytes(model)
        sizes[model.id] = bytes
        return bytes
    }

    public func isRecommended(_ model: LocalTranscriptionModel) -> Bool {
        if let cached = recommendations[model.id] { return cached }
        let recommended = engineProvider()?.isRecommendedOnThisDevice(model) ?? true
        recommendations[model.id] = recommended
        return recommended
    }

    /// Re-reads install state from disk, keeping any download in progress.
    public func refresh() {
        let engine = engineProvider()
        sizes.removeAll()
        recommendations.removeAll()
        for model in models where downloads[model.id] == nil {
            states[model.id] = engine?.isInstalled(model) == true ? .installed : .notInstalled
        }
    }

    public func download(_ model: LocalTranscriptionModel) {
        guard downloads[model.id] == nil else { return }
        guard let engine = engineProvider() else {
            states[model.id] = .failed(IOSLocalTranscriptionError.engineUnavailable.localizedDescription)
            return
        }
        guard !engine.isInstalled(model), !IOSLocalTranscriptionModels.isInUse(model.id) else { return }
        // Do not load multiple large Core ML bundles at once across windows.
        guard downloads.isEmpty, IOSLocalModelReadiness.shared.phase != .loading else {
            states[model.id] = .failed("Wait for the other transcription model to finish downloading or loading.")
            return
        }
        guard prepareDownload(model, engine: engine) else { return }
        states[model.id] = .downloading(0)
        let modelID = model.id
        let progress = IOSDownloadProgress()
        activeProgress = progress
        downloads[modelID] = Task { [weak self] in
            do {
                try Task.checkCancellation()
                try await engine.install(model) { [weak self] fraction in
                    guard progress.advance(fraction) else { return }
                    Task { @MainActor [weak self] in
                        guard let self, self.activeProgress === progress,
                              case let .downloading(previous) = self.states[modelID],
                              fraction > previous else { return }
                        self.states[modelID] = .downloading(min(max(fraction, 0), 1))
                    }
                }
                guard engine.isInstalled(model) else {
                    throw IOSLocalTranscriptionError.notDownloaded(model.displayName)
                }
                self?.finishDownload(modelID, state: .installed)
            } catch {
                self?.installationFailed(error, model: model, engine: engine)
            }
        }
    }

    private func prepareDownload(_ model: LocalTranscriptionModel, engine: IOSLocalTranscriptionEngine) -> Bool {
        // FluidAudio validates and resumes its own byte-range partials.
        // WhisperKit needs an empty slot after an interrupted extraction.
        do {
            if model.engine != .fluidAudio { try engine.remove(model) }
        } catch {
            states[model.id] = .failed(error.localizedDescription)
            return false
        }
        // FluidAudio streams to disk and checks the remaining bytes in the
        // engine where the SDK's partial file locations are known.
        let neededMB = model.engine == .fluidAudio ? 64 : max(model.approximateSizeMB, 1) * 2
        if let free = freeSpaceBytes(), free < Int64(neededMB) * 1_048_576 {
            states[model.id] = .failed(
                IOSLocalTranscriptionError.insufficientSpace(neededMB: neededMB).localizedDescription
            )
            return false
        }
        return true
    }

    private func installationFailed(
        _ error: Error, model: LocalTranscriptionModel, engine: IOSLocalTranscriptionEngine
    ) {
        // FluidAudio owns transient errors including its own stall watchdog
        // and keeps range-resumable files even after its retries run out.
        if model.engine != .fluidAudio, !engine.isInstalled(model), !IOSLocalTranscriptionModels.isInUse(model.id) {
            try? engine.remove(model)
        }
        let cancelled = Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled
        finishDownload(model.id, state: cancelled ? .notInstalled : .failed(error.localizedDescription))
    }

    public func cancelDownload(_ model: LocalTranscriptionModel) {
        downloads[model.id]?.cancel()
    }

    private func finishDownload(_ modelID: String, state: IOSLocalModelInstallState) {
        downloads[modelID] = nil
        activeProgress = nil
        sizes[modelID] = nil
        states[modelID] = state
        AppSettings.shared.publishKeyboardProfileSelectionIfAvailabilityChanged()
    }

    /// Deletes a model's files. A model transcribing a recording is kept.
    public func remove(_ model: LocalTranscriptionModel) throws {
        guard downloads[model.id] == nil else { throw IOSLocalTranscriptionError.modelInUse(model.displayName) }
        guard !IOSLocalTranscriptionModels.isInUse(model.id) else {
            throw IOSLocalTranscriptionError.modelInUse(model.displayName)
        }
        guard let engine = engineProvider() else { throw IOSLocalTranscriptionError.engineUnavailable }
        if IOSLocalModelReadiness.shared.model?.id == model.id {
            IOSLocalModelReadiness.shared.release()
        }
        try engine.remove(model)
        if model.id == FluidAudioLocalModels.cohereTranscribeID {
            IOSLocalModelReadiness.shared.safety.resetAfterRemoval()
        }
        sizes[model.id] = nil
        states[model.id] = .notInstalled
        AppSettings.shared.publishKeyboardProfileSelectionIfAvailabilityChanged()
    }

    /// Adds a WhisperKit model from a Hugging Face repository.
    @discardableResult
    public func importModel(repoID: String, modelName: String) throws -> LocalTranscriptionModel {
        let repoID = repoID.trimmingCharacters(in: .whitespacesAndNewlines)
        let modelName = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard HuggingFaceRepoInput.isValidRepoID(repoID) else {
            throw IOSLocalTranscriptionError.invalidRepository(repoID)
        }
        guard !modelName.isEmpty else { throw IOSLocalTranscriptionError.missingModelName }
        let model = WhisperKitHuggingFaceModels.importedModel(repoID: repoID, modelName: modelName)
        let updated = WhisperKitHuggingFaceModels.deduplicated(importedModels + [model])
        try store.save(updated)
        importedModels = updated
        refresh()
        return model
    }

    /// Removes an imported model's files and forgets the import.
    public func removeImport(_ model: LocalTranscriptionModel) throws {
        guard downloads[model.id] == nil else { throw IOSLocalTranscriptionError.modelInUse(model.displayName) }
        if engineProvider()?.isInstalled(model) == true { try remove(model) }
        let updated = importedModels.filter { $0.id != model.id }
        try store.save(updated)
        importedModels = updated
        states[model.id] = nil
    }

    public func isImported(_ model: LocalTranscriptionModel) -> Bool {
        importedModels.contains { $0.id == model.id }
    }
}
#endif
