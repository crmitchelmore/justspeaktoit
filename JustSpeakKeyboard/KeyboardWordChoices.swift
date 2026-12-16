import Foundation
import SpeakCore
#if canImport(UIKit)
import UIKit
#endif

/// Local, tap-only alternatives. The only text passed to the system spell
/// checker is the selected word. Nothing about a selection survives this call.
@MainActor
enum KeyboardWordChoices {
    static func suggestions(
        word: String, before: String, after: String, original: String?, language: String?
    ) -> [String] {
        guard isWord(word) else { return [] }
        guard let left = context(before, preceding: true),
              let right = context(after, preceding: false),
              !isAddressFragment(left: left, right: right) else { return [] }

        let locale = Locale(identifier: TranscriptionLanguageCatalog.localeIdentifier(for: language ?? ""))
        let previous = nearbyWords(in: left, preceding: true)
        let following = nearbyWords(in: right, preceding: false)
        let key = normalized(word, locale: locale)
        let groups = soundAlikes(
            language: locale.language.languageCode?.identifier,
            next: following.first?.lowercased(with: locale)
        )
        var choices: [String] = []
        var seen = Set([key])
        func offer(_ candidate: String) {
            guard choices.count < 3, isWord(candidate) else { return }
            let replacement = matchingCase(of: word, in: candidate, locale: locale)
            if seen.insert(normalized(replacement, locale: locale)).inserted {
                choices.append(replacement)
            }
        }

        if let original, isWord(original), original != word {
            if normalized(original, locale: locale) == key {
                choices.append(original) // Preserve a corrected name or acronym's exact spelling.
            } else {
                offer(original)
            }
        }
        groups.first { $0.contains(key) }?.forEach(offer)
        for token in previous + following where choices.count < 3 {
            let other = normalized(token, locale: locale)
            // A single substitution, insertion, deletion or letter move.
            guard min(key.count, other.count) >= 4, abs(key.count - other.count) <= 1,
                  other != key, other.difference(from: key).count <= 2 else { continue }
            offer(token)
        }
        #if canImport(UIKit)
        if choices.count < 3 { spellingGuesses(for: word, locale: locale).prefix(8).forEach(offer) }
        #endif
        return choices
    }

    private static func isWord(_ text: String) -> Bool {
        text.utf8.prefix(97).count <= 96 && text.count <= 32
            && text.first?.isLetter == true && text.last?.isLetter == true
            && text.allSatisfy { $0.isLetter || "'’-".contains($0) }
    }

    /// Bound work even on large fields. Drop the entire outer token at a
    /// cut so neither a partial word nor the tail of a URL becomes eligible.
    private static func context(_ text: String, preceding: Bool) -> String? {
        let bytes = preceding ? text.utf8.suffix(161) : text.utf8.prefix(161)
        if bytes.count <= 160 { return String(bytes: bytes, encoding: .utf8) }
        if preceding, let first = bytes.firstIndex(where: { $0 <= 32 }) {
            return String(bytes: bytes[first...], encoding: .utf8)
        }
        if !preceding, let last = bytes.lastIndex(where: { $0 <= 32 }) {
            return String(bytes: bytes[...last], encoding: .utf8)
        }
        return nil
    }

    private static func isAddressFragment(left: String, right: String) -> Bool {
        let prefix = left.split(whereSeparator: \.isWhitespace).last
        let suffix = right.split(whereSeparator: \.isWhitespace).first
        let markers = "@/:#?=&%"
        if left.last?.isWhitespace == false,
           left.last == "." || prefix?.contains(where: { markers.contains($0) }) == true { return true }
        guard right.first?.isWhitespace == false, let suffix else { return false }
        if suffix.first == "." { return suffix.dropFirst().first?.isLetter == true }
        return suffix.contains { "@/#=&%".contains($0) }
    }

    /// Keep only complete words in this sentence. Split on whitespace first
    /// so a domain, email address or URL cannot be mined for separate words.
    private static func nearbyWords(in text: String, preceding: Bool) -> [String] {
        var tokens = text.split { $0.isWhitespace && !$0.isNewline }
        if preceding { tokens.reverse() }
        let punctuation = CharacterSet(charactersIn: ".,!?;:()[]“”‘’\"'。？！")
        var words: [String] = []
        for token in tokens.prefix(8) {
            let boundary = token.contains { $0.isNewline || ".!?;。？！".contains($0) }
            if preceding && boundary { break }
            let candidate = String(token).trimmingCharacters(in: punctuation)
            if isWord(candidate) { words.append(candidate) }
            if boundary { break }
        }
        return words
    }

    private static func normalized(_ text: String, locale: Locale) -> String {
        text.lowercased(with: locale).replacingOccurrences(of: "’", with: "'")
    }

    private static func matchingCase(of word: String, in text: String, locale: Locale) -> String {
        if word.count > 1, word == word.uppercased(with: locale), word != word.lowercased(with: locale) {
            return text.uppercased(with: locale)
        }
        if word.first?.isUppercase == true {
            return String(text.prefix(1)).uppercased(with: locale) + text.dropFirst()
        }
        return text
    }

    /// Dictation errors often spell a different *valid* word. Rank common
    /// ambiguities ahead of guesses intended for spelling mistakes.
    private static func soundAlikes(language: String?, next: String?) -> [[String]] {
        switch language {
        case "en":
            let their: [String]
            let nextWord = next ?? ""
            if ["is", "was", "are", "were", "goes", "will"].contains(nextWord) || next == nil {
                their = ["there", "their", "they're"]
            } else if ["going", "coming", "here", "ready", "doing"].contains(nextWord) {
                their = ["they're", "their", "there"]
            } else {
                their = ["their", "there", "they're"]
            }
            let too = ["late", "much", "many", "soon", "far", "hard", "long"].contains(nextWord) || next == nil
            return [
                their, too ? ["too", "to", "two"] : ["to", "two", "too"],
                ["your", "you're"], ["its", "it's"], ["hear", "here"], ["right", "write", "rite"],
                ["where", "wear", "ware"], ["whether", "weather"], ["meet", "meat"],
                ["site", "sight", "cite"], ["know", "no"], ["then", "than"], ["by", "buy", "bye"],
                ["piece", "peace"], ["for", "four", "fore"], ["which", "witch"], ["our", "hour"]
            ]
        case "es": return [["hola", "ola"], ["ha", "a"], ["sí", "si"], ["tu", "tú"]]
        case "fr": return [["et", "est"], ["a", "à"], ["ou", "où"], ["son", "sont"], ["ces", "ses", "c'est"]]
        case "de": return [["seit", "seid"], ["das", "dass"], ["war", "wahr"]]
        default: return []
        }
    }

    /// Match both BCP 47 (en-GB) and Apple (en_GB) identifiers. A regional
    /// fallback must still use the same language and writing system.
    static func spellingLanguage(for locale: Locale, available: [String]) -> String? {
        guard let code = locale.language.languageCode else { return nil }
        var fallback: String?
        for identifier in available {
            let candidate = Locale(identifier: identifier)
            guard candidate.language.languageCode == code,
                  candidate.language.script == locale.language.script else { continue }
            if candidate.region == locale.region { return identifier }
            if fallback == nil { fallback = identifier }
        }
        return fallback
    }

    #if canImport(UIKit)
    private static let checker = UITextChecker()

    private static func spellingGuesses(for word: String, locale: Locale) -> [String] {
        guard let language = spellingLanguage(for: locale, available: UITextChecker.availableLanguages) else {
            return []
        }
        let range = NSRange(word.startIndex..., in: word)
        return checker.guesses(forWordRange: range, in: word, language: language) ?? []
    }
    #endif
}
