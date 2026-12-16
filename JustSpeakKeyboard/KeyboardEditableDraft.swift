import Foundation

/// Local to one take. Reapply the edits from the last user interaction, never
/// from a previous recognizer revision, which may briefly retract whole words.
struct KeyboardEditableDraft {
    private(set) var text = ""
    private var edited: [Token] = []
    private var displayed: [Token] = []
    var hasEdits: Bool { !edited.isEmpty }
    var erased: Bool {
        hasEdits && edited.contains { $0.word.change != nil }
            && text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)).isEmpty
    }

    mutating func update(_ transcript: String) {
        guard hasEdits else { text = transcript; return }
        displayed = project(onto: transcript)
        text = Self.render(displayed)
    }

    func applyingEdits(to final: String) -> String {
        guard hasEdits, !final.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return final }
        guard !erased else { return "" }
        let tokens = project(onto: final)
        // A recognizer may add punctuation after the user erases every word.
        if tokens.contains(where: { $0.word.change != nil }),
           tokens.allSatisfy({ $0.word.text.isEmpty }) { return "" }
        return Self.render(tokens)
    }

    mutating func edit(_ range: NSRange, replacement: String) {
        guard valid(range), (text as NSString).substring(with: range) != replacement else { return }
        if displayed.isEmpty { displayed = Self.tokenize(text) }
        var offset = 0
        var insertion: String? = replacement
        for index in displayed.indices {
            displayed[index].word.apply(range, at: &offset, insertion: &insertion, gap: false)
            displayed[index].gap.apply(range, at: &offset, insertion: &insertion, gap: true)
        }
        edited = displayed
        text = Self.render(displayed)
    }

    func originalWord(at range: NSRange) -> String? {
        guard range.length > 0, valid(range) else { return nil }
        var offset = 0
        for token in displayed {
            let length = token.word.text.utf16.count
            if range.location == offset, range.length == length {
                return token.word.change?.original
            }
            offset += length + token.gap.text.utf16.count
        }
        return nil
    }

    private func valid(_ range: NSRange) -> Bool {
        let count = text.utf16.count
        guard range.location >= 0, range.location <= count,
              range.length >= 0, range.length <= count - range.location else { return false }
        return String.Index(utf16Offset: range.location, in: text).samePosition(in: text) != nil
            && String.Index(utf16Offset: range.upperBound, in: text).samePosition(in: text) != nil
    }
}

private extension KeyboardEditableDraft {
    struct Change {
        let original: String
        let replacement: String
    }

    struct Part {
        var source = ""
        var change: Change?
        var text: String { change?.replacement ?? source }

        /// A caret on a word boundary belongs to the gap, so typing a space
        /// does not lock the preceding word against a better final spelling.
        mutating func apply(_ range: NSRange, at offset: inout Int, insertion: inout String?, gap: Bool) {
            let end = offset + text.utf16.count
            defer { offset = end }
            let start = max(offset, range.location)
            let stop = min(end, range.upperBound)
            if range.length == 0 {
                guard insertion != nil, start == stop, gap || (start > offset && start < end) else { return }
            } else {
                guard start < stop else { return }
            }
            let local = NSRange(location: start - offset, length: stop - start)
            let value = (text as NSString).replacingCharacters(in: local, with: insertion ?? "")
            change = Change(original: change?.original ?? source, replacement: value)
            insertion = nil
        }
    }

    /// Punctuation and whitespace live between words. The first token holds
    /// the leading gap, even when there are no words yet.
    struct Token {
        var word = Part()
        var gap = Part()

        mutating func applyGap(from old: Part) {
            guard let edit = old.change else { return }
            var value = edit.replacement
            if edit.original.isEmpty && !value.isEmpty && value.allSatisfy(\.isWhitespace) {
                // A typed space absorbs the model's next separator, keeping
                // any punctuation the final model supplied before it.
                value = String(gap.source.prefix { !$0.isWhitespace }) + value
            } else if edit.original.last?.isWhitespace != true, value.last?.isWhitespace != true,
                      let separator = gap.source.last, separator.isWhitespace {
                // Deleting a trailing full stop must not join the next word.
                value.append(separator)
            }
            gap.change = Change(original: edit.original, replacement: value)
        }
    }

    static func tokenize(_ text: String) -> [Token] {
        var tokens = [Token()]
        var previous = text.startIndex
        text.enumerateSubstrings(in: text.startIndex..., options: [.byWords, .substringNotRequired]) { _, word, _, _ in
            tokens[tokens.count - 1].gap.source = String(text[previous..<word.lowerBound])
            tokens.append(Token(word: Part(source: String(text[word]))))
            previous = word.upperBound
        }
        tokens[tokens.count - 1].gap.source = String(text[previous...])
        return tokens
    }

    static func render(_ tokens: [Token]) -> String {
        tokens.reduce(into: "") { $0 += $1.word.text + $1.gap.text }
    }
}

private extension KeyboardEditableDraft {
    /// Align whole words so a corrected homophone stays corrected when the
    /// final pass changes capitalization, punctuation or surrounding words.
    /// Pair substitutions in order within each run of differing words.
    func project(onto transcript: String) -> [Token] {
        let incoming = Self.tokenize(transcript)
        let (removed, added) = Self.differences(edited, incoming)
        var result: [Token] = []
        var old = 0
        var new = 0
        while old < edited.count && new < incoming.count {
            if removed.contains(old) == added.contains(new) {
                var change = edited[old].word.change
                if let change, change.replacement.isEmpty, new + 1 < incoming.count,
                   added.contains(new + 1),
                   (incoming[new].word.source + incoming[new + 1].word.source).lowercased()
                   == change.original.lowercased() {
                    // A deleted compound can return as two words in the final.
                    new += 1
                }
                if let replacement = change?.replacement, replacement.contains(" "),
                   let end = Self.matchSplit(replacement, in: incoming, from: new), added.contains(end) {
                    // The recognizer has already made the user's word split.
                    // Consume those words once, retaining the separator after them.
                    result.append(contentsOf: incoming[new..<end])
                    new = end
                    change = nil
                }
                var token = incoming[new]
                token.word.change = change
                token.applyGap(from: edited[old].gap)
                result.append(token)
                old += 1
                new += 1
            } else if added.contains(new) {
                result.append(incoming[new])
                new += 1
            } else {
                Self.retainDeletion(edited[old], in: &result)
                old += 1
            }
        }
        for token in edited.dropFirst(old) { Self.retainDeletion(token, in: &result) }
        result.append(contentsOf: incoming.dropFirst(new))
        Self.removeOrphanedSpaces(in: &result)
        return result
    }

    /// If a partial retracts a deleted word, keep its zero-width edit so
    /// the next user action can't forget the deletion when speech returns.
    static func retainDeletion(_ token: Token, in result: inout [Token]) {
        guard token.word.change?.replacement == "" else { return }
        result.append(Token(word: token.word))
    }

    static func removeOrphanedSpaces(in result: inout [Token]) {
        var sawWord = false
        for index in result.indices.dropFirst() {
            if !result[index].word.text.isEmpty {
                sawWord = true
            } else if !sawWord || (result[index - 1].gap.text.last?.isWhitespace == true
                && result[index].gap.text.allSatisfy(\.isWhitespace)) {
                // A deleted word cannot introduce a leading or doubled space.
                result[index].gap.change = Change(original: result[index].gap.source, replacement: "")
            }
        }
    }

    static func matchSplit(_ replacement: String, in incoming: [Token], from start: Int) -> Int? {
        let parts = replacement.lowercased().split(whereSeparator: \.isWhitespace)
        guard parts.count > 1, incoming.count - start >= parts.count else { return nil }
        for (offset, part) in parts.enumerated() where incoming[start + offset].word.source.lowercased() != part {
            return nil
        }
        return start + parts.count - 1
    }

    /// Bound the diff's work and storage in the keyboard extension. Extremely
    /// long takes retain positional edits and still accept every new word.
    static func differences(_ old: [Token], _ new: [Token]) -> (Set<Int>, Set<Int>) {
        guard max(old.count, new.count) <= 512 else { return ([], []) }
        let before = old.map { $0.word.source.lowercased() }
        let after = new.map { $0.word.source.lowercased() }
        var removed = Set<Int>()
        var added = Set<Int>()
        for change in after.difference(from: before) {
            switch change {
            case let .remove(index, _, _): removed.insert(index)
            case let .insert(index, _, _): added.insert(index)
            }
        }
        return (removed, added)
    }
}
