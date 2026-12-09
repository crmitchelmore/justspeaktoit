import Foundation
import SpeakCore

/// Coordinates streaming PCM16 audio to a recovery WAV during in-keyboard
/// dictation and transcribing any interrupted recording when the keyboard
/// reappears.
@MainActor
final class KeyboardInterruptedRecoveryCoordinator {
    private let store: KeyboardInterruptedRecordingStore?
    private var activeSession: KeyboardInterruptedRecordingStore.ActiveSession?
    private var recoveryTask: Task<Void, Never>?

    init(store: KeyboardInterruptedRecordingStore? = nil) {
        if let store {
            self.store = store
        } else if let directory = KeyboardInterruptedRecordingStore.appGroupRecoveryDirectory() {
            self.store = KeyboardInterruptedRecordingStore(directoryURL: directory)
        } else {
            self.store = nil
        }
    }

    func appendPCM(
        samples: [Int16],
        sampleRate: Double,
        localeIdentifier: String,
        documentIdentifier: UUID?
    ) {
        guard let store else { return }
        if activeSession == nil {
            activeSession = store.beginRecording(
                sampleRate: Int(sampleRate.rounded()),
                localeIdentifier: localeIdentifier,
                documentIdentifier: documentIdentifier
            )
        }
        activeSession?.writer.append(samples: samples)
    }

    /// Saves the active WAV when the keyboard is interrupted mid-recording
    /// (e.g. screen lock or app switch).
    func saveInterruptedIfActive() {
        guard let store, let session = activeSession else { return }
        activeSession = nil
        _ = store.saveInterrupted(session)
    }

    /// Discards the staging WAV after a normal finish or explicit user cancel.
    func discardActive() {
        activeSession?.writer.discard()
        activeSession = nil
    }

    /// Checks for a pending interrupted recording and transcribes it on iOS 26+.
    /// Invokes `onRecovered(transcript, shouldAutoInsert)` on the main actor.
    func recoverPendingIfNeeded(
        currentDocumentIdentifier: UUID?,
        onRecovered: @escaping @MainActor (String, Bool) -> Void
    ) {
        guard recoveryTask == nil,
              let store,
              let pending = store.loadPending() else {
            return
        }
        let metadata = pending.metadata
        let audioURL = pending.audioURL
        guard #available(macOS 26.0, iOS 26.0, *),
              KeyboardMemoryBudget.hasDirectCaptureHeadroom else {
            return
        }

        recoveryTask = Task { [weak self] in
            defer { self?.recoveryTask = nil }
            let locale = metadata.localeIdentifier.isEmpty ? nil : metadata.localeIdentifier
            guard let result = try? await AppleSpeechAnalyzerTranscriber.transcribeFile(
                at: audioURL,
                localeIdentifier: locale
            ) else {
                store.clear()
                return
            }
            store.clear()
            let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            let autoInsert = metadata.shouldAutoInsert(into: currentDocumentIdentifier)
            onRecovered(text, autoInsert)
        }
    }
}
