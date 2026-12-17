import Foundation
import SpeakCore

extension DesktopRecordingStore.Record {
    /// Speakers History offers for naming (`SpeakerTranscript.namingCandidates`).
    public var transcriptSpeakers: [String] {
        SpeakerTranscript.namingCandidates(
            raw: originalText, polished: processedText ?? correctedText,
            knownMultiSpeaker: captureSource?.includesSystemAudio == true || importedFile == true
        )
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
