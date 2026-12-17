import Foundation

/// Speaker diarization ("who spoke when") shared by every platform.
///
/// - `isRequested` is a task-local flag hosts set around a transcription of a
///   recording that includes system audio (a meeting or call) or of an
///   imported audio file, so batch clients
///   ask their provider for speaker turns without threading a new parameter
///   through every `transcribeFile` signature.
/// - `supports(modelID:)` lists the catalogue models that return speaker turns,
///   so pickers can mark them and warn when the selected model cannot.
/// - `labelledTranscript(_:)` lays turns out as `Speaker N: text` lines, the
///   format `SpeakerTranscript` parses for naming speakers in History.
public enum SpeakerDiarization {
    @TaskLocal public static var isRequested = false

    /// Batch models whose client asks for, and labels, speaker turns. Soniox,
    /// GPT-4o Transcribe Diarize, Modulate and Mistral (when it returns
    /// speakers) label speakers on every request; the rest when `isRequested`.
    public static let batchModelIDs: Set<String> = [
        "openai/gpt-4o-transcribe-diarize",
        "soniox/stt-async-v6",
        "revai/default",
        GeminiTranscribeModels.batchCatalogID,
        "mistral/voxtral-mini-latest",
        MistralVoxtral3.miniBatchID,
        MistralVoxtral3.smallBatchID,
        "modulate/velma-2-stt-batch",
        "deepgram/nova-3",
        "deepgram/nova",
        "deepgram/enhanced",
        "deepgram/base",
        AssemblyAIModels.universal35ProBatchID,
        AssemblyAIModels.universal2BatchID,
        ModelCatalog.elevenLabsScribeV3BatchID,
        ModelCatalog.elevenLabsScribeV2BatchID,
        ModelCatalog.elevenLabsScribeV2MedicalBatchID,
        BatchTranscriptionModelIdentifiers.speechmaticsEnhanced,
        BatchTranscriptionModelIdentifiers.speechmaticsStandard,
        BatchTranscriptionModelIdentifiers.gladiaSolaria,
        XAISpeechToText.batchCatalogID,
        AzureTranscriptionModels.fast,
        AzureTranscriptionModels.mai2,
        AzureTranscriptionModels.mai25
    ]

    /// Streaming models that label speakers in their live transcript.
    /// Modulate labels speakers itself; Deepgram (v1, not Flux), Soniox and
    /// Speechmatics do when a host sets `LiveClientOptions.labelsSpeakers`.
    public static let liveModelIDs: Set<String> = [
        "modulate/velma-2-stt-streaming",
        "deepgram/nova-3-streaming",
        "deepgram/nova-2-streaming",
        "soniox/stt-rt-v6-streaming",
        "soniox/stt-rt-v5-streaming",
        "soniox/stt-rt-v4-streaming",
        "soniox/stt-rt-v3-streaming",
        "speechmatics/enhanced-streaming"
    ]

    public static func supports(modelID: String) -> Bool {
        batchModelIDs.contains(modelID) || liveModelIDs.contains(modelID)
    }

    /// Whether a recording from `source`, or an imported audio file (often a
    /// meeting, interview or call recording), should ask for speaker turns.
    public static func shouldRequest(
        for source: AudioCaptureSource?, importedFile: Bool, enabled: Bool
    ) -> Bool {
        enabled && (importedFile || source?.includesSystemAudio == true)
    }

    /// Whether a recording from `source` should ask for speaker turns.
    public static func shouldRequest(for source: AudioCaptureSource?, enabled: Bool) -> Bool {
        shouldRequest(for: source, importedFile: false, enabled: enabled)
    }

    /// Short picker badge for diarization-capable models.
    public static let badge = "Speakers"

    /// Shown when system audio or an imported file is transcribed with a model that cannot diarize.
    public static func unsupportedWarning(modelName: String) -> String {
        "\(modelName) can't tell speakers apart. Choose a model marked \"\(badge)\" "
            + "to label who said what in system audio and imported files."
    }

    /// One fragment of a transcript and the provider's raw speaker identifier.
    /// `text` carries its own leading spacing; a `nil` speaker continues the
    /// current turn (punctuation, spacing tokens).
    public struct Piece: Sendable, Equatable {
        public let speaker: String?
        public let text: String

        public init(speaker: String?, text: String) {
            self.speaker = speaker
            self.text = text
        }
    }

    /// `Speaker N: text` lines, numbered by first appearance, or `nil` when the
    /// pieces carry fewer than two speakers (a single voice stays unlabelled).
    public static func labelledTranscript(_ pieces: [Piece]) -> String? {
        var order: [String: Int] = [:]
        var turns: [(speaker: Int, text: String)] = []
        var leading = ""
        for piece in pieces {
            let raw = piece.speaker?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let raw, !raw.isEmpty {
                let index = order[raw] ?? {
                    let next = order.count + 1
                    order[raw] = next
                    return next
                }()
                if turns.last?.speaker == index {
                    turns[turns.count - 1].text += piece.text
                } else {
                    // Unattributed text before the first speaker opens their turn.
                    turns.append((index, leading + piece.text))
                    leading = ""
                }
            } else if turns.isEmpty {
                leading += piece.text
            } else {
                turns[turns.count - 1].text += piece.text
            }
        }
        guard order.count > 1 else { return nil }
        let lines = turns.compactMap { turn -> String? in
            let text = turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : "Speaker \(turn.speaker): \(text)"
        }
        return lines.joined(separator: "\n")
    }

    /// Space-joined word pieces, for providers that return bare words.
    public static func wordPieces<S: Sequence>(
        _ words: S, speaker: (S.Element) -> String?, text: (S.Element) -> String
    ) -> [Piece] {
        words.enumerated().map { index, word in
            Piece(speaker: speaker(word), text: (index == 0 ? "" : " ") + text(word))
        }
    }
}
