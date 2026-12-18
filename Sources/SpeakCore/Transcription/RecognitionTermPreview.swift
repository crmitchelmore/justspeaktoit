import Foundation

/// Preview the actual request, not a promise that the recognizer will use every hint.
public struct RecognitionTermPreview: Sendable {
    public let sent: [String]
    public let duplicates: [String]
    public let invalid: [String]
    public let overflow: [String]
    public let ignoredSeeds: [String]

    public static func meta(_ raw: String) -> Self {
        let words = raw.components(separatedBy: CharacterSet(charactersIn: ",\n"))
        return Self(words, encode: { MetaMuseVoiceTranscribe.keywords(from: $0.joined(separator: ",")) })
    }

    public static func assemblyAIStreaming(_ words: [String], ignoredSeeds: [String]) -> Self {
        Self(words, ignored: ignoredSeeds, encode: AssemblyAIStreamingRequest.wireKeyterms)
    }

    private init(_ words: [String], ignored: [String] = [], encode: ([String]) -> [String]) {
        let terms = words.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        sent = encode(terms)
        var seen = Set<String>()
        var duplicates: [String] = []
        var invalid: [String] = []
        var overflow: [String] = []
        var index = 0
        for term in terms {
            if encode([term]).isEmpty {
                invalid.append(term)
                continue
            }
            let duplicate = !seen.insert(term.lowercased()).inserted
            if duplicate { duplicates.append(term) }
            // AssemblyAI preserves duplicates on the wire. Meta removes them.
            if index < sent.count, sent[index] == term {
                index += 1
            } else if !duplicate {
                overflow.append(term)
            }
        }
        self.duplicates = duplicates
        self.invalid = invalid
        self.overflow = overflow
        ignoredSeeds = ignored.filter { !seen.contains($0.lowercased()) }
    }

    public var summary: String {
        var lines = ["In request (\(sent.count)): " + sent.joined(separator: ", ")]
        for (title, words) in [
            ("Duplicates", duplicates), ("Invalid", invalid), ("Ignored dictionary terms", ignoredSeeds),
            ("Over limit", overflow)
        ] where !words.isEmpty {
            lines.append(title + ": " + words.joined(separator: ", "))
        }
        if !overflow.isEmpty { lines.append("Move important terms to the start of the list.") }
        return lines.joined(separator: "\n")
    }
}
