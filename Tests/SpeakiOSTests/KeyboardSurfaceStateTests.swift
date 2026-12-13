#if IOS_KEYBOARD_FEATURE
import SpeakCore
import XCTest

final class KeyboardSurfaceStateTests: XCTestCase {
    private func surface(
        _ phase: KeyboardSurfaceState.Phase, liveText: String = "", isBusy: Bool = false, bothChips: Bool = false
    ) -> KeyboardSurfaceState {
        KeyboardSurfaceState(phase: phase, liveText: liveText, isBusy: isBusy, showsBothChips: bothChips)
    }

    func testLiveText_replacesTheStatusLineAndIsReadWithItsStatus() {
        let stopping = surface(.direct(.stopping), liveText: "hello there")
        XCTAssertEqual(stopping.stripText, "hello there")
        XCTAssertEqual(stopping.stripAccessibilityLabel, "Finishing dictation. hello there")

        let idle = surface(.direct(.idle))
        XCTAssertEqual(idle.stripText, "Tap the mic and speak. Words appear as you talk.")
        XCTAssertEqual(idle.stripAccessibilityLabel, idle.stripText)
    }

    func testWaitingForApp_asksForTheConnectTapAndNamesTheRecordedEndReason() {
        XCTAssertEqual(
            surface(.handoff(.waitingForApp, endReason: nil)).stripText,
            "Open Just Speak to start a keyboard session. Tap Setup for instructions."
        )
        XCTAssertEqual(
            surface(.handoff(.waitingForApp, endReason: .sessionWindowElapsed)).stripText,
            "The keyboard session expired. Tap Setup to reconnect."
        )
        XCTAssertEqual(
            surface(.handoff(.openAppManually, endReason: nil)).stripText,
            "In Just Speak, tap Start Keyboard Session. Return here and tap the mic."
        )
    }

    func testWaitingForApp_makesTheMicAConnectKey() {
        let waiting = surface(.handoff(.waitingForApp, endReason: nil))
        XCTAssertFalse(waiting.micDisabled)
        XCTAssertEqual(waiting.micCaption, "Setup")
        XCTAssertEqual(waiting.micAccessibilityLabel, "Show keyboard setup instructions")
        XCTAssertNil(surface(.handoff(.waitingForApp, endReason: nil), bothChips: true).micCaption)

        let manual = surface(.handoff(.openAppManually, endReason: nil))
        XCTAssertTrue(manual.micDisabled)
        XCTAssertEqual(manual.micAccessibilityLabel, "Waiting for Just Speak")
        XCTAssertEqual(manual.micCaption, "Waiting")
    }

    func testDownloadedStreamingProfile_explainsColdMicAndShowsModelWhenReady() {
        let local = FluidAudioLocalModels.parakeetEOU
        let profile = KeyboardDictationProfileCatalog.selection(for: KeyboardAppProfileConfiguration(
            transcriptionMode: .streaming, transcriptionModelIdentifier: local.id, languageIdentifier: "en_GB",
            postProcessingEnabled: false, postProcessingModelIdentifier: nil
        )).selectedProfile
        var cold = surface(.handoff(.waitingForApp, endReason: nil))
        cold.profile = profile
        XCTAssertTrue(cold.stripText.contains("Streaming runs on device"))
        XCTAssertTrue(cold.stripText.contains("Just Speak to start the mic"))
        var warm = surface(.handoff(.idle, endReason: nil))
        warm.profile = profile
        XCTAssertEqual(warm.stripText, "\(local.displayName) · On device · Streaming · Mic ready")
        XCTAssertEqual(warm.stripAccessibilityLabel, warm.stripText)
        XCTAssertEqual(warm.micCaption, "Speak")
        var finishing = surface(.handoff(.transcribing, endReason: nil))
        finishing.profile = profile
        XCTAssertFalse(finishing.stripText.contains("Batch"))
    }

    func testStripSymbolAndTone_followThePhase() {
        XCTAssertEqual(surface(.direct(.recording)).stripTone, .live)
        XCTAssertEqual(surface(.direct(.failed(.noSpeech))).stripTone, .warning)
        XCTAssertEqual(surface(.handoff(.inserted, endReason: nil)).stripTone, .success)
        XCTAssertEqual(surface(.handoff(.waitingForApp, endReason: nil)).stripSymbol, "arrow.up.forward.app")
        XCTAssertEqual(surface(.handoff(.waitingForApp, endReason: nil)).stripTone, .neutral)
        XCTAssertEqual(surface(.blocked(.fullAccessRequired)).stripTone, .warning)
    }

    func testMicCaption_dropsWithBothChipsAndWhenBlocked() {
        XCTAssertEqual(surface(.direct(.idle)).micCaption, "Speak")
        XCTAssertEqual(surface(.handoff(.recording, endReason: nil)).micCaption, "Stop")
        XCTAssertNil(surface(.handoff(.recording, endReason: nil), bothChips: true).micCaption)
        XCTAssertNil(surface(.blocked(.sharedContainerUnavailable)).micCaption)
    }

    func testMicAndEditingKeys_lockOnlyWhileTheirPathIsBusy() {
        let blocked = surface(.blocked(.fullAccessRequired), isBusy: true)
        XCTAssertTrue(blocked.micDisabled)
        XCTAssertFalse(blocked.controlsDisabled)

        XCTAssertTrue(surface(.direct(.recording), isBusy: true).controlsDisabled)
        XCTAssertFalse(surface(.direct(.recording), isBusy: true).micDisabled, "the mic is the stop key")
        XCTAssertTrue(surface(.direct(.stopping)).micDisabled)
        XCTAssertTrue(surface(.handoff(.targetChanged, endReason: nil)).micDisabled)

        XCTAssertTrue(surface(.handoff(.transcribing, endReason: nil)).controlsDisabled)
        XCTAssertFalse(surface(.handoff(.waitingForApp, endReason: nil)).controlsDisabled)
    }

    func testCancel_isOfferedOnlyWhileACaptureCanStillBeAbandoned() {
        XCTAssertTrue(surface(.direct(.starting)).showsCancel)
        XCTAssertFalse(surface(.direct(.stopping)).showsCancel)
        XCTAssertTrue(surface(.handoff(.transcribing, endReason: nil)).showsCancel)
        XCTAssertFalse(surface(.handoff(.inserted, endReason: nil)).showsCancel)
        XCTAssertFalse(surface(.blocked(.fullAccessRequired)).showsCancel)
    }
}
#endif
