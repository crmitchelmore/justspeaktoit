import Foundation

/// Portable catalogue definitions for in-process FluidAudio Core ML speech
/// recognition models (NVIDIA Parakeet TDT v2/v3 and Cohere Transcribe).
///
/// Both iOS and macOS project these entries through `LocalModelHostSupport`
/// when `LocalModelBackend.fluidAudioCoreML` is supported.
public enum FluidAudioLocalModels {
    public enum ModelKind: String, Equatable, Hashable, Sendable {
        case parakeetTDTv2 = "parakeet-tdt-v2"
        case parakeetTDTv3 = "parakeet-tdt-v3"
    }

    public static let parakeetTDTv2ID = "local/fluidaudio/parakeet-tdt-v2"
    public static let parakeetTDTv3ID = "local/fluidaudio/parakeet-tdt-v3"

    public static let parakeetTDTv2 = LocalTranscriptionModel(
        id: parakeetTDTv2ID,
        displayName: "Parakeet TDT v2 (English)",
        modelName: ModelKind.parakeetTDTv2.rawValue,
        engine: .fluidAudio,
        approximateSizeMB: 470,
        description: "NVIDIA Parakeet TDT 0.6B v2 running on Apple Neural Engine via Core ML. "
            + "Very fast English-only transcription with top accuracy (2.1% WER).",
        tags: [.fast, .quality, .leading],
        supportsLiveStreaming: false
    )

    public static let parakeetTDTv3 = LocalTranscriptionModel(
        id: parakeetTDTv3ID,
        displayName: "Parakeet TDT v3 (Multilingual)",
        modelName: ModelKind.parakeetTDTv3.rawValue,
        engine: .fluidAudio,
        approximateSizeMB: 490,
        description: "NVIDIA Parakeet TDT 0.6B v3 running on Apple Neural Engine via Core ML. "
            + "Fast multilingual transcription across 25 European languages.",
        tags: [.fast, .quality],
        supportsLiveStreaming: false
    )

    public static let allModels: [LocalTranscriptionModel] = [
        parakeetTDTv2,
        parakeetTDTv3
    ]

    public static func kind(for modelID: String) -> ModelKind? {
        switch modelID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case parakeetTDTv2ID:
            return .parakeetTDTv2
        case parakeetTDTv3ID:
            return .parakeetTDTv3
        default:
            return nil
        }
    }
}
