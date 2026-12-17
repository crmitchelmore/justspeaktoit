import Foundation

/// Immutable local history value. Existing stores keep encoding their platform adapters.
/// Local URLs, diagnostics and network payloads are not a cross-device disclosure policy.
public struct HistoryRecord: Codable, Identifiable, Hashable, Sendable {
    public static let currentSchemaVersion = 1
    public let schemaVersion: Int
    public let id: UUID
    public let createdAt: Date
    public let updatedAt: Date
    public let modelsUsed: [String]
    public let modelUsages: [ApplicationModelUsage]
    public let rawTranscription: String?
    public let postProcessedTranscription: String?
    public let recordingDuration: TimeInterval
    public let cost: ApplicationHistoryCost?
    public let audioFileURL: URL?
    public let networkExchanges: [ApplicationHistoryNetworkExchange]
    public let events: [ApplicationHistoryEvent]
    public let phaseTimestamps: ApplicationPhaseTimestamps?
    public let trigger: ApplicationHistoryTrigger?
    public let personalCorrections: PersonalLexiconHistorySummary?
    public let errors: [ApplicationHistoryError]
    public let source: ApplicationHistoryItemSource?
    public let postProcessingPrompt: ApplicationPostProcessingPromptPayload?
    public let diagnosticContext: ApplicationHistoryDiagnosticContext?
    /// Original native request admission only; no fabricated legacy machine metadata.
    public let requestContext: RequestDiagnosticContext?
    /// Original typed transcription failure, independent of later polish results.
    public let requestFailure: RequestDiagnosticContext.Failure?
    public let latency: SessionLatencyMetrics?
    public let desktopHistory: AnyCodable?
    public let model: String?
    public let wordCount: Int?
    public let originPlatform: String
    public let errorMessage: String?
    public let captureSource: AudioCaptureSource?

    /// Every field but the duration has a default.
    /// `HistoryRecord+SourceCompatibility.swift` keeps the shorter published
    /// signatures for existing binaries and API checks.
    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        updatedAt: Date? = nil,
        modelsUsed: [String] = [],
        modelUsages: [ApplicationModelUsage] = [],
        rawTranscription: String? = nil,
        postProcessedTranscription: String? = nil,
        recordingDuration: TimeInterval,
        cost: ApplicationHistoryCost? = nil,
        audioFileURL: URL? = nil,
        networkExchanges: [ApplicationHistoryNetworkExchange] = [],
        events: [ApplicationHistoryEvent] = [],
        phaseTimestamps: ApplicationPhaseTimestamps? = nil,
        trigger: ApplicationHistoryTrigger? = nil,
        personalCorrections: PersonalLexiconHistorySummary? = nil,
        errors: [ApplicationHistoryError] = [],
        source: ApplicationHistoryItemSource? = nil,
        postProcessingPrompt: ApplicationPostProcessingPromptPayload? = nil,
        diagnosticContext: ApplicationHistoryDiagnosticContext? = nil,
        latency: SessionLatencyMetrics? = nil,
        desktopHistory: AnyCodable? = nil,
        model: String? = nil,
        wordCount: Int? = nil,
        originPlatform: String = "macos",
        errorMessage: String? = nil,
        requestContext: RequestDiagnosticContext? = nil,
        requestFailure: RequestDiagnosticContext.Failure? = nil,
        captureSource: AudioCaptureSource? = nil
    ) {
        self.schemaVersion = Self.currentSchemaVersion
        self.id = id
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.modelsUsed = modelsUsed
        self.modelUsages = modelUsages
        self.rawTranscription = rawTranscription
        self.postProcessedTranscription = postProcessedTranscription
        self.recordingDuration = recordingDuration
        self.cost = cost
        self.audioFileURL = audioFileURL
        self.networkExchanges = networkExchanges
        self.events = events
        self.phaseTimestamps = phaseTimestamps
        self.trigger = trigger
        self.personalCorrections = personalCorrections
        self.errors = errors
        self.source = source
        self.postProcessingPrompt = postProcessingPrompt
        self.diagnosticContext = diagnosticContext
        self.requestContext = RequestDiagnosticContext.admissionOnly(requestContext)
        self.requestFailure = requestFailure.map {
            .init(stage: $0.stage, code: $0.code, domain: $0.domain, httpStatus: $0.httpStatus)
        }
        self.latency = latency
        self.desktopHistory = desktopHistory
        self.model = model
        self.wordCount = wordCount
        self.originPlatform = originPlatform
        self.errorMessage = errorMessage
        self.captureSource = captureSource
    }

    public func hash(into hasher: inout Hasher) {
        // Equality includes request metadata. Hashing stable identity/date
        // fields preserves equal-value hashing without persisting a hash value.
        hasher.combine(self.id)
        hasher.combine(self.createdAt)
        hasher.combine(self.updatedAt)
    }

    /// Native records keep their original platform's presentation choices.
    public var presentation: HistoryPresentationItem {
        if self.model != nil { return self.iosPresentation }
        return self.makePresentation(
            raw: self.rawTranscription,
            models: self.modelUsages.isEmpty ? self.modelsUsed : self.modelUsages.map(\.modelIdentifier),
            cost: self.cost?.total ?? 0, errors: self.errors.count
        )
    }

    /// An iOS display adapter may retain a richer source without adopting its
    /// multi-model/cost/capture-error presentation. Local errors remain filterable.
    public var iosPresentation: HistoryPresentationItem {
        self.makePresentation(
            raw: self.rawTranscription ?? "",
            models: [self.model ?? self.modelUsages.first?.modelIdentifier ?? self.modelsUsed.first ?? ""],
            cost: 0, errors: self.errorMessage == nil ? 0 : 1
        )
    }

    private func makePresentation(
        raw: String?, models: [String], cost: Decimal, errors: Int
    ) -> HistoryPresentationItem {
        HistoryPresentationItem(
            id: self.id, createdAt: self.createdAt,
            rawTranscription: raw, processedTranscription: self.postProcessedTranscription,
            modelIdentifiers: models, recordingDuration: self.recordingDuration,
            cost: cost, errorCount: errors, originPlatform: self.originPlatform
        )
    }

    public var bestText: String? { self.postProcessedTranscription ?? self.rawTranscription }
    public var hasPolishedText: Bool { !(self.postProcessedTranscription ?? "").isEmpty }

    /// Editing the iOS-visible fields preserves every retained local diagnostic.
    public func replacingLocalText(
        postProcessedTranscription: String?, errorMessage: String?, updatedAt: Date
    ) -> Self {
        Self(
            copying: self, rawTranscription: self.rawTranscription,
            postProcessedTranscription: postProcessedTranscription, errorMessage: errorMessage, updatedAt: updatedAt
        )
    }

    /// Assign stored fields directly so adding a diagnostic requires a copy decision,
    /// even if the public initializer gives it a default.
    init(
        copying record: Self, rawTranscription: String?, postProcessedTranscription: String?,
        errorMessage: String?, updatedAt: Date
    ) {
        self.schemaVersion = record.schemaVersion
        self.id = record.id
        self.createdAt = record.createdAt
        self.updatedAt = updatedAt
        self.modelsUsed = record.modelsUsed
        self.modelUsages = record.modelUsages
        self.rawTranscription = rawTranscription
        self.postProcessedTranscription = postProcessedTranscription
        self.recordingDuration = record.recordingDuration
        self.cost = record.cost
        self.audioFileURL = record.audioFileURL
        self.networkExchanges = record.networkExchanges
        self.events = record.events
        self.phaseTimestamps = record.phaseTimestamps
        self.trigger = record.trigger
        self.personalCorrections = record.personalCorrections
        self.errors = record.errors
        self.source = record.source
        self.postProcessingPrompt = record.postProcessingPrompt
        self.diagnosticContext = record.diagnosticContext
        self.requestContext = record.requestContext
        self.requestFailure = record.requestFailure
        self.latency = record.latency
        self.desktopHistory = record.desktopHistory
        self.model = record.model
        self.wordCount = record.wordCount
        self.originPlatform = record.originPlatform
        self.errorMessage = errorMessage
        self.captureSource = record.captureSource
    }

    /// Replaces the session-detail metadata a platform recorded locally
    /// (models by phase, phase timestamps and trigger), keeping every other field.
    public func replacingSessionDetails(
        modelUsages: [ApplicationModelUsage], phaseTimestamps: ApplicationPhaseTimestamps?,
        trigger: ApplicationHistoryTrigger?
    ) -> Self {
        Self(
            id: self.id, createdAt: self.createdAt, updatedAt: self.updatedAt,
            modelsUsed: self.modelsUsed, modelUsages: modelUsages,
            rawTranscription: self.rawTranscription, postProcessedTranscription: self.postProcessedTranscription,
            recordingDuration: self.recordingDuration, cost: self.cost, audioFileURL: self.audioFileURL,
            networkExchanges: self.networkExchanges, events: self.events, phaseTimestamps: phaseTimestamps,
            trigger: trigger, personalCorrections: self.personalCorrections, errors: self.errors,
            source: self.source, postProcessingPrompt: self.postProcessingPrompt,
            diagnosticContext: self.diagnosticContext, latency: self.latency, desktopHistory: self.desktopHistory,
            model: self.model, wordCount: self.wordCount, originPlatform: self.originPlatform,
            errorMessage: self.errorMessage, requestContext: self.requestContext, requestFailure: self.requestFailure,
            captureSource: self.captureSource
        )
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion
        case id
        case createdAt
        case updatedAt
        case modelsUsed
        case modelUsages
        case rawTranscription
        case postProcessedTranscription
        case recordingDuration
        case cost
        case audioFileURL
        case networkExchanges
        case events
        case phaseTimestamps
        case trigger
        case personalCorrections
        case errors
        case source
        case postProcessingPrompt
        case diagnosticContext
        case requestContext
        case requestFailure
        case latency
        case desktopHistory
        case model
        case wordCount
        case originPlatform
        case errorMessage
        case captureSource
    }
}
