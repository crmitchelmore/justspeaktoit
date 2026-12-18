#if os(macOS)
import Foundation
import SpeakCore

/// Bridges automation commands onto the same managers the UI drives.
///
/// Deliberately thin: it maps app types onto the wire types and nothing else.
/// Option rejection, file-argument validation and error mapping are the shared
/// `AutomationCommandDispatcher` policy, so the Windows app answers the same
/// requests the same way. Dictation start/stop and file transcription reuse the
/// existing session and provider pipelines so an automation session behaves
/// exactly like a hotkey session.
@MainActor
final class AppAutomationHandler: AutomationCommandHandling, AutomationSpeechHost, AutomationCaptureSourceHost {
    let main: MainManager
    private let history: HistoryManager
    private let transcription: TranscriptionManager
    let tts: TextToSpeechManager
    private let appVersion: String
    /// Settings read and written by `get_configuration` / `set_configuration`.
    let configuration: AppSettingsConfiguration?
    /// Whether the user allowed automation to change settings.
    let allowsConfigurationChanges: @MainActor () -> Bool

    init(
        main: MainManager,
        history: HistoryManager,
        transcription: TranscriptionManager,
        tts: TextToSpeechManager,
        appVersion: String,
        configuration: AppSettingsConfiguration? = nil,
        allowsConfigurationChanges: @escaping @MainActor () -> Bool = { false }
    ) {
        self.main = main
        self.history = history
        self.transcription = transcription
        self.tts = tts
        self.appVersion = appVersion
        self.configuration = configuration
        self.allowsConfigurationChanges = allowsConfigurationChanges
    }

    private lazy var transcriptWaiter = AutomationTranscriptWaiter(history: self.history) { [weak self] in
        guard let session = self?.main.activeSession, session.isLocalAutomationCapture else { return nil }
        return session.id
    }

    func handle(_ request: AutomationRequest) async -> AutomationResponse {
        guard request.command == .awaitTranscript else {
            return await AutomationCommandDispatcher.response(to: request, host: self)
        }
        do {
            let result = try await self.transcriptWaiter.wait(for: request)
            return .success(id: request.id, command: request.command, result: result)
        } catch {
            return .failure(id: request.id, command: request.command,
                            error: error as? AutomationError ?? AutomationError(
                                code: .appUnavailable, message: "Capture wait cancelled."))
        }
    }

    // MARK: - AutomationCommandHost

    func automationStatus() async -> AutomationResult {
        var result = AutomationResult(
            sessionActive: self.main.activeSession != nil,
            appVersion: self.appVersion,
            captureID: self.main.activeSession.flatMap { $0.isLocalAutomationCapture ? $0.id.uuidString : nil }
        )
        if let active = self.main.activeSession {
            result.source = active.captureSource.rawValue
            let preview = self.main.livePreview.isEmpty
                ? self.main.transcriptionManager.liveTranscript.text
                : self.main.livePreview
            if !preview.isEmpty || self.main.isStreamingTranscriptionMode {
                result.liveText = preview
            }
        }
        return result
    }

    /// Reads the whole persisted history, not the loaded page.
    ///
    /// `items` is the paged view the History window scrolls through (50 entries),
    /// while the wire contract advertises up to `AutomationLimits.maxHistoryLimit`,
    /// so paging must not silently truncate an automation reply. Waiting for the
    /// initial load also stops a request made during launch from reporting an
    /// empty history for a user who has one.
    func automationHistory(limit: Int) async -> [AutomationHistoryEntry] {
        await self.history.waitUntilLoaded()
        return self.history.allItems.prefix(limit).map { item in
            let text = Self.transcript(of: item)
            return AutomationHistoryEntry(
                id: item.id.uuidString,
                text: text,
                createdAt: item.createdAt,
                model: item.modelUsages.first?.modelIdentifier ?? item.modelsUsed.first,
                durationSeconds: item.recordingDuration,
                wordCount: AutomationHistoryEntry.wordCount(of: text),
                source: item.captureSource?.rawValue
            )
        }
    }

    /// The dispatcher has already checked the file exists and is within the cap.
    func automationTranscribeFile(at url: URL) async throws -> AutomationResult {
        do {
            let result = try await self.transcription.transcribeFile(at: url)
            return AutomationResult(
                text: result.text,
                model: result.modelIdentifier,
                durationSeconds: result.duration
            )
        } catch {
            throw AutomationError(code: .transcriptionFailed, message: error.localizedDescription)
        }
    }

    func automationStartDictation() async throws -> AutomationResult {
        try await self.automationStartDictation(source: .mic)
    }

    func automationStartDictation(source: AudioCaptureSource) async throws -> AutomationResult {
        guard self.main.activeSession == nil, !self.main.isEndingSession else {
            throw AutomationError.dictationAlreadyRunning
        }
        // Await the real session boundary rather than polling a detached UI task.
        // Permission and provider setup can legitimately exceed five seconds; the
        // server's request deadline reports that delay while the idempotent command
        // continues and can be collected by retrying the same request id.
        let outcome = await self.main.startSession(trigger: .automation, captureSource: source)
        guard outcome == .started, self.main.activeSession != nil else {
            throw AutomationError(
                code: .transcriptionFailed,
                message: Self.failureMessage(from: self.main.state) ?? "Dictation could not be started."
            )
        }
        var result = AutomationResult(sessionActive: true, captureID: self.main.activeSession?.id.uuidString)
        result.source = source.rawValue
        return result
    }

    private static func failureMessage(from state: MainManager.State) -> String? {
        guard case .failed(let message) = state else { return nil }
        return message
    }

    func automationStopDictation() async throws -> AutomationResult {
        try await self.stop(expected: nil)
    }

    private func stop(expected: UUID?) async throws -> AutomationResult {
        guard let session = self.main.activeSession else {
            throw AutomationError.noDictationRunning
        }
        // endSession claims captureRuntime.beginEnding on this same actor
        // before its first suspension. Reprocessing can reuse a History UUID.
        if let expected, session.id != expected || !session.isLocalAutomationCapture || self.main.isEndingSession {
            throw AutomationError.captureChanged
        }
        let sessionID = session.id
        let captureSource = session.captureSource
        await self.main.endSession(trigger: .automation)

        switch self.main.state {
        case .completed(let item) where item.id == sessionID:
            var result = AutomationResult(
                text: Self.transcript(of: item),
                model: item.modelUsages.first?.modelIdentifier ?? item.modelsUsed.first,
                durationSeconds: item.recordingDuration,
                sessionActive: false
            )
            result.source = (item.captureSource ?? captureSource).rawValue
            return result
        case .failed(let message):
            throw AutomationError(code: .transcriptionFailed, message: message)
        default:
            // Delivery can still be in flight. Only this session's own item counts —
            // the newest history entry may belong to an earlier session.
            let item = self.history.item(id: sessionID)
            var result = AutomationResult(
                text: item.map(Self.transcript(of:)) ?? "",
                model: item?.modelUsages.first?.modelIdentifier ?? item?.modelsUsed.first,
                durationSeconds: item?.recordingDuration,
                sessionActive: self.main.activeSession != nil
            )
            result.source = (item?.captureSource ?? captureSource).rawValue
            return result
        }
    }

    /// Post-processed text when there is any, matching what History shows.
    static func transcript(of item: HistoryItem) -> String {
        item.postProcessedTranscription?.isEmpty == false
            ? item.postProcessedTranscription ?? ""
            : item.rawTranscription ?? ""
    }
}

extension AppAutomationHandler: AutomationInspectionHost {
    func automationCapabilities() -> AutomationCapabilities {
        let sources: [AudioCaptureSource]
        if #available(macOS 14.2, *) { sources = AudioCaptureSource.allCases } else { sources = [.mic] }
        return AutomationCapabilities(
            sources: sources, supportsAwait: true, configuration: self.configuration != nil,
            writesAllowed: self.allowsConfigurationChanges()
        )
    }

    func automationStopCapture(_ id: UUID) async throws -> AutomationResult {
        try await self.stop(expected: id)
    }

    func automationHistoryMetadata(limit: Int) async -> AutomationHistoryMetadata {
        await self.history.waitUntilLoaded()
        return AutomationHistoryMetadata(entries: self.history.allItems.prefix(limit).map { Self.metadata(of: $0) })
    }

    static func metadata(of item: HistoryItem) -> AutomationHistoryMetadata.Entry {
        .init(
            id: item.id, createdAt: item.createdAt, failed: !item.errors.isEmpty,
            completed: item.rawTranscription != nil || item.postProcessedTranscription != nil,
            durationSeconds: item.recordingDuration,
            model: item.modelUsages.first?.modelIdentifier ?? item.modelsUsed.first
        )
    }

    func automationFilePreview(for request: AutomationRequest) async -> AutomationFilePreview {
        await self.transcription.automationFilePreview(for: request, consent: self.main.cloudSharingConsent)
    }
}
#endif
