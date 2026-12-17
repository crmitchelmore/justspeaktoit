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
    /// `alternatives[0].speaker`, punctuation attaches to the word before it.
    static func speakerPieces(from object: [String: Any]) -> [SpeakerDiarization.Piece] {
        (object["results"] as? [[String: Any]] ?? []).compactMap { result in
            guard let alternative = (result["alternatives"] as? [[String: Any]])?.first,
                  let content = alternative["content"] as? String else { return nil }
            if result["type"] as? String == "punctuation" { return .init(speaker: nil, text: content) }
            // `UU` is Speechmatics' "unknown speaker"; it continues the current turn.
            let speaker = (alternative["speaker"] as? String).flatMap { $0 == "UU" ? nil : $0 }
            return .init(speaker: speaker, text: " " + content)
        }
    }
}
