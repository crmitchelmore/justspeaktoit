import Foundation

/// One downloadable model file qualified by its exact bytes. The URL is pinned
/// to an immutable revision; a file with another size or SHA-256 is a
/// different artefact, never a variant of this one.
public struct LocalModelFileArtifact: Hashable, Sendable {
    public let url: URL
    /// The installed file name. A plain basename, never a path.
    public let filename: String
    public let byteCount: Int64
    /// Lowercase hexadecimal SHA-256 of the file contents.
    public let sha256: String
    /// SPDX identifier of the weights' licence.
    public let license: String
    /// Where the weights come from, for notices and History provenance.
    public let provenance: String

    public init(url: URL, filename: String, byteCount: Int64, sha256: String, license: String, provenance: String) {
        self.url = url
        self.filename = filename
        self.byteCount = byteCount
        self.sha256 = sha256
        self.license = license
        self.provenance = provenance
    }

    /// Hosts a download of this artefact may be redirected to. Hugging Face
    /// serves pinned files from its own content hosts; integrity comes from
    /// the size and SHA-256, never from the host.
    public var allowedHosts: Set<String> {
        guard let host = url.host?.lowercased() else { return [] }
        if host == "huggingface.co" { return WhisperCppModels.huggingFaceHosts }
        return [host]
    }
}

/// A pinned single-file transcription model for desktop and Android.
///
/// This is not a second model list. Every entry names an existing
/// `ModelCatalog.localTranscription` identifier (the one saved in settings,
/// profiles and History) and adds the exact weights and decoder. The original
/// type name is kept for callers; Cohere uses transcribe.cpp, not whisper.cpp.
public struct WhisperCppModel: Hashable, Sendable {
    public enum Decoder: String, Sendable {
        case whisper
        case parakeetTDT
        case cohereTranscribe

        /// Native ABI shared by the C desktop adapters and Android JNI.
        public var nativeID: Int32 {
            switch self {
            case .whisper: 0
            case .parakeetTDT: 1
            case .cohereTranscribe: 2
            }
        }

        public var family: String {
            switch self {
            case .whisper: "whisper"
            case .parakeetTDT: "parakeet"
            case .cohereTranscribe: "cohere"
            }
        }
    }

    /// The shared `ModelCatalog.localTranscription` identifier.
    public let catalogueID: String
    /// Runtime-neutral name. The catalogue's display name names the Apple
    /// runtime (WhisperKit), which a whisper.cpp host does not run.
    public let displayName: String
    public let summary: String
    /// The GGML tensor type of the pinned weights, such as `f16` or `q5_0`.
    public let quantization: String
    public let multilingual: Bool
    public let decoder: Decoder
    public let repository: String
    public let revision: String
    public let artifact: LocalModelFileArtifact

    public var backend: LocalModelBackend {
        decoder == .cohereTranscribe ? .transcribeCppGGUF : .whisperCppGGML
    }
}

/// Pinned weights for in-process desktop and Android transcription.
///
/// Whisper uses the upstream project's conversions. Parakeet uses the TDT
/// decoder from the same runtime, with separately attributed Q8_0 conversions
/// of the NVIDIA checkpoints. Cohere uses a separate GGUF loader. The two distilled Whisper catalogue
/// entries are deliberately absent: there are no upstream whisper.cpp weights
/// for the distilled turbo checkpoint, and whisper.cpp documents that its
/// decoding of distilled checkpoints does not use their chunked long-form
/// algorithm, so they are not qualified. Adding an entry needs its catalogue
/// identifier, the upstream file's size and digest, and a Windows CI receipt.
public enum WhisperCppModels {
    /// Default source for the OpenAI Whisper weights.
    public static let repository = "ggerganov/whisper.cpp"
    public static let revision = "5359861c739e955e79d9a303bcbc70fb988958b1"

    /// Hugging Face redirects file downloads to regional content hosts that
    /// change over time (for example `us.aws.cdn.hf.co`), so its own domains
    /// are admitted with their subdomains (a leading dot).
    static let huggingFaceHosts: Set<String> = ["huggingface.co", ".huggingface.co", ".hf.co"]

    static let provenance = "OpenAI Whisper weights converted to GGML by the whisper.cpp project "
        + "(huggingface.co/\(repository) at revision \(revision))"

    /// In `ModelCatalog.localTranscription` order.
    public static let all: [WhisperCppModel] = [
        model(
            Pin(catalogueID: "local/whisperkit/tiny", displayName: "Whisper Tiny", file: "ggml-tiny.bin",
                quantization: "f16", bytes: 77_691_713,
                sha256: "be07e048e1e599ad46341c8d2a135645097a538221678b7acdd1b1919c6e1b21"),
            summary: "Smallest on-device Whisper model: fastest, lowest accuracy."
        ),
        model(
            Pin(catalogueID: "local/whisperkit/base", displayName: "Whisper Base", file: "ggml-base.bin",
                quantization: "f16", bytes: 147_951_465,
                sha256: "60ed5bc3dd14eea856493d334349b405782ddcaf0028d4b5df4088345fba2efe"),
            summary: "Balanced on-device Whisper model for everyday dictation."
        ),
        model(
            Pin(catalogueID: "local/whisperkit/small", displayName: "Whisper Small", file: "ggml-small.bin",
                quantization: "f16", bytes: 487_601_967,
                sha256: "1be3a9b2063867b937e64e2ec7483364a79917e157fa98c5d94b5c1fffea987b"),
            summary: "Higher-accuracy on-device Whisper model; fastest with a Vulkan GPU."
        ),
        model(
            Pin(catalogueID: "local/whisperkit/large-v3-turbo", displayName: "Whisper Large v3 Turbo",
                file: "ggml-large-v3-turbo-q5_0.bin", quantization: "q5_0", bytes: 574_041_195,
                sha256: "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2"),
            summary: "Near-Large accuracy, 5-bit quantised to about 550 MB. Recommended with a Vulkan GPU."
        ),
        parakeet(
            FluidAudioLocalModels.parakeetTDTv2, version: "v2",
            source: ("JoaoZaokk/parakeet-tdt-0.6b-v2-ggml", "873e1ee9a7e4871e407c77b2f413d8a5e8c0af17"),
            bytes: 658_909_748, sha256: "668e1daca59c7a7b0c5072624e5c4abf99b84b60cee29cf2d0c82f1c9b97baa2"
        ),
        parakeet(
            FluidAudioLocalModels.parakeetTDTv3, version: "v3",
            source: ("ggml-org/parakeet-GGUF", "35156454d1a39de06863303dd209fd2bed6ee079"),
            bytes: 668_757_119, sha256: "4d64e9e96c2792186d072fde0034df0ad670cf680a2f53069052ead827fd600e"
        ),
        cohereTranscribe()
    ]

    public static func model(forCatalogueID identifier: String) -> WhisperCppModel? {
        let lowered = identifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return all.first { $0.catalogueID == lowered }
    }

    private struct Pin {
        let catalogueID: String
        let displayName: String
        let file: String
        let quantization: String
        let bytes: Int64
        let sha256: String
    }

    private static func model(_ pin: Pin, summary: String) -> WhisperCppModel {
        // Pinned constants: the literal always forms a valid URL.
        let url = URL(string: "https://huggingface.co/\(repository)/resolve/\(revision)/\(pin.file)")!
        return WhisperCppModel(
            catalogueID: pin.catalogueID, displayName: pin.displayName, summary: summary,
            quantization: pin.quantization, multilingual: true, decoder: .whisper,
            repository: repository, revision: revision,
            artifact: LocalModelFileArtifact(
                url: url, filename: pin.file, byteCount: pin.bytes, sha256: pin.sha256, license: "MIT",
                provenance: provenance
            )
        )
    }

    private static func parakeet(
        _ entry: LocalTranscriptionModel, version: String,
        source: (repository: String, revision: String), bytes: Int64, sha256: String
    ) -> WhisperCppModel {
        let (repository, revision) = source
        let checkpoint = "parakeet-tdt-0.6b-\(version)"
        let filename = "ggml-\(checkpoint)-q8_0.bin"
        let multilingual = entry.id == FluidAudioLocalModels.parakeetTDTv3ID
        let language = multilingual ? "Detects 25 European languages." : "English only."
        return WhisperCppModel(
            catalogueID: entry.id, displayName: entry.displayName,
            summary: "\(language) Transcribes after Stop on the CPU. NVIDIA Parakeet, 8-bit (CC BY 4.0).",
            quantization: "q8_0", multilingual: multilingual, decoder: .parakeetTDT,
            repository: repository, revision: revision,
            artifact: LocalModelFileArtifact(
                url: URL(string: "https://huggingface.co/\(repository)/resolve/\(revision)/\(filename)")!,
                filename: filename, byteCount: bytes, sha256: sha256, license: "CC-BY-4.0",
                provenance: "NVIDIA (huggingface.co/nvidia/\(checkpoint), creativecommons.org/licenses/by/4.0/), "
                    + "converted to GGML Q8_0 by \(repository) at \(revision)"
            )
        )
    }

    private static func cohereTranscribe() -> WhisperCppModel {
        let entry = FluidAudioLocalModels.cohereTranscribe
        let repository = "handy-computer/\(entry.modelName)-gguf"
        let revision = "7353b6040bdc1be9e5a3823d99d5fe12afe88264"
        let filename = "\(entry.modelName)-Q4_K_M.gguf"
        return WhisperCppModel(
            catalogueID: entry.id, displayName: entry.displayName,
            summary: "Transcribes after Stop on the CPU. Choose a supported language; otherwise uses English. "
                + "Cohere Labs, 4-bit (Apache 2.0).",
            quantization: "q4_k_m", multilingual: true, decoder: .cohereTranscribe,
            repository: repository, revision: revision,
            artifact: LocalModelFileArtifact(
                url: URL(string: "https://huggingface.co/\(repository)/resolve/\(revision)/\(filename)")!,
                filename: filename, byteCount: 1_558_162_944,
                sha256: "0ea56826d8bd5d74b7143a4a04e022dc1bb75452cfae49d98b6acb0c1d16a1fb",
                license: "Apache-2.0",
                provenance: "Cohere Labs (huggingface.co/CohereLabs/\(entry.modelName)), "
                    + "converted to GGUF Q4_K_M by \(repository) at \(revision)"
            )
        )
    }
}
