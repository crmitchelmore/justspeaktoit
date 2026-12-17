import Foundation

/// Formats a dictated transcript for insertion at the host document's cursor.
///
/// Handles two common insertion glitches when dictating into an existing text
/// field:
/// 1. **Leading spacing:** inserts a space when the text before the cursor
///    does not end with whitespace and the transcript does not begin with
///    closing/attaching punctuation.
/// 2. **Mid-sentence lowercasing:** speech recognisers capitalise the first
///    word of every utterance even when the user resumes mid-sentence. When
///    `contextBeforeInput` ends inside an unfinished sentence (not empty, not
///    terminal punctuation `.`, `!`, `?`, or a newline), the first word is
///    lowercased unless it is the English pronoun `I` (or its contractions),
///    an acronym/mixed-case identifier (`API`, `iOS`), or a proper noun
///    identified by the platform checker.
public enum KeyboardTextInsertionFormatter {
    static let attachingLeadingPunctuation: Set<Character> = [
        ".", ",", ";", ":", "!", "?", ")", "]", "}", "…", "'", "’", "\"", "”"
    ]

    static let sentenceEndingCharacters: Set<Character> = [
        ".", "!", "?", "…", "\n", "\r"
    ]

    static let sentenceOpeningWrappers: Set<Character> = [
        "\"", "“", "'", "‘", "(", "[", "{", "—", "–", "-", "•"
    ]

    static let sentenceClosingWrappers: Set<Character> = ["\"", "”", "'", "’", ")", "]"]

    static let englishFirstPersonPronouns: Set<String> = [
        "I", "I'm", "I’m", "I'll", "I’ll", "I've", "I’ve", "I'd", "I’d"
    ]

    /// Formats `transcript` for insertion after `contextBeforeInput`, including
    /// a leading space when appropriate and mid-sentence lowercasing.
    public static func formatForInsertion(
        _ transcript: String,
        contextBeforeInput: String?,
        shouldLowercaseMidSentence: Bool = true,
        isProperNoun: (String) -> Bool = { _ in false }
    ) -> String {
        guard !transcript.isEmpty else { return transcript }

        let adjusted = shouldLowercaseMidSentence
            ? lowercasingLeadingWordIfMidSentence(
                transcript,
                contextBeforeInput: contextBeforeInput,
                isProperNoun: isProperNoun
            )
            : transcript

        return prependSeparatorIfNeeded(adjusted, contextBeforeInput: contextBeforeInput)
    }

    /// Lowercases the leading word of `transcript` when `contextBeforeInput`
    /// indicates the cursor is inside an unfinished sentence.
    public static func lowercasingLeadingWordIfMidSentence(
        _ transcript: String,
        contextBeforeInput: String?,
        isProperNoun: (String) -> Bool = { _ in false }
    ) -> String {
        guard isMidSentence(contextBeforeInput: contextBeforeInput) else {
            return transcript
        }

        // Skip any leading whitespace so we inspect the actual first word.
        let leadingWhitespaceEnd = transcript.firstIndex { !$0.isWhitespace } ?? transcript.endIndex
        guard leadingWhitespaceEnd < transcript.endIndex else { return transcript }

        let firstChar = transcript[leadingWhitespaceEnd]
        guard firstChar.isUppercase else { return transcript }

        let wordEnd = transcript[leadingWhitespaceEnd...].firstIndex { char in
            char.isWhitespace || (char.isPunctuation && char != "'" && char != "’")
        } ?? transcript.endIndex
        let word = String(transcript[leadingWhitespaceEnd..<wordEnd])

        guard !shouldPreserveCapitalization(word: word, isProperNoun: isProperNoun) else {
            return transcript
        }

        let nextIndex = transcript.index(after: leadingWhitespaceEnd)
        let loweredFirst = String(firstChar).lowercased()
        return String(transcript[..<leadingWhitespaceEnd])
            + loweredFirst
            + String(transcript[nextIndex...])
    }

    /// Returns `true` when `contextBeforeInput` ends in the middle of a
    /// sentence (there is preceding non-whitespace text and its last
    /// meaningful character is not terminal punctuation or a newline).
    public static func isMidSentence(contextBeforeInput: String?) -> Bool {
        guard let context = contextBeforeInput, !context.isEmpty else {
            return false
        }
        // A trailing newline always begins a fresh line/sentence.
        if let last = context.last, last == "\n" || last == "\r" {
            return false
        }

        let trimmed = context.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            return false
        }

        // Walk back past closing quotes/brackets to see if the preceding text
        // actually ended a sentence (e.g. `He said "Hi." `).
        var index = trimmed.endIndex
        while index > trimmed.startIndex {
            let previous = trimmed.index(before: index)
            let char = trimmed[previous]
            if sentenceClosingWrappers.contains(char) {
                index = previous
                continue
            }
            if sentenceEndingCharacters.contains(char) {
                return false
            }
            if sentenceOpeningWrappers.contains(char) && previous == trimmed.startIndex {
                return false
            }
            return true
        }
        return false
    }

    /// Prepends a single space when `contextBeforeInput` ends with a
    /// non-whitespace character and `text` starts with a character that should
    /// not glue onto it.
    public static func prependSeparatorIfNeeded(
        _ text: String,
        contextBeforeInput: String?
    ) -> String {
        guard let first = text.first,
              !first.isWhitespace,
              !attachingLeadingPunctuation.contains(first),
              let last = contextBeforeInput?.last,
              !last.isWhitespace else {
            return text
        }
        return " " + text
    }

    private static func shouldPreserveCapitalization(
        word: String,
        isProperNoun: (String) -> Bool
    ) -> Bool {
        if englishFirstPersonPronouns.contains(word) {
            return true
        }
        // Preserve acronyms and camel/mixed-case identifiers (e.g. API, URL, iOS, GitHub).
        let uppercaseCount = word.filter(\.isUppercase).count
        if uppercaseCount >= 2 {
            return true
        }
        // Single-letter uppercase tokens other than "A" (e.g. "B", "X") are usually labels/initials.
        if word.count == 1 && word != "A" {
            return true
        }
        return isProperNoun(word)
    }
}
