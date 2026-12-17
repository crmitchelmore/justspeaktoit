import Foundation

/// Speaker-labelled live transcript for streaming providers that tag words or
/// tokens with a speaker. Confirmed pieces accumulate; the provisional tail is
/// replaced on every update, as the providers restate it. The snapshot's
/// `displayText` is the `Speaker N:` layout once two speakers have been heard,
/// and nil before that, so hosts keep their ordinary text until then.
///
/// Not synchronized: each client keeps one per run on its own state queue.
final class LiveSpeakerTurns: @unchecked Sendable {
    private var confirmed: [SpeakerDiarization.Piece] = []
    private var provisional: [SpeakerDiarization.Piece] = []

    func append(final pieces: [SpeakerDiarization.Piece]) {
        confirmed += pieces
        provisional = []
    }

    func replaceProvisional(with pieces: [SpeakerDiarization.Piece]) {
        provisional = pieces
    }

    /// Commits the provisional tail, as a provider does when a session closes.
    func commitProvisional() {
        confirmed += provisional
        provisional = []
    }

    var labelledText: String? { SpeakerDiarization.labelledTranscript(confirmed + provisional) }

    func snapshot() -> StreamingTranscriptSnapshot {
        StreamingTranscriptSnapshot(displayText: labelledText)
    }
}
