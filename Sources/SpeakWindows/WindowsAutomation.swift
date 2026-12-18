import Foundation
import SpeakCore
import SpeakDesktop
import SpeakDesktopHost
import SpeakWindowsPlatform
import CWindowsSupport

/// The Windows answers to the shared automation verbs, over the same
/// controller the window drives. Option rejection, file checks and error
/// mapping are the shared `AutomationCommandDispatcher` policy, so `speak`
/// behaves as it does against the Mac app.
final class WindowsAutomationHost: AutomationSpeechHost, AutomationCaptureSourceHost, @unchecked Sendable {
    private let controller: WindowsAppController

    init(controller: WindowsAppController) { self.controller = controller }

    func automationStatus() async -> AutomationResult {
        await controller.automationStatus()
    }

    func automationHistory(limit: Int) async -> [AutomationHistoryEntry] {
        await controller.automationHistory(limit: limit)
    }

    func automationTranscribeFile(at url: URL) async throws -> AutomationResult {
        try await controller.automationTranscribe(url)
    }

    func automationStartDictation() async throws -> AutomationResult {
        try await controller.automationStartDictation()
    }

    func automationStartDictation(source: AudioCaptureSource) async throws -> AutomationResult {
        try await controller.automationStartDictation(source: source)
    }

    func automationStopDictation() async throws -> AutomationResult {
        try await controller.automationStopDictation()
    }

    func automationSpeak(_ speech: AutomationSpeechRequest) async throws -> AutomationResult {
        try await controller.automationSpeak(speech)
    }

    func automationVoices() async throws -> [AutomationVoice] {
        try await controller.automationVoices()
    }
}

extension WindowsAutomationHost: AutomationInspectionHost {
    func automationCapabilities() async -> AutomationCapabilities {
        AutomationCapabilities(
            sources: AudioCaptureSource.allCases, supportsAwait: false, configuration: false,
            writesAllowed: false, maxFileBytes: DesktopHostImport.maxAudioFileBytes
        )
    }

    func automationHistoryMetadata(limit: Int) async -> AutomationHistoryMetadata {
        await controller.automationHistoryMetadata(limit: limit)
    }

    func automationStopCapture(_ id: UUID) async throws -> AutomationResult {
        try await controller.automationStopDictation(expected: id)
    }

    func automationFilePreview(for request: AutomationRequest) async -> AutomationFilePreview {
        await controller.windowsFilePreview(request)
    }
}

extension WindowsAppController {
    /// Newest first, from every saved record rather than the visible search.
    func automationHistory(limit: Int) -> [AutomationHistoryEntry] {
        DesktopHistorySearch.ordered(Array(history.values)).prefix(limit).map { record in
            let text = record.displayText ?? ""
            return AutomationHistoryEntry(
                id: record.id.uuidString, text: text, createdAt: record.createdAt,
                model: record.modelIdentifier, durationSeconds: record.recordingDuration,
                wordCount: AutomationHistoryEntry.wordCount(of: text), source: record.captureSource?.rawValue
            )
        }
    }

    private var automationFileModel: String {
        settings.batchModel ?? (WindowsModels.isLive(settings.model)
            ? ModelCatalog.defaultBatchTranscriptionModel : settings.model)
    }

    func windowsFilePreview(_ request: AutomationRequest) -> AutomationFilePreview {
        let model = automationFileModel
        return desktopFilePreview(request, model: model, supported: DesktopTranscription.provider(for: model) != nil)
    }

    /// Transcribes the file with the remembered batch model, like the Mac's
    /// automation transcription: nothing is added to History and nothing is
    /// inserted or copied.
    func automationTranscribe(_ url: URL) async throws -> AutomationResult {
        guard !closed else { throw AutomationError(code: .appUnavailable, message: "Just Speak to It is closing.") }
        let model = automationFileModel
        guard DesktopTranscription.provider(for: model) != nil else {
            throw AutomationError(code: .transcriptionFailed, message: "Choose a batch transcription model first.")
        }
        try requireAutomationCloudSharing([DesktopHostCloudSharing.transcription(model: model)])
        let key = try effects.apiKey(name: credentialIdentifier(for: model))
        guard !key.isEmpty else {
            throw AutomationError(
                code: .transcriptionFailed,
                message: "Save an API key for \(ModelCatalog.friendlyName(for: model)) first."
            )
        }
        do {
            try WindowsNative.validateImport(url)
            let result = try await effects.transcribe(
                WindowsTranscriptionRequest(audio: url, model: model, key: key, duration: 0, language: nil), with: self
            )
            return AutomationResult(text: result.text, model: model, durationSeconds: result.duration)
        } catch {
            throw AutomationError(code: .transcriptionFailed, message: error.localizedDescription)
        }
    }

    /// Starts the same pipeline as Record, with no captured field, and returns
    /// once capture is live.
    func automationStartDictation(source: AudioCaptureSource = .mic) async throws -> AutomationResult {
        let deviceID: String
        switch source {
        case .mic: deviceID = selectedMicrophone()
        case .system: deviceID = WindowsHostPlatform.defaultMonitorDeviceID
        case .both: deviceID = desktopMixedInputPrefix + selectedMicrophone()
        }
        guard dictationSessionID == nil, !busy else { throw AutomationError.dictationAlreadyRunning }
        let profile = captureProfile(modelIndex: selectedIndex(), executablePath: nil)
        try requireAutomationCloudSharing(cloudSharingRequests(for: profile, polish: captureLivePolish(profile)))
        await toggle(
            target: nil, modelIndex: selectedIndex(), deviceID: deviceID, targetExecutablePath: nil,
            textOutput: textOutputOptions()
        )
        guard await dictationSessionReady() else {
            throw AutomationError(code: .internalError, message: "Dictation could not start. See the app for details.")
        }
        var result = automationStatus()
        // The start reply acknowledges capture. Poll status for the live preview.
        result.liveText = nil
        return result
    }

    /// Stops the active session and returns its saved transcript.
    func automationStopDictation(expected: UUID? = nil) async throws -> AutomationResult {
        guard canStopDictationSession, let id = dictationSessionID else {
            throw AutomationError.noDictationRunning
        }
        if let expected, expected != id { throw AutomationError.captureChanged }
        let owned = hasOwnedDictation
        await toggle(
            target: nil, modelIndex: selectedIndex(), deviceID: selectedMicrophone(), targetExecutablePath: nil,
            textOutput: textOutputOptions()
        )
        let record: DesktopRecordingStore.Record
        if owned {
            record = try completedDictationRecord(id)
        } else {
            guard dictationSessionID != id else {
                throw AutomationError(
                    code: .internalError, message: "Capture retirement is incomplete; audio remains owned."
                )
            }
            guard let saved = history[id] else {
                throw AutomationError(
                    code: .transcriptionFailed,
                    message: "Dictation ended before capture was ready; no transcript was produced."
                )
            }
            if let failure = saved.failure, saved.displayText == nil {
                throw AutomationError(code: .transcriptionFailed, message: failure)
            }
            record = saved
        }
        var result = AutomationResult(
            text: record.displayText ?? "", model: record.modelIdentifier, durationSeconds: record.result?.duration
        )
        result.source = record.captureSource?.rawValue
        return result
    }
}

/// Starts and stops the pipe server when the user allows automation, and
/// reports the outcome in the window's Settings menu and status line.
final class WindowsAutomationSwitch: @unchecked Sendable {
    private let lock = NSLock()
    private var server: WindowsAutomationPipeServer?
    private let controller: WindowsAppController

    init(controller: WindowsAppController) { self.controller = controller }

    /// Returns the state actually reached and a message for the status line.
    func apply(enabled: Bool) -> (enabled: Bool, message: String?) {
        lock.withLock {
            guard enabled else {
                server?.stop()
                server = nil
                return (false, nil)
            }
            if server?.isRunning == true { return (true, nil) }
            do {
                let created = WindowsAutomationPipeServer(pipeName: try WindowsAutomationPipeServer.defaultPipeName())
                let host = WindowsAutomationHost(controller: controller)
                try created.start { request in await AutomationCommandDispatcher.response(to: request, host: host) }
                server = created
                return (true, "Automation is on: the speak command can control this app for your Windows account.")
            } catch {
                return (false, "Automation could not start: \(error.localizedDescription)")
            }
        }
    }

    func stop() { _ = apply(enabled: false) }

    /// `apply` joins native threads; never on the UI thread or an actor.
    static func applyOffThread(
        _ automation: WindowsAutomationSwitch, enabled: Bool
    ) async -> (enabled: Bool, message: String?) {
        await withCheckedContinuation { continuation in
            Thread { continuation.resume(returning: automation.apply(enabled: enabled)) }.start()
        }
    }

    /// Restarts automation the user left on; a failure is shown with the ready status.
    static func restore(_ holder: WindowsEventContext) async {
        guard await holder.controller.automationEnabled() else { return }
        let reached = await applyOffThread(holder.automation, enabled: true)
        WindowsNative.automation(enabled: reached.enabled)
        if !reached.enabled, let message = reached.message { await holder.controller.setAutomationWarning(message) }
    }

    static func shutDown(_ holder: WindowsEventContext) async {
        let automation = holder.automation
        await Task.detached { automation.stop() }.value
    }
}

/// The Settings menu's automation item. Starting or stopping the pipe server
/// joins threads, so it runs off the UI thread and the settings queue's actor
/// hop; the menu then shows the state actually reached.
func automationEvent(requested: Bool, holder: WindowsEventContext) {
    holder.enqueueSettings {
        let reached = await WindowsAutomationSwitch.applyOffThread(holder.automation, enabled: requested)
        await holder.controller.saveAutomation(enabled: reached.enabled)
        WindowsNative.automation(enabled: reached.enabled)
        WindowsNative.update(reached.message ?? "Automation is off. The speak command cannot reach this app.")
    }
}

extension WindowsAppController {
    func automationEnabled() -> Bool { settings.automationEnabled ?? false }

    /// Shown with the ready status when saved automation could not restart.
    func setAutomationWarning(_ warning: String) {
        microphoneWarning = [microphoneWarning, warning].compactMap { $0 }.joined(separator: " ")
    }

    func saveAutomation(enabled: Bool) {
        guard !closed else { return }
        var changed = settings
        changed.automationEnabled = enabled
        do {
            try effects.writeSettings(
                JSONEncoder().encode(changed), to: directory.appendingPathComponent("settings.json")
            )
            settings = changed
        } catch { update("Could not save the automation setting: \(error.localizedDescription)") }
    }
}

extension WindowsNative {
    static func automation(enabled: Bool) {
        _ = jsti_window_set_automation(enabled ? 1 : 0)
    }
}
