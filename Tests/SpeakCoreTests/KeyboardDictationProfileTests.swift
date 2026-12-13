import XCTest

@testable import SpeakCore

final class KeyboardDictationProfileTests: XCTestCase {
    func testCatalogueOffersLocalAndExactAppModeWithinTwoTaps() {
        let selection = makeSelection()

        XCTAssertEqual(
            selection.availableProfiles.map(\.id),
            [KeyboardDictationProfileCatalog.directIdentifier, KeyboardDictationProfileCatalog.appIdentifier]
        )
        XCTAssertLessThanOrEqual(
            selection.availableProfiles.count - 1,
            KeyboardDictationProfileCatalog.maxCycleTaps
        )
        XCTAssertEqual(selection.selectedIdentifier, KeyboardDictationProfileCatalog.appIdentifier)
        XCTAssertEqual(selection.nextQuickIdentifier, KeyboardDictationProfileCatalog.directIdentifier)
    }

    func testProfileLabels_distinguishMicrophoneOwnerFromModelLocation() {
        let app = makeSelection()
        XCTAssertEqual(app.chipLabel, "Model")
        XCTAssertEqual(app.selectedProfile.transcriptionSummary, "Cloud · Batch · Cloud polish")
        XCTAssertFalse(app.displayName.hasPrefix("App:"))
        let apple = app.selecting("direct-apple-speech")
        XCTAssertEqual(apple.chipLabel, "Apple")
        XCTAssertEqual(apple.displayName, "Apple Speech only")
        XCTAssertEqual(apple.selectedProfile.transcriptionSummary, "On device · Streaming")
        XCTAssertFalse(apple.selectedProfile.polishes)
        XCTAssertEqual(apple.nextQuickIdentifier, "app-current-mode")
        XCTAssertTrue(app.availableProfiles.allSatisfy {
            $0.chipLabel.count <= KeyboardDictationProfileCatalog.maxChipLabelLength
        })
    }

    func testDownloadedProfiles_showModelAndModeAndDiscloseCloudPolishSeparately() {
        for (model, mode, description) in [
            (FluidAudioLocalModels.parakeetEOU, KeyboardDictationTranscriptionMode.streaming, "On device · Streaming"),
            (FluidAudioLocalModels.parakeetTDTv3, .batch, "On device · Batch")
        ] {
            let selection = KeyboardDictationProfileCatalog.selection(for: KeyboardAppProfileConfiguration(
                transcriptionMode: mode, transcriptionModelIdentifier: model.id,
                languageIdentifier: "en_GB", postProcessingEnabled: true,
                postProcessingModelIdentifier: "openai/gpt-5-mini"
            ))
            XCTAssertEqual(selection.displayName, model.displayName)
            XCTAssertEqual(selection.chipLabel, "Model")
            XCTAssertEqual(selection.selectedProfile.transcriptionSummary, description + " · Cloud polish")
        }
    }

    func testOldLabels_areUpdatedWithoutReplacingTheStoredSelection() throws {
        let profile = KeyboardDictationProfileOption(
            id: "app-current-mode", displayName: "App: Old name", chipLabel: "App",
            route: .appHandoff, transcriptionMode: .batch,
            transcriptionModelIdentifier: FluidAudioLocalModels.parakeetTDTv3ID,
            languageIdentifier: "en_GB", postProcessingEnabled: false
        )
        let old = KeyboardProfileSelection(
            selectedIdentifier: profile.id, availableProfiles: [profile], defaultIdentifier: profile.id,
            catalogueRevision: 1, catalogueModifiedAt: .distantPast
        )
        let decoded = try JSONDecoder().decode(KeyboardProfileSelection.self, from: JSONEncoder().encode(old))
        XCTAssertEqual(decoded.selectedProfile, profile)
        XCTAssertEqual(decoded.chipLabel, "Model")
        XCTAssertEqual(decoded.displayName, FluidAudioLocalModels.parakeetTDTv3.displayName)
    }

    func testAppProjectionPreservesExecutionConfigurationWithoutCredentials() throws {
        let selection = makeSelection()
        let profile = selection.selectedProfile

        XCTAssertEqual(profile.route, .appHandoff)
        XCTAssertEqual(profile.transcriptionMode, .batch)
        XCTAssertEqual(profile.transcriptionModelIdentifier, "openai/gpt-transcribe")
        XCTAssertEqual(profile.languageIdentifier, "en_GB")
        XCTAssertTrue(profile.postProcessingEnabled)
        XCTAssertEqual(profile.postProcessingModelIdentifier, "openai/gpt-5-mini")

        let encoded = try XCTUnwrap(String(data: JSONEncoder().encode(selection), encoding: .utf8))
        let lowercased = encoded.lowercased()
        XCTAssertFalse(lowercased.contains("apikey"))
        XCTAssertFalse(lowercased.contains("secret"))
        XCTAssertFalse(lowercased.contains("token"))
        XCTAssertFalse(lowercased.contains("prompt"))
    }

    func testLocalModeStaysAvailableWithoutFoundationModels() {
        let selection = makeSelection(postProcessingModel: AppleLocalModels.foundationModelID)
        let local = selection.availableProfiles[0]

        XCTAssertEqual(local.route, .directAppleSpeech)
        XCTAssertFalse(local.polishes)
        XCTAssertEqual(local.transcriptionModelIdentifier, AppleLocalModels.legacySpeechModelID)
        XCTAssertEqual(selection.availableProfiles[1].route, .appHandoff)
    }

    func testRetiredSelectionFallsBackToAppDefault() {
        let selection = KeyboardDictationProfileCatalog.selection(
            for: configuration,
            selectedIdentifier: "retired-profile"
        )

        XCTAssertEqual(selection.selectedIdentifier, KeyboardDictationProfileCatalog.appIdentifier)
        XCTAssertEqual(selection.selectedProfile.route, .appHandoff)
    }

    func testSelectionRoundTripsWithCatalogueRevision() throws {
        let selection = makeSelection().selecting(KeyboardDictationProfileCatalog.directIdentifier)
        let decoded = try JSONDecoder().decode(
            KeyboardProfileSelection.self,
            from: JSONEncoder().encode(selection)
        )

        XCTAssertEqual(decoded, selection)
        XCTAssertEqual(decoded.selectedProfile.route, .directAppleSpeech)
    }

    /// Issue #661: the menu must not show an unavailable App profile as if it would run.
    func testAppProfileCarriesUnavailabilityThroughTheAppGroupProjection() throws {
        var unavailable = configuration
        unavailable.availability = TranscriptionModelAvailability(
            status: .missingCredential, providerName: "Azure Speech"
        )
        let selection = KeyboardDictationProfileCatalog.selection(for: unavailable)
        let decoded = try JSONDecoder().decode(
            KeyboardProfileSelection.self, from: JSONEncoder().encode(selection)
        )

        XCTAssertFalse(decoded.selectedProfile.isAvailable)
        XCTAssertEqual(decoded.selectedProfile.unavailableNote, "Unavailable: Azure Speech API key not set")
        XCTAssertTrue(decoded.availableProfiles[0].isAvailable, "Apple Speech needs no key")
        XCTAssertNil(decoded.availableProfiles[0].unavailableNote)
        XCTAssertTrue(KeyboardDictationProfileCatalog.selection(for: configuration).selectedProfile.isAvailable)
    }

    func testProfileWrittenBeforeAvailabilityExistedDecodesAsAvailable() throws {
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(makeSelection().selectedProfile))
                as? [String: Any]
        )
        object.removeValue(forKey: "availability")
        let decoded = try JSONDecoder().decode(
            KeyboardDictationProfileOption.self, from: JSONSerialization.data(withJSONObject: object)
        )

        XCTAssertNil(decoded.availability)
        XCTAssertTrue(decoded.isAvailable)
    }

    private var configuration: KeyboardAppProfileConfiguration {
        KeyboardAppProfileConfiguration(
            transcriptionMode: .batch,
            transcriptionModelIdentifier: "openai/gpt-transcribe",
            languageIdentifier: "en_GB",
            postProcessingEnabled: true,
            postProcessingModelIdentifier: "openai/gpt-5-mini"
        )
    }

    private func makeSelection(postProcessingModel: String = "openai/gpt-5-mini") -> KeyboardProfileSelection {
        KeyboardDictationProfileCatalog.selection(
            for: KeyboardAppProfileConfiguration(
                transcriptionMode: .batch,
                transcriptionModelIdentifier: "openai/gpt-transcribe",
                languageIdentifier: "en_GB",
                postProcessingEnabled: true,
                postProcessingModelIdentifier: postProcessingModel
            ),
            revision: 7,
            modifiedAt: Date(timeIntervalSince1970: 1_000)
        )
    }
}
