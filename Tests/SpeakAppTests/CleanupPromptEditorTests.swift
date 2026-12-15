import AppKit
import SwiftUI
import XCTest

@testable import SpeakApp

@MainActor
final class CleanupPromptEditorTests: XCTestCase {
    func testEditor_acceptsAndSavesMultilineInputAcrossModelChanges() throws {
        let suite = "CleanupPromptEditorTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let persistence = AppSettingsPersistence(defaults: defaults)
        let settings = CleanupTuningPreferences(persistence: persistence)
        let prompt = Binding(
            get: { settings.postProcessingSystemPrompt },
            set: { settings.postProcessingSystemPrompt = $0 }
        )
        let edits = [
            ("openai/gpt-4o-mini", "Fix spelling.\nKeep the tone."),
            ("local/post-processing/qwen3-0.6b-q4", "Use short paragraphs.\nKeep all names.")
        ]
        for (model, edit) in edits {
            let editor = CleanupPromptEditor(prompt: prompt, model: model)
            try replaceText(in: editor, from: prompt.wrappedValue, to: edit)
            XCTAssertEqual(prompt.wrappedValue, edit)
            XCTAssertEqual(CleanupTuningPreferences(persistence: persistence).postProcessingSystemPrompt, edit)
        }
    }

    private func replaceText(in editor: CleanupPromptEditor, from original: String, to edit: String) throws {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 220),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: editor)
        window.contentView = host
        host.layoutSubtreeIfNeeded()

        let text = try XCTUnwrap(textView(in: host))
        let centre = NSPoint(x: text.bounds.midX, y: text.bounds.midY)
        XCTAssertTrue(host.hitTest(text.convert(centre, to: host.superview)) === text)
        XCTAssertTrue(text.isEditable)
        XCTAssertTrue(window.makeFirstResponder(text))
        XCTAssertEqual(text.string, original)
        text.insertText(edit, replacementRange: NSRange(location: 0, length: original.utf16.count))
    }

    private func textView(in view: NSView) -> NSTextView? {
        if let text = view as? NSTextView { return text }
        for child in view.subviews {
            if let found = textView(in: child) { return found }
        }
        return nil
    }
}
