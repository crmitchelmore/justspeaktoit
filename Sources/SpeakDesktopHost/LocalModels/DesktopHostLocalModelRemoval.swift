import Foundation
import SpeakCore
import SpeakDesktop

// Moved from the Windows host, which shares it with Linux.
extension DesktopHostController where Platform: DesktopHostLocalModelPlatform {
    func discardPartialDownload(_ spec: WhisperCppModel) {
        guard !localModelInUse(spec.catalogueID), localModels.ownership.beginRemoval(spec.catalogueID) else {
            update("Wait for the current model operation to finish before discarding progress.")
            return
        }
        let installer = localInstaller
        let item = LocalModelInstaller.Item(spec)
        activeOperations += 1
        Task { [self] in
            do {
                try await Task.detached { try installer.discardPartial(item) }.value
                update("Discarded the partial download for \(spec.displayName).")
            } catch { update("Progress was not discarded: \(error.localizedDescription)") }
            localModels.ownership.endRemoval(spec.catalogueID)
            publishLocalModels()
            finishOperation()
        }
        publishLocalModels()
    }

    /// Refuses a model in use, whichever model the app has selected. Otherwise
    /// deletes it and frees the runtime's cache off this actor, so a running
    /// recognition cannot hold up cancellation, recording or settings.
    func removeLocalModel(_ spec: WhisperCppModel) {
        if localModelInUse(spec.catalogueID) {
            update("\(spec.displayName) is in use. Remove it after the current recording finishes.")
            return
        }
        // Ignored while a download or an earlier removal owns this model's files.
        guard localModels.ownership.beginRemoval(spec.catalogueID) else { return }
        let installer = localInstaller
        let item = LocalModelInstaller.Item(spec)
        let file = installer.fileURL(for: item)
        let teardown = localModels.teardown
        let runtime = localModels.runtime
        // Shutdown waits for the files to go; the settings queue does not.
        activeOperations += 1
        Task { [self] in
            // The runtime closed the file once loaded, so it can go first. Another
            // recognition may replace this model while the job waits; the runtime
            // then keeps that one, checking what it holds under its own lock.
            let failure = await teardown.remove(
                { try installer.remove(item) }, release: { _ = runtime?.releaseModel(loadedFrom: file) }
            )
            finishRemoval(spec, failure: failure)
        }
        update("Removing \(spec.displayName)\u{2026}")
        publishLocalModels()
    }

    /// The model a recording will be transcribed with, which a profile may
    /// choose, is in use, as is every model a transcription holds.
    private func localModelInUse(_ model: String) -> Bool {
        let recorded = recording.flatMap {
            localModelSpec(for: $0.record.modelIdentifier)
        }
        return recorded?.catalogueID == model || localModels.ownership.isInUse(model)
    }

    private func finishRemoval(_ spec: WhisperCppModel, failure: String?) {
        localModels.ownership.endRemoval(spec.catalogueID)
        if let failure {
            update("\(spec.displayName) could not be removed: \(failure)")
        } else {
            update("\(spec.displayName) removed from \(Platform.localDeviceName).")
        }
        publishLocalModels()
        finishOperation()
    }
}
