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

    /// Once labelled text has been shown it stays authoritative, so a provisional
    /// second speaker that a later update withdraws never leaves the host folding
    /// fresh text onto a labelled draft.
    private var shownLabels = false

    var labelledText: String? { SpeakerDiarization.labelledTranscript(confirmed + provisional) }

    func snapshot() -> StreamingTranscriptSnapshot {
        if let labelled = labelledText {
            shownLabels = true
            return StreamingTranscriptSnapshot(displayText: labelled)
        }
        guard shownLabels else { return StreamingTranscriptSnapshot() }
        let plain = (confirmed + provisional).map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
        return StreamingTranscriptSnapshot(displayText: plain)
    }
}
