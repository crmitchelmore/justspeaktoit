import Foundation

/// The live (streaming) half of the Android cloud catalogue; see `CloudCatalogAndroidExport`.
extension CloudCatalogAndroidExport {
    /// Live providers whose WebSocket protocol Android implements, in catalogue order.
    static let liveProviderIDs: Set<LiveTranscriptionProviderID> = [
        .deepgram, .assemblyai, .openai, .elevenlabs, .cartesia, .modulate, .soniox, .revai, .reson8,
        .speechmatics, .gladia, .azure
    ]

    /// The live models Android streams, in catalogue order: every current route of an Android live
    /// provider. A new route of one of these providers appears on Android without edits here.
    static var liveTranscriptionModels: [ModelCatalog.Option] {
        let individualModels = [XAISpeechToText.liveCatalogID, MistralVoxtral3.realtimeID,
                                MetaMuseVoiceTranscribe.liveCatalogID, GeminiTranscribeModels.liveCatalogID,
                                AlibabaSpeechModels.funLive, XAIVoiceModels.voice3CatalogID]
        return ModelCatalog.liveTranscription.filter { option in
            guard let route = LiveTranscriptionRouting.route(for: option.id),
                  liveProviderIDs.contains(route.provider) || individualModels.contains(option.id) else {
                return false
            }
            return ModelRetirements.retirement(for: option.id) == nil
        }
    }

    private static let liveAPIVersions: [LiveTranscriptionProviderID: String] = [
        .cartesia: CartesiaLiveClient.apiVersion, .azure: AzureVoiceLiveProtocol.apiVersion
    ]

    struct LiveModel: Encodable {
        let catalogId, displayName, provider, apiName: String
        let languageCodes: [String]?
        let apiVersion: String?
        let inputTranscriptionModel: String?
        let languageHints: [String: String]?
        let sampleRate: Int
        /// The wire field for the spoken-language hint, or empty when the route takes none.
        let languageField: String
        /// The wire field for the vocabulary (`prompt`, `keyterm`, `keyterms`, `keyterms_prompt`),
        /// or empty when the route takes none.
        let vocabularyField: String
        /// `LiveModelCapabilities.postStopFinalizeBudget`, in milliseconds.
        let postStopFinalizeBudgetMs: Int
    }

    static func exportedLive(_ option: ModelCatalog.Option) -> LiveModel? {
        guard let route = LiveTranscriptionRouting.route(for: option.id) else { return nil }
        let capabilities = ModelCatalog.liveCapabilities(for: option.id)
        let api: String
        var hints = languageHints(for: option.id)
        if route.provider == .revai {
            api = RevAIStreaming.transcriber
            var codes = Dictionary(uniqueKeysWithValues: RevAIStreaming.supportedLanguageCodes.map { ($0, $0) })
            codes["zh"] = "cmn"
            hints = codes
        } else {
            api = option.id == XAISpeechToText.liveCatalogID ? XAISpeechToText.apiModelName : route.apiModelName
        }
        let grokVoice = option.id == XAIVoiceModels.voice3CatalogID
        let fields = liveFields(for: route.provider, api: api)
        return LiveModel(
            catalogId: option.id, displayName: option.displayName, provider: route.provider.rawValue,
            apiName: api, languageCodes: languageCodes(for: option.id),
            apiVersion: liveAPIVersions[route.provider],
            inputTranscriptionModel: grokVoice ? XAIVoiceModels.inputTranscriptionAPIName : nil,
            languageHints: hints, sampleRate: route.sampleRate,
            languageField: capabilities.supportsLanguageHint ? fields.language : "",
            vocabularyField: grokVoice ? "" : fields.vocabulary,
            postStopFinalizeBudgetMs: Int((capabilities.postStopFinalizeBudget * 1000).rounded())
        )
    }

    private static func liveFields(for provider: LiveTranscriptionProviderID, api: String)
        -> (language: String, vocabulary: String) {
        if let fields = fixedFields[provider] { return fields }
        switch provider {
        case .openai:
            return (OpenAITranscriptionModels.usesLanguageHintsArray(api) ? "languages" : "language",
                    OpenAITranscriptionModels.supportsRealtimePrompt(api) ? "prompt" : "")
        case .deepgram:
            return (api == "flux-general-multi" ? "language_hint" : "language",
                    TranscriptionKeywordPolicy.deepgramQuery(model: api, words: ["x"]).first?.name ?? "")
        case .elevenlabs:
            return ("language_code", ElevenLabsLiveProtocol.keytermModelIDs.contains(api) ? "keyterms" : "")
        default:
            return ("", "")
        }
    }

    private static let fixedFields: [LiveTranscriptionProviderID: (language: String, vocabulary: String)] = [
        .assemblyai: ("", "keyterms_prompt"),
        .gladia: ("language_config.languages", ""),
        .google: ("languageCodes", "customVocabulary"),
        .meta: ("languageBias", "keywords"),
        .reson8: ("language", ""),
        .revai: ("language", ""),
        .soniox: ("language_hints", "context.terms"),
        .speechmatics: ("language", "additional_vocab"),
        .xai: ("language", "keyterm")
    ]
}
