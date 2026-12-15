#if canImport(Darwin)
import XCTest
@testable import SpeakCore

final class KeyboardLocalDictationTests: XCTestCase {
    private typealias Route = KeyboardLocalDictation
    private let permitted = Route.Preferences(sessionsOnly: false, microphoneGranted: true, skipPolish: false)

    private func profile(
        _ id: String, mode: KeyboardDictationTranscriptionMode = .batch, polish: Bool = false
    ) -> KeyboardDictationProfileOption {
        KeyboardDictationProfileCatalog.selection(for: .init(
            transcriptionMode: mode, transcriptionModelIdentifier: id,
            languageIdentifier: "en-GB", postProcessingEnabled: polish,
            postProcessingModelIdentifier: polish ? "openai/gpt-5-mini" : nil
        )).selectedProfile
    }

    func testColdKeyboard_matchesOnlyImplementedModelAndModePairs() {
        let cases: [(KeyboardDictationProfileOption, Route.Decision)] = [
            (profile(AppleLocalModels.dictationTranscriberModelID, mode: .streaming), .keyboard(.apple)),
            (profile(AppleLocalModels.speechTranscriberModelID, mode: .streaming), .keyboard(.apple)),
            (profile(FluidAudioLocalModels.parakeetTDTv2ID), .keyboard(.parakeetV2)),
            (profile(FluidAudioLocalModels.parakeetTDTv3ID), .keyboard(.parakeetV3)),
            (profile(FluidAudioLocalModels.parakeetTDTv2ID, mode: .streaming), .unsupported),
            (profile(FluidAudioLocalModels.parakeetEOUID, mode: .streaming), .keyboard(.parakeetV2)),
            (profile(FluidAudioLocalModels.cohereTranscribeNanoID), .unsupported),
            (profile(FluidAudioLocalModels.cohereTranscribeID), .unsupported),
            (profile("local/whisperkit/tiny"), .unsupported),
            (profile("deepgram/nova-3"), .unsupported),
            (profile("deepgram/nova-3-streaming", mode: .streaming), .unsupported)
        ]
        for (choice, expected) in cases {
            let result = Route.decide(
                profile: choice, preferences: permitted, hasSession: false, hasMemory: true, modelInstalled: true
            )
            XCTAssertEqual(result, expected, choice.transcriptionModelIdentifier)
        }
    }

    func testPolish_requiresAnExplicitOptOutAndKeepsTheWarmRoute() {
        let choice = profile(FluidAudioLocalModels.parakeetTDTv2ID, polish: true)
        let skip = Route.Preferences(sessionsOnly: false, microphoneGranted: true, skipPolish: true)
        XCTAssertEqual(Route.decide(
            profile: choice, preferences: permitted, hasSession: false, hasMemory: true, modelInstalled: true
        ), .polish)
        XCTAssertEqual(Route.decide(
            profile: choice, preferences: skip, hasSession: false, hasMemory: true, modelInstalled: true
        ), .keyboard(.parakeetV2))
        XCTAssertEqual(Route.decide(
            profile: choice, preferences: skip, hasSession: true, hasMemory: false, modelInstalled: false
        ), .session)
    }

    func testSkipPolish_checksTranscriptionEvenWhenTheCombinedProfileIsUnavailable() throws {
        let skip = Route.Preferences(sessionsOnly: false, microphoneGranted: true, skipPolish: true)
        var config = KeyboardAppProfileConfiguration(
            transcriptionMode: .batch, transcriptionModelIdentifier: FluidAudioLocalModels.parakeetTDTv2ID,
            languageIdentifier: "en-GB", postProcessingEnabled: true, postProcessingModelIdentifier: "openai/gpt-5-mini"
        )
        config.availability = TranscriptionModelAvailability(status: .missingCredential, providerName: "OpenAI")
        func selected() throws -> Route.Decision {
            let profile = KeyboardDictationProfileCatalog.selection(for: config).selectedProfile
            let data = try JSONEncoder().encode(profile)
            let decoded = try JSONDecoder().decode(KeyboardDictationProfileOption.self, from: data)
            return Route.decide(
                profile: decoded, preferences: skip, hasSession: false, hasMemory: true, modelInstalled: true
            )
        }
        XCTAssertEqual(try selected(), .unavailable, "Old snapshots fail closed")
        config.transcriptionAvailability = .available
        XCTAssertEqual(try selected(), .keyboard(.parakeetV2))
        config.transcriptionAvailability = config.availability
        XCTAssertEqual(try selected(), .unavailable)
    }

    func testRealtime_usesKeyboardWeightsEvenIfTheAppDownloadWasRemoved() {
        var choice = profile(FluidAudioLocalModels.parakeetEOUID, mode: .streaming)
        choice.availability = TranscriptionModelAvailability(status: .unsupportedOnPlatform, providerName: "Realtime")
        choice.transcriptionAvailability = choice.availability
        func route(_ installed: Bool, session: Bool = false) -> Route.Decision {
            Route.decide(
                profile: choice, preferences: permitted, hasSession: session, hasMemory: true, modelInstalled: installed
            )
        }
        XCTAssertEqual(route(true), .keyboard(.parakeetV2))
        XCTAssertEqual(route(false), .keyboard(.apple))
        XCTAssertEqual(route(true, session: true), .session)
    }

    func testRequirements_reportAnActionableReasonForEachFallback() {
        let choice = profile(FluidAudioLocalModels.parakeetTDTv3ID)
        func check(_ prefs: Route.Preferences, _ expected: Route.Decision, room: Bool = true, installed: Bool = true) {
            let result = Route.decide(
                profile: choice, preferences: prefs, hasSession: false, hasMemory: room, modelInstalled: installed
            )
            XCTAssertEqual(result, expected)
            XCTAssertFalse(result.instruction.isEmpty)
        }
        check(.init(sessionsOnly: true, microphoneGranted: true, skipPolish: false), .sessionOnly)
        check(.init(sessionsOnly: false, microphoneGranted: false, skipPolish: false), .microphone)
        check(permitted, .keyboard(.apple), installed: false)
        check(permitted, .memory, room: false)
    }
}
#endif
