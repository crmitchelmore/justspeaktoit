import Foundation
import XCTest

/// Source-level distribution guards complement the behavioural SpeakCore tests
/// because the keyboard extension itself has no unit-test target.
final class KeyboardProfileGuardTests: XCTestCase {
    private var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func source(_ path: String) throws -> String {
        try String(contentsOf: repositoryRoot.appendingPathComponent(path), encoding: .utf8)
    }

    func testExtensionRoutesAppProfilesWithoutResolvingCredentials() throws {
        let model = try source("JustSpeakKeyboard/KeyboardViewModel.swift")
        let handoff = try source("JustSpeakKeyboard/KeyboardHandoffController.swift")

        XCTAssertTrue(model.contains("profileSelection.route == .appHandoff"))
        XCTAssertTrue(handoff.contains("profile: profile"))
        for keyboardSource in [model, handoff] {
            XCTAssertFalse(keyboardSource.contains("URLSession"))
            XCTAssertFalse(keyboardSource.lowercased().contains("apikey"))
        }
    }

    func testProfileMenuShowsRouteAndIsDisabledWhileBusy() throws {
        // The profile menu lives in the control row the root view composes.
        let controlRow = try source("JustSpeakKeyboard/KeyboardControlRow.swift")

        XCTAssertTrue(controlRow.contains("Menu {"))
        XCTAssertTrue(controlRow.contains("profile.route.displayName"))
        XCTAssertTrue(controlRow.contains("profile.keyboardName"))
        XCTAssertTrue(controlRow.contains("profile.transcriptionSummary"))
        XCTAssertTrue(controlRow.contains("model.selectProfile(profile.id)"))
        XCTAssertTrue(controlRow.contains(".disabled(surface.isBusy)"))
    }

    func testEveryOwningAppSettingPublishesAtItsMutationBoundary() throws {
        let settings = try source("Sources/SpeakiOS/Settings/AppSettings.swift")
        let coordinator = try source("Sources/SpeakiOS/Services/KeyboardInstantDictationCoordinator.swift")

        let derived = try source("Sources/SpeakiOS/Settings/AppSettings+Derived.swift")
        XCTAssertTrue(derived.contains("publishAppProfileSelection(configuration: configuration)"))
        XCTAssertTrue(derived.contains("publishKeyboardSelection(followModel: false)"))
        let models = ["selectedModel", "transcriptionMode", "batchTranscriptionModel"]
        for property in models + ["preferredLocaleIdentifier", "postProcessingEnabled", "postProcessingModel"] {
            guard let propertyRange = settings.range(of: "@Published public var \(property)") else {
                return XCTFail("Missing \(property)")
            }
            // Inspect this property only. A neighbouring didSet must not satisfy the guard.
            let observer = settings[propertyRange.upperBound...].components(separatedBy: "\n    }")[0]
            let publish = models.contains(property)
                ? "publishKeyboardSelection(followModel: \(property) != oldValue"
                : "publishKeyboardProfileSelection()"
            XCTAssertTrue(observer.contains(publish), "\(property) is not mirrored")
        }
        guard let languageRange = settings.range(of: "@Published public var preferredLocaleIdentifier") else {
            return XCTFail("Missing preferredLocaleIdentifier")
        }
        XCTAssertTrue(
            settings[languageRange.lowerBound...].prefix(700).contains("mirrorAppPreference"),
            "preferredLocaleIdentifier does not refresh the keyboard language ring"
        )
        XCTAssertTrue(coordinator.contains("AppSettings.shared.publishKeyboardProfileSelection()"))
    }
}
