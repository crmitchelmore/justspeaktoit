import XCTest

final class ActionButtonSettingsUITests: XCTestCase {
    private var app: XCUIApplication!

    /// Generous on purpose: these waits only cost time when an element is
    /// missing, and this class runs first in the UI bundle, on a simulator that
    /// is still cold on a loaded CI runner (issue #793).
    private static let launchTimeout: TimeInterval = 60
    private static let elementTimeout: TimeInterval = 15

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_GB", "-diagnosticsConsent", "declined"]
        app.launch()
        #if targetEnvironment(simulator)
        // In split view the sidebar and toolbar can both be labelled Settings.
        try app.skipFirstRunForUITest(ready: app.buttons["settingsNavLink"])
        #endif
        // `launch()` returns when the process is up, not when the first screen
        // has rendered; tapping a tab that is not there yet fails the test
        // without a useful message.
        XCTAssertTrue(
            app.buttons["settingsNavLink"].waitForExistence(timeout: Self.launchTimeout),
            "The recorder Settings control did not appear within \(Int(Self.launchTimeout))s of launch"
        )
    }

    func testActionButtonDestinationCanBeConfigured() {
        openSettings()
        openSettingsPage("recording", title: "Recording & Shortcuts")

        // Each step taps only a settled, fully visible control and re-taps a
        // dropped tap: a row that merely existed after a swipe was tapped while
        // still moving or under the bottom bar, and never opened (issue #1431).
        XCTAssertTrue(
            app.tap(
                app.buttons["hardwareTriggerSettingsLink"],
                until: app.navigationBars["Action Button & Shortcuts"],
                timeout: Self.elementTimeout
            ),
            "Action Button & Shortcuts screen did not open from hardwareTriggerSettingsLink"
        )

        let historyDestination = app.buttons["Save to History Only"]
        XCTAssertTrue(
            historyDestination.waitForExistence(timeout: Self.elementTimeout),
            "Save to History Only destination not offered"
        )
        let historySummary = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "Clipboard and post-processing are skipped")
        ).firstMatch
        XCTAssertTrue(
            app.tap(historyDestination, until: historySummary, timeout: Self.elementTimeout),
            "Choosing Save to History Only did not update the destination summary"
        )

        let clipboardGuidance = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "Do not add a separate Copy to Clipboard action")
        ).firstMatch
        XCTAssertTrue(scrollUpUntilExists(clipboardGuidance), "Clipboard guidance not shown for the history choice")
        XCTAssertTrue(scrollUpUntilExists(app.buttons["openShortcutsAppButton"]), "openShortcutsAppButton not found")

        XCTAssertTrue(
            app.tap(
                app.navigationBars["Action Button & Shortcuts"].buttons.element(boundBy: 0),
                until: app.navigationBars["Recording & Shortcuts"],
                inChrome: true,
                timeout: Self.elementTimeout
            ),
            "Back did not return to Recording & Shortcuts"
        )
        XCTAssertTrue(
            app.staticTexts["Save to History Only"].waitForExistence(timeout: Self.elementTimeout),
            "Settings did not reflect the chosen destination after going back"
        )
    }

    func testModelPickersExposeCredentialReadiness() {
        openSettings()
        openSettingsPage("transcription", title: "Transcription")

        let locationPicker = app.segmentedControls["transcriptionLocationPicker"]
        XCTAssertTrue(scrollUpUntilExists(locationPicker), "transcriptionLocationPicker not found in Settings")

        // Existing is not enough: on a 874pt window this row existed at
        // y 855-949 and the tap at its centre landed off screen.
        let noKeyStatus = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@", "No API key required")
        ).firstMatch
        XCTAssertTrue(
            app.tap(
                app.descendants(matching: .any)["appleOnDeviceModelPicker"],
                until: noKeyStatus,
                timeout: Self.elementTimeout
            ),
            "Local model picker did not state that no API key is required"
        )

        XCTAssertTrue(
            app.tap(
                app.navigationBars.buttons.element(boundBy: 0),
                until: app.navigationBars["Transcription"],
                inChrome: true,
                timeout: Self.elementTimeout
            ),
            "Back did not return to Transcription from the local model picker"
        )
        let localMode = app.segmentedControls["localTranscriptionEnginePicker"]
        XCTAssertTrue(localMode.buttons["Streaming"].exists)
        XCTAssertTrue(localMode.buttons["Batch"].exists)
        let rows = app.descendants(matching: .any)
        let realtime = rows["downloadedModelRow.local-streaming-fluidaudio-parakeet-realtime-eou-120m"]
        XCTAssertTrue(realtime.waitForExistence(timeout: Self.elementTimeout))
        XCTAssertFalse(rows["downloadedModelRow.local-whisperkit-tiny"].exists)
        let remoteModelPicker = app.descendants(matching: .any)["remoteStreamingModelPicker"]
        XCTAssertTrue(
            app.tap(locationPicker.buttons["Remote"], until: remoteModelPicker, timeout: Self.elementTimeout),
            "remoteStreamingModelPicker not found after switching to Remote"
        )

        XCTAssertFalse(localMode.exists)
        XCTAssertFalse(realtime.exists)
        XCTAssertFalse(app.staticTexts["Downloaded Models"].exists)
        let readyOrMissingStatus = app.descendants(matching: .any).matching(
            NSPredicate(
                format: "label CONTAINS %@ OR label CONTAINS %@",
                "API key is set",
                "API key is not set"
            )
        ).firstMatch
        XCTAssertTrue(
            app.tap(remoteModelPicker, until: readyOrMissingStatus, timeout: Self.elementTimeout),
            "Remote model picker did not state whether the API key is set"
        )
    }

    #if IOS_KEYBOARD_FEATURE
    func testKeyboardOnboardingExplainsSupportedSetup() {
        openSettings()
        openSettingsPage("recording", title: "Recording & Shortcuts")

        XCTAssertTrue(
            app.tap(
                app.buttons["keyboardSetupLink"],
                until: app.navigationBars["Just Speak Keyboard"],
                timeout: Self.elementTimeout
            ),
            "Just Speak Keyboard screen did not open from keyboardSetupLink"
        )
        XCTAssertTrue(
            app.buttons["openKeyboardSettingsButton"].waitForExistence(timeout: Self.elementTimeout),
            "openKeyboardSettingsButton not found"
        )
        XCTAssertTrue(scrollUpUntilExists(app.staticTexts["Why Full Access?"]), "Full Access explanation not shown")
        XCTAssertTrue(scrollUpUntilExists(app.staticTexts["Where It Won’t Appear"]), "Availability note not shown")
    }
    #else
    func testKeyboardOnboardingIsHiddenWhenFeatureIsDisabled() {
        openSettings()
        openSettingsPage("recording", title: "Recording & Shortcuts")

        // Proving absence is the one place a long wait is pure cost.
        XCTAssertFalse(
            scrollUpUntilExists(app.buttons["keyboardSetupLink"], initialTimeout: 2, settleTimeout: 1),
            "keyboardSetupLink must not appear when the keyboard feature is disabled"
        )
    }
    #endif

    /// Opens Settings from the main screen's toolbar link and waits for its
    /// navigation bar, so a failure names this step instead of a Settings row
    /// (and the absence test cannot pass on the main screen).
    ///
    /// On a cold simulator the first tap after launch can be synthesised so
    /// slowly that the app never acts on it: in run 36936506087 it took about
    /// 9s (0.3s in the next test) and every later snapshot still showed the
    /// main screen with this link on it. Such a tap is repeated. Once Settings
    /// is open the root toolbar link is gone, so no extra tap is sent.
    private func openSettings(attempts: Int = 3) {
        let settingsLink = app.buttons["settingsNavLink"]
        let settingsBar = app.navigationBars["Settings"]
        for _ in 0..<attempts {
            if settingsBar.exists { return }
            guard settingsLink.waitForExistence(timeout: Self.elementTimeout) else { break }
            settingsLink.tap()
            if settingsBar.waitForExistence(timeout: Self.elementTimeout) { return }
        }
        XCTAssertTrue(settingsBar.exists, "Settings did not open from settingsNavLink after \(attempts) taps")
    }

    /// Opens a Settings sub-page from the root list (#1470) and waits for its
    /// navigation bar, so a dropped tap fails here rather than on a later row.
    private func openSettingsPage(_ page: String, title: String) {
        XCTAssertTrue(
            app.tap(
                app.buttons["settingsPage.\(page)"],
                until: app.navigationBars[title],
                timeout: Self.elementTimeout
            ),
            "\(title) did not open from settingsPage.\(page)"
        )
    }

    /// Waits for `element`, swiping up between attempts. The first wait covers a
    /// screen that is still laying out; the settle wait covers the scroll
    /// animation. Both return as soon as the element exists.
    private func scrollUpUntilExists(
        _ element: XCUIElement,
        initialTimeout: TimeInterval = 5,
        settleTimeout: TimeInterval = 2,
        maxSwipes: Int = 6
    ) -> Bool {
        if element.waitForExistence(timeout: initialTimeout) {
            return true
        }
        for _ in 0..<maxSwipes {
            app.swipeUp()
            if element.waitForExistence(timeout: settleTimeout) {
                return true
            }
        }
        return false
    }
}
