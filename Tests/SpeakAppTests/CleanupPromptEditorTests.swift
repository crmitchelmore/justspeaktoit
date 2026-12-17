import AppKit
import SwiftUI
import XCTest

@testable import SpeakApp

@MainActor
final class CleanupPromptEditorTests: XCTestCase {
    private static let models = [
        ("cloud", "openai/gpt-4o-mini", "Fix spelling.\nKeep the tone."),
        ("downloaded local", "local/post-processing/qwen3-0.6b-q4", "Use short paragraphs.\nKeep all names."),
        ("rules", "local/post-processing/rules", "Saved for AI models.\nKeep it.")
    ]

    func testEditor_isEditableAboveTheReadOnlyPreviewForEveryModelType() throws {
        let suite = "CleanupPromptEditorTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let persistence = AppSettingsPersistence(defaults: defaults)
        let settings = CleanupTuningPreferences(persistence: persistence)
        let prompt = Binding(
            get: { settings.postProcessingSystemPrompt },
            set: { settings.postProcessingSystemPrompt = $0 }
        )
        for (kind, model, edit) in Self.models {
            let editor = CleanupPromptEditor(prompt: prompt, model: model, preview: preview(model, prompt: edit))
            try replaceText(in: editor, from: prompt.wrappedValue, to: edit, kind: kind)
            XCTAssertEqual(prompt.wrappedValue, edit, kind)
            XCTAssertEqual(CleanupTuningPreferences(persistence: persistence).postProcessingSystemPrompt, edit, kind)
        }
    }

    func testPreview_showsTheFinalPromptBuiltFromTheEditedPrompt() {
        let edit = "Keep my bullet points."
        XCTAssertTrue(preview("openai/gpt-4o-mini", prompt: edit).contains(edit))
        XCTAssertTrue(preview("local/post-processing/qwen3-0.6b-q4", prompt: edit).contains(edit))
        XCTAssertFalse(preview("local/post-processing/rules", prompt: edit).contains(edit))
    }

    private func preview(_ model: String, prompt: String) -> String {
        CleanupPromptPreview.text(
            model: model, customPrompt: prompt, outputLanguage: "English", lexiconRuleCount: 0,
            includeLexiconDirectives: true, includeContextTags: true
        )
    }

    private func replaceText(
        in editor: CleanupPromptEditor, from original: String, to edit: String, kind: String
    ) throws {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 520),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: editor)
        window.contentView = host
        host.layoutSubtreeIfNeeded()

        let editable = textViews(in: host).filter(\.isEditable)
        XCTAssertEqual(editable.count, 1, "\(kind): only the prompt is editable; the preview is read-only")
        let text = try XCTUnwrap(editable.first, kind)
        let centre = NSPoint(x: text.bounds.midX, y: text.bounds.midY)
        XCTAssertTrue(host.hitTest(text.convert(centre, to: host.superview)) === text, kind)
        XCTAssertTrue(window.makeFirstResponder(text), kind)
        XCTAssertEqual(text.string, original, kind)
        text.insertText(edit, replacementRange: NSRange(location: 0, length: original.utf16.count))
    }

    private func textViews(in view: NSView) -> [NSTextView] {
        var found = (view as? NSTextView).map { [$0] } ?? []
        for child in view.subviews { found += textViews(in: child) }
        return found
    }
}
