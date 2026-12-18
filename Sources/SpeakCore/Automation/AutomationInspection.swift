import Foundation

/// These verbs require explicit host support. In particular, never emulate a
/// conditional stop with a status poll or metadata by filtering full History.
package protocol AutomationInspectionHost: AutomationCommandHost {
    func automationCapabilities() async -> AutomationCapabilities
    func automationHistoryMetadata(limit: Int) async -> AutomationHistoryMetadata
    func automationFilePreview(for request: AutomationRequest) async -> AutomationFilePreview
    func automationStopCapture(_ id: UUID) async throws -> AutomationResult
}

public struct AutomationCapabilities: Codable, Equatable, Sendable {
    public let commands: [String]
    public let captureSources: [String]
    public let grants: [String]
    public let limits: [String: Int]

    package init(
        sources: [AudioCaptureSource], supportsAwait: Bool, configuration: Bool,
        writesAllowed: Bool, maxFileBytes: Int = AutomationLimits.maxAudioFileBytes
    ) {
        var supported: [AutomationCommand] = [
            .capabilities, .status, .startDictation, .stopDictation, .stopCapture,
            .history, .historyMetadata, .transcribeFile, .previewTranscription, .speakText, .listVoices
        ]
        if supportsAwait { supported.append(.awaitTranscript) }
        if configuration { supported += [.getConfiguration, .setConfiguration] }
        self.commands = supported.map(\.rawValue)
        self.captureSources = sources.map(\.rawValue)
        self.grants = configuration && writesAllowed ? ["automation", "write_settings"] : ["automation"]
        var limits = [
            "maxFrameBytes": AutomationLimits.maxFrameBytes,
            "maxPathLength": AutomationLimits.maxPathLength,
            "maxAudioFileBytes": maxFileBytes,
            "maxHistoryLimit": AutomationLimits.maxHistoryLimit,
            "maxIdentifierLength": AutomationLimits.maxIdentifierLength,
            "maxSpeechCharacters": AutomationLimits.maxSpeechCharacters,
            "maxTimeoutSeconds": Int(AutomationLimits.maxTimeout),
            "transcriptionTimeoutSeconds": Int(AutomationLimits.transcriptionTimeout)
        ]
        if supportsAwait {
            limits["maxAwaitTimeoutSeconds"] = Int(AutomationLimits.maxAwaitTimeout)
            limits["maxTranscriptWaits"] = AutomationLimits.maxTranscriptWaits
        }
        if configuration { limits["maxConfigurationKeys"] = AutomationLimits.maxConfigurationKeys }
        self.limits = limits
    }
}

public struct AutomationHistoryMetadata: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public let id: UUID
        public let createdAt: Date
        public let status: String
        public let durationSeconds: TimeInterval?
        public let model: String?

        package init(
            id: UUID, createdAt: Date, failed: Bool, completed: Bool, durationSeconds: TimeInterval?, model: String?
        ) {
            self.id = id
            self.createdAt = createdAt
            self.status = failed ? "failed" : (completed ? "completed" : "pending")
            self.durationSeconds = durationSeconds
            self.model = model
        }
    }

    public let version: Int
    public let entries: [Entry]

    package init(entries: [Entry]) {
        self.version = 1
        self.entries = entries
    }
}

public struct AutomationFilePreview: Codable, Equatable, Sendable {
    public let fileAccepted: Bool
    public let fileProblem: String?
    public let model: String
    public let route: String
    public let missingSetup: [String]
    public let maxAudioFileBytes: Int
    public let notice: String

    package init(
        request: AutomationRequest, model: String, local: Bool, missingSetup: [String],
        maxFileBytes: Int = AutomationLimits.maxAudioFileBytes, validate: (URL) throws -> Void = { _ in }
    ) {
        self.model = model
        self.route = local ? "local" : "remote"
        self.missingSetup = missingSetup
        self.maxAudioFileBytes = maxFileBytes
        self.notice = "Local checks only. No audio sent. The file and settings are checked again when you "
            + "transcribe; provider acceptance is not guaranteed."
        do {
            let url = try AutomationRequestPolicy.audioFile(for: request)
            try validate(url)
            self.fileProblem = nil
            self.fileAccepted = true
        } catch {
            self.fileProblem = error.localizedDescription
            self.fileAccepted = false
        }
    }
}

extension AutomationCommandDispatcher {
    static func inspectionResult(
        for request: AutomationRequest, host: some AutomationCommandHost
    ) async throws -> AutomationResult {
        guard let inspection = host as? any AutomationInspectionHost else {
            throw AutomationError(code: .unsupportedCommand, message: "Update the app to use this command.")
        }
        var result = AutomationResult()
        switch request.command {
        case .capabilities:
            result.capabilities = await inspection.automationCapabilities()
        case .historyMetadata:
            result.historyMetadata = await inspection.automationHistoryMetadata(limit: request.resolvedLimit)
        case .previewTranscription:
            result.filePreview = await inspection.automationFilePreview(for: request)
        case .stopCapture:
            guard let captureID = request.captureID, let id = UUID(uuidString: captureID) else {
                throw AutomationError(code: .invalidArgument, message: "stop_capture requires a capture UUID.")
            }
            return try await inspection.automationStopCapture(id)
        default:
            throw AutomationError(code: .unsupportedCommand, message: "Unexpected automation command.")
        }
        return result
    }
}

extension AutomationError {
    package static let captureChanged = AutomationError(
        code: .notRecording, message: "The requested capture is no longer recording. Nothing was stopped."
    )
}
