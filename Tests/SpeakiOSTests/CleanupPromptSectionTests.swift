#if os(iOS)
import SpeakCore
import SwiftUI
import UIKit
import XCTest

@testable import SpeakiOSLib

/// Settings › Post-Processing › Model & Prompt: an editable cleanup prompt sits
/// above the read-only final prompt, and cleanup uses what was typed.
@MainActor
final class CleanupPromptSectionTests: XCTestCase {
    private let suiteName = "CleanupPromptSectionTests"
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    func testPrompt_persistsAndDrivesTheCleanupPolicy() {
        let settings = AppSettings(defaults: defaults, loadsSecureStorage: false)
        XCTAssertEqual(settings.postProcessingSystemPrompt, "")
        settings.postProcessingSystemPrompt = "Keep my bullet points.\nUse British spelling."

        let stored = AppSettings.storedPostProcessingSystemPrompt(in: defaults)
        XCTAssertEqual(AppSettings(defaults: defaults, loadsSecureStorage: false).postProcessingSystemPrompt, stored)
        let prompt = iOSPostProcessingManager.effectiveSystemPrompt(customPrompt: stored)
        XCTAssertTrue(prompt.hasPrefix("Keep my bullet points."))
        XCTAssertFalse(prompt.contains(TranscriptCleanupPolicy.baseSystemPrompt))
        XCTAssertEqual(
            iOSPostProcessingManager.effectiveSystemPrompt(customPrompt: "  "), TranscriptCleanupPolicy.systemPrompt()
        )
        XCTAssertEqual(CleanupPromptSection.preview(for: stored), prompt)
    }

    func testSection_hostsOneEditableTextView() throws {
        let host = UIHostingController(rootView: Form { CleanupPromptSection(prompt: .constant("Tidy it.")) })
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 1600))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()

        let editable = textViews(in: host.view).filter(\.isEditable)
        XCTAssertEqual(editable.count, 1, "only the prompt is editable; the preview is read-only")
        XCTAssertTrue(try XCTUnwrap(editable.first).isUserInteractionEnabled)
    }

    private func textViews(in view: UIView) -> [UITextView] {
        var found = (view as? UITextView).map { [$0] } ?? []
        for child in view.subviews { found += textViews(in: child) }
        return found
    }
}
#endif
