import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SpeakCore

/// Live providers implemented by the shared desktop session. Hosts must also
/// qualify their native transport before exposing this projection in the UI.
/// Models, routing and credential metadata remain owned by SpeakCore.
public enum DesktopLiveTranscription {
    /// The live routes the shared desktop session implements. xAI serves two
    /// live products under one provider and only the dedicated speech-to-text
    /// stream is qualified for desktop transcription, so it is admitted by
    /// identifier; the portable Grok Voice client stays unexposed pending
    /// live transcription-only/no-assistant acceptance. Azure Voice
    /// Live connects only to the user's own resource, whose endpoint the host
    /// stores and passes to `makeClient(model:apiKey:language:azureEndpoint:makeConnection:)`.
    /// Computed on each read so a host running across a shutdown day stops
    /// offering the retired model.
    public static var liveModels: [ModelCatalog.Option] { liveModels(at: Date()) }

    public static func liveModels(at date: Date) -> [ModelCatalog.Option] {
        ModelCatalog.liveTranscription(at: date).filter(isImplemented)
    }

    private static func isImplemented(_ option: ModelCatalog.Option) -> Bool {
        guard let route = LiveTranscriptionRouting.route(for: option.id) else { return false }
        switch route.provider {
        case .deepgram, .assemblyai, .openai, .speechmatics, .soniox, .elevenlabs, .mistral, .gladia, .cartesia,
             .revai, .azure, .reson8, .google, .meta, .modulate:
            return true
        case .xai: return route.modelID == XAISpeechToText.liveCatalogID
        default: return false
        }
    }

    /// A host can forward hints only for implemented routes whose canonical
    /// protocol capability accepts them. New routes inherit this projection.
    public static var languageHintModelIDs: Set<String> {
        Set(liveModels.filter { ModelCatalog.liveCapabilities(for: $0.id).supportsLanguageHint }.map(\.id))
    }

    /// Hosts supply native I/O; provider choice and protocol behaviour stay
    /// shared so adding a route does not require another platform-owned list.
    ///
    /// `language` is the Speak selection as stored (`en_GB`, `Automatic`, nil);
    /// a route that takes a language hint maps it to its own code. Routes without
    /// hint support omit it; provider clients reject unsupported explicit choices
    /// when required by their contract rather than silently substituting Automatic.
    public static func makeClient(
        model: String, apiKey: String, language: String? = nil,
        makeConnection: @escaping @Sendable (URLRequest) -> any StreamingWebSocketConnection
    ) -> (any FinalizingStreamingTranscriptionClient)? {
        makeClient(model: model, apiKey: apiKey, language: language, azureEndpoint: "", makeConnection: makeConnection)
    }

    /// The same mapping for hosts that store the Azure Speech resource
    /// endpoint. The Azure routes connect only to it, and report a missing or
    /// untrusted endpoint when they start, before any connection; every other
    /// route ignores it.
    public static func makeClient(
        model: String, apiKey: String, language: String? = nil, azureEndpoint: String,
        makeConnection: @escaping @Sendable (URLRequest) -> any StreamingWebSocketConnection
    ) -> (any FinalizingStreamingTranscriptionClient)? {
        makeClient(
            model: model, apiKey: apiKey, language: language, azureEndpoint: azureEndpoint,
            initiateGladiaSession: nil, makeConnection: makeConnection
        )
    }

    public static func makeClient( // swiftlint:disable:this function_parameter_count
        model: String, apiKey: String, language: String?, azureEndpoint: String, options: LiveClientOptions,
        makeConnection: @escaping @Sendable (URLRequest) -> any StreamingWebSocketConnection
    ) -> (any FinalizingStreamingTranscriptionClient)? {
        makeClient(
            model: model, apiKey: apiKey, language: language, azureEndpoint: azureEndpoint,
            initiateGladiaSession: nil, options: options, makeConnection: makeConnection
        )
    }

    /// The same mapping with Gladia's HTTPS session request injectable, so its
    /// request can be observed without a network; `nil` uses `URLSession.shared`.
    ///
    /// One case per implemented route is the point of this switch: the
    /// route-to-client mapping stays auditable in one place, so its length and
    /// branch count grow with the provider list rather than with any logic.
    static func makeClient( // swiftlint:disable:this cyclomatic_complexity function_body_length
        model: String, apiKey: String, language: String?, azureEndpoint: String = "",
        initiateGladiaSession: GladiaLiveClient.SessionInitiator?,
        options: LiveClientOptions = LiveClientOptions(),
        makeConnection: @escaping @Sendable (URLRequest) -> any StreamingWebSocketConnection
    ) -> (any FinalizingStreamingTranscriptionClient)? {
        guard let route = route(forID: model) else { return nil }
        let identifier = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let hint = ModelCatalog.liveCapabilities(for: identifier).supportsLanguageHint
            ? TranscriptionLanguageCatalog.providerLanguage(for: language ?? "") : nil
        switch route.provider {
        case .reson8:
            // Routing admits only `Reson8Model` live IDs.
            guard let reson8 = Reson8Model(modelID: route.modelID) else { return nil }
            return Reson8LiveClient(
                apiKey: apiKey, model: reson8, language: hint, sampleRate: route.sampleRate,
                makeConnection: makeConnection
            )
        case .openai:
            return OpenAIRealtimeLiveClient(
                apiKey: apiKey, model: route.apiModelName, language: hint?.localeLanguageCode,
                prompt: TranscriptionKeywordPolicy.prompt(options.keywords),
                sampleRate: route.sampleRate,
                makeConnection: makeConnection
            )
        case .deepgram:
            let client = DeepgramLiveClient(
                apiKey: apiKey, model: route.apiModelName, language: hint, sampleRate: route.sampleRate,
                keywords: options.keywords,
                makeConnection: makeConnection
            )
            client.labelsSpeakers = options.labelsSpeakers
            return client
        case .assemblyai:
            return AssemblyAILiveClient(
                apiKey: apiKey, speechModel: route.apiModelName, sampleRate: route.sampleRate,
                keyterms: options.assemblyAIKeyterms,
                postStopFinalizeBudget: options.postStopFinalizeBudget
                    ?? ModelCatalog.liveCapabilities(for: identifier).postStopFinalizeBudget,
                stopGracePeriod: options.stopGracePeriod,
                makeConnection: makeConnection
            )
        case .xai:
            // `route(forID:)` admits only the dedicated speech-to-text stream.
            return XAISpeechToTextLiveClient(
                apiKey: apiKey, language: hint, keywords: options.keywords,
                sampleRate: route.sampleRate, makeConnection: makeConnection
            )
        case .speechmatics:
            let client = SpeechmaticsLiveClient(
                apiKey: apiKey, model: route.apiModelName, language: hint, sampleRate: route.sampleRate,
                keywords: options.keywords,
                makeConnection: makeConnection
            )
            client.labelsSpeakers = options.labelsSpeakers
            return client
        case .elevenlabs:
            return ElevenLabsLiveClient(
                apiKey: apiKey, modelID: route.apiModelName, language: hint,
                sampleRate: route.sampleRate, keywords: options.keywords, makeConnection: makeConnection
            )
        case .soniox:
            let client = SonioxLiveClient(
                apiKey: apiKey, model: route.apiModelName, language: hint, sampleRate: route.sampleRate,
                keywords: options.keywords,
                makeConnection: makeConnection
            )
            client.labelsSpeakers = options.labelsSpeakers
            return client
        case .mistral:
            // Voxtral detects the spoken language itself and its session has
            // no language field, so a saved selection is never sent.
            return MistralVoxtralLiveClient(
                apiKey: apiKey, model: route.apiModelName, sampleRate: route.sampleRate, makeConnection: makeConnection
            )
        case .gladia:
            // The session request is plain HTTPS; only the single-use socket
            // it returns uses the host's native WebSocket transport. The
            // request pins the hint to one of Gladia's documented codes, and
            // Gladia detects the language when there is none.
            return GladiaLiveClient(
                apiKey: apiKey, model: route.apiModelName, language: hint, sampleRate: route.sampleRate,
                options: options,
                initiateSession: initiateGladiaSession ?? GladiaLiveClient.sessionInitiator(session: .shared),
                makeConnection: makeConnection
            )
        case .cartesia:
            // Ink-2's canonical capability takes no language hint, so none is sent.
            return CartesiaLiveClient(
                apiKey: apiKey, model: route.apiModelName, sampleRate: route.sampleRate,
                postStopFinalizeBudget: options.postStopFinalizeBudget
                    ?? ModelCatalog.liveCapabilities(for: identifier).postStopFinalizeBudget,
                stopGracePeriod: options.stopGracePeriod, makeConnection: makeConnection
            )
        case .revai:
            // The client maps the selection to one of Rev.ai's documented codes
            // and resolves Automatic to the system language, as it does on
            // Apple platforms, because Rev.ai reads a missing code as English.
            return RevAILiveClient(
                accessToken: apiKey, language: hint, sampleRate: route.sampleRate, makeConnection: makeConnection
            )
        case .azure:
            // The canonical capability takes no hint, so Azure's multilingual
            // detection, its documented default, serves every selection.
            return AzureVoiceLiveClient(
                credentials: apiKey, endpoint: azureEndpoint, model: route.apiModelName, language: hint,
                sampleRate: route.sampleRate, makeConnection: makeConnection
            )
        case .google:
            return GeminiLiveClient(
                apiKey: apiKey, model: route.apiModelName, language: hint?.localeLanguageCode,
                customVocabulary: GeminiTranscribeModels.boundedCustomVocabulary(options.keywords),
                sampleRate: route.sampleRate, makeConnection: makeConnection
            )
        case .meta:
            return MetaMuseLiveClient(
                apiKey: apiKey, model: route.apiModelName, language: hint,
                keywords: options.keywords, sampleRate: route.sampleRate, makeConnection: makeConnection
            )
        case .modulate:
            return ModulateLiveClient(
                apiKey: apiKey, sampleRate: route.sampleRate, options: options.modulate,
                makeConnection: makeConnection
            )
        default: return nil
        }
    }

    public static func route(forID modelID: String) -> LiveTranscriptionRoute? {
        let identifier = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard liveModels.contains(where: { $0.id == identifier }) else { return nil }
        return LiveTranscriptionRouting.route(for: identifier)
    }

    /// Native desktop capture batching, independent of the driver's packet period.
    /// Deepgram's Apple controller forwards roughly 20 ms input packets directly;
    /// a 20 ms Windows frame avoids adding a 100 ms application batch. Other routes
    /// retain 100 ms, including AssemblyAI's required 50–1000 ms audio messages.
    /// Batch/unknown routes keep the existing 100 ms default. Apple capture is unchanged.
    public static func captureFrameMilliseconds(forID modelID: String) -> Int {
        route(forID: modelID)?.provider == .deepgram ? 20 : 100
    }

    public static func provider(forID modelID: String) -> TranscriptionProviderMetadata? {
        guard let route = route(forID: modelID), let credentialID = route.apiKeyIdentifier else { return nil }
        return TranscriptionProviderMetadata(
            id: route.provider.rawValue,
            displayName: route.provider.displayName,
            website: route.provider.apiKeyURL?.absoluteString ?? "",
            apiKeyIdentifier: credentialID
        )
    }
}
