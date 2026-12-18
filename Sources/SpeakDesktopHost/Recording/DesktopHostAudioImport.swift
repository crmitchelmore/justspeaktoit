import Foundation
import SpeakCore
import SpeakDesktop

/// Owns the inspected bytes until dismissal, shutdown or handoff to History.
final class DesktopAudioImportReview {
    let id = UUID()
    let file: URL
    let index: Int
    let model: String
    let cleanup: DesktopPostProcessing.Options

    init(source: URL, directory: URL, index: Int, model: String, cleanup: DesktopPostProcessing.Options) throws {
        self.index = index
        self.model = model
        self.cleanup = cleanup
        file = directory.appendingPathComponent("Import-\(id.uuidString).\(source.pathExtension)")
        try FileManager.default.copyItem(at: source, to: file)
    }

    deinit { try? FileManager.default.removeItem(at: file) }
}

extension DesktopHostController {
    package func reviewAudio(
        path: String, modelIndex: Int,
        inspect: @Sendable @escaping (URL) -> AudioImportPreview,
        present: @Sendable (UUID, String) throws -> Void
    ) async {
        let models = DesktopHostModels.all
        guard isReady, !busy, !closed, recording == nil, pendingAudioImport == nil,
              models.indices.contains(modelIndex) else { return }
        let model = models[modelIndex].id
        guard !DesktopHostModels.isLive(model), !DesktopHostModels.isLocalLive(model) else {
            update("Choose a batch model to import an audio file.")
            return
        }
        let source = URL(fileURLWithPath: path)
        do {
            try DesktopHostImport.validate(source)
            let review = try DesktopAudioImportReview(
                source: source, directory: directory, index: modelIndex, model: model,
                cleanup: settings.postProcessing ?? .init()
            )
            try DesktopHostImport.validate(review.file)
            pendingAudioImport = review
            let file = review.file
            let preview = await Task.detached(priority: .userInitiated) { inspect(file) }.value
            guard !closed, pendingAudioImport === review else { return }
            try present(review.id, preview.message(
                filename: source.lastPathComponent, file: file, model: model,
                cleanup: review.cleanup.mode == .disabled ? nil : review.cleanup.modelIdentifier
            ))
        } catch {
            pendingAudioImport = nil
            update(error.localizedDescription)
        }
    }

    package func answerAudioImport(_ token: String, confirm: Bool) async {
        guard let review = pendingAudioImport, review.id == UUID(uuidString: token) else { return }
        pendingAudioImport = nil
        guard confirm, !closed else { return }
        let models = DesktopHostModels.all
        guard !busy, recording == nil, models.indices.contains(review.index),
              models[review.index].id == review.model, review.cleanup == (settings.postProcessing ?? .init()) else {
            update("Import settings or activity changed. Choose the file again.")
            return
        }
        defer { withExtendedLifetime(review) {} }
        await importAudio(path: review.file.path, modelIndex: review.index)
    }

    package func importAudio(path: String, modelIndex: Int) async {
        guard isReady, !busy, !closed, recording == nil,
              DesktopHostModels.all.indices.contains(modelIndex),
              !DesktopHostModels.isLive(DesktopHostModels.all[modelIndex].id),
              !DesktopHostModels.isLocalLive(DesktopHostModels.all[modelIndex].id) else { return }
        cancelOutput()
        guard selectModel(modelIndex) else { return }
        busy = true
        activeOperations += 1
        defer { busy = false; finishOperation() }
        do {
            try await playback.stopAndWait()
            guard !closed else { return }
            _ = try requireCredentialOrLocalModel(settings.model)
            try requireCloudSharing([
                DesktopHostCloudSharing.transcription(model: settings.model),
                DesktopHostCloudSharing.postProcessing(settings.postProcessing ?? .init())
            ])
            let localModel = beginLocalUse(settings.model) // Held across the save until transcription ends.
            defer { endLocalUse(localModel) }
            let source = URL(fileURLWithPath: path)
            try DesktopHostImport.validate(source)
            let id = UUID()
            let filename = id.uuidString + "." + source.pathExtension
            let destination = directory.appendingPathComponent("History").appendingPathComponent(filename)
            try FileManager.default.copyItem(at: source, to: destination)
            var record = DesktopRecordingStore.Record(id: id, audioFilename: filename, modelIdentifier: settings.model)
            record.languageIdentifier = settings.configuration?.language
            record.importedFile = true
            try await saveRecord(record)
            if closed {
                var cancelled = record
                cancelled.failure = "Import cancelled when the app closed. Audio retained."
                try await saveRecord(cancelled)
                return
            }
            // An import has no recording hotkey, so it never outputs automatically.
            await transcribe(record, duration: 0, output: nil)
        } catch { update(error.localizedDescription, state: 0) }
    }
}
