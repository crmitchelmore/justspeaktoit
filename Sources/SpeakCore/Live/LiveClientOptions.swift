import Foundation

/// Provider-specific preferences passed through the shared live-client factory.
public struct ModulateLiveOptions: Sendable, Equatable {
    public let speakerDiarization: Bool
    public let emotionSignal: Bool
    public let accentSignal: Bool
    public let piiPhiTagging: Bool

    public init(
        speakerDiarization: Bool = false,
        emotionSignal: Bool = false,
        accentSignal: Bool = false,
        piiPhiTagging: Bool = false
    ) {
        self.speakerDiarization = speakerDiarization
        self.emotionSignal = emotionSignal
        self.accentSignal = accentSignal
        self.piiPhiTagging = piiPhiTagging
    }

    public static let none = ModulateLiveOptions()
}

/// Options whose meaning differs between live transcription providers.
public struct LiveClientOptions: Sendable, Equatable {
    public let keywords: [String]
    public let assemblyAIKeyterms: [String]
    public let modulate: ModulateLiveOptions
    public let postStopFinalizeBudget: TimeInterval?
    public let stopGracePeriod: TimeInterval
    public private(set) var pronunciationKeyterms: AssemblyAIPronunciationKeyterms.Selection?
    /// Ask streaming providers that can tell speakers apart for `Speaker N:`
    /// turns (`SpeakerDiarization.liveModelIDs`), as hosts do for system audio.
    public private(set) var labelsSpeakers = false

    public init(
        keywords: [String] = [],
        assemblyAIKeyterms: [String] = [],
        modulate: ModulateLiveOptions = .none
    ) {
        self.keywords = keywords
        self.assemblyAIKeyterms = assemblyAIKeyterms
        self.modulate = modulate
        self.postStopFinalizeBudget = nil
        self.stopGracePeriod = 0
    }

    public init(
        keywords: [String],
        assemblyAIKeyterms: [String],
        modulate: ModulateLiveOptions,
        postStopFinalizeBudget: TimeInterval?,
        stopGracePeriod: TimeInterval
    ) {
        self.keywords = keywords
        self.assemblyAIKeyterms = assemblyAIKeyterms
        self.modulate = modulate
        self.postStopFinalizeBudget = Self.sanitized(postStopFinalizeBudget)
        self.stopGracePeriod = Self.sanitized(stopGracePeriod) ?? 0
    }

    public func capturingPronunciationKeyterms(_ selection: AssemblyAIPronunciationKeyterms.Selection?) -> Self {
        var captured = self
        captured.pronunciationKeyterms = selection
        return captured
    }

    public func labellingSpeakers(_ labels: Bool) -> Self {
        var labelled = self
        labelled.labelsSpeakers = labels
        return labelled
    }

    public func includingPronunciationWords(_ words: [String]) -> Self {
        guard let pronunciationKeyterms, pronunciationKeyterms.modern == nil else { return self }
        let selection = pronunciationKeyterms.capturingModernWords(words)
        return Self(
            keywords: keywords, assemblyAIKeyterms: selection.keyterms, modulate: modulate,
            postStopFinalizeBudget: postStopFinalizeBudget, stopGracePeriod: stopGracePeriod
        ).capturingPronunciationKeyterms(selection).labellingSpeakers(labelsSpeakers)
    }

    private static func sanitized(_ value: TimeInterval?) -> TimeInterval? {
        guard let value, value.isFinite else { return nil }
        return max(0, value)
    }
}
