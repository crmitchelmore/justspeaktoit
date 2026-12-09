import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Lightweight on-device proper-noun check backed by `UITextChecker`.
///
/// Used when lowercasing the first word of a mid-sentence dictation: if the
/// lowercased form is flagged as misspelled while the capitalised form is
/// recognised as valid, the word is likely a proper noun (e.g. "London",
/// "Tuesday", "Swift") and keeps its capital letter.
@MainActor
enum KeyboardProperNounChecker {
    #if canImport(UIKit)
    private static let checker = UITextChecker()
    #endif

    static func isProperNoun(_ word: String, language: String = "en_US") -> Bool {
        #if canImport(UIKit)
        let lowered = word.lowercased()
        guard lowered != word else { return false }

        let loweredRange = NSRange(location: 0, length: (lowered as NSString).length)
        let loweredMisspelled = checker.rangeOfMisspelledWord(
            in: lowered,
            range: loweredRange,
            startingAt: 0,
            wrap: false,
            language: language
        ).location != NSNotFound
        guard loweredMisspelled else { return false }

        let originalRange = NSRange(location: 0, length: (word as NSString).length)
        let originalMisspelled = checker.rangeOfMisspelledWord(
            in: word,
            range: originalRange,
            startingAt: 0,
            wrap: false,
            language: language
        ).location != NSNotFound
        return !originalMisspelled
        #else
        return false
        #endif
    }
}
