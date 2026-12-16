import Foundation

/// Finds and renames the speakers in a speaker-labelled transcript
/// (`Speaker 1: …` lines from `SpeakerDiarization`).
///
/// Names live in the transcript text itself, so a renamed speaker is saved with
/// the History item, syncs with its text and shows on every platform without a
/// new stored field. A transcript counts as speaker-labelled only when every
/// non-empty line starts with a label and at least two labels appear, so
/// ordinary dictation that happens to contain a colon is never mistaken for it.
public enum SpeakerTranscript {
    /// The name for the person at this device's microphone.
    public static let youName = "You"
    public static let maximumNameLength = 40

    /// Distinct speaker labels in order of first appearance, or empty when the
    /// text is not a speaker-labelled transcript.
    public static func speakers(in text: String) -> [String] {
        var labels: [String] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            guard let label = label(of: trimmed) else { return [] }
            if !labels.contains(label) { labels.append(label) }
        }
        return labels.count > 1 ? labels : []
    }

    /// The name with surrounding whitespace removed, or nil when it can't be a label.
    public static func validName(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maximumNameLength,
              !trimmed.contains(":"), !trimmed.contains(where: \.isNewline) else { return nil }
        return trimmed
    }

    /// Replaces `label` at the start of each of its lines with `name`. Text that
    /// is not speaker-labelled, an unknown label or an invalid name is returned
    /// unchanged. Renaming to another speaker's name merges the two.
    public static func renaming(_ label: String, to name: String, in text: String) -> String {
        guard let name = validName(name), name != label, speakers(in: text).contains(label) else { return text }
        return text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            let leading = line.prefix { $0 == " " || $0 == "\t" }
            let rest = line.dropFirst(leading.count)
            guard rest.hasPrefix(label + ": ") else { return String(line) }
            return String(leading) + name + String(rest.dropFirst(label.count))
        }.joined(separator: "\n")
    }

    /// A label as `SpeakerDiarization` writes it (`Speaker 3`), before naming.
    public static func isProviderLabel(_ label: String) -> Bool {
        label.hasPrefix("Speaker ") && label.dropFirst("Speaker ".count).allSatisfy(\.isNumber)
            && label.count > "Speaker ".count
    }

    private static func label(of line: String) -> String? {
        guard let range = line.range(of: ": ") else { return nil }
        let label = String(line[..<range.lowerBound])
        guard validName(label) == label, !line[range.upperBound...].trimmingCharacters(in: .whitespaces).isEmpty
        else { return nil }
        return label
    }
}

extension ApplicationHistoryItem {
    /// Speakers in the polished transcript, or the raw one when cleanup dropped
    /// the labels. Only a system-audio recording, or a transcript that still has
    /// a provider's `Speaker N` label, counts, so ordinary notes such as
    /// `Note: …` / `Reminder: …` are never offered for naming.
    public var transcriptSpeakers: [String] {
        let polished = SpeakerTranscript.speakers(in: postProcessedTranscription ?? "")
        let speakers = polished.isEmpty ? SpeakerTranscript.speakers(in: rawTranscription ?? "") : polished
        guard captureSource?.includesSystemAudio == true
                || speakers.contains(where: SpeakerTranscript.isProviderLabel) else { return [] }
        return speakers
    }

    /// The item with `label` renamed in its raw and polished transcripts, or nil
    /// when nothing would change.
    public func renamingSpeaker(_ label: String, to name: String, updatedAt: Date = Date()) -> Self? {
        let raw = rawTranscription.map { SpeakerTranscript.renaming(label, to: name, in: $0) }
        let polished = postProcessedTranscription.map { SpeakerTranscript.renaming(label, to: name, in: $0) }
        guard raw != rawTranscription || polished != postProcessedTranscription else { return nil }
        var item = Self(
            id: id, createdAt: createdAt, updatedAt: updatedAt, modelsUsed: modelsUsed, modelUsages: modelUsages,
            rawTranscription: raw, postProcessedTranscription: polished, recordingDuration: recordingDuration,
            cost: cost, audioFileURL: audioFileURL, networkExchanges: networkExchanges, events: events,
            phaseTimestamps: phaseTimestamps, trigger: trigger, personalCorrections: personalCorrections,
            errors: errors, source: source, postProcessingPrompt: postProcessingPrompt,
            diagnosticContext: diagnosticContext, latency: latency, desktopHistory: desktopHistory
        )
        item.captureSource = captureSource
        return item
    }
}
