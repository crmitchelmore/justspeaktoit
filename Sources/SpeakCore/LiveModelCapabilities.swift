import Foundation

/// Identifiers for the user-facing "Processing Speed" modes.
///
/// This lives in `SpeakCore` (rather than alongside `AppSettings.SpeedMode`)
/// so that the model catalogue can declare which modes a model supports
/// without taking a dependency on the macOS app target.
///
/// Raw values intentionally match `AppSettings.SpeedMode.rawValue` so the two
/// enums can be bridged 1:1 by raw value.
public enum SpeedModeID: String, Sendable, CaseIterable, Hashable {
    case instant
    case livePolish

    public var displayName: String {
        switch self {
        case .instant: return "Instant"
        case .livePolish: return "Auto-Clean"
        }
    }
}

/// Per-model capabilities that influence the live transcription pipeline.
public struct LiveModelCapabilities: Sendable, Hashable {
    /// The set of `SpeedModeID`s this model supports. `instant` is always
    /// supported — it represents the raw passthrough of the provider's
    /// transcript with no live LLM rewriting.
    public let supportedSpeedModes: Set<SpeedModeID>

    /// How long the live controller should wait, after the user stops
    /// recording, for the provider to deliver its final transcript.
    ///
    /// Most streaming providers (Deepgram, Soniox, ElevenLabs) finalise
    /// during the session, so the budget is 0. AssemblyAI Universal-3.6 Pro
    /// commits one formatted transcript at end-of-turn, so its budget remains
    /// non-zero to capture a ForceEndpoint response before teardown.
    public let postStopFinalizeBudget: TimeInterval

    /// Whether the existing live protocol accepts a spoken-language hint.
    /// Hosts must also implement forwarding before exposing this capability.
    /// Unknown models remain conservative until their wire contract is verified.
    public let supportsLanguageHint: Bool

    /// Preserves the existing public initializer, including function references.
    public init(
        supportedSpeedModes: Set<SpeedModeID>,
        postStopFinalizeBudget: TimeInterval = 0
    ) {
        self.init(
            supportedSpeedModes: supportedSpeedModes, postStopFinalizeBudget: postStopFinalizeBudget,
            supportsLanguageHint: false
        )
    }

    public init(
        supportedSpeedModes: Set<SpeedModeID>,
        postStopFinalizeBudget: TimeInterval = 0,
        supportsLanguageHint: Bool
    ) {
        self.supportedSpeedModes = supportedSpeedModes
        self.postStopFinalizeBudget = postStopFinalizeBudget
        self.supportsLanguageHint = supportsLanguageHint
    }

    /// The default for any model that doesn't appear in the lookup table:
    /// instant only, no finalisation wait.
    public static let `default` = LiveModelCapabilities(
        supportedSpeedModes: [.instant],
        postStopFinalizeBudget: 0
    )
}

extension ModelCatalog {
    /// Look up the live transcription capabilities for the given model id.
    ///
    /// Unknown ids fall back to `LiveModelCapabilities.default` (instant only).
    public static func liveCapabilities(for modelID: String) -> LiveModelCapabilities {
        if let exact = liveCapabilityRegistry[modelID] {
            return exact
        }
        // Conservative fallback: any other model is treated as instant-only.
        // Add explicit entries above to opt a model into richer modes.
        return .default
    }

    /// Explicit per-model capability registry. Keep in sync with
    /// `ModelCatalog.liveTranscription`: every catalogue entry that needs an
    /// API key must appear here, or `AppSettings.enforceSpeedModeConstraints()`
    /// silently rewrites the user's speed mode to `.instant` whenever that
    /// model is selected. `LiveModelCapabilitiesTests` asserts that parity.
    static let liveCapabilityRegistry: [String: LiveModelCapabilities] = [
        FileSpeechProvider.reson8LiveID: LiveModelCapabilities(
            supportedSpeedModes: [.instant, .livePolish],
            postStopFinalizeBudget: FileSpeechProvider.reson8FinishBudget,
            supportsLanguageHint: true
        ),
        Reson8Model.rumble2.liveID: LiveModelCapabilities(
            supportedSpeedModes: [.instant, .livePolish],
            postStopFinalizeBudget: FileSpeechProvider.reson8FinishBudget,
            supportsLanguageHint: true
        ),
        AlibabaSpeechModels.funLive: LiveModelCapabilities(
            supportedSpeedModes: [.instant, .livePolish], postStopFinalizeBudget: 5
        ),
        AzureTranscriptionModels.mai2Streaming: LiveModelCapabilities(
            supportedSpeedModes: [.instant, .livePolish], postStopFinalizeBudget: 5
        ),
        AzureTranscriptionModels.speechLive: LiveModelCapabilities(
            supportedSpeedModes: [.instant, .livePolish], postStopFinalizeBudget: 5
        ),
        AzureTranscriptionModels.maiLive: LiveModelCapabilities(
            supportedSpeedModes: [.instant, .livePolish], postStopFinalizeBudget: 5
        ),
        // Apple on-device — raw passthrough only.
        "apple/local/SFSpeechRecognizer": .default,
        "apple/local/SpeechTranscriber": .default,
        "apple/local/DictationTranscriber": .default,
        "apple/local/Dictation": .default,

        // Streaming providers that emit incremental finals during the session.
        // Live Polish is supported because MainManager's incremental tail
        // rewrite pipeline only needs incremental text updates.
        "deepgram/nova-3-streaming": LiveModelCapabilities(
            supportedSpeedModes: [.instant, .livePolish],
            supportsLanguageHint: true
        ),
        // The English-only Flux route does not accept a language hint.
        "deepgram/flux-general-en-streaming": LiveModelCapabilities(
            supportedSpeedModes: [.instant, .livePolish]
        ),
        "deepgram/flux-general-multi-streaming": LiveModelCapabilities(
            supportedSpeedModes: [.instant, .livePolish],
            supportsLanguageHint: true
        ),
        // Ink-2's turns stream is English only and has no language field in
        // its query or `config` message, so a selected language is reported as
        // unavailable rather than sent.
        "cartesia/ink-2-streaming": LiveModelCapabilities(
            supportedSpeedModes: [.instant, .livePolish],
            postStopFinalizeBudget: 1.5
        ),
        // Gladia's trailing finals and `end_session` follow `stop_recording`.
        // The macOS Gladia controller waits this window after its own
        // `stop_recording`; the shared client used on iOS and Windows builds
        // its whole finish bound from the same window. Its session request
        // pins a selected language in `language_config.languages`, as the
        // macOS controller and the iOS route already send it.
        "gladia/solaria-1-streaming": LiveModelCapabilities(
            supportedSpeedModes: [.instant, .livePolish],
            postStopFinalizeBudget: GladiaLive.finalEventWindow,
            supportsLanguageHint: true
        ),
        // Gemini finalises a turn after server-side VAD detects the pause; the
        // client audioStreamEnd flush needs a moment to bring the trailing
        // utterance back before teardown.
        GeminiTranscribeModels.liveCatalogID: LiveModelCapabilities(
            supportedSpeedModes: [.instant, .livePolish],
            postStopFinalizeBudget: 2.0,
            supportsLanguageHint: true
        ),
        // Meta Muse Voice emits one `speechComplete` per endpointed turn, which
        // the incremental tail rewrite can polish like any other segment final.
        MetaMuseVoiceTranscribe.liveCatalogID: LiveModelCapabilities(
            supportedSpeedModes: [.instant, .livePolish],
            supportsLanguageHint: true
        ),
        "modulate/velma-2-stt-streaming": LiveModelCapabilities(
            supportedSpeedModes: [.instant, .livePolish]
        ),
        "soniox/stt-rt-v6-streaming": LiveModelCapabilities(
            supportedSpeedModes: [.instant, .livePolish],
            supportsLanguageHint: true
        ),
        // Rev.ai finalises a segment as soon as its hypothesis stops changing,
        // so the incremental tail rewrite can polish each one. `EOS` returns a
        // trailing hypothesis, which the budget keeps room for. The stream's
        // documented `language` query takes the selection, which the shared
        // client maps to Rev.ai's own code.
        RevAIStreaming.liveCatalogID: LiveModelCapabilities(
            supportedSpeedModes: [.instant, .livePolish],
            postStopFinalizeBudget: 2.0,
            supportsLanguageHint: true
        ),
        // Voxtral Realtime streams append-only deltas and emits no
        // per-utterance final: the authoritative transcript is the
        // `transcription.done` frame that follows the flush, so the budget
        // stays large enough to capture it before teardown.
        MistralVoxtral3.realtimeID: LiveModelCapabilities(
            supportedSpeedModes: [.instant, .livePolish],
            postStopFinalizeBudget: MistralVoxtralRealtime.finishBudget
        ),
        MistralVoxtralRealtime.liveCatalogID: LiveModelCapabilities(
            supportedSpeedModes: [.instant, .livePolish],
            postStopFinalizeBudget: MistralVoxtralRealtime.finishBudget
        ),
        "speechmatics/enhanced-streaming": LiveModelCapabilities(
            supportedSpeedModes: [.instant, .livePolish],
            postStopFinalizeBudget: 2.0,
            supportsLanguageHint: true
        ),
        "elevenlabs/scribe-v2-streaming": LiveModelCapabilities(
            supportedSpeedModes: [.instant, .livePolish],
            supportsLanguageHint: true
        ),
        ModelCatalog.elevenLabsScribeV3LiveID: LiveModelCapabilities(
            supportedSpeedModes: [.instant, .livePolish],
            supportsLanguageHint: true
        ),
        XAIVoiceModels.voice3CatalogID: LiveModelCapabilities(
            supportedSpeedModes: [.instant, .livePolish],
            postStopFinalizeBudget: 3.0
        ),
        // xAI's dedicated speech-to-text stream locks chunks of speech during
        // the session, which the incremental tail rewrite can polish. The
        // authoritative transcript only arrives after `audio.done`, so the
        // budget stays non-zero to capture that frame before teardown.
        XAISpeechToText.liveCatalogID: LiveModelCapabilities(
            supportedSpeedModes: [.instant, .livePolish],
            postStopFinalizeBudget: 2.0,
            supportsLanguageHint: true
        ),

        // AssemblyAI Universal-3.6 Pro Streaming emits incremental turns and
        // one formatted final turn. Keep a non-zero post-stop budget so the
        // controller can capture the ForceEndpoint response before teardown.
        // Its existing request has no supported spoken-language override.
        AssemblyAIModels.universal36ProStreamingID: LiveModelCapabilities(
            supportedSpeedModes: [.instant, .livePolish],
            postStopFinalizeBudget: 2.0
        ),

        // OpenAI Realtime gpt-realtime-whisper: emits incremental
        // transcription deltas during the session and a per-item completed
        // event. We use a small post-stop budget to wait for the in-flight
        // commit to round-trip, then close the socket.
        "openai/gpt-realtime-whisper-streaming": LiveModelCapabilities(
            supportedSpeedModes: [.instant, .livePolish],
            postStopFinalizeBudget: 0.5,
            supportsLanguageHint: true
        ),

        // OpenAI's recommended live transcription model emits low-latency
        // deltas and a completed event for each committed audio item.
        OpenAITranscriptionModels.gptLiveTranscribeStreamingCatalogID: LiveModelCapabilities(
            supportedSpeedModes: [.instant, .livePolish],
            postStopFinalizeBudget: 0.5,
            supportsLanguageHint: true
        ),

        // OpenAI gpt-4o-mini-transcribe / gpt-4o-transcribe over the
        // Realtime API: same WebSocket transport and event shape as
        // gpt-realtime-whisper, with the added benefit of supporting the
        // `input_audio_transcription.prompt` field for keyterm biasing.
        "openai/gpt-4o-mini-transcribe-streaming": LiveModelCapabilities(
            supportedSpeedModes: [.instant, .livePolish],
            postStopFinalizeBudget: 0.5,
            supportsLanguageHint: true
        ),
        "openai/gpt-4o-transcribe-streaming": LiveModelCapabilities(
            supportedSpeedModes: [.instant, .livePolish],
            postStopFinalizeBudget: 0.5,
            supportsLanguageHint: true
        )
    ]
}
