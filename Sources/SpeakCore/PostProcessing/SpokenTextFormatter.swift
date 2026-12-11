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

    private static func applySpokenEmailsAndHandles(_ input: String) -> String {
        var result = input
        // e.g. "chris at example dot com" or "chris dot smith at company dot co dot uk"
        let emailPattern =
            #"(?i)\b([a-z0-9_]+(?:\s+dot\s+[a-z0-9_]+)*)\s+at\s+([a-z0-9-]+(?:\s+dot\s+[a-z0-9-]+)*)\s+dot\s+("#
            + emailTLDs
            + #")\b"#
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
                    .replacingOccurrences(of: #"\s+dot\s+"#, with: ".", options: .regularExpression)
                let domain = result[domainRange]
                    .lowercased()
                    .replacingOccurrences(of: #"\s+dot\s+"#, with: ".", options: .regularExpression)
                let tld = result[tldRange].lowercased()
                result.replaceSubrange(fullRange, with: "\(local)@\(domain).\(tld)")
            }
        }

        // Explicit "at sign <handle>" -> "@handle"
        result = replacing(
            in: result,
            pattern: #"(?i)\bat\s+sign\s+([a-z0-9_.-]+)\b"#,
            with: "@$1"
        )
        return result
    }

    // MARK: - Spoken lists

    private static func applySpokenLists(_ input: String) -> String {
        var result = input
        result = replacing(
            in: result,
            pattern: #"(?i)(?:^|\s+)(?:next\s+bullet|bullet\s+point)\s+"#,
            with: "\n• "
        )
        if result.hasPrefix("\n• ") {
            result.removeFirst()
        }

        // Convert sequential "number one ... number two ..." only when at least
        // "number one" and "number two" both appear.
        let hasOne = result.range(of: #"(?i)\bnumber\s+(?:one|1)\b"#, options: .regularExpression) != nil
        let hasTwo = result.range(of: #"(?i)\bnumber\s+(?:two|2)\b"#, options: .regularExpression) != nil
        if hasOne && hasTwo {
            let numberWords: [(String, String)] = [
                ("one|1", "1"), ("two|2", "2"), ("three|3", "3"),
                ("four|4", "4"), ("five|5", "5"), ("six|6", "6"),
                ("seven|7", "7"), ("eight|8", "8"), ("nine|9", "9"), ("ten|10", "10")
            ]
            for (word, digit) in numberWords {
                result = replacing(
                    in: result,
                    pattern: #"(?i)(?:^|\s+)number\s+(?:"# + word + #")[\s,:-]+"#,
                    with: "\n\(digit). "
                )
            }
            if result.hasPrefix("\n") {
                result.removeFirst()
            }
        }
        return result
    }

    // MARK: - Spoken punctuation

    private static func applySpokenPunctuation(_ input: String) -> String {
        var result = input
        let directReplacements: [(String, String)] = [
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
            (#"(?i)\s+\bclose\s+quote\b"#, "\"")
        ]
        for (pattern, replacement) in directReplacements {
            result = replacing(in: result, pattern: pattern, with: replacement)
        }

        // Guard "comma" and "period"/"full stop" against common noun phrases
        // such as "a period of time", "the comma", "grace period", etc.
        // Leading spaces before the replaced punctuation are collapsed in
        // `normalizeSpacingAndCapitalization`.
        result = replacing(
            in: result,
            pattern: #"(?i)(?<!\ba\s)(?<!\bthe\s)\bcomma\b"#,
            with: ","
        )
        let periodPattern = #"(?i)(?<!\ba\s)(?<!\bthe\s)(?<!\bgrace\s)"#
            + #"(?<!\btrial\s)(?<!\bwaiting\s)(?<!\btime\s)\b(?:full\s+stop|period)\b(?!\s+of\b)"#
        result = replacing(
            in: result,
            pattern: periodPattern,
            with: "."
        )
        return result
    }

    // MARK: - Spacing & capitalization

    private static func normalizeSpacingAndCapitalization(_ input: String) -> String {
        var result = input
        // Collapse repeated horizontal spaces without disturbing newlines.
        result = replacing(in: result, pattern: #" {2,}"#, with: " ")
        // Remove stray spaces before punctuation.
        result = replacing(in: result, pattern: #" +([.,!?;:])"#, with: "$1")
        // Ensure a space after punctuation when followed immediately by a letter.
        result = replacing(in: result, pattern: #"([,!?;:])([A-Za-z])"#, with: "$1 $2")
        // Trim spaces around newlines.
        result = replacing(in: result, pattern: #" *\n *"#, with: "\n")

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

    private static func applyStylePreset(_ input: String, preset: DictationStylePreset) -> String {
        switch preset {
        case .verbatim, .polished:
            return input
        case .casual:
            // Strip a single trailing period on short single-sentence messages
            // so quick replies feel natural, while keeping multi-sentence text
            // and ellipses ("...") intact.
            guard input.count <= 100,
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
            return replacing(in: input, pattern: #"(?m)^[-*]\s+"#, with: "• ")
        }
    }

    private static func replacing(in text: String, pattern: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }
}
