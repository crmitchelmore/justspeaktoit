import Foundation
import XCTest
@testable import SpeakCore

/// Desktop ASR artefacts extend the shared catalogue; they never form a second
/// model list. These invariants make a new catalogue entry or a new pin fail
/// here until both sides agree.
final class WhisperCppModelsTests: XCTestCase {
    func testEveryPinnedModelIsASharedCatalogueEntryInCatalogueOrder() {
        let catalogue = ModelCatalog.localTranscription.map(\.id)
        let pinned = WhisperCppModels.all.map(\.catalogueID)
        XCTAssertEqual(Set(pinned).count, pinned.count, "One pin per catalogue entry")
        XCTAssertTrue(Set(pinned).isSubset(of: Set(catalogue)))
        XCTAssertEqual(pinned, catalogue.filter { pinned.contains($0) }, "Pins follow catalogue order")
        for model in WhisperCppModels.all {
            let entry = ModelCatalog.localTranscription.first { $0.id == model.catalogueID }
            XCTAssertEqual(entry?.engine, model.decoder == .whisper ? .whisperKit : .fluidAudio)
        }
    }

    func testQualifiedSetIsExplicit() {
        // Distilled checkpoints have no upstream whisper.cpp weights of the
        // same checkpoint (turbo) or no chunked decoding in whisper.cpp; adding
        // one must be a deliberate, reviewed change to this list.
        XCTAssertEqual(WhisperCppModels.all.map(\.catalogueID), [
            "local/whisperkit/tiny", "local/whisperkit/base", "local/whisperkit/small",
            "local/whisperkit/large-v3-turbo",
            FluidAudioLocalModels.parakeetTDTv2ID, FluidAudioLocalModels.parakeetTDTv3ID,
            FluidAudioLocalModels.cohereTranscribeID
        ])
        XCTAssertNil(WhisperCppModels.model(forCatalogueID: "local/whisperkit/distil-large-v3"))
        XCTAssertNil(WhisperCppModels.model(forCatalogueID: "local/whisperkit/distil-large-v3-turbo"))
    }

    func testArtefactsArePinnedByRevisionSizeAndDigest() {
        for model in WhisperCppModels.all {
            XCTAssertTrue(HuggingFaceWhisperModel.isHex(model.revision, count: 40))
            let artifact = model.artifact
            XCTAssertEqual(artifact.url.scheme, "https")
            XCTAssertEqual(artifact.url.host, "huggingface.co")
            XCTAssertEqual(
                artifact.url.absoluteString,
                "https://huggingface.co/\(model.repository)/resolve/\(model.revision)/\(artifact.filename)"
            )
            XCTAssertEqual(artifact.url.lastPathComponent, artifact.filename)
            if model.decoder == .cohereTranscribe {
                XCTAssertTrue(artifact.filename.hasSuffix(".gguf"))
                XCTAssertEqual(artifact.license, "Apache-2.0")
                XCTAssertEqual(model.backend, .transcribeCppGGUF)
            } else {
                XCTAssertTrue(artifact.filename.hasPrefix("ggml-") && artifact.filename.hasSuffix(".bin"))
                XCTAssertEqual(artifact.license, model.decoder == .whisper ? "MIT" : "CC-BY-4.0")
                XCTAssertEqual(model.backend, .whisperCppGGML)
            }
            XCTAssertTrue(artifact.sha256.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil)
            XCTAssertGreaterThan(artifact.byteCount, 10_000_000)
            XCTAssertTrue(artifact.allowedHosts.contains("huggingface.co"))
            XCTAssertFalse(model.displayName.contains("WhisperKit"), "A whisper.cpp host does not run WhisperKit")
        }
        XCTAssertEqual(Set(WhisperCppModels.all.map(\.artifact.sha256)).count, WhisperCppModels.all.count)
    }

    func testCatalogueEntriesGainADesktopBackendOnlyThroughAPin() {
        let mac = LocalModelHostSupport.macOS(channel: .appStore)
        let directAppleSilicon = LocalModelHostSupport.macOS(channel: .direct, isAppleSilicon: true)
        for entry in ModelCatalog.localTranscription {
            let pin = WhisperCppModels.model(forCatalogueID: entry.id)
            XCTAssertEqual(entry.backends.contains(.whisperCppGGML), pin?.backend == .whisperCppGGML, entry.id)
            XCTAssertEqual(entry.backends.contains(.transcribeCppGGUF), pin?.backend == .transcribeCppGGUF, entry.id)
            switch entry.engine {
            case .whisperKit:
                XCTAssertEqual(entry.backend, .whisperKitCoreML, "The Whisper primary backend is unchanged")
                XCTAssertEqual(mac.preferredBackend(for: entry), .whisperKitCoreML)
            case .fluidAudio:
                XCTAssertEqual(entry.backend, .fluidAudioCoreML)
                if entry.id == FluidAudioLocalModels.cohereTranscribeID {
                    XCTAssertEqual(entry.backends, [.fluidAudioCoreML, .transcribeCppGGUF])
                } else if entry.id == FluidAudioLocalModels.parakeetTDTv2ID ||
                            entry.id == FluidAudioLocalModels.parakeetTDTv3ID {
                    XCTAssertEqual(entry.backends, [.fluidAudioCoreML, .whisperCppGGML])
                } else {
                    XCTAssertEqual(entry.backends, [.fluidAudioCoreML])
                }
                XCTAssertEqual(mac.preferredBackend(for: entry), .fluidAudioCoreML)
            case .phonon:
                XCTAssertNil(pin, "Phonon cannot gain a desktop ASR route")
                XCTAssertEqual(entry.backend, .phononFermion)
                XCTAssertEqual(entry.backends, [.phononFermion])
                XCTAssertEqual(directAppleSilicon.preferredBackend(for: entry), .phononFermion)
                XCTAssertNil(mac.preferredBackend(for: entry), "Fermion is unavailable in App Store builds")
            default:
                XCTFail("Unqualified canonical engine: \(entry.engine)")
            }
        }
    }

    func testLookupTrimsAndIgnoresCase() {
        XCTAssertEqual(WhisperCppModels.model(forCatalogueID: " LOCAL/WhisperKit/Base ")?.displayName, "Whisper Base")
        XCTAssertNil(WhisperCppModels.model(forCatalogueID: "local/whisperkit/huggingface/x/y"))
    }
}
