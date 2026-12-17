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

    /// Speakers to offer for naming: those of the polished transcript, or of the
    /// raw one when cleanup dropped the labels. A transcript known to come from
    /// several voices (system audio or an imported file) always counts; any
    /// other only while it still has a provider's `Speaker N` label or a
    /// speaker marked **You**, so ordinary notes such as `Note: …` /
    /// `Reminder: …` are never offered for naming.
    public static func namingCandidates(raw: String?, polished: String?, knownMultiSpeaker: Bool) -> [String] {
        let fromPolished = speakers(in: polished ?? "")
        let found = fromPolished.isEmpty ? speakers(in: raw ?? "") : fromPolished
        guard knownMultiSpeaker || found.contains(where: { isProviderLabel($0) || $0 == youName }) else { return [] }
        return found
    }

    /// Cleanup output that keeps `raw`'s speaker turns. Text that is not
    /// speaker-labelled passes through. Cleanup that kept every label in order
    /// is used as is; one that returned one line per turn but dropped or
    /// changed the labels gets them back; anything else (turns merged, split or
    /// lost) falls back to `raw`, because who said what matters more than polish.
    public static func keepingTurns(of raw: String, in cleaned: String) -> String {
        let turns = lines(of: raw)
        guard speakers(in: raw).count > 1 else { return cleaned }
        let rawLabels = turns.compactMap(label(of:))
        let output = lines(of: cleaned)
        if output.compactMap(label(of:)) == rawLabels, output.count == rawLabels.count { return cleaned }
        // Labels moved or replaced, or turns merged or split: who said what is no longer trustworthy.
        guard output.count == rawLabels.count, !output.contains(where: { label(of: $0) != nil }) else { return raw }
        return zip(rawLabels, output).map { label, line in
            let body = line.hasPrefix(label + ": ") ? String(line.dropFirst(label.count + 2)) : line
            return label + ": " + body.trimmingCharacters(in: .whitespaces)
        }.joined(separator: "\n")
    }

    private static func lines(of text: String) -> [String] {
        text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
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
    /// Speakers to offer for naming (`SpeakerTranscript.namingCandidates`).
    public var transcriptSpeakers: [String] {
        SpeakerTranscript.namingCandidates(
            raw: rawTranscription, polished: postProcessedTranscription,
            knownMultiSpeaker: captureSource?.includesSystemAudio == true || source == .importedFile
        )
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

extension HistoryRecord {
    /// Speakers to offer for naming (`SpeakerTranscript.namingCandidates`).
    public var transcriptSpeakers: [String] {
        SpeakerTranscript.namingCandidates(
            raw: rawTranscription, polished: postProcessedTranscription,
            knownMultiSpeaker: captureSource?.includesSystemAudio == true || source == .importedFile
        )
    }

    /// The record with `label` renamed in its raw and polished transcripts, or
    /// nil when nothing would change.
    public func renamingSpeaker(_ label: String, to name: String, updatedAt: Date = Date()) -> Self? {
        let raw = rawTranscription.map { SpeakerTranscript.renaming(label, to: name, in: $0) }
        let polished = postProcessedTranscription.map { SpeakerTranscript.renaming(label, to: name, in: $0) }
        guard raw != rawTranscription || polished != postProcessedTranscription else { return nil }
        return Self(
            id: id, createdAt: createdAt, updatedAt: updatedAt, modelsUsed: modelsUsed, modelUsages: modelUsages,
            rawTranscription: raw, postProcessedTranscription: polished, recordingDuration: recordingDuration,
            cost: cost, audioFileURL: audioFileURL, networkExchanges: networkExchanges, events: events,
            phaseTimestamps: phaseTimestamps, trigger: trigger, personalCorrections: personalCorrections,
            errors: errors, source: source, postProcessingPrompt: postProcessingPrompt,
            diagnosticContext: diagnosticContext, latency: latency, desktopHistory: desktopHistory,
            model: model, wordCount: wordCount, originPlatform: originPlatform, errorMessage: errorMessage,
            requestContext: requestContext, requestFailure: requestFailure, captureSource: captureSource
        )
    }
}

/// Names given to speakers in earlier transcripts, offered when naming a new one.
/// They come from History itself (the names live in transcript text), so they
/// sync with it and need no store of their own.
public enum SpeakerNameMemory {
    /// Distinct names from `speakerLists` (each a transcript's speakers, newest
    /// transcript first), most recent first, without `Speaker N` labels or **You**.
    /// A lazy sequence is read only until `limit` names are found.
    public static func recentNames<Lists: Sequence>(
        from speakerLists: Lists, limit: Int = 8
    ) -> [String] where Lists.Element == [String] {
        var names: [String] = []
        for name in speakerLists.joined()
        where !SpeakerTranscript.isProviderLabel(name) && name != SpeakerTranscript.youName
            && !names.contains(name) {
            names.append(name)
            if names.count == limit { break }
        }
        return names
    }
}
