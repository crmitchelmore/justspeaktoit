import Foundation

package enum HistoryRecordingState: String, Sendable {
    case checking = "Checking recording…"
    case available = "Recording available here"
    case unavailable = "Recording missing or unreadable"
    case synced = "Synced text only"
    case unlinked = "No local recording linked"
}

package enum HistoryRecovery {
    package static func summary(
        audio: HistoryRecordingState, hasText: Bool, final: Bool?, delivery: String? = nil
    ) -> String {
        let action: String
        if hasText {
            action = "Copy the saved text first."
        } else if audio == .available {
            action = "Listen before retrying."
        } else {
            action = "Check the original device or recording folder."
        }
        let text: String
        switch (hasText, final) {
        case (false, _): text = "No text saved"
        case (true, true): text = "Final text saved"
        case (true, false): text = "Partial text saved · No final text recorded"
        case (true, nil): text = "Text saved · Final status unknown"
        }
        return "\(action) \(audio.rawValue) · \(text) · \(delivery ?? "Delivery not verified")"
    }
}

/// Local alignment with fixed lookahead. Long rewrites become one replacement rather than a
/// quadratic edit matrix. Spaces and punctuation remain tokens, including trailing punctuation.
package struct HistoryCleanupDiff: Sendable {
    package struct Change: Equatable, Sendable {
        package let before: String
        package let after: String
        package let position: Int

        package var description: String {
            let original = before.isEmpty ? "nothing" : before.debugDescription
            let polished = after.isEmpty ? "nothing" : after.debugDescription
            return "At character \(position) · Original: \(original) · Polished: \(polished)"
        }
    }

    package let changes: [Change]

    package init(original: String, polished: String) {
        let raw = Self.tokens(original)
        let clean = Self.tokens(polished)
        var left = 0
        var right = 0
        var position = 1
        var edits: [Change] = []
        while left < raw.count || right < clean.count {
            if left < raw.count, right < clean.count, raw[left] == clean[right] {
                position += raw[left].count
                left += 1
                right += 1
                continue
            }
            let start = left
            let other = right
            while left < raw.count, right < clean.count {
                if let match = Self.anchor(raw, clean, left, right) {
                    (left, right) = match
                    break
                }
                left += 1
                right += 1
            }
            if left == raw.count || right == clean.count {
                left = raw.count
                right = clean.count
            }
            let before = raw[start..<left].joined()
            edits.append(Change(before: before, after: clean[other..<right].joined(), position: position))
            position += before.count
        }
        changes = edits
    }

    private static func anchor(
        _ raw: [String], _ clean: [String], _ left: Int, _ right: Int
    ) -> (Int, Int)? {
        for distance in 0...8 {
            for advance in 0...distance {
                let first = left + advance
                let second = right + distance - advance
                guard first < raw.count, second < clean.count, raw[first] == clean[second] else { continue }
                return (first, second)
            }
        }
        return nil
    }

    private static func tokens(_ text: String) -> [String] {
        var result: [String] = []
        var word = ""
        for character in text {
            if character.isLetter || character.isNumber {
                word.append(character)
            } else {
                if !word.isEmpty { result.append(word); word = "" }
                result.append(String(character))
            }
        }
        if !word.isEmpty { result.append(word) }
        return result
    }

    package func caption(at index: Int) -> String {
        guard changes.indices.contains(index) else { return "No cleanup changes." }
        return "Change \(index + 1) of \(changes.count). \(changes[index].description)"
    }
}
