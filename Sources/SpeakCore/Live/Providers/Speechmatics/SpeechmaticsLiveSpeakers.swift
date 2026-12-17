import Foundation

extension SpeechmaticsLiveClient: StreamingTranscriptSnapshotProviding {
    /// Asks Speechmatics for `diarization: speaker` and lays the session out as
    /// `Speaker N:` turns (`transcriptSnapshot`). Set before `start`.
    public var labelsSpeakers: Bool {
        get { synchronized { speakerLabels } }
        set { synchronized { speakerLabels = newValue } }
    }

    /// `Speaker N:` turns once two speakers are heard while labelling speakers; otherwise empty.
    public func transcriptSnapshot(captureDuration _: TimeInterval) -> StreamingTranscriptSnapshot {
        synchronized { speakerLabels ? run.speakerTurns.snapshot() : StreamingTranscriptSnapshot() }
    }

    /// A transcript frame's `results` as speaker pieces: words carry their
    /// `alternatives[0].speaker`; punctuation follows its `attaches_to`, joining
    /// the word before it (the default) or, for `next`, the word after it.
    static func speakerPieces(from object: [String: Any]) -> [SpeakerDiarization.Piece] {
        var pieces: [SpeakerDiarization.Piece] = []
        var joinsNext = false
        for result in object["results"] as? [[String: Any]] ?? [] {
            guard let alternative = (result["alternatives"] as? [[String: Any]])?.first,
                  let content = alternative["content"] as? String else { continue }
            if result["type"] as? String == "punctuation" {
                let opening = result["attaches_to"] as? String == "next"
                pieces.append(.init(speaker: nil, text: (opening && !joinsNext ? " " : "") + content))
                joinsNext = opening
                continue
            }
            // `UU` is Speechmatics' "unknown speaker"; it continues the current turn.
            let speaker = (alternative["speaker"] as? String).flatMap { $0 == "UU" ? nil : $0 }
            pieces.append(.init(speaker: speaker, text: (joinsNext ? "" : " ") + content))
            joinsNext = false
        }
        return pieces
    }
}
