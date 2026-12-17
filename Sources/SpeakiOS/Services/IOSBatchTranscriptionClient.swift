#if os(iOS)
import AVFoundation
import Foundation
import SpeakCore

// The routing table and one upload method per provider live together so the
// iOS upload paths are auditable in one place; its length tracks the provider list.
// swiftlint:disable:next type_body_length
struct IOSBatchTranscriptionClient {
    let apiKey: String
    let keywords: [String]
    let session: URLSession
    var openAIStaging: MultipartUploadStaging = .shared

    // A flat routing table: one `case` per upload path, each delegating to a
    // named method. Its length grows with the provider list rather than with
    // any provider-specific logic.
    // swiftlint:disable:next function_body_length cyclomatic_complexity
    func transcribeFile(
        at url: URL, model: String, language: String?, uploadDirectory: URL = FileManager.default.temporaryDirectory
    ) async throws -> TranscriptionResult {
        // Credential resolution uses the trimmed ID. Use the same ID for both
        // route selection and the provider request, including file-only callers.
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = ModelRetirements.successor(for: trimmed, mode: .batch) ?? trimmed
        try ModelRetirements.ensureAvailable(model)
        // Covers every file upload: recordings, the Share extension's
        // hand-off, recovery, offline upgrades, Watch audio and Shortcuts.
        try await requireCloudSharingConsent(model: model, purpose: .batchTranscription)
        let route = IOSBatchTranscriptionRoute.route(for: model)
        // Unknown/manual IDs can resolve to another provider's key. Refuse that
        // mismatch before validating the key or reading the recording.
        if route == .openRouter {
            try requireOpenRouterRoute(for: model)
        }
        let upload: IOSBatchUploadCopy?
        if url.pathExtension.lowercased() == "caf", route != .downloadedLocal, route != .appleSpeechAnalyzer {
            _ = try requireAPIKey()
            upload = try IOSBatchUploadCopy(source: url, in: uploadDirectory)
        } else {
            upload = nil
        }
        defer { upload?.discard() }
        let url = upload?.url ?? url
        switch route {
        case .downloadedLocal:
            return try await IOSLocalTranscriptionModels.transcribe(at: url, modelID: model, language: language)
        case .fileSpeech(let provider):
            return try await FileSpeechBatchClient(
                provider: provider, session: session,
                durationResolver: { url in
                    await resolvedTranscriptionDuration(reported: nil, lastSegmentEnd: nil, audioURL: url)
                }
            ).transcribeFile(at: url, apiKey: try requireAPIKey(), model: model, language: language)
        case .shared(let provider):
            return try await transcribeWithSharedClient(
                provider, at: url, model: model, language: language, apiKey: try requireAPIKey()
            )
        case .appleSpeechAnalyzer:
            if #available(iOS 26.0, *) {
                return try await AppleSpeechAnalyzerTranscriber.transcribeFile(
                    at: url,
                    localeIdentifier: language,
                    engine: AppleSpeechAnalyzerEngine(modelID: model)
                )
            }
            throw AppleLocalModelError.speechTranscriberUnavailable
        case .openAI:
            return try await transcribeWithOpenAI(
                at: url,
                model: model,
                language: language,
                apiKey: try requireAPIKey()
            )
        case .cartesia:
            return try await transcribeWithCartesia(
                at: url,
                language: language,
                apiKey: try requireAPIKey()
            )
        case .gladia:
            return try await transcribeWithGladia(
                at: url,
                model: model,
                language: language,
                apiKey: try requireAPIKey()
            )
        case .azure:
            return try await AzureBatchTranscriptionClient(session: session).transcribeFile(
                at: url, credentials: try requireAPIKey(),
                endpoint: UserDefaults.standard.string(forKey: AzureSpeechConfiguration.endpointDefaultsKey) ?? "",
                model: model, language: language, keywords: keywords
            )
        case .alibaba:
            return try await AlibabaAppleBatchTranscription.transcribeFile(
                at: url, credentials: try requireAPIKey(), model: model, language: language, session: session
            )
        case .metaMuse:
            return try await MetaMuseBatchClient(session: session).transcribeFile(
                at: url,
                apiKey: try requireAPIKey(),
                model: model,
                language: language,
                keywords: keywords
            )
        case .gemini:
            return try await transcribeWithGemini(
                at: url,
                model: model,
                language: language,
                apiKey: try requireAPIKey()
            )
        case .xai:
            return try await transcribeWithXAI(
                at: url,
                language: language,
                apiKey: try requireAPIKey()
            )
        case .openRouter:
            return try await transcribeWithOpenRouter(
                at: url,
                model: model,
                language: language,
                apiKey: try requireAPIKey()
            )
        }
    }

    private func requireOpenRouterRoute(for model: String) throws {
        guard case .apiKey(let identifier, _) = ModelCredentialResolver.requirement(
            for: model, purpose: .batchTranscription
        ), identifier == ProviderCredentialCatalogue.apiKeyIdentifier(for: "openrouter") else {
            throw IOSBatchTranscriptionError.jobFailed(
                "Batch transcription", "This batch model is not supported on this device."
            )
        }
    }

    private func requireAPIKey() throws -> String {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw IOSBatchTranscriptionError.apiKeyMissing }
        return trimmed
    }

    private func transcribeWithOpenAI(
        at url: URL,
        model: String,
        language: String?,
        apiKey: String
    ) async throws -> TranscriptionResult {
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/audio/transcriptions")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        let modelName = model.split(separator: "/").last.map(String.init) ?? model
        let diarize = modelName == "gpt-4o-transcribe-diarize"
        var fields: [OpenAICompatibleBatchTranscriptionClient.FormField] = [
            .init(name: "model", value: modelName),
            .init(name: "response_format", value: diarize ? "diarized_json" : "json")
        ]
        if diarize { fields.append(.init(name: "chunking_strategy", value: "auto")) }
        if let languageCode = language?.split(whereSeparator: { $0 == "_" || $0 == "-" }).first {
            fields.append(.init(
                name: OpenAITranscriptionModels.batchLanguageFieldName(for: modelName),
                value: String(languageCode)
            ))
        }
        let data: Data
        do {
            let client = OpenAICompatibleBatchTranscriptionClient(session: session, staging: openAIStaging)
            data = try await client.upload(
                request: request, fields: fields,
                file: .init(
                    fieldName: "file", filename: url.lastPathComponent,
                    mimeType: BatchTranscriptionJob.mimeType(for: url) ?? "audio/m4a", sourceURL: url
                ),
                providerID: "openai"
            ).data
        } catch TranscriptionProviderError.invalidResponse {
            throw IOSBatchTranscriptionError.invalidResponse
        } catch let TranscriptionProviderError.httpError(statusCode, body) {
            throw IOSBatchTranscriptionError.httpError("OpenAI", statusCode, body)
        }
        let payload = try JSONDecoder().decode(OpenAIResponse.self, from: data)
        let text = payload.transcriptText
        guard !text.isEmpty else { throw IOSBatchTranscriptionError.emptyTranscript }
        return await result(text: text, url: url, model: model, rawPayload: data)
    }

    /// Google's Interactions API, using the Google key rather than the
    /// OpenRouter one. The shared client keeps word timings and the diarised
    /// `spk_N` labels exactly as macOS does: one segment per annotated word,
    /// with the speaker attribution preserved in the raw payload.
    private func transcribeWithGemini(
        at url: URL,
        model: String,
        language: String?,
        apiKey: String
    ) async throws -> TranscriptionResult {
        do {
            return try await GeminiInteractionsClient(session: session).transcribeFile(
                at: url,
                apiKey: apiKey,
                model: model,
                language: language
            )
        } catch GeminiBatchError.missingAPIKey {
            throw IOSBatchTranscriptionError.apiKeyMissing
        } catch GeminiBatchError.emptyTranscript {
            throw IOSBatchTranscriptionError.emptyTranscript
        } catch TranscriptionProviderError.invalidResponse {
            throw IOSBatchTranscriptionError.invalidResponse
        } catch let TranscriptionProviderError.httpError(statusCode, body) {
            throw IOSBatchTranscriptionError.httpError(
                GeminiTranscribeModels.providerDisplayName, statusCode, body)
        }
    }

    /// Ink Whisper through the shared `CartesiaBatchClient`. Errors are mapped
    /// onto the same vocabulary as the sibling routes so the keyboard and the
    /// app show the provider name, and a silent recording is reported instead
    /// of inserting nothing.
    private func transcribeWithCartesia(
        at url: URL,
        language: String?,
        apiKey: String
    ) async throws -> TranscriptionResult {
        let result: TranscriptionResult
        do {
            result = try await CartesiaBatchClient(session: session).transcribeFile(
                at: url, apiKey: apiKey, language: language
            )
        } catch TranscriptionProviderError.apiKeyMissing {
            throw IOSBatchTranscriptionError.apiKeyMissing
        } catch TranscriptionProviderError.invalidResponse {
            throw IOSBatchTranscriptionError.invalidResponse
        } catch let TranscriptionProviderError.httpError(statusCode, body) {
            throw IOSBatchTranscriptionError.httpError("Cartesia", statusCode, body)
        }
        guard !result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw IOSBatchTranscriptionError.emptyTranscript
        }
        return result
    }

    /// xAI's dedicated speech-to-text endpoint through the shared
    /// `XAIBatchTranscriptionClient`, so iPhone and Mac send the same request
    /// and read the same response. Its errors are mapped onto the vocabulary
    /// the keyboard already reports, so the provider name reaches the user.
    private func transcribeWithXAI(
        at url: URL,
        language: String?,
        apiKey: String
    ) async throws -> TranscriptionResult {
        do {
            return try await XAIBatchTranscriptionClient(session: session).transcribeFile(
                at: url,
                apiKey: apiKey,
                language: language,
                keywords: keywords
            )
        } catch TranscriptionProviderError.apiKeyMissing {
            throw IOSBatchTranscriptionError.apiKeyMissing
        } catch XAISpeechToTextError.emptyTranscript {
            throw IOSBatchTranscriptionError.emptyTranscript
        } catch XAISpeechToTextError.fileTooLarge {
            throw IOSBatchTranscriptionError.audioTooLarge
        } catch XAISpeechToTextError.invalidResponse {
            throw IOSBatchTranscriptionError.invalidResponse
        } catch let XAISpeechToTextError.httpError(statusCode, message) {
            throw IOSBatchTranscriptionError.httpError("xAI", statusCode, message)
        }
    }

    /// Solaria-1 through the shared `GladiaBatchClient`. Errors are mapped onto
    /// the same vocabulary as the sibling routes so the keyboard and the app
    /// name the provider, and a silent recording is reported rather than
    /// inserting nothing.
    private func transcribeWithGladia(
        at url: URL,
        model: String,
        language: String?,
        apiKey: String
    ) async throws -> TranscriptionResult {
        let result: TranscriptionResult
        do {
            result = try await GladiaBatchClient(session: session).transcribeFile(
                at: url, apiKey: apiKey, model: model, language: language
            )
        } catch TranscriptionProviderError.apiKeyMissing {
            throw IOSBatchTranscriptionError.apiKeyMissing
        } catch TranscriptionProviderError.invalidResponse {
            throw IOSBatchTranscriptionError.invalidResponse
        } catch let TranscriptionProviderError.httpError(statusCode, body) {
            throw IOSBatchTranscriptionError.httpError(GladiaBatchClient.providerName, statusCode, body)
        } catch let error as BatchTranscriptionJobError {
            throw IOSBatchTranscriptionError.from(error, service: GladiaBatchClient.providerName)
        }
        guard !result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw IOSBatchTranscriptionError.emptyTranscript
        }
        return result
    }

    private func transcribeWithOpenRouter(
        at url: URL,
        model: String,
        language: String?,
        apiKey: String
    ) async throws -> TranscriptionResult {
        let client = OpenRouterAPIClient(apiKey: apiKey, session: session)
        do {
            return try await client.transcribeFile(at: url, model: model, language: language)
        } catch OpenRouterClientError.audioFileTooLarge {
            throw IOSBatchTranscriptionError.audioTooLarge
        } catch OpenRouterClientError.invalidResponse {
            throw IOSBatchTranscriptionError.invalidResponse
        } catch let OpenRouterClientError.httpStatus(statusCode, body) {
            throw IOSBatchTranscriptionError.httpError("OpenRouter", statusCode, body)
        }
    }

    private func result(text: String, url: URL, model: String, rawPayload: Data) async -> TranscriptionResult {
        let asset = AVURLAsset(url: url)
        let duration = (try? await asset.load(.duration).seconds) ?? 0
        return TranscriptionResult(
            text: text,
            segments: [.init(startTime: 0, endTime: duration, text: text)],
            confidence: nil,
            duration: duration,
            modelIdentifier: model,
            cost: nil,
            rawPayload: String(data: rawPayload, encoding: .utf8),
            debugInfo: nil
        )
    }
}

private struct OpenAIResponse: Decodable {
    let text: String?
    let segments: [OpenAIResponseSegment]?

    var transcriptText: String {
        guard let segments, segments.contains(where: { $0.speaker != nil }) else {
            return text ?? segments?.map(\.text).joined(separator: " ") ?? ""
        }
        return segments.map { segment in
            guard let speaker = segment.speaker else { return segment.text }
            return "\(speaker.replacingOccurrences(of: "_", with: " ").capitalized): \(segment.text)"
        }.joined(separator: "\n")
    }
}

private struct OpenAIResponseSegment: Decodable {
    let text: String
    let speaker: String?
}

#endif
