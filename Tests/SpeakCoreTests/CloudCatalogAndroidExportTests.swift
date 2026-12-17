import Foundation
import XCTest

@testable import SpeakCore

/// The Android app's cloud catalogue is a committed JSON asset; this keeps it identical to SpeakCore.
final class CloudCatalogAndroidExportTests: XCTestCase {
    private var assetURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("android/app/src/main/assets/cloud_catalog.json")
    }

    func testAndroidAssetMatchesCatalogue() throws {
        let expected = try CloudCatalogAndroidExport.json()
        if ProcessInfo.processInfo.environment["UPDATE_CLOUD_CATALOG_ANDROID"] == "1" {
            try FileManager.default.createDirectory(
                at: assetURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try expected.write(to: assetURL)
        }
        let committed = try Data(contentsOf: assetURL)
        XCTAssertEqual(
            committed, expected,
            "android/app/src/main/assets/cloud_catalog.json is stale. Regenerate with "
                + "UPDATE_CLOUD_CATALOG_ANDROID=1 swift test --filter CloudCatalogAndroidExportTests"
        )
    }

    func testExportedModelsAreCurrentDirectBatchModelsOfAndroidProviders() throws {
        let models = CloudCatalogAndroidExport.transcriptionModels
        XCTAssertFalse(models.isEmpty)
        let batchIDs = Set(ModelCatalog.batchTranscription.map(\.id))
        for model in models {
            XCTAssertTrue(batchIDs.contains(model.id), model.id)
            XCTAssertNil(ModelRetirements.retirement(for: model.id), model.id)
            let provider = try XCTUnwrap(CloudCatalogAndroidExport.transcriptionProviderID(of: model.id), model.id)
            XCTAssertTrue(CloudCatalogAndroidExport.transcriptionProviderIDs.contains(provider), model.id)
            switch provider {
            case "openai": XCTAssertTrue(OpenAITranscriptionModels.directBatchModelIDs.contains(model.id), model.id)
            case "google": XCTAssertTrue(GeminiTranscribeModels.directBatchModelIDs.contains(model.id), model.id)
            case OpenRouterService.providerID:
                XCTAssertTrue(OpenRouterInlineAudioTranscriptionClient.batchCatalogIDs.contains(model.id), model.id)
            default: XCTAssertTrue(model.id.hasPrefix("\(provider)/"), model.id)
            }
        }
        XCTAssertEqual(models.first?.id, OpenAITranscriptionModels.gptTranscribeCatalogID)
    }

    func testLiveModelsAreCurrentRoutesOfAndroidLiveProviders() throws {
        let models = CloudCatalogAndroidExport.liveTranscriptionModels
        let providers: Set<LiveTranscriptionProviderID> = [
            .deepgram, .assemblyai, .openai, .elevenlabs, .cartesia, .modulate, .soniox, .revai, .reson8,
            .speechmatics, .gladia, .azure
        ]
        let individualModels = [XAISpeechToText.liveCatalogID, MistralVoxtral3.realtimeID,
                                MetaMuseVoiceTranscribe.liveCatalogID, GeminiTranscribeModels.liveCatalogID,
                                AlibabaSpeechModels.funLive, XAIVoiceModels.voice3CatalogID]
        let expected = ModelCatalog.liveTranscription.filter { option in
            guard let route = LiveTranscriptionRouting.route(for: option.id) else { return false }
            return (providers.contains(route.provider)
                || individualModels.contains(option.id))
                && ModelRetirements.retirement(for: option.id) == nil
        }
        XCTAssertEqual(models.map(\.id), expected.map(\.id))
        for model in models {
            let provider = try XCTUnwrap(LiveTranscriptionRouting.route(for: model.id)).provider.rawValue
            XCTAssertTrue(CloudCatalogAndroidExport.transcriptionProviderIDs.contains(provider), model.id)
        }
        XCTAssertTrue(models.map(\.id).contains(AssemblyAIModels.universal36ProStreamingID))
        XCTAssertTrue(models.map(\.id).contains(OpenAITranscriptionModels.gptLiveTranscribeStreamingCatalogID))
        XCTAssertTrue(models.map(\.id).contains(ModelCatalog.elevenLabsScribeV3LiveID))
        XCTAssertTrue(models.map(\.id).contains("elevenlabs/scribe-v2-streaming"))

        let object = try JSONSerialization.jsonObject(with: CloudCatalogAndroidExport.json()) as? [String: Any]
        let exported = try XCTUnwrap(object?["liveTranscriptionModels"] as? [[String: Any]])
        for entry in exported {
            let id = try XCTUnwrap(entry["catalogId"] as? String)
            let route = try XCTUnwrap(LiveTranscriptionRouting.route(for: id))
            let capabilities = ModelCatalog.liveCapabilities(for: id)
            let wireModel = id == XAISpeechToText.liveCatalogID ? XAISpeechToText.apiModelName : route.apiModelName
            if id == RevAIStreaming.liveCatalogID {
                XCTAssertEqual(entry["apiName"] as? String, RevAIStreaming.transcriber)
                XCTAssertEqual((entry["languageHints"] as? [String: String])?["zh"], "cmn")
            } else {
                XCTAssertEqual(entry["apiName"] as? String, wireModel, id)
            }
            XCTAssertEqual(entry["sampleRate"] as? Int, route.sampleRate, id)
            XCTAssertEqual((entry["languageField"] as? String)?.isEmpty, !capabilities.supportsLanguageHint, id)
            XCTAssertEqual(
                entry["postStopFinalizeBudgetMs"] as? Int,
                Int((capabilities.postStopFinalizeBudget * 1000).rounded()), id
            )
            if route.provider == .elevenlabs {
                XCTAssertEqual(entry["languageField"] as? String, "language_code", id)
                XCTAssertEqual(entry["vocabularyField"] as? String, "keyterms", id)
            }
        }
    }

    /// Android offers every provider whose shared batch client iOS calls, plus OpenAI, Reson8, the
    /// direct routes the desktop hosts run, the region-bound Azure, Alibaba and StepFun routes and
    /// OpenRouter, so every current batch model reaches Android.
    func testAndroidTranscriptionProvidersCoverEverySharedBatchClientProvider() {
        XCTAssertEqual(
            Set(CloudCatalogAndroidExport.transcriptionProviderIDs),
            BatchTranscriptionRouting.iosSharedClientProviderIDs.union([
                "openai", "reson8", "cartesia", "gladia", "google", "meta", "smallest", "xai", "azure",
                "alibaba", "stepfun", OpenRouterService.providerID
            ])
        )
        let offered = Set(CloudCatalogAndroidExport.transcriptionModels.map(\.id))
        var missing: Set<String> = []
        // On-device Apple models are listed only on hosts that support them and are not cloud routes.
        for option in ModelCatalog.batchTranscription
        where ModelRetirements.retirement(for: option.id) == nil && !option.id.hasPrefix("apple/") {
            guard let provider = CloudCatalogAndroidExport.transcriptionProviderID(of: option.id),
                  CloudCatalogAndroidExport.transcriptionProviderIDs.contains(provider) else {
                missing.insert(String(option.id.prefix { $0 != "/" }))
                continue
            }
            XCTAssertTrue(offered.contains(option.id), option.id)
        }
        XCTAssertEqual(missing, [])
    }

    func testOnlyOpenAICompatibleModelsTakeAPromptAndLanguageRulesMatchSpeakCore() throws {
        let object = try JSONSerialization.jsonObject(with: CloudCatalogAndroidExport.json()) as? [String: Any]
        let models = try XCTUnwrap(object?["transcriptionModels"] as? [[String: Any]])
        for model in models {
            let id = try XCTUnwrap(model["catalogId"] as? String)
            let provider = try XCTUnwrap(model["provider"] as? String)
            if model["supportsPrompt"] as? Bool == true {
                XCTAssertTrue(CloudCatalogAndroidExport.openAICompatibleProviderIDs.contains(provider), id)
            }
            XCTAssertEqual(model["languageCodes"] as? [String], CloudCatalogAndroidExport.languageCodes(for: id), id)
            XCTAssertEqual(
                model["languageHints"] as? [String: String], CloudCatalogAndroidExport.languageHints(for: id), id
            )
            XCTAssertEqual(
                model["requiresPCM16WAV"] as? Bool,
                id == MetaMuseVoiceTranscribe.batchCatalogID
                    || AzureTranscriptionModels.batchIDs.contains(id)
                    || AlibabaSpeechModels.batchIDs.contains(id)
                    || OpenRouterInlineAudioTranscriptionClient.requiresCanonicalPCM16WAV(model: id),
                id
            )
            if provider == OpenRouterService.providerID {
                XCTAssertEqual(model["apiName"] as? String, id)
            }
        }
        let languageCoded = models.filter { $0["languageCodes"] != nil }.compactMap { $0["catalogId"] as? String }
        XCTAssertEqual(
            Set(languageCoded), Set(Reson8Model.allCases.map(\.batchID) + FileSpeechProvider.smallest.modelIDs)
        )
        let hinted = models.filter { $0["languageHints"] != nil }.compactMap { $0["catalogId"] as? String }
        XCTAssertEqual(
            Set(hinted),
            [GladiaBatchClient.catalogID, XAISpeechToText.batchCatalogID, MetaMuseVoiceTranscribe.batchCatalogID]
        )
        XCTAssertEqual(Set(models.compactMap { $0["catalogId"] as? String }.filter { $0.hasPrefix("reson8/") }),
                       Set(Reson8Model.allCases.map(\.batchID)))
    }

    func testDocumentCarriesCredentialsCleanupModelAndPrompt() throws {
        let object = try JSONSerialization.jsonObject(with: CloudCatalogAndroidExport.json()) as? [String: Any]
        XCTAssertEqual(object?["version"] as? Int, 1)
        let providers = object?["providers"] as? [[String: String]]
        XCTAssertEqual(
            providers?.map { $0["credentialId"] },
            CloudCatalogAndroidExport.transcriptionProviderIDs.map(ProviderCredentialCatalogue.apiKeyIdentifier(for:))
                + ["anthropic.apiKey"]
        )
        XCTAssertEqual(providers?.first?["credentialId"], "openai.apiKey")
        let cleanup = object?["cleanup"] as? [String: String]
        XCTAssertEqual(cleanup?["model"], ModelCatalog.defaultPostProcessingModel)
        XCTAssertEqual(cleanup?["systemPrompt"], TranscriptCleanupPolicy.systemPrompt())
    }

    func testDocumentCarriesVoiceEditPromptAndFormattingTerms() throws {
        let object = try JSONSerialization.jsonObject(with: CloudCatalogAndroidExport.json()) as? [String: Any]
        let voiceEdit = try XCTUnwrap(object?["voiceEdit"] as? [String: Any])
        XCTAssertEqual(voiceEdit["systemPrompt"] as? String, VoiceEditPolicy.systemPrompt)
        XCTAssertEqual(voiceEdit["quoteTerms"] as? [String], VoiceEditFormattingIntent.quoteTerms)
        XCTAssertEqual(voiceEdit["codeFenceTerms"] as? [String], VoiceEditFormattingIntent.codeFenceTerms)
        XCTAssertEqual(voiceEdit["whitespaceTerms"] as? [String], VoiceEditFormattingIntent.whitespaceTerms)
        // Android appends a blank line and the JSON payload to the intro, as `userMessage` does.
        let intro = try XCTUnwrap(voiceEdit["userMessageIntro"] as? String)
        XCTAssertTrue(VoiceEditPolicy.userMessage(selection: "a", instruction: "b").hasPrefix(intro + "\n\n{"))
    }

    func testDocumentCarriesGeminiNanoOutsideTheCloudCleanupModels() throws {
        let object = try JSONSerialization.jsonObject(with: CloudCatalogAndroidExport.json()) as? [String: Any]
        let nano = try XCTUnwrap(object?["geminiNano"] as? [String: Any])
        XCTAssertEqual(nano["selectionId"] as? String, AndroidLocalModels.geminiNanoID)
        XCTAssertEqual(nano["displayName"] as? String, AndroidLocalModels.geminiNano.displayName)
        XCTAssertEqual(nano["description"] as? String, AndroidLocalModels.geminiNano.description)
        XCTAssertEqual(nano["inputTokenLimit"] as? Int, 4_000)
        let cleanupIDs = (object?["cleanupModels"] as? [[String: String]] ?? []).compactMap { $0["selectionId"] }
        XCTAssertFalse(cleanupIDs.contains(AndroidLocalModels.geminiNanoID))
        // Android-only: no other platform's cleanup catalogue offers it, and a synced selection
        // falls back to the cloud default there while History keeps its name.
        XCTAssertFalse(ModelCatalog.postProcessing.contains { $0.id == AndroidLocalModels.geminiNanoID })
        XCTAssertEqual(
            ModelCatalog.normalizedPostProcessingModel(AndroidLocalModels.geminiNanoID),
            ModelCatalog.defaultPostProcessingModel
        )
        XCTAssertEqual(ModelCatalog.friendlyName(for: AndroidLocalModels.geminiNanoID), "Gemini Nano (On-device)")
    }

    func testCleanupModelsAreNativeRoutesThenOpenRouterSlugs() throws {
        let object = try JSONSerialization.jsonObject(with: CloudCatalogAndroidExport.json()) as? [String: Any]
        let models = try XCTUnwrap(object?["cleanupModels"] as? [[String: String]])
        let offered = Set(ModelCatalog.cloudPostProcessing.map(\.id))
        let native = NativeTextModels.postProcessing.filter { offered.contains($0.id) }
        XCTAssertEqual(Array(models.prefix(native.count)).map { $0["selectionId"] }, native.map(\.id))
        for model in models.dropFirst(native.count) {
            XCTAssertEqual(model["provider"], OpenRouterService.providerID)
            XCTAssertEqual(model["apiName"], model["selectionId"])
        }
        let ids = Set(models.compactMap { $0["selectionId"] })
        XCTAssertTrue(ids.contains(ModelCatalog.defaultPostProcessingModel))
        XCTAssertTrue(models.allSatisfy { !($0["selectionId"] ?? "").hasPrefix("local/") })
    }

    func testOpenRouterBrowserDescribesEveryOpenRouterCleanupModel() throws {
        let object = try JSONSerialization.jsonObject(with: CloudCatalogAndroidExport.json()) as? [String: Any]
        let browser = try XCTUnwrap(object?["openRouterBrowser"] as? [String: Any])
        XCTAssertEqual(browser["browseButtonTitle"] as? String, OpenRouterModelBrowserCatalog.browseButtonTitle)
        XCTAssertEqual(browser["useTitle"] as? String, "Use for cleanup")
        let cleanup = try XCTUnwrap(object?["cleanupModels"] as? [[String: String]])
        let openRouter = cleanup.filter { $0["provider"] == OpenRouterService.providerID }
            .compactMap { $0["selectionId"] }
        let rows = try XCTUnwrap(browser["cleanupModels"] as? [[String: Any]])
        XCTAssertEqual(rows.count, openRouter.count)
        XCTAssertEqual(Set(rows.compactMap { $0["selectionId"] as? String }), Set(openRouter))
        for row in rows {
            XCTAssertEqual(row["slug"] as? String, row["selectionId"] as? String)
            XCTAssertFalse((row["provider"] as? String ?? "").isEmpty)
            XCTAssertFalse((row["searchText"] as? [String] ?? []).isEmpty)
        }
    }

    func testOpenRouterBrowserListsAndroidsBundledOpenRouterTranscriptionModels() throws {
        let object = try JSONSerialization.jsonObject(with: CloudCatalogAndroidExport.json()) as? [String: Any]
        let browser = try XCTUnwrap(object?["openRouterBrowser"] as? [String: Any])
        let models = try XCTUnwrap(object?["transcriptionModels"] as? [[String: Any]])
        let openRouter = models.filter { $0["provider"] as? String == OpenRouterService.providerID }
            .compactMap { $0["catalogId"] as? String }
        let rows = try XCTUnwrap(browser["transcriptionModels"] as? [[String: Any]])
        XCTAssertFalse(openRouter.isEmpty)
        XCTAssertEqual(Set(rows.compactMap { $0["selectionId"] as? String }), Set(openRouter))
        XCTAssertEqual(browser["transcriptionUseTitle"] as? String, "Use for transcription")
        XCTAssertEqual(browser["discoverySettingTitle"] as? String, CleanupModelSelection.settingTitle)
        XCTAssertEqual(browser["transcriptionModelsURL"] as? String,
                       OpenRouterModelBrowserCatalog.transcriptionModelsURL.absoluteString)
        XCTAssertEqual((browser["vendorNames"] as? [String: String])?["openai"], "OpenAI")
    }

    func testDocumentCarriesLanguagesAndVocabularyPromptRules() throws {
        let object = try JSONSerialization.jsonObject(with: CloudCatalogAndroidExport.json()) as? [String: Any]
        let languages = try XCTUnwrap(object?["languages"] as? [[String: String]])
        XCTAssertEqual(languages.map { $0["id"] }, TranscriptionLanguageCatalog.options.map(\.id))
        XCTAssertEqual(languages.first?["id"], TranscriptionLanguageCatalog.automaticIdentifier)
        let prompt = try XCTUnwrap(object?["keywordPrompt"] as? [String: Int])
        XCTAssertEqual(prompt["maximumBytes"], TranscriptionKeywordPolicy.promptMaximumCharacters)
        XCTAssertEqual(prompt["maximumTerms"], TranscriptionKeywordPolicy.promptMaximumTerms)
        let models = try XCTUnwrap(object?["transcriptionModels"] as? [[String: Any]])
        for model in models {
            let apiName = try XCTUnwrap(model["apiName"] as? String)
            let expected = OpenAITranscriptionModels.supportsBatchPrompt(apiName)
            XCTAssertEqual(model["supportsPrompt"] as? Bool, expected, apiName)
        }
    }
}

extension CloudCatalogAndroidExportTests {
    func testSpeakerHistoryIncludesBatchAndLiveModelsEvenOutsideAndroidRoutes() throws {
        let object = try JSONSerialization.jsonObject(with: CloudCatalogAndroidExport.json()) as? [String: Any]
        let ids = try XCTUnwrap(object?["speakerHistoryModelIds"] as? [String])
        XCTAssertEqual(ids, SpeakerDiarization.batchModelIDs.union(SpeakerDiarization.liveModelIDs).sorted())
        let synced = "soniox/stt-rt-v3-streaming"
        XCTAssertTrue(ids.contains(synced))
        XCTAssertFalse(CloudCatalogAndroidExport.liveTranscriptionModels.contains { $0.id == synced })
    }

    func testAndroidOffersEveryCurrentIOSCloudStreamingModel() {
        let cloud = ModelCatalog.liveTranscription.filter { option in
            guard let route = LiveTranscriptionRouting.route(for: option.id) else { return false }
            return route.isSupportedOnIOS && route.provider != .apple
                && ModelRetirements.retirement(for: option.id) == nil
        }
        XCTAssertEqual(CloudCatalogAndroidExport.liveTranscriptionModels.map(\.id), cloud.map(\.id))
    }
}
