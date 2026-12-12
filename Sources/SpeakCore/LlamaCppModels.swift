import Foundation

/// A `ModelCatalog.localPostProcessing` entry that a bundled llama.cpp is
/// qualified to serve, with its GGUF weights pinned by exact bytes.
///
/// This is not a second model list. Every entry names an existing catalogue
/// identifier (the one saved in settings, profiles and History) and adds only
/// what a host that downloads by pin needs: the immutable Hugging Face
/// revision, byte count, SHA-256 and licence of the catalogue's file.
public struct LlamaCppModel: Hashable, Sendable {
    /// The shared `ModelCatalog.localPostProcessing` identifier.
    public let catalogueID: String
    public let displayName: String
    public let summary: String
    public let repository: String
    public let revision: String
    public let artifact: LocalModelFileArtifact

    public var backend: LocalModelBackend { .llamaCppGGUF }

    /// The desktop hosts' digest identity for the same weights
    /// (`HuggingFaceGGUFModel.storageIdentifier`).
    public var storageIdentifier: String { "local/llamacpp/sha256/" + artifact.sha256 }
}

/// Pinned GGUF weights for the recommended local cleanup models.
///
/// Qualification rule: an entry is listed only for a `localPostProcessing`
/// model, using that entry's repository and filename at a pinned revision,
/// with the file's Hugging Face LFS byte count and SHA-256. Desktop hosts
/// resolve the same files through `HuggingFaceGGUFModel` metadata at run time;
/// Android cannot, so it downloads exactly these pins
/// (`LlamaCppAndroidExport`). Changing a pin means a new revision, size and
/// digest together, and fresh device checks.
public enum LlamaCppModels {
    /// The iOS CPU runtime has dedicated non-thinking prompts for these
    /// architectures. Keep other hosts on their qualified pins until their
    /// adapters support the same chat templates. Existing downloads keep
    /// their original IDs, paths and hashes on every host.
    static let iosUpgrades: [Upgrade] = {
        #if os(iOS)
        [
            Upgrade(
                slug: "qwen3.5-0.8b", name: "Qwen3.5-0.8B", title: "Qwen3.5 0.8B Q4",
                summary: "Compact on-device cleanup for short transcripts.",
                revision: "6ab461498e2023f6e3c1baea90a8f0fe38ab64d0", bytes: 532_517_120,
                sha256: "bd258782e35f7f458f8aced1adc053e6e92e89bc735ba3be89d38a06121dc517"
            ),
            Upgrade(
                slug: "qwen3.5-2b", name: "Qwen3.5-2B", title: "Qwen3.5 2B Q4",
                summary: "A larger Qwen model for detailed cleanup instructions.",
                revision: "f6d5376be1edb4d416d56da11e5397a961aca8ae", bytes: 1_280_835_840,
                sha256: "aaf42c8b7c3cab2bf3d69c355048d4a0ee9973d48f16c731c0520ee914699223",
                minimumGiB: 5
            ),
            Upgrade(
                slug: "smollm3-3b", name: "SmolLM3-3B", title: "SmolLM3 3B Q4",
                summary: "Multilingual cleanup. The largest download, with higher memory use.",
                revision: "a7bc17204c8a326d6bd6e466e076959eddae2025", bytes: 1_915_306_528,
                sha256: "4de907d2d388a5508fb7cb443a06effe14cce3518b0a78d3bdd9e74d9edce989",
                minimumGiB: 7
            )
        ]
        #else
        []
        #endif
    }()

    struct Upgrade {
        let entry: LocalPostProcessingModel
        let pin: Pin
        let minimumBytes: Int64?

        init(
            slug: String, name: String, title: String, summary: String, revision: String,
            bytes: Int64, sha256: String, minimumGiB: Int64? = nil
        ) {
            let identifier = "local/post-processing/\(slug)-q4"
            entry = LocalPostProcessingModel(
                id: identifier, displayName: title, repoID: "unsloth/\(name)-GGUF",
                filename: "\(name)-Q4_K_M.gguf", approximateSizeMB: Int(bytes / 1_000_000),
                description: summary
            )
            pin = Pin(catalogueID: identifier, revision: revision, bytes: bytes, sha256: sha256)
            minimumBytes = minimumGiB.map { $0 << 30 }
        }
    }

    /// In catalogue order.
    public static let all: [LlamaCppModel] = (iosUpgrades.map(\.pin) + [
        Pin(catalogueID: "local/post-processing/qwen3-1.7b-q4",
            revision: "d7f544eead698dbd1f15126ef60b45a1e1933222", bytes: 1_107_409_472,
            sha256: "b139949c5bd74937ad8ed8c8cf3d9ffb1e99c866c823204dc42c0d91fa181897"),
        Pin(catalogueID: "local/post-processing/qwen3-0.6b-q4",
            revision: "50968a4468ef4233ed78cd7c3de230dd1d61a56b", bytes: 396_705_472,
            sha256: "ac2d97712095a558e31573f62f466a3f9d93990898b0ec79d7c974c1780d524a"),
        Pin(catalogueID: "local/post-processing/smollm2-360m-instruct-q4",
            revision: "7be6f65f1db715fe5dc5a4634c0d459b4eed42ec", bytes: 270_590_880,
            sha256: "2fa3f013dcdd7b99f9b237717fa0b12d75bbb89984cc1274be1471a465bac9c2")
    ]).compactMap(model)

    public static func model(forCatalogueID identifier: String) -> LlamaCppModel? {
        let lowered = identifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return all.first { $0.catalogueID == lowered }
    }

    /// All pinned Qwen and SmolLM weights are Apache-2.0.
    static let license = "Apache-2.0"

    struct Pin {
        let catalogueID: String
        let revision: String
        let bytes: Int64
        let sha256: String
    }

    /// Nil only when the pin names no catalogue entry, which the parity tests reject.
    static func model(_ pin: Pin) -> LlamaCppModel? {
        guard let entry = ModelCatalog.localPostProcessing.first(where: { $0.id == pin.catalogueID }),
              let url = URL(string: "https://huggingface.co/\(entry.repoID)/resolve/\(pin.revision)/\(entry.filename)")
        else {
            return nil
        }
        return LlamaCppModel(
            catalogueID: entry.id, displayName: entry.displayName, summary: entry.description,
            repository: entry.repoID, revision: pin.revision,
            artifact: LocalModelFileArtifact(
                url: url, filename: entry.filename, byteCount: pin.bytes, sha256: pin.sha256, license: license,
                provenance: "Hugging Face \(entry.repoID) @ \(pin.revision), LFS SHA-256 \(pin.sha256)"
            )
        )
    }
}
