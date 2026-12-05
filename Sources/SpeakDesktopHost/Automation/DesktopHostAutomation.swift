import Foundation
import SpeakCore
import SpeakDesktop

package protocol DesktopHostAutomationPlatform: DesktopHostDefaultTextOutputPlatform, DesktopHostReadAloudPlatform {}

package protocol DesktopSystemOutputPlatform {
    static var defaultMonitorDeviceID: String { get }
}

package protocol DesktopMixedInputPlatform: DesktopSystemOutputPlatform {}

package protocol DesktopMonitorCapturePlatform: DesktopHostAutomationPlatform, DesktopMixedInputPlatform {}

// Prefix reserved for the desktop host; the suffix retains the selected microphone.
package let desktopMixedInputPrefix = "@JSTI_BOTH@"

extension DesktopHostController: AutomationCaptureSourceHost where Platform: DesktopMonitorCapturePlatform {
    package func automationStartDictation(source: AudioCaptureSource) async throws -> AutomationResult {
        switch source {
        case .mic: try await automationStartDictation()
        case .system: try await startAutomationCapture(deviceID: Platform.defaultMonitorDeviceID)
        case .both: try await startAutomationCapture(deviceID: desktopMixedInputPrefix + selectedMicrophone())
        }
    }
}

extension DesktopHostController: AutomationSpeechHost where Platform: DesktopHostAutomationPlatform {}

extension DesktopHostController {
    package func automationStatus() -> AutomationResult {
        var result = AutomationResult(sessionActive: dictationSessionID != nil)
        result.source = dictationSessionID.flatMap { history[$0]?.captureSource?.rawValue }
        if let active = recording?.live ?? ownedDictation?.request.live, active.id == dictationSessionID {
            result.liveText = active.displayPreview().text
        }
        return result
    }
}

extension DesktopHostController: AutomationCommandHost where Platform: DesktopHostAutomationPlatform {
    package func automationHistory(limit: Int) -> [AutomationHistoryEntry] {
        history.values.sorted { $0.createdAt > $1.createdAt }.prefix(max(0, limit)).map { record in
            let text = record.displayText ?? ""
            return AutomationHistoryEntry(
                id: record.id.uuidString, text: text, createdAt: record.createdAt,
                model: record.modelIdentifier, durationSeconds: record.recordingDuration,
                wordCount: AutomationHistoryEntry.wordCount(of: text), source: record.captureSource?.rawValue
            )
        }
    }

    /// A separately owned read-only command: no History record, output job,
    /// clipboard, profile actions or post-processing pipeline is started.
    package func automationTranscribeFile(at url: URL) async throws -> AutomationResult {
        guard isReady, !closed else { throw automationUnavailable }
        try Task.checkCancellation()
        guard automationTranscriptions.count < 4 else {
            throw AutomationError(code: .transcriptionFailed, message: "Automation transcription is busy.")
        }
        let profile = resolveSelectedProfile(
            defaultModel: batchModelForAudioFile(),
            executablePath: nil
        )
        let model = profile.modelIdentifier
        let localFile = DesktopHostModels.isLocal(model)
        if localFile { try localFileAdmission.beginFile() }
        defer { if localFile { localFileAdmission.endFile() } }
        let held = beginLocalUse(model)
        defer { endLocalUse(held) }
        do {
            let request = try automationFileRequest(url, profile: profile)
            let options = profile.transcriptionOptions ?? settings.configuration?.liveOptions ?? .desktopDefaults
            let result = try await runAutomationFileCommand(request, options: options)
            try Task.checkCancellation()
            guard !closed else { throw automationUnavailable }
            return AutomationResult(text: result.text, model: model, durationSeconds: result.duration)
        } catch let error as AutomationError {
            throw error
        } catch is CancellationError {
            throw AutomationError(code: .appUnavailable, message: "Automation transcription was cancelled.")
        } catch {
            throw AutomationError(code: .transcriptionFailed, message: error.localizedDescription)
        }
    }

    private func automationFileRequest(
        _ url: URL, profile: DesktopProfileSession
    ) throws -> DesktopHostTranscriptionRequest {
        let model = profile.modelIdentifier
        guard DesktopHostModels.isLocal(model) || DesktopHostModels.provider(for: model) != nil,
              !DesktopHostModels.isLive(model), !DesktopHostModels.isLocalLive(model) else {
            throw DesktopTranscriptionError.unsupportedModel
        }
        if let limitation = profile.blockingLimitation { throw DesktopHostError(message: limitation.message) }
        try DesktopHostImport.validate(url)
        try checkUploadSize(url, model: model)
        try requireAutomationCloudSharing([DesktopHostCloudSharing.transcription(model: model)])
        var request = DesktopHostTranscriptionRequest(
            audio: url, model: model, key: try requireCredentialOrLocalModel(model), duration: 0,
            language: profile.language, keywords: batchKeywords(for: model, options: profile.transcriptionOptions),
            azureEndpoint: azureResourceEndpoint()
        )
        request.historySaved = false
        request.modulateFeatures = profile.modulateBatchFeatures
        return request
    }

    private func runAutomationFileCommand(
        _ request: DesktopHostTranscriptionRequest, options: LiveClientOptions
    ) async throws -> TranscriptionResult {
        let effects = effects
        let id = UUID()
        let task = Task {
            try Task.checkCancellation()
            let request = try await self.automationVocabularyRequest(request, options: options)
            try Task.checkCancellation()
            return try await effects.transcribe(request, with: self)
        }
        automationTranscriptions[id] = task
        activeOperations += 1
        defer { automationTranscriptions.removeValue(forKey: id); finishOperation() }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: { task.cancel() }
    }

    private func automationVocabularyRequest(
        _ request: DesktopHostTranscriptionRequest, options: LiveClientOptions
    ) async throws -> DesktopHostTranscriptionRequest {
        let hints = try await recognitionVocabulary()
        let keywords = batchKeywords(
            for: request.model, options: options.includingPronunciationWords(hints.pronunciationWords)
        )
        var combined = DesktopHostTranscriptionRequest(
            audio: request.audio, model: request.model, key: request.key, duration: request.duration,
            language: request.language, keywords: keywords + hints.keywords,
            azureEndpoint: request.azureEndpoint
        )
        combined.historySaved = request.historySaved
        combined.modulateFeatures = request.modulateFeatures
        return combined
    }

    package func automationStartDictation() async throws -> AutomationResult {
        try await startAutomationCapture(deviceID: selectedMicrophone())
    }

    fileprivate func startAutomationCapture(deviceID: String) async throws -> AutomationResult {
        guard isReady, !closed else { throw automationUnavailable }
        try Task.checkCancellation()
        guard dictationSessionID == nil, !busy, !handsFreeMachine.isArmed else {
            throw AutomationError.dictationAlreadyRunning
        }
        let index = selectedIndex()
        let profile = captureProfile(modelIndex: index, executablePath: nil)
        if DesktopHostModels.isLocalLive(profile.modelIdentifier) { try localFileAdmission.requireLiveAvailable() }
        try requireAutomationCloudSharing(cloudSharingRequests(for: profile, polish: captureLivePolish(profile)))
        await toggleCaptured(
            target: nil, modelIndex: index, deviceID: deviceID,
            textOutput: settings.textOutput ?? Platform.defaultTextOutput, profile: profile
        )
        guard await dictationSessionReady() else {
            throw AutomationError(
                code: .transcriptionFailed, message: "Dictation could not start. See the app for details."
            )
        }
        return automationStatus()
    }

    package func automationStopDictation() async throws -> AutomationResult {
        guard isReady, !closed else { throw automationUnavailable }
        try Task.checkCancellation()
        guard let id = dictationSessionID, canStopDictationSession, !handsFreeMachine.isArmed else {
            throw AutomationError.noDictationRunning
        }
        await toggle(
            target: nil, modelIndex: selectedIndex(), deviceID: selectedMicrophone(),
            targetExecutablePath: nil, textOutput: settings.textOutput ?? Platform.defaultTextOutput
        )
        guard dictationSessionID != id, let record = history[id], record.result != nil,
              record.failure == nil, record.postProcessingFailure == nil else {
            throw AutomationError(
                code: .transcriptionFailed,
                message: history[id]?.failure ?? history[id]?.postProcessingFailure
                    ?? "Dictation did not complete. Captured audio is retained in History."
            )
        }
        var result = AutomationResult(
            text: record.displayText ?? "", model: record.modelIdentifier,
            durationSeconds: record.result?.duration, sessionActive: false
        )
        result.source = record.captureSource?.rawValue
        return result
    }
}

extension DesktopHostController {
    private var automationUnavailable: AutomationError {
        AutomationError(code: .appUnavailable, message: "Just Speak to It is not ready or is closing.")
    }

    package var automationDesired: Bool {
        settings.configuration?.values[ApplicationPreferenceKey.enableAutomationServer.rawValue]?.storage == .bool(true)
    }

    /// Retained or legacy requests are not evidence of device-local approval.
    package func automationEnabled() -> Bool {
        DesktopAutomationConsent.allowed(
            desired: automationDesired, localGrant: settings.automationLocalConsent,
            legacyGrant: settings.automationEnabled, requiresLocalGrant: true
        )
    }

    package func saveAutomationPreference(enabled: Bool) throws {
        guard !closed else { throw automationUnavailable }
        let changed = try automationSettings(enabled: enabled)
        if !enabled { settings = changed }
        do {
            try effects.writeSettings(
                JSONEncoder().encode(changed), to: directory.appendingPathComponent("settings.json")
            )
        } catch {
            if !enabled { throw automationRevocationPersistenceError(error) }
            throw error
        }
        settings = changed
    }

    func automationSettings(enabled: Bool) throws -> Settings {
        var changed = settings
        var values = try configuration().values
        values[ApplicationPreferenceKey.enableAutomationServer.rawValue] = AnyCodable(.bool(enabled))
        changed.configuration = try DesktopConfiguration(values: values)
        changed.automationLocalConsent = enabled
        changed.automationEnabled = nil
        return changed
    }

    func automationRevocationPersistenceError(_ error: Error) -> DesktopHostError {
        DesktopHostError(message: "Automation is off for this run, but its revocation could not be saved. "
            + "Restart may restore the previous local grant. \(error.localizedDescription)")
    }

    package func setAutomationPreferenceHandler(_ handler: @escaping @Sendable () async -> Void) {
        automationPreferenceChanged = handler
    }

    package func automationPreferenceDescription() -> String {
        automationDesired && !automationEnabled()
            ? "Imported automation preference is on, but local access is off. "
                + "Enable here to grant access on this computer."
            : "Automation is off. The speak command cannot reach this app."
    }
}
