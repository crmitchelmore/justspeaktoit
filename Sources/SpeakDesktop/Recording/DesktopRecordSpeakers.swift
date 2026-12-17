import Foundation
import SpeakCore

extension DesktopRecordingStore.Record {
    /// Speakers History offers for naming (`SpeakerTranscript.namingCandidates`).
    public var transcriptSpeakers: [String] {
        SpeakerTranscript.namingCandidates(
            raw: originalText, polished: processedText ?? correctedText, knownMultiSpeaker: knownMultiSpeaker
        )
    }

    /// Speakers of the transcript shown for `variant`, so naming always changes the text on screen.
    public func transcriptSpeakers(shown variant: DesktopTranscriptVariant) -> [String] {
        SpeakerTranscript.namingCandidates(
            raw: nil, polished: text(for: variant), knownMultiSpeaker: knownMultiSpeaker
        )
    }

    /// History sync carries only the text, so a synced copy transcribed by a model that
    /// labels speakers counts too; that keeps names editable after every label is named.
    private var knownMultiSpeaker: Bool {
        captureSource?.includesSystemAudio == true || importedFile == true
            || (isSyncedCopy && SpeakerDiarization.supports(modelID: modelIdentifier))
    }

    /// The record with `label` renamed in its original, corrected and processed
    /// transcripts, or nil when nothing would change.
    public func renamingSpeaker(_ label: String, to name: String) -> Self? {
        func rename(_ text: String?) -> String? { text.map { SpeakerTranscript.renaming(label, to: name, in: $0) } }
        var renamed = self
        if let result {
            renamed.result = TranscriptionResult(
                text: rename(result.text) ?? result.text, segments: result.segments, confidence: result.confidence,
                duration: result.duration, modelIdentifier: result.modelIdentifier, cost: result.cost,
                rawPayload: result.rawPayload, debugInfo: result.debugInfo
            )
        }
        renamed.correctedText = rename(correctedText)
        renamed.processedText = rename(processedText)
        guard renamed.result?.text != result?.text || renamed.correctedText != correctedText
            || renamed.processedText != processedText else { return nil }
        return renamed
    }
}
