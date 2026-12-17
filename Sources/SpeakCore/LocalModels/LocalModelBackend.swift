import Foundation

/// A runtime family that executes downloaded local models. The set is open: a
/// platform gains a runtime only with its native implementation.
public struct LocalModelRuntime: RawRepresentable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    /// WhisperKit, executing Whisper compiled to Core ML in process.
    public static let whisperKit = LocalModelRuntime(rawValue: "whisperkit")
    /// FluidAudio, executing Parakeet TDT and Cohere Transcribe Core ML models in process.
    public static let fluidAudio = LocalModelRuntime(rawValue: "fluidaudio")
    /// sherpa-onnx transducer recognisers.
    public static let sherpaOnnx = LocalModelRuntime(rawValue: "sherpa-onnx")
    /// llama.cpp language models.
    public static let llamaCpp = LocalModelRuntime(rawValue: "llama.cpp")
    /// whisper.cpp, executing Whisper (CPU or Vulkan) and Parakeet TDT (CPU) in process.
    public static let whisperCpp = LocalModelRuntime(rawValue: "whisper.cpp")
    /// transcribe.cpp, executing Cohere Transcribe on the CPU.
    public static let transcribeCpp = LocalModelRuntime(rawValue: "transcribe.cpp")
    /// Fermion's external MLX runtime for Phonon on Apple silicon.
    public static let fermion = LocalModelRuntime(rawValue: "fermion")
}

/// The on-disk artefact format a runtime loads.
public struct LocalModelArtifactFormat: RawRepresentable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public static let coreML = LocalModelArtifactFormat(rawValue: "coreml")
    public static let onnx = LocalModelArtifactFormat(rawValue: "onnx")
    public static let gguf = LocalModelArtifactFormat(rawValue: "gguf")
    /// whisper.cpp's single-file GGML model format (`ggml-*.bin`).
    public static let ggml = LocalModelArtifactFormat(rawValue: "ggml")
    public static let fermion = LocalModelArtifactFormat(rawValue: "fermion")
}

/// What executing a downloaded model requires: a runtime and the artefact
/// format it loads.
///
/// Portable metadata does not make an artefact portable. Core ML Whisper
/// weights still need a Core ML runtime, even though their catalogue entries
/// compile on every platform.
public struct LocalModelBackend: Hashable, Sendable {
    public let runtime: LocalModelRuntime
    public let artifactFormat: LocalModelArtifactFormat

    public init(runtime: LocalModelRuntime, artifactFormat: LocalModelArtifactFormat) {
        self.runtime = runtime
        self.artifactFormat = artifactFormat
    }

    public static let whisperKitCoreML = LocalModelBackend(runtime: .whisperKit, artifactFormat: .coreML)
    public static let fluidAudioCoreML = LocalModelBackend(runtime: .fluidAudio, artifactFormat: .coreML)
    public static let sherpaOnnx = LocalModelBackend(runtime: .sherpaOnnx, artifactFormat: .onnx)
    public static let llamaCppGGUF = LocalModelBackend(runtime: .llamaCpp, artifactFormat: .gguf)
    public static let whisperCppGGML = LocalModelBackend(runtime: .whisperCpp, artifactFormat: .ggml)
    public static let transcribeCppGGUF = LocalModelBackend(runtime: .transcribeCpp, artifactFormat: .gguf)
    public static let phononFermion = LocalModelBackend(runtime: .fermion, artifactFormat: .fermion)
}

/// A downloaded local model and the backends that can execute it.
public protocol DownloadedLocalModel {
    /// The primary backend; `nil` when no backend can execute the model.
    var backend: LocalModelBackend? { get }
    /// Every backend with a qualified artefact for this model. Most entries
    /// have exactly one; qualified ASR entries also have pinned GGML or GGUF
    /// weights. Defaults to `backend`.
    var backends: Set<LocalModelBackend> { get }
}

public extension DownloadedLocalModel {
    var backends: Set<LocalModelBackend> {
        backend.map { [$0] } ?? []
    }
}

extension LocalTranscriptionModel: DownloadedLocalModel {
    /// Each admitted engine keeps its actual runtime and artefact format.
    public var backend: LocalModelBackend? {
        switch engine {
        case .whisperKit: return .whisperKitCoreML
        case .fluidAudio: return .fluidAudioCoreML
        case .phonon: return .phononFermion
        default: return nil
        }
    }

    /// A second route requires a pin for the same catalogue ID and engine.
    /// Imported Core ML models never gain a GGML route by sharing a name.
    public var backends: Set<LocalModelBackend> {
        var result: Set<LocalModelBackend> = backend.map { [$0] } ?? []
        if let pin = WhisperCppModels.model(forCatalogueID: id),
           engine == (pin.decoder == .whisper ? .whisperKit : .fluidAudio) {
            result.insert(pin.backend)
        }
        return result
    }
}

extension LocalStreamingModelSource: DownloadedLocalModel {}

extension LocalPostProcessingModel: DownloadedLocalModel {}

/// The downloaded-model backends a host has actually implemented.
///
/// Hosts project the shared catalogues through this value, so an entry appears
/// only where both its runtime and its artefact format are implemented. A
/// catalogue listing, an identifier prefix or a decodable record is never a
/// capability claim.
public struct LocalModelHostSupport: Equatable, Sendable {
    public let backends: Set<LocalModelBackend>

    public init(backends: Set<LocalModelBackend>) {
        self.backends = backends
    }

    /// A host with no local runtime.
    public static let unsupported = LocalModelHostSupport(backends: [])

    /// Windows runs GGML Whisper and Parakeet through whisper.cpp, and the pinned
    /// Cohere GGUF through transcribe.cpp. Imports remain standard Whisper only.
    /// Whether the runtime DLLs are present is a separate runtime check.
    public static let windows = LocalModelHostSupport(backends: [.whisperCppGGML, .transcribeCppGGUF])

    /// Linux builds both libraries from the same pins as Windows.
    public static let linux = LocalModelHostSupport(backends: windows.backends)

    /// iOS and iPadOS run WhisperKit's Core ML models in process, for batch
    /// transcription of completed recordings. The downloads are model weights
    /// (data), never code, so they are allowed by App Store guideline 2.5.2.
    /// sherpa-onnx, whisper.cpp and llama.cpp would need a runtime compiled into
    /// the app, and Fermion spawns an executable, so none of them run here.
    /// Larger models also need a recent device with enough memory, which the
    /// host reports as advice rather than hiding the entry.
    public static let iOS = LocalModelHostSupport(backends: [.whisperKitCoreML, .fluidAudioCoreML])

    /// macOS runs WhisperKit's Core ML models in process on every channel.
    /// sherpa-onnx, llama.cpp and Fermion install or spawn executables, which only
    /// Developer ID builds may do; SpeakApp applies the same rule at compile
    /// time through `APP_STORE`.
    public static func macOS(channel: DistributionChannel) -> LocalModelHostSupport {
        #if os(macOS) && arch(arm64)
        macOS(channel: channel, isAppleSilicon: true)
        #else
        macOS(channel: channel, isAppleSilicon: false)
        #endif
    }

    /// Explicit architecture also supports truthful projections of another host.
    public static func macOS(channel: DistributionChannel, isAppleSilicon: Bool) -> LocalModelHostSupport {
        var backends: Set<LocalModelBackend> = []
        if channel.supportsDownloadedCoreMLModels {
            backends.insert(.whisperKitCoreML)
            backends.insert(.fluidAudioCoreML)
        }
        if channel.supportsExternalLocalModelRuntime {
            backends.insert(.sherpaOnnx)
            backends.insert(.llamaCppGGUF)
        }
        if PhononLocalModels.isSupported(channel: channel, isAppleSilicon: isAppleSilicon) {
            backends.insert(.phononFermion)
        }
        return LocalModelHostSupport(backends: backends)
    }

    public func canExecute(_ backend: LocalModelBackend?) -> Bool {
        guard let backend else { return false }
        return backends.contains(backend)
    }

    /// Whether any qualified artefact of `model` runs on this host.
    public func canExecute<Model: DownloadedLocalModel>(model: Model) -> Bool {
        !backends.isDisjoint(with: model.backends)
    }

    /// The backend this host uses for `model`: the model's primary backend
    /// when the host runs it, otherwise another qualified one.
    public func preferredBackend<Model: DownloadedLocalModel>(for model: Model) -> LocalModelBackend? {
        if let primary = model.backend, backends.contains(primary) { return primary }
        return model.backends.intersection(backends).sorted { $0.runtime.rawValue < $1.runtime.rawValue }.first
    }

    /// The entries of `models` this host can execute, in their original order.
    public func executableModels<Model: DownloadedLocalModel>(in models: [Model]) -> [Model] {
        models.filter { canExecute(model: $0) }
    }
}
