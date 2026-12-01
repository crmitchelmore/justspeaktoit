import Foundation
import SpeakCore
import SpeakDesktop

extension DesktopHostController {
    static func prepareModelCatalog(directory: URL, settings: inout Settings) throws -> OpenRouterAudioCatalogStore {
        CleanupModelDiscoveryStore.shared.setEnabled(
            settings.configuration?.enabled(CleanupModelSelection.preferenceKey) ?? false
        )
        // Remote batch, live and on-device choices keep separate slots, so
        // switching Source restores each one's last model.
        let isLocalLive = DesktopHostModels.isLocalLive
        let isLocal: (String) -> Bool = { DesktopHostModels.isLocal($0) && !isLocalLive($0) }
        let activeLocalLive = isLocalLive(settings.model) ? settings.model : nil
        settings.localLiveModel = settings.localLiveModel.flatMap { isLocalLive($0) ? $0 : nil }
        let remoteBatch = settings.batchModel.flatMap { isLocal($0) || isLocalLive($0) ? nil : $0 }
        let selection = DesktopModelSelection.migrated(
            model: settings.model, batchModel: remoteBatch, liveModel: settings.liveModel,
            isLive: DesktopHostModels.isLive,
            isBatch: { DesktopTranscription.provider(for: $0) != nil || isLocal($0) }
        )
        settings.model = selection.model
        settings.liveModel = selection.liveModel
        if let chosen = selection.batchModel, isLocal(chosen) {
            settings.localModel = chosen
            settings.batchModel = DesktopModelSelection.migrated(
                model: remoteBatch, batchModel: remoteBatch, liveModel: nil, isLive: DesktopHostModels.isLive,
                isBatch: { DesktopTranscription.provider(for: $0) != nil }
            ).batchModel
        } else {
            settings.batchModel = selection.batchModel
            settings.localModel = settings.localModel.flatMap { isLocal($0) ? $0 : nil }
        }
        if let activeLocalLive {
            settings.model = activeLocalLive
            settings.localLiveModel = activeLocalLive
        }
        let credential = DesktopTranscription.batchModels.lazy.compactMap { DesktopHostModels.provider(for: $0.id) }
            .first { $0.id == OpenRouterService.providerID }?.apiKeyIdentifier
        let catalog = OpenRouterAudioCatalogStore(
            apiKeyProvider: { credential.flatMap { try? Platform.apiKey(name: $0) } },
            cacheURL: directory.appendingPathComponent("OpenRouterAudioCatalog.json")
        )
        try DesktopHostModels.update(
            discovered: catalog.snapshot.models,
            retaining: [settings.model, settings.batchModel, settings.liveModel].compactMap { $0 }
        )
        return catalog
    }

    /// File transcription uses the active batch choice, or the batch slot for the active live source.
    func batchModelForAudioFile() -> String {
        let active = settings.model
        if DesktopHostModels.isLocalLive(active) {
            return settings.localModel ?? DesktopLocalStreaming.batchModelID(forLiveModelID: active) ?? active
        }
        if DesktopHostModels.isLive(active) {
            return settings.batchModel ?? ModelCatalog.defaultBatchTranscriptionModel
        }
        return active
    }

    /// Initial labels come from disk only; startup never waits for discovery.
    package func configureModelCatalog() throws {
        try Platform.publishModels(status: modelCatalogStatus(modelCatalog.snapshot), refreshing: false)
    }

    package func refreshModels(force: Bool) {
        guard !closed else { return }
        if !force, modelDiscovery.task != nil { return }
        modelDiscovery.task?.cancel()
        let catalog = modelCatalog
        modelDiscovery.task = Task.detached { [weak self] in
            let snapshot = await catalog.refresh(force: force) { [weak self] state in
                await self?.publishModelCatalog(state)
            }
            // Fresh cached state also publishes, even if no refresh was needed.
            await self?.publishModelCatalog(snapshot)
        }
    }

    package func publishModelCatalog(_ state: OpenRouterAudioCatalogState) {
        guard !closed, state.revision >= modelDiscovery.catalogRevision else { return }
        do {
            try DesktopHostModels.update(
                discovered: state.models,
                retaining: [settings.model, settings.batchModel, settings.liveModel].compactMap { $0 }
            )
            try Platform.publishModels(status: modelCatalogStatus(state), refreshing: state.isRefreshing)
            modelDiscovery.catalogRevision = state.revision
        } catch {
            // Catalogue feedback has its own control; recording status and
            // transcript text must remain unchanged while discovery completes.
            try? Platform.publishModels(status: error.localizedDescription, refreshing: false)
        }
    }

    private func modelCatalogStatus(_ state: OpenRouterAudioCatalogState) -> String {
        if state.isRefreshing { return "Refreshing OpenRouter models… Current selection retained." }
        if let error = state.errorMessage { return error + " Saved models retained." }
        let count = state.models(for: .transcription).count
        guard let date = state.lastUpdated else { return "OpenRouter discovery not loaded. Refresh to find models." }
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return "OpenRouter: \(count) transcription models · Updated \(formatter.string(from: date))."
    }
}
