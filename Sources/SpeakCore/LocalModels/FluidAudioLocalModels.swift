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
        case cohereTranscribe = "cohere-transcribe-03-2026"
        #if os(iOS)
        case cohereTranscribeNano = "cohere-transcribe-2.0-nano"
        #endif
    }

    public static let parakeetEOUID = "local/streaming/fluidaudio/parakeet-realtime-eou-120m"
    public static let parakeetEOU = LocalTranscriptionModel(
        id: parakeetEOUID,
        displayName: "Parakeet Realtime EOU 120M",
        modelName: "parakeet-realtime-eou-120m",
        engine: .fluidAudio,
        approximateSizeMB: 224,
        description: "Streams English speech on device. Words appear as you speak and may change as you continue.",
        tags: [.fast, .privacy],
        supportsLiveStreaming: true
    )

    public static let parakeetTDTv2ID = "local/fluidaudio/parakeet-tdt-v2"
    public static let parakeetTDTv3ID = "local/fluidaudio/parakeet-tdt-v3"
    public static let cohereTranscribeID = "local/fluidaudio/cohere-transcribe-03-2026"

    public static let cohereTranscribeNanoID = "local/fluidaudio/cohere-transcribe-2.0-nano"

    /// ISO 639-1 language codes supported by both Cohere checkpoints.
    public static let cohereSupportedLanguageCodes: Set<String> = [
        "en", "fr", "de", "es", "it", "pt", "nl", "pl", "el", "ar", "ja", "zh", "vi", "ko"
    ]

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

    public static let cohereTranscribe = LocalTranscriptionModel(
        id: cohereTranscribeID,
        displayName: "Cohere Transcribe (2B, 14 Languages)",
        modelName: ModelKind.cohereTranscribe.rawValue,
        engine: .fluidAudio,
        approximateSizeMB: 2100,
        description: "Cohere Transcribe 03-2026 (2B, INT8 hybrid Core ML / Apple Neural Engine). "
            + "High-accuracy offline transcription across 14 languages with ~130 MB resident RAM on ANE.",
        tags: [.quality],
        supportsLiveStreaming: false
    )

    #if os(iOS)
    public static let cohereTranscribeNano = LocalTranscriptionModel(
        id: cohereTranscribeNanoID,
        displayName: "Cohere Transcribe 2.0 Nano (450M)",
        modelName: ModelKind.cohereTranscribeNano.rawValue,
        engine: .fluidAudio,
        approximateSizeMB: 530,
        description: "Automatically detects 14 languages and transcribes on device after you stop recording.",
        tags: [.fast, .privacy],
        supportsLiveStreaming: false
    )
    #endif

    public static let allModels: [LocalTranscriptionModel] = {
        var models = [parakeetTDTv2, parakeetTDTv3]
        // Only the iOS adapter loads Nano's v3 encoder and v4 decoder.
        #if os(iOS)
        models.append(cohereTranscribeNano)
        #endif
        models.append(cohereTranscribe)
        return models
    }()

    public static func isCohere(_ modelID: String) -> Bool {
        modelID == cohereTranscribeID || modelID == cohereTranscribeNanoID
    }

    public static func kind(for modelID: String) -> ModelKind? {
        switch modelID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case parakeetTDTv2ID:
            return .parakeetTDTv2
        case parakeetTDTv3ID:
            return .parakeetTDTv3
        case cohereTranscribeID:
            return .cohereTranscribe
        #if os(iOS)
        case cohereTranscribeNanoID:
            return .cohereTranscribeNano
        #endif
        default:
            return nil
        }
    }

    /// Resolves a BCP-47 locale or ISO 639-1 language code to a Cohere-supported
    /// 2-letter language code, falling back to `"en"`.
    public static func resolvedCohereLanguageCode(for language: String?) -> String {
        supportedCohereLanguageCode(for: language) ?? "en"
    }

    /// Nano can detect the language if no supported locale was requested.
    public static func supportedCohereLanguageCode(for language: String?) -> String? {
        guard let raw = language?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let primary = raw
            .lowercased()
            .split(whereSeparator: { $0 == "-" || $0 == "_" })
            .first
            .map(String.init) ?? ""
        return cohereSupportedLanguageCodes.contains(primary) ? primary : nil
    }
}
