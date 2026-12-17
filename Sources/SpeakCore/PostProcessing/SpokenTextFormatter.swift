import Foundation

/// Output style preset applied deterministically after transcription.
public enum DictationStylePreset: String, CaseIterable, Codable, Identifiable, Sendable {
    case verbatim
    case casual
    case polished
    case notes

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .verbatim: return "Verbatim"
        case .casual: return "Casual"
        case .polished: return "Polished"
        case .notes: return "Notes"
        }
    }

    public var summary: String {
        switch self {
        case .verbatim:
            return "Keep spoken wording and punctuation as transcribed."
        case .casual:
            return "Natural messaging style without a stiff trailing period on short messages."
        case .polished:
            return "Clean punctuation, capitalization, and spacing for email and docs."
        case .notes:
            return "Format spoken items and line breaks cleanly for quick notes."
        }
    }
}

/// Configuration for deterministic spoken-command formatting.
public struct SpokenTextFormatterOptions: Codable, Equatable, Sendable {
    /// Desktop and Android opt in so existing dictations stay unchanged.
    static let portableDefaults = SpokenTextFormatterOptions(enabled: false)

    public var enabled: Bool
    public var spokenPunctuation: Bool
    public var spokenLists: Bool
    public var spokenEmailsAndHandles: Bool
    public var stylePreset: DictationStylePreset

    public init(
        enabled: Bool = true,
        spokenPunctuation: Bool = true,
        spokenLists: Bool = true,
        spokenEmailsAndHandles: Bool = true,
        stylePreset: DictationStylePreset = .polished
    ) {
        self.enabled = enabled
        self.spokenPunctuation = spokenPunctuation
        self.spokenLists = spokenLists
        self.spokenEmailsAndHandles = spokenEmailsAndHandles
        self.stylePreset = stylePreset
    }
}

/// Pure, deterministic, zero-latency formatter that converts spoken punctuation,
/// lists, and email addresses into written text and applies the selected
/// `DictationStylePreset`.
public enum SpokenTextFormatter {
    private static let emailTLDs = "com|org|net|io|co|uk|dev|ai|app|edu|gov|me|ca|de|fr|au"
    static let casualLimit = 100

    public static func format(
        _ text: String,
        options: SpokenTextFormatterOptions = SpokenTextFormatterOptions()
    ) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        guard options.enabled else { return trimmed }

        var result = trimmed
        if options.spokenEmailsAndHandles {
            result = applySpokenEmailsAndHandles(result)
        }
        if options.spokenLists {
            result = applySpokenLists(result)
        }
        if options.spokenPunctuation {
            result = applySpokenPunctuation(result)
        }
        result = normalizeSpacingAndCapitalization(result)
        result = applyStylePreset(result, preset: options.stylePreset)
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Spoken emails & handles

    static let emailPattern =
        #"(?i)\b([a-z0-9_]+(?:\s+dot\s+[a-z0-9_]+)*)\s+at\s+([a-z0-9-]+(?:\s+dot\s+[a-z0-9-]+)*)\s+dot\s+("#
        + emailTLDs + #")\b"#
    static let handlePattern = #"(?i)\bat\s+sign\s+([a-z0-9_.-]+)\b"#
    static let dotPattern = #"\s+dot\s+"#

    private static func applySpokenEmailsAndHandles(_ input: String) -> String {
        var result = input
        if let regex = try? NSRegularExpression(pattern: emailPattern) {
            let matches = regex.matches(
                in: result,
                range: NSRange(result.startIndex..., in: result)
            )
            for match in matches.reversed() {
                guard let fullRange = Range(match.range, in: result),
                      let localRange = Range(match.range(at: 1), in: result),
                      let domainRange = Range(match.range(at: 2), in: result),
                      let tldRange = Range(match.range(at: 3), in: result) else {
                    continue
                }
                let local = result[localRange]
                    .lowercased()
                    .replacingOccurrences(of: dotPattern, with: ".", options: .regularExpression)
                let domain = result[domainRange]
                    .lowercased()
                    .replacingOccurrences(of: dotPattern, with: ".", options: .regularExpression)
                let tld = result[tldRange].lowercased()
                result.replaceSubrange(fullRange, with: "\(local)@\(domain).\(tld)")
            }
        }

        // Explicit "at sign <handle>" -> "@handle"
        return replacing(in: result, pattern: handlePattern, with: "@$1")
    }

    // MARK: - Spoken lists

    static let bulletPattern = #"(?i)(?:^|\s+)(?:next\s+bullet|bullet\s+point)\s+"#
    private static let numberWords = [
        "one|1", "two|2", "three|3", "four|4", "five|5",
        "six|6", "seven|7", "eight|8", "nine|9", "ten|10"
    ]
    static let numberGuards = numberWords.prefix(2).map { #"(?i)\bnumber\s+(?:"# + $0 + #")\b"# }
    static let numberedItems = numberWords.enumerated().map { index, word in
        (#"(?i)(?:^|\s+)number\s+(?:"# + word + #")[\s,:-]+"#, "\n\(index + 1). ")
    }

    private static func applySpokenLists(_ input: String) -> String {
        var result = replacing(in: input, pattern: bulletPattern, with: "\n• ")
        if result.hasPrefix("\n• ") {
            result.removeFirst()
        }

        // Convert sequential "number one ... number two ..." only when at least
        // "number one" and "number two" both appear.
        if numberGuards.allSatisfy({ result.range(of: $0, options: .regularExpression) != nil }) {
            for (pattern, replacement) in numberedItems {
                result = replacing(in: result, pattern: pattern, with: replacement)
            }
            if result.hasPrefix("\n") {
                result.removeFirst()
            }
        }
        return result
    }

    // MARK: - Spoken punctuation

    // Order matters: recognise multi-word commands before individual punctuation words.
    static let punctuation: [(String, String)] = [
        (#"(?i)\s*\bnew\s+paragraph\b\s*"#, "\n\n"),
        (#"(?i)\s*\b(?:new|next)\s+line\b\s*"#, "\n"),
        (#"(?i)\s*\bquestion\s+mark\b"#, "?"),
        (#"(?i)\s*\bexclamation\s+(?:mark|point)\b"#, "!"),
        (#"(?i)\s*\bsemi\s*-?\s*colon\b"#, ";"),
        (#"(?i)\s*\bellipsis\b"#, "..."),
        (#"(?i)\s*\bdot\s+dot\s+dot\b"#, "..."),
        (#"(?i)\s*\bem\s+dash\b\s*"#, " — "),
        (#"(?i)\bopen\s+parenthesis\s+"#, "("),
        (#"(?i)\s+\bclose\s+parenthesis\b"#, ")"),
        (#"(?i)\bopen\s+quote\s+"#, "\""),
        (#"(?i)\s+\bclose\s+quote\b"#, "\""),
        // Keep noun phrases such as "the comma", "grace period" and "a period of time".
        (#"(?i)(?<!\ba\s)(?<!\bthe\s)\bcomma\b"#, ","),
        (#"(?i)(?<!\ba\s)(?<!\bthe\s)(?<!\bgrace\s)"#
            + #"(?<!\btrial\s)(?<!\bwaiting\s)(?<!\btime\s)\b(?:full\s+stop|period)\b(?!\s+of\b)"#, ".")
    ]

    private static func applySpokenPunctuation(_ input: String) -> String {
        punctuation.reduce(input) { replacing(in: $0, pattern: $1.0, with: $1.1) }
    }

    // MARK: - Spacing & capitalization

    static let spacing: [(String, String)] = [
        (#" {2,}"#, " "), (#" +([.,!?;:])"#, "$1"), (#"([,!?;:])([A-Za-z])"#, "$1 $2"), (#" *\n *"#, "\n")
    ]

    private static func normalizeSpacingAndCapitalization(_ input: String) -> String {
        let result = spacing.reduce(input) { replacing(in: $0, pattern: $1.0, with: $1.1) }

        // Capitalize first letter of each sentence / line / bullet item.
        // Only treat `.` / `!` / `?` as sentence terminators when followed by
        // whitespace or a newline so emails/domains (`chris.smith@example.com`)
        // stay lowercase.
        var output = ""
        output.reserveCapacity(result.count)
        var capitalizeNext = true
        var afterTerminator = false
        for scalar in result.unicodeScalars {
            let char = Character(scalar)
            if capitalizeNext && char.isLetter {
                output.append(String(char).uppercased())
                capitalizeNext = false
                afterTerminator = false
            } else {
                output.append(char)
                if char == "\n" {
                    capitalizeNext = true
                    afterTerminator = false
                } else if char == "." || char == "!" || char == "?" {
                    afterTerminator = true
                } else if afterTerminator && char.isWhitespace {
                    capitalizeNext = true
                    afterTerminator = false
                } else if !char.isWhitespace && char != "•" && char != "\"" && char != "(" {
                    capitalizeNext = false
                    afterTerminator = false
                }
            }
        }
        return output
    }

    // MARK: - Style presets

    static let notesPattern = #"(?m)^[-*]\s+"#

    private static func applyStylePreset(_ input: String, preset: DictationStylePreset) -> String {
        switch preset {
        case .verbatim, .polished:
            return input
        case .casual:
            // Strip a single trailing period on short single-sentence messages
            // so quick replies feel natural, while keeping multi-sentence text
            // and ellipses ("...") intact.
            guard input.count <= casualLimit,
                  input.hasSuffix("."),
                  !input.hasSuffix(".."),
                  !input.contains("\n") else {
                return input
            }
            let body = input.dropLast()
            if !body.contains(".") && !body.contains("!") && !body.contains("?") {
                return String(body)
            }
            return input
        case .notes:
            // Normalize leading markdown dashes/asterisks into bullet symbols.
            return replacing(in: input, pattern: notesPattern, with: "• ")
        }
    }

    private static func replacing(in text: String, pattern: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }
}
