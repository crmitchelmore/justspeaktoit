import Foundation
import SpeakCore
import SpeakDesktop

extension DesktopHostController {
    package func prepareRecordingFeedback(loader: (any DesktopRecordingFeedbackLoader)? = nil) async {
        guard !closed else { return }
        if recordingFeedback == nil, let loader = loader ?? Platform.makeRecordingFeedbackLoader() {
            recordingFeedback = DesktopRecordingFeedback(loader: loader) { [weak self] message in
                Task {
                    if let self { await self.recordingFeedbackFailed(message) } else {
                        FileHandle.standardError.write(Data("\(message)\n".utf8))
                    }
                }
            }
        }
        do { try await configureRecordingFeedback(configuration()) } catch {
            recordingFeedbackFailed(error.localizedDescription)
        }
    }

    func configureRecordingFeedback(_ configuration: DesktopConfiguration) async throws {
        guard let profile = RecordingFeedbackProfile(rawValue: configuration.text("recordingSoundProfile")) else {
            throw DesktopConfigurationError.invalidField("Recording sound profile")
        }
        let preferences = try DesktopRecordingFeedbackPreferences(
            enabled: configuration.enabled("recordingSoundsEnabled"), profile: profile,
            volume: Float(configuration.number("recordingSoundVolume")),
            overrides: customRecordingSounds.overrides
        )
        recordingFeedbackPreview?.cancel()
        await recordingFeedback?.configure(preferences)
    }

    package func previewRecordingFeedback(_ sound: RecordingFeedbackSound) throws {
        guard !closed, !busy, recording == nil, !handsFreeMachine.isArmed else {
            throw DesktopHostError(message: "Finish dictation before previewing recording sounds.")
        }
        guard let feedback = recordingFeedback else {
            throw DesktopHostError(message: "Recording sound output is not available on this host.")
        }
        recordingFeedbackPreview?.cancel()
        recordingFeedbackPreview = Task { await feedback.preview(sound) }
    }

    /// Validates `path` (header limits, then the native decoder), copies it into
    /// app storage as `sound`'s cue and re-prepares the cue channel.
    package func importCustomRecordingSound(_ sound: RecordingFeedbackSound, path: String) async throws {
        guard !closed, !busy, recording == nil, !handsFreeMachine.isArmed else {
            throw DesktopHostError(message: "Finish dictation before changing recording sounds.")
        }
        let source = URL(fileURLWithPath: path)
        let note: String?
        do {
            note = try Self.inspectCustomRecordingSound(source, host: Platform.customRecordingSoundHost)
            if let loader = Platform.makeRecordingFeedbackLoader() {
                do { try await loader.validateCustomSound(at: source) } catch {
                    throw CustomRecordingSoundError.undecodable(error.localizedDescription)
                }
            }
            try customRecordingSounds.install(source, for: sound)
        } catch {
            throw DesktopHostError(message: error.localizedDescription)
        }
        try await configureRecordingFeedback(configuration())
        update(["Custom \(sound.rawValue) sound saved: \(source.lastPathComponent).", note]
            .compactMap { $0 }.joined(separator: " "))
    }

    package func resetCustomRecordingSounds() async throws {
        guard !closed, !busy, recording == nil, !handsFreeMachine.isArmed else {
            throw DesktopHostError(message: "Finish dictation before changing recording sounds.")
        }
        RecordingFeedbackSound.allCases.forEach(customRecordingSounds.reset)
        try await configureRecordingFeedback(configuration())
        update("Recording sounds reset to the bundled profile.")
    }

    /// The sound profile row's title, naming any custom cue so the editor shows it.
    package nonisolated var recordingSoundProfileTitle: String {
        let custom = RecordingFeedbackSound.allCases.compactMap { sound in
            customRecordingSounds.displayName(for: sound).map { "\(sound.rawValue): \($0)" }
        }
        return custom.isEmpty ? "Recording sound profile"
            : "Recording sound profile (custom \(custom.joined(separator: ", ")))"
    }

    static func inspectCustomRecordingSound(_ url: URL, host: CustomRecordingSoundHost) throws -> String? {
        let ext = url.pathExtension.lowercased()
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        try CustomRecordingSoundPolicy.validateFile(fileExtension: ext, byteCount: size, host: host)
        let data: Data
        do { data = try Data(contentsOf: url) } catch {
            throw CustomRecordingSoundError.undecodable(error.localizedDescription)
        }
        let facts = try RecordingSoundWAVInspector.facts(of: data, fileExtension: ext)
        return try CustomRecordingSoundPolicy.validate(facts, host: host)
    }

    private func recordingFeedbackFailed(_ message: String) {
        FileHandle.standardError.write(Data("\(message)\n".utf8))
        guard !closed else { return }
        update("Recording sounds unavailable. Check audio output; dictation still works.")
    }
}
