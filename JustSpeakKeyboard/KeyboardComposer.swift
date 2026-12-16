import Foundation
import SpeakCore

/// Short-lived, in-memory text for one appearance. The live selection belongs
/// to the preview. A selection in another app is read only while idle.
@MainActor
struct KeyboardComposer {
    struct Choice: Identifiable {
        let id = UUID()
        let word: String
    }

    private(set) var draft = KeyboardEditableDraft()
    private(set) var selection: NSRange?
    private(set) var choices: [Choice] = []
    private var hostSelection: KeyboardDocumentReads?
    private var original: String?
    private var confirmed = ""
    private var source = ""

    mutating func update(_ transcript: String) {
        let previous = draft.text
        source = transcript
        draft.update(transcript)
        guard let selection else { return }
        // Appended speech leaves a correction in place. Invalidate the
        // selection on earlier revisions so it never moves to another word.
        let end = NSMaxRange(selection)
        guard end <= draft.text.utf16.count,
              previous.utf16.prefix(end).elementsEqual(draft.text.utf16.prefix(end)),
              Range(selection, in: draft.text) != nil else {
            clearSelection()
            return
        }
        if selection.length > 0, Self.wordRange(at: selection.location, in: draft.text) != selection {
            clearSelection()
        }
    }

    mutating func select(offset: Int, language: String) {
        clearSelection()
        let text = draft.text
        guard let range = Self.wordRange(at: offset, in: text),
              let indices = Range(range, in: text) else { return }
        selection = range
        suggest(
            String(text[indices]), before: String(text[..<indices.lowerBound].suffix(192)),
            after: String(text[indices.upperBound...].prefix(192)),
            original: draft.originalWord(at: range), language: language
        )
    }

    mutating func placeCaret(at offset: Int) {
        guard offset >= 0, offset <= draft.text.utf16.count,
              String.Index(utf16Offset: offset, in: draft.text).samePosition(in: draft.text) != nil else { return }
        clearSelection()
        if offset < draft.text.utf16.count { selection = NSRange(location: offset, length: 0) }
    }

    mutating func replace(_ choice: Choice) {
        guard choices.contains(where: { $0.id == choice.id }), let selection else { return }
        draft.edit(selection, replacement: choice.word)
        clearSelection()
    }

    mutating func insertSpace() {
        guard !draft.text.isEmpty else { return }
        let offset = selection.map(NSMaxRange) ?? draft.text.utf16.count
        draft.edit(NSRange(location: offset, length: 0), replacement: " ")
        placeCaret(at: offset + 1)
    }

    mutating func deleteBackward() {
        let text = draft.text
        guard !text.isEmpty else { return }
        var range = selection ?? NSRange(location: text.utf16.count, length: 0)
        if range.length == 0 {
            guard range.location > 0, let caret = Range(range, in: text)?.lowerBound else { return }
            range = NSRange(text.index(before: caret)..<caret, in: text)
        } else if let selected = Range(range, in: text) {
            if text[selected.upperBound...].first == " " {
                range.length += 1
            } else if text[..<selected.lowerBound].last == " " {
                range.location -= 1
                range.length += 1
            }
        }
        draft.edit(range, replacement: "")
        placeCaret(at: range.location)
    }

    mutating func clearSelection() {
        selection = nil
        choices = []
        hostSelection = nil
    }

    mutating func finish(final: String) {
        confirmed = String(final.suffix(1600))
        original = String(source.suffix(1600))
        source = ""
        draft = KeyboardEditableDraft()
        clearSelection()
    }

    mutating func observeHost(_ reads: KeyboardDocumentReads?, language: String) {
        if let reads, KeyboardPartDelivery.isEmpty(reads) {
            original = nil
            confirmed = ""
        }
        guard let reads, !reads.isSecureField, let word = reads.selected,
              !word.isEmpty, word.count <= 48, !word.contains(where: \.isWhitespace) else {
            clearSelection()
            return
        }
        guard reads != hostSelection else { return }
        clearSelection()
        hostSelection = reads
        let before = String((reads.before ?? "").suffix(192))
        let after = String((reads.after ?? "").prefix(192))
        suggest(word, before: before, after: after, original: originalWord(word, before, after), language: language)
    }

    mutating func replacement(_ choice: Choice, in reads: KeyboardDocumentReads?) -> String? {
        defer { clearSelection() }
        guard let hostSelection, hostSelection == reads, choices.contains(where: { $0.id == choice.id }) else {
            return nil
        }
        return choice.word
    }

    private mutating func suggest(
        _ word: String, before: String, after: String, original: String?, language: String
    ) {
        choices = KeyboardWordChoices.suggestions(
            word: word, before: before, after: after, original: original, language: language
        ).prefix(3).map { Choice(word: $0) }
    }

    /// Offer an earlier interpretation only when neighbouring words uniquely
    /// locate this selection in the last preview in this field.
    private func originalWord(_ word: String, _ before: String, _ after: String) -> String? {
        guard let original, !original.isEmpty else { return nil }
        let left = before.split(whereSeparator: \.isWhitespace).last
        let right = after.split(whereSeparator: \.isWhitespace).first
        guard left != nil || right != nil else { return nil }
        let target = [left.map(String.init), word, right.map(String.init)].compactMap { $0 }.joined(separator: " ")
        guard confirmed.localizedCaseInsensitiveContains(target) else { return nil }
        let tokens = original.split(whereSeparator: \.isWhitespace)
        let matches = tokens.indices.filter { index in
            (left == nil || (index > 0 && tokens[index - 1] == left)) &&
                (right == nil || (index + 1 < tokens.count && tokens[index + 1] == right))
        }
        guard matches.count == 1, let index = matches.first else { return nil }
        return String(tokens[index]).trimmingCharacters(in: .punctuationCharacters)
    }

    static func wordRange(at offset: Int, in text: String) -> NSRange? {
        guard offset >= 0, offset < text.utf16.count else { return nil }
        let position = String.Index(utf16Offset: offset, in: text)
        guard let index = position.samePosition(in: text), index < text.endIndex else { return nil }
        let first = text.index(index, offsetBy: -64, limitedBy: text.startIndex) ?? text.startIndex
        let last = text.index(index, offsetBy: 64, limitedBy: text.endIndex) ?? text.endIndex
        var current: Range<String.Index>?
        var result: Range<String.Index>?
        text.enumerateSubstrings(in: first..<last, options: [.byWords, .localized]) { _, word, _, stop in
            // Keep an explicit connector inside e.g. “well-known”. An empty
            // gap is a real boundary for Japanese, Thai and other scripts.
            if let previous = current, ["-", "’", "'"].contains(String(text[previous.upperBound..<word.lowerBound])) {
                current = previous.lowerBound..<word.upperBound
            } else {
                if result != nil { stop = true; return }
                current = word
            }
            if current?.contains(index) == true { result = current }
        }
        if let result { return NSRange(result, in: text) }
        guard text[index].isLetter || text[index].isNumber else { return nil }
        return NSRange(index..<text.index(after: index), in: text)
    }
}
