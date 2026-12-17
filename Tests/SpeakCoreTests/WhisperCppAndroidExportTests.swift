import Foundation
import XCTest

@testable import SpeakCore

/// Android's Downloaded models list reads a committed JSON asset; this keeps it identical to
/// `WhisperCppModels`.
final class WhisperCppAndroidExportTests: XCTestCase {
    private var assetURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("android/app/src/main/assets/whisper_models.json")
    }

    func testAndroidAssetMatchesPins() throws {
        let expected = try WhisperCppAndroidExport.json()
        if ProcessInfo.processInfo.environment["UPDATE_WHISPER_MODELS_ANDROID"] == "1" {
            try expected.write(to: assetURL)
        }
        let committed = try Data(contentsOf: assetURL)
        XCTAssertEqual(
            committed, expected,
            "android/app/src/main/assets/whisper_models.json is stale. Regenerate with "
                + "scripts/update-android-assets"
        )
    }

    func testEveryPinIsExportedOnceWithItsIntegrityFields() throws {
        let object = try JSONSerialization.jsonObject(with: WhisperCppAndroidExport.json()) as? [String: Any]
        XCTAssertEqual(object?["version"] as? Int, 3)
        let models = try XCTUnwrap(object?["models"] as? [[String: Any]])
        XCTAssertEqual(models.compactMap { $0["catalogId"] as? String }, WhisperCppModels.all.map(\.catalogueID))
        for (model, pin) in zip(models, WhisperCppModels.all) {
            XCTAssertEqual(model["decoder"] as? String, pin.decoder.rawValue)
            XCTAssertEqual(model["nativeID"] as? Int32, pin.decoder.nativeID)
            if pin.decoder == .cohereTranscribe {
                let languages = try XCTUnwrap(model["supportedLanguageCodes"] as? [String])
                XCTAssertEqual(Set(languages), FluidAudioLocalModels.cohereSupportedLanguageCodes)
                let fallback = FluidAudioLocalModels.resolvedCohereLanguageCode(for: nil)
                XCTAssertEqual(model["fallbackLanguage"] as? String, fallback)
            }
            XCTAssertEqual(model["repository"] as? String, pin.repository)
            XCTAssertEqual(model["revision"] as? String, pin.revision)
            XCTAssertEqual(model["url"] as? String, pin.artifact.url.absoluteString)
            XCTAssertEqual(model["sha256"] as? String, pin.artifact.sha256)
            XCTAssertEqual(model["bytes"] as? Int64, pin.artifact.byteCount)
            XCTAssertEqual(model["license"] as? String, pin.artifact.license)
            XCTAssertEqual(model["allowedHosts"] as? [String], [".hf.co", ".huggingface.co", "huggingface.co"])
        }
    }

    func testLargeV3TurboParakeetAndCohereNeedAMemoryFloor() {
        let gated = WhisperCppModels.all.filter {
            WhisperCppAndroidExport.minimumDeviceMemoryBytes(forCatalogueID: $0.catalogueID) != nil
        }
        XCTAssertEqual(gated.map(\.catalogueID), [
            "local/whisperkit/large-v3-turbo", FluidAudioLocalModels.parakeetTDTv2ID,
            FluidAudioLocalModels.parakeetTDTv3ID, FluidAudioLocalModels.cohereTranscribeID
        ])
        let floors = WhisperCppAndroidExport.memoryFloors.keys
        XCTAssertTrue(floors.allSatisfy { WhisperCppModels.model(forCatalogueID: $0) != nil })
    }
}
