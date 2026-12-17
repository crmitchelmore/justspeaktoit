import Foundation

extension DeepgramLiveClient: StreamingTranscriptSnapshotProviding {
    /// Asks Deepgram v1 models to `diarize` and lays the session out as
    /// `Speaker N:` turns (`transcriptSnapshot`). Set before `start`.
    public var labelsSpeakers: Bool {
        get { synchronized { speakerLabels } }
        set { synchronized { speakerLabels = newValue } }
    }

    /// `Speaker N:` turns once two speakers are heard while labelling speakers; otherwise empty.
    public func transcriptSnapshot(captureDuration _: TimeInterval) -> StreamingTranscriptSnapshot {
        synchronized { speakerLabels ? run.speakerTurns.snapshot() : StreamingTranscriptSnapshot() }
    }

    /// Folds a result's speaker-tagged words into the run's turns. State queue only.
    func recordSpeakers(_ json: String, isFinal: Bool, _ active: DeepgramLiveRun) {
        let pieces = Self.speakerPieces(from: json)
        if isFinal {
            active.speakerTurns.append(final: pieces)
        } else { active.speakerTurns.replaceProvisional(with: pieces) }
    }
}
