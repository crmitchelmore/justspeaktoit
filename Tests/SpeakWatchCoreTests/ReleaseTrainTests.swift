import XCTest
@testable import SpeakWatchCore

final class ReleaseTrainTests: XCTestCase {
    func testStablePersistenceNamesRemainCompatible() {
        XCTAssertEqual(ReleaseTrain.stable.supportDirectory, "SpeakApp")
        XCTAssertEqual(ReleaseTrain.stable.iosAppGroup, "group.com.justspeaktoit.ios")
        XCTAssertEqual(
            ReleaseTrain.stable.namespace("com.github.speakapp.credentials"), "com.github.speakapp.credentials"
        )
        XCTAssertEqual(ReleaseTrain.stable.feedURL, "https://just-speak-to-it.thinkplay.chatgpt.site/appcast.xml")
    }

    func testAlphaSeparatesEveryCatalogueNamespace() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Sources/SpeakCore/Resources/ReleaseTrains.json"))
        let catalogue = try JSONDecoder().decode([String: [String: String]].self, from: data)
        let stable = try XCTUnwrap(catalogue["stable"])
        let alpha = try XCTUnwrap(catalogue["alpha"])
        XCTAssertEqual(Set(stable.keys), Set(alpha.keys))
        for key in stable.keys {
            XCTAssertNotEqual(stable[key], alpha[key], "Shared namespace: \(key)")
            XCTAssertEqual(ReleaseTrain.alpha.value(key), alpha[key], "Generated catalogue drift: \(key)")
        }
        XCTAssertEqual(ReleaseTrain.alpha.deepLink("transcribe")?.scheme, "justspeaktoit-alpha")
        XCTAssertEqual(ReleaseTrain.alpha.cliExecutableName, "speak-alpha")
    }

    func testTransportRejectsCrossTrainAndAlphaRejectsLegacyPeers() {
        XCTAssertTrue(ReleaseTrain.stable.acceptsPeer(nil))
        XCTAssertTrue(ReleaseTrain.alpha.acceptsPeer(.alpha))
        XCTAssertFalse(ReleaseTrain.alpha.acceptsPeer(nil))
        XCTAssertFalse(ReleaseTrain.alpha.acceptsPeer(.stable))
        XCTAssertFalse(ReleaseTrain.stable.acceptsPeer(.alpha))
    }

    func testAlphaExtensionInfersSafeTrainWhenMetadataMissing() {
        XCTAssertEqual(
            ReleaseTrain.resolve(metadata: nil, bundleIdentifier: "com.justspeaktoit.ios.alpha.keyboard"), .alpha
        )
        XCTAssertEqual(ReleaseTrain.resolve(metadata: nil, bundleIdentifier: "com.justspeaktoit.ios"), .stable)
    }
}
