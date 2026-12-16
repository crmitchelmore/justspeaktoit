import Foundation
import SpeakCore

/// Transcription placement selection, owned by `AppSettings` so it is a
/// persisted, testable source of truth rather than settings-screen state.
extension AppSettings {
    enum TranscriptionLocation: String, CaseIterable, Identifiable {
        case remote
        case local

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .remote: return "Remote"
            case .local: return "Local"
            }
        }
    }

    enum RemoteTranscriptionMode: String, CaseIterable, Identifiable {
        case streaming
        case batch

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .streaming: return "Remote Streaming"
            case .batch: return "Remote Batch"
            }
        }
    }

    enum LocalTranscriptionSource: String, CaseIterable, Identifiable {
        case apple
        case downloaded

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .apple: return "Apple Speech"
            case .downloaded: return "Downloaded Model"
            }
        }
    }

    // MARK: - Derived state

    var isAppleOnDeviceTranscriptionSelected: Bool {
        transcriptionMode == .liveNative
            && ModelCatalog.isOnDeviceLiveTranscriptionModel(liveTranscriptionModel)
    }

    var isLocalTranscriptionSelected: Bool {
        transcriptionMode == .localModel || isAppleOnDeviceTranscriptionSelected
    }

    var isRemoteStreamingTranscriptionSelected: Bool {
        transcriptionMode == .liveNative && !isAppleOnDeviceTranscriptionSelected
    }

    var isStreamingTranscriptionSelected: Bool {
        transcriptionMode == .liveNative
            || (transcriptionMode == .localModel && localTranscriptionMode == .streaming)
    }

    /// The model the current transcription mode would run.
    var activeTranscriptionModelIdentifier: String {
        switch transcriptionMode {
        case .liveNative: return liveTranscriptionModel
        case .batchRemote: return batchTranscriptionModel
        case .localModel:
            return localTranscriptionMode == .streaming ? localStreamingModelSource : localTranscriptionModel
        }
    }

    /// The warning to show when system audio is recorded with a model that
    /// cannot label speakers, or nil when speaker labels will work (or are off).
    var systemAudioSpeakerLabelWarning: String? {
        let model = activeTranscriptionModelIdentifier
        guard identifySpeakersInSystemAudioEnabled, !SpeakerDiarization.supports(modelID: model) else { return nil }
        return SpeakerDiarization.unsupportedWarning(modelName: ModelCatalog.friendlyName(for: model))
    }

    var transcriptionLocation: TranscriptionLocation {
        isLocalTranscriptionSelected ? .local : .remote
    }

    var localTranscriptionSource: LocalTranscriptionSource {
        if isLocalTranscriptionSelected {
            return isAppleOnDeviceTranscriptionSelected ? .apple : .downloaded
        }
        return rememberedLocalTranscriptionSource
    }

    var remoteTranscriptionMode: RemoteTranscriptionMode {
        if isLocalTranscriptionSelected { return rememberedRemoteTranscriptionMode }
        return transcriptionMode == .batchRemote ? .batch : .streaming
    }

    // MARK: - Selection

    /// Switches between local and remote transcription, restoring whatever the
    /// user last chose on the side they are returning to. Defaults apply only
    /// when that side has no remembered selection.
    func selectTranscriptionLocation(_ location: TranscriptionLocation) {
        switch location {
        case .local:
            selectLocalTranscriptionSource(rememberedLocalTranscriptionSource)
        case .remote:
            selectRemoteTranscriptionMode(rememberedRemoteTranscriptionMode)
        }
    }

    func selectLocalTranscriptionSource(_ source: LocalTranscriptionSource) {
        rememberedLocalTranscriptionSource = source
        switch source {
        case .apple:
            liveTranscriptionModel = liveTranscriptionSelection.model(
                for: .onDevice,
                activeModel: liveTranscriptionModel
            )
            transcriptionMode = .liveNative
        case .downloaded:
            transcriptionMode = .localModel
        }
    }

    func selectRemoteTranscriptionMode(_ mode: RemoteTranscriptionMode) {
        rememberedRemoteTranscriptionMode = mode
        switch mode {
        case .streaming:
            liveTranscriptionModel = liveTranscriptionSelection.model(
                for: .remote,
                activeModel: liveTranscriptionModel
            )
            transcriptionMode = .liveNative
        case .batch:
            transcriptionMode = .batchRemote
        }
    }

    /// Repairs the remembered local source after a downloaded model is removed.
    /// A remote session stays remote; an active downloaded-local session falls
    /// back to Apple Speech when no installed replacement remains.
    func repairDownloadedTranscriptionSelection(fallbackModelID: String?) {
        if let fallbackModelID {
            localTranscriptionModel = fallbackModelID
            return
        }
        rememberedLocalTranscriptionSource = .apple
        guard transcriptionMode == .localModel else { return }
        selectLocalTranscriptionSource(.apple)
    }

    /// Removing the selected streaming source must leave batch mode with usable
    /// downloaded files, or return local transcription to Apple Speech.
    func repairDownloadedStreamingSelection(fallbackSourceID: String?, fallbackBatchModelID: String?) {
        if let fallbackSourceID {
            localStreamingModelSource = fallbackSourceID
            return
        }
        localStreamingModelSource = ""
        repairDownloadedTranscriptionSelection(fallbackModelID: fallbackBatchModelID)
        localTranscriptionMode = .batch
    }

    /// Batch and streaming rows share the same WhisperKit files. Repair both
    /// remembered IDs before deciding whether the selected mode needs to change.
    func repairRemovedWhisperKitSelection(
        modelID: String, streamingSourceID: String,
        fallbackBatchModelID: String?, fallbackStreamingSourceID: String?
    ) {
        let repairsBatch = localTranscriptionModel == modelID
        let repairsStreaming = localStreamingModelSource == streamingSourceID
        if repairsBatch, let fallbackBatchModelID {
            localTranscriptionModel = fallbackBatchModelID
        }
        if repairsStreaming {
            localStreamingModelSource = fallbackStreamingSourceID ?? ""
        }

        switch localTranscriptionMode {
        case .batch:
            guard repairsBatch, fallbackBatchModelID == nil else { return }
            if let fallbackStreamingSourceID {
                localStreamingModelSource = fallbackStreamingSourceID
                localTranscriptionMode = .streaming
            } else {
                repairDownloadedTranscriptionSelection(fallbackModelID: nil)
            }
        case .streaming:
            guard repairsStreaming, fallbackStreamingSourceID == nil else { return }
            repairDownloadedStreamingSelection(fallbackSourceID: nil, fallbackBatchModelID: fallbackBatchModelID)
        }
    }
}
