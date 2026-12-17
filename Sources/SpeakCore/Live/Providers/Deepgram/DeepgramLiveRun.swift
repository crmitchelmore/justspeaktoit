import Foundation

/// All fields are confined to DeepgramLiveClient's serial state queue. Each
/// session owns its own counters so late sends cannot release a new run's budget.
final class DeepgramLiveRun: @unchecked Sendable {
    enum Phase { case idle, connecting, active, finishing, closed }
    var phase = Phase.idle
    var connection: (any StreamingWebSocketConnection)?
    var ready = false
    var outgoing: [Data] = []
    var sending = false
    var sendID: UInt64 = 0
    var closeSent = false
    let sendBudget: StreamingAudioSendBudget
    var accumulated = TranscriptAccumulator(shape: .standaloneSegments)
    /// Speaker-labelled text, kept only when the client labels speakers.
    let speakerTurns = LiveSpeakerTurns()
    /// Flux only: the latest interim text of the turn still open. `CloseStream`
    /// never emits `EndOfTurn`, so Deepgram documents this as the final text.
    var openFluxTurn: String?
    var waiters: [CheckedContinuation<String?, Never>] = []
    var onTranscript: ((String, Bool) -> Void)?
    var onError: ((Error) -> Void)?

    init(sampleRate: Int) {
        self.sendBudget = StreamingAudioSendBudget(
            sampleRate: sampleRate, seconds: StreamingAudioPreroll.defaultBudgetSeconds
        )
    }

    /// Folds a final into the transcript; for Flux, tracks the turn still open.
    func record(_ text: String, isFinal: Bool, flux: Bool) {
        if isFinal { accumulated.append(final: text) }
        if flux { openFluxTurn = isFinal ? nil : text }
    }

    /// Folds a Flux turn left open at close into the finals, once.
    func settledTranscript() -> String? {
        if let open = openFluxTurn {
            openFluxTurn = nil
            accumulated.append(final: open)
        }
        return accumulated.transcriptOrNil
    }
}
