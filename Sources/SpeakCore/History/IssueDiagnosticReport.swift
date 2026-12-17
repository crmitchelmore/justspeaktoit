import Foundation

/// One frozen allowlisted artifact. This does not upload, write files, read
/// secrets or collect context. Consumers preview these exact bytes, then ask
/// for per-report consent before copy/export/open; a URL is not an attachment.
public struct IssueDiagnosticReport: Sendable {
    public enum Section: String, CaseIterable, Codable, Sendable {
        case environment, models, options, failures, timeline
    }

    public static let attachmentFilename = "justspeaktoit-diagnostics.json"
    public static let maximumJSONBytes = 16 * 1_024
    public let title: String
    public let body: String
    public let jsonData: Data
    public let jsonString: String
    public let issueURL: URL?
    /// Preview only. Counts reflect the same projection as the frozen JSON.
    public let omissionSummary: String?
    package let contextSummary: String

    public init(
        context: RequestDiagnosticContext? = nil,
        recordedModels: [RequestDiagnosticContext.ModelSelection] = [],
        environment: RequestDiagnosticContext.Environment = .unavailable,
        failures: [RequestDiagnosticContext.Failure] = [],
        events: [RequestDiagnosticContext.Event] = [],
        omittedSections: Set<Section> = []
    ) {
        self.init(
            context: context, recordedModels: recordedModels, environment: environment,
            failures: failures, events: events, omittedSections: omittedSections, observedHandoff: nil
        )
    }

    public init(
        context: RequestDiagnosticContext? = nil,
        recordedModels: [RequestDiagnosticContext.ModelSelection] = [],
        environment: RequestDiagnosticContext.Environment = .unavailable,
        failures: [RequestDiagnosticContext.Failure] = [],
        events: [RequestDiagnosticContext.Event] = [],
        omittedSections: Set<Section> = [],
        observedHandoff: RequestDiagnosticContext?
    ) {
        self.init(
            context: context, recordedModels: recordedModels, environment: environment,
            failures: failures, events: events, omittedSections: omittedSections,
            observedHandoff: observedHandoff, postProcessingObservation: nil
        )
    }

    public init(
        context: RequestDiagnosticContext? = nil,
        recordedModels: [RequestDiagnosticContext.ModelSelection] = [],
        environment: RequestDiagnosticContext.Environment = .unavailable,
        failures: [RequestDiagnosticContext.Failure] = [],
        events: [RequestDiagnosticContext.Event] = [],
        omittedSections: Set<Section> = [],
        observedHandoff: RequestDiagnosticContext?,
        postProcessingObservation: RequestDiagnosticContext.PostProcessingObservation?
    ) {
        self.init(
            context: context, modelSelections: recordedModels, environment: environment,
            failures: failures, events: events, omittedSections: omittedSections,
            observedHandoff: observedHandoff, postProcessingObservation: postProcessingObservation
        )
    }

    /// Accept lazy collections so History can report the full count without
    /// running catalogue lookups on models beyond the report limit.
    public init(
        context: RequestDiagnosticContext? = nil,
        modelSelections: some Collection<RequestDiagnosticContext.ModelSelection>,
        environment: RequestDiagnosticContext.Environment = .unavailable,
        failures: [RequestDiagnosticContext.Failure] = [],
        events: [RequestDiagnosticContext.Event] = [],
        omittedSections: Set<Section> = [],
        observedHandoff: RequestDiagnosticContext? = nil,
        postProcessingObservation: RequestDiagnosticContext.PostProcessingObservation? = nil
    ) {
        let payload = Payload(
            context: context, recordedModels: modelSelections, environment: environment,
            failures: failures, events: events, omittedSections: omittedSections, observedHandoff: observedHandoff,
            postProcessingObservation: postProcessingObservation
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        let encoded = try? encoder.encode(payload)
        let accepted = encoded.flatMap { $0.count <= Self.maximumJSONBytes ? $0 : nil }
        contextSummary = accepted == nil ? "Diagnostics could not be prepared." : payload.contextSummary
        omissionSummary = accepted == nil ? nil : payload.omissionSummary
        // No byte slicing, partial JSON, raw encoding error or original payload
        // fallback. Failure itself is safe and visible on every output surface.
        let data = accepted ?? Data(#"{"schemaVersion":1,"reportState":"serializationUnavailable"}"#.utf8)
        let json = String(data: data, encoding: .utf8) ?? "{}"
        let title = "Request issue — privacy-safe diagnostics"
        let body = """
        ## Description
        Describe the problem (for example wrong text, a slow request or the wrong model) and reproduction steps
        here after reviewing these details.

        ## Request diagnostics
        These details contain only recorded allowlisted fields. Missing or invalid values are omitted.
        Legacy records do not establish request-time effective configuration.
        Admission and recorded model IDs are not verified handoffs.
        An observed handoff means a client call, not remote acceptance or its wrapped transport.
        Failure observations may overlap; they are not a request count.
        No transcript, audio, raw errors, logs, persistent IDs or absolute timestamps are included.

        ```json
        \(json)
        ```

        Attach \(Self.attachmentFilename) manually if desired. Opening this draft does not upload the JSON attachment.
        Add your own reproduction steps after reviewing what you want to share.
        """
        self.title = title
        self.body = body
        self.jsonData = data
        self.jsonString = json
        var components = URLComponents(string: "https://github.com/crmitchelmore/justspeaktoit/issues/new")
        components?.queryItems = [
            URLQueryItem(name: "title", value: title), URLQueryItem(name: "body", value: body),
            URLQueryItem(name: "labels", value: "bug")
        ]
        let url = components?.url
        self.issueURL = url.flatMap { $0.absoluteString.utf8.count <= 7_500 ? $0 : nil }
    }
}

private extension IssueDiagnosticReport {
    struct Truncation: Encodable {
        let recordedModels: Int
        let failures: Int
        let timeline: Int
    }

    struct Payload: Encodable {
        let schemaVersion = 1
        let contextState: String
        let context: RequestDiagnosticContext?
        let observedHandoff: RequestDiagnosticContext?
        let postProcessingHandoff: RequestDiagnosticContext?
        let recordedModels: [RequestDiagnosticContext.ModelSelection]?
        let environment: RequestDiagnosticContext.Environment?
        let failures: [RequestDiagnosticContext.Failure]?
        let timeline: [RequestDiagnosticContext.Event]?
        let omittedSections: [Section]
        let omissionReason: String?
        let truncated: Truncation

        var contextSummary: String {
            if contextState == "userRemoved" { return "You removed diagnostics from this draft." }
            if context == nil { return "No request-time context was saved for this entry." }
            return "This draft includes the recorded request-time context."
        }

        var omissionSummary: String? {
            if contextState == "userRemoved" { return contextSummary }
            var notices: [String] = []
            if !omittedSections.isEmpty {
                notices.append("You removed: \(omittedSections.map(\.rawValue).joined(separator: ", ")).")
            }
            let counts = [(truncated.recordedModels, "model"), (truncated.failures, "failure"),
                          (truncated.timeline, "timeline event")]
            let cut = counts.compactMap { count, name in
                count > 0 ? "\(count) \(name)\(count == 1 ? "" : "s")" : nil
            }
            if !cut.isEmpty { notices.append("Omitted for length: \(cut.joined(separator: ", ")).") }
            return notices.isEmpty ? nil : notices.joined(separator: " ")
        }

        init(
            context: RequestDiagnosticContext?,
            recordedModels: some Collection<RequestDiagnosticContext.ModelSelection>,
            environment: RequestDiagnosticContext.Environment, failures: [RequestDiagnosticContext.Failure],
            events: [RequestDiagnosticContext.Event], omittedSections: Set<Section>,
            observedHandoff: RequestDiagnosticContext?,
            postProcessingObservation: RequestDiagnosticContext.PostProcessingObservation?
        ) {
            let phase = postProcessingObservation?.sanitized
            let combinedFailures = failures + (phase?.finalFailure.map { [$0] } ?? [])
            let combinedEvents = events + (phase?.fallbackObserved == true
                ? [.init(stage: .postProcessing, outcome: .fallback)] : [])
            let removeAll = omittedSections == Set(Section.allCases)
            self.contextState = removeAll ? "userRemoved" : context?.provenance.rawValue ?? "missingLegacyContext"
            self.context = Self.projectContext(removeAll ? nil : context, omittedSections: omittedSections)
            let handoff = observedHandoff?.provenance == .observedHandoff ? observedHandoff : nil
            self.observedHandoff = Self.projectContext(removeAll ? nil : handoff, omittedSections: omittedSections)
            self.postProcessingHandoff = Self.projectContext(
                removeAll ? nil : phase?.handoff, omittedSections: omittedSections
            )
            self.recordedModels = omittedSections.contains(.models) ? nil : recordedModels.prefix(8).map(\.sanitized)
            self.environment = omittedSections.contains(.environment) ? nil : .init(
                platform: environment.platform, architecture: environment.architecture, channel: environment.channel,
                appVersion: environment.appVersion, appBuild: environment.appBuild, osVersion: environment.osVersion,
                microphonePermission: environment.microphonePermission
            )
            self.failures = omittedSections.contains(.failures) ? nil : combinedFailures.prefix(8).map {
                .init(stage: $0.stage, code: $0.code, domain: $0.domain, httpStatus: $0.httpStatus)
            }
            self.timeline = omittedSections.contains(.timeline) ? nil : combinedEvents.prefix(16).map {
                .init(stage: $0.stage, outcome: $0.outcome, elapsedMilliseconds: $0.elapsedMilliseconds)
            }
            self.omittedSections = Section.allCases.filter { omittedSections.contains($0) }
            self.omissionReason = omittedSections.isEmpty ? nil : "userRemoved"
            self.truncated = Truncation(
                recordedModels: self.recordedModels.map { recordedModels.count - $0.count } ?? 0,
                failures: self.failures.map { combinedFailures.count - $0.count } ?? 0,
                timeline: self.timeline.map { combinedEvents.count - $0.count } ?? 0
            )
        }

        private static func projectContext(
            _ context: RequestDiagnosticContext?, omittedSections: Set<Section>
        ) -> RequestDiagnosticContext? {
            context.map { value in
                let safe = value.sanitized
                return RequestDiagnosticContext(
                    provenance: safe.provenance, model: omittedSections.contains(.models) ? .project(nil) : safe.model,
                    postProcessingModel: omittedSections.contains(.models) ? .project(nil) : safe.postProcessingModel,
                    observedProvider: omittedSections.contains(.models) ? nil : safe.observedProvider,
                    mode: safe.mode, origin: safe.origin, language: safe.language, destination: safe.destination,
                    options: omittedSections.contains(.options) ? .init() : safe.options
                )
            }
        }

        func encode(to encoder: Encoder) throws {
            var values = encoder.container(keyedBy: IssueDiagnosticPayloadKeys.self)
            try values.encode(schemaVersion, forKey: .schemaVersion)
            try values.encode(contextState, forKey: .contextState)
            try values.encodeIfPresent(context, forKey: .context)
            try values.encodeIfPresent(observedHandoff, forKey: .observedHandoff)
            try values.encodeIfPresent(postProcessingHandoff, forKey: .postProcessingHandoff)
            try values.encodeIfPresent(recordedModels, forKey: .recordedModels)
            try values.encodeIfPresent(environment, forKey: .environment)
            try values.encodeIfPresent(failures, forKey: .failures)
            try values.encodeIfPresent(timeline, forKey: .timeline)
            try values.encode(omittedSections, forKey: .omittedSections)
            try values.encodeIfPresent(omissionReason, forKey: .omissionReason)
            try values.encode(truncated, forKey: .truncated)
        }
    }
}

private enum IssueDiagnosticPayloadKeys: String, CodingKey {
    case schemaVersion, contextState, context, observedHandoff, recordedModels, environment, failures, timeline
    case omittedSections, omissionReason, truncated, postProcessingHandoff
}
