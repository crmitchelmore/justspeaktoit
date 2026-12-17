import Foundation
import SpeakCore
import SpeakDesktop

/// Voice-command preferences captured with a microphone recording, so a settings
/// edit made while it records or finishes cannot change how its transcript expands.
package struct DesktopHostVoiceCommandPolicy: Equatable, Sendable {
    let enabled: Bool
    let triggers: String
    let formatting: SpokenTextFormatterOptions

    init(_ configuration: DesktopConfiguration) {
        enabled = configuration.enabled("voiceCommandsEnabled")
        triggers = configuration.text("clipboardInsertionTriggers")
        formatting = configuration.spokenFormatting
    }

    /// A recording without stored preferences keeps canonical defaults, never later settings.
    init(recorded configuration: DesktopConfiguration?) throws {
        try self.init(configuration ?? DesktopConfiguration())
    }

    func process(_ raw: String, format: Bool, clipboard: String?) -> String {
        guard format else {
            return VoiceCommandProcessor.process(
                raw, enabled: enabled, customTriggers: triggers, clipboardText: clipboard
            )
        }
        guard let clipboard, !clipboard.isEmpty else { return SpokenTextFormatter.format(raw, options: formatting) }
        // Protect the original triggers before punctuation can change them. Clipboard text is never speech.
        let marker = raw.contains("\u{FFFC}") || triggers.contains("\u{FFFC}") ? UUID().uuidString : "\u{FFFC}"
        let marked = VoiceCommandProcessor.process(
            raw, enabled: enabled, customTriggers: triggers, clipboardText: marker
        )
        return SpokenTextFormatter.format(marked, options: formatting)
            .replacingOccurrences(of: marker, with: clipboard)
    }
}

extension DesktopHostController {
    /// Runs once per successful provider result, before vocabulary and polish.
    /// History selection and Copy consume saved variants. Microphone recordings
    /// pass the policy frozen at Record; imports and retries use current settings.
    func applyVoiceCommands(
        _ original: DesktopRecordingStore.Record, policy recorded: DesktopHostVoiceCommandPolicy? = nil
    ) async throws -> DesktopRecordingStore.Record {
        guard !closed, !cancellationRequested else { throw CancellationError() }
        try Task.checkCancellation()
        guard let raw = original.originalText, original.correctedText == nil else { return original }
        let policy = try recorded ?? DesktopHostVoiceCommandPolicy(configuration())
        let format = policy.formatting.enabled && original.importedFile != true &&
            original.captureSource?.includesSystemAudio != true
        var record = original
        guard policy.enabled,
              VoiceCommandProcessor.containsClipboardCommand(in: raw, customTriggers: policy.triggers) else {
            if format { record.correctedText = SpokenTextFormatter.format(raw, options: policy.formatting) }
            return record
        }
        let effects = effects
        let task = Task {
            try await DesktopVoiceCommandClipboardRead.run { try await effects.voiceCommandClipboardText() }
        }
        voiceCommandTask = task
        defer { voiceCommandTask = nil }
        let snapshot = try await task.value
        guard !closed, !cancellationRequested else { throw CancellationError() }
        try Task.checkCancellation()
        record.correctedText = policy.process(raw, format: format, clipboard: snapshot)
        // Persist before any later asynchronous correction or remote request.
        try await saveRecord(record)
        return record
    }
}

/// Native clipboard owners can stall or ignore cancellation. Do not hold the
/// host's cancellation/shutdown path waiting for such an owner.
enum DesktopVoiceCommandClipboardRead {
    static let maximumBytes = 1_048_576

    static func run(
        timeout: Duration = .seconds(3),
        failureMessage: String = "Clipboard voice command could not be read. Original transcript and audio retained.",
        timeoutMessage: String = "Clipboard voice command timed out. Original transcript and audio retained.",
        read: @escaping @Sendable () async throws -> String?
    ) async throws -> String? {
        let gate = Gate()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                gate.arm(continuation)
                gate.track(Task {
                    do {
                        try Task.checkCancellation()
                        let text = try await read()
                        guard text?.utf8.count ?? 0 <= maximumBytes else {
                            throw DesktopHostError(message: "Clipboard text exceeds the 1 MiB voice-command limit.")
                        }
                        gate.settle(.success(text))
                    } catch {
                        // A native error may contain clipboard-owner text. Never persist it.
                        gate.settle(.failure(error is CancellationError ? CancellationError()
                            : DesktopHostError(message: failureMessage)))
                    }
                })
                gate.track(Task {
                    do { try await Task.sleep(for: timeout) } catch { return }
                    gate.settle(.failure(DesktopHostError(message: timeoutMessage)))
                })
            }
        } onCancel: { gate.settle(.failure(CancellationError())) }
    }

    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var result: Result<String?, Error>?
        private var continuation: CheckedContinuation<String?, Error>?
        private var tasks: [Task<Void, Never>] = []

        func arm(_ continuation: CheckedContinuation<String?, Error>) {
            let settled = lock.withLock { () -> Result<String?, Error>? in
                if let result { return result }
                self.continuation = continuation
                return nil
            }
            if let settled { continuation.resume(with: settled) }
        }

        func track(_ task: Task<Void, Never>) {
            let cancel = lock.withLock {
                if result != nil { return true }
                tasks.append(task)
                return false
            }
            if cancel { task.cancel() }
        }

        func settle(_ result: Result<String?, Error>) {
            let settled = lock.withLock { () -> (CheckedContinuation<String?, Error>?, [Task<Void, Never>])? in
                guard self.result == nil else { return nil }
                self.result = result
                defer { continuation = nil; tasks = [] }
                return (continuation, tasks)
            }
            guard let (continuation, tasks) = settled else { return }
            continuation?.resume(with: result)
            tasks.forEach { $0.cancel() }
        }
    }
}
