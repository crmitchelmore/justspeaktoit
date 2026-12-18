import Foundation
import SpeakCore
import SpeakDesktop

/// Text-output options and the field captured for a recording or explicit
/// History paste. Imports and History retries never carry output authority.
package struct DesktopHostRecordingOutput<Platform: DesktopHostPlatform>: Sendable {
    package let options: Platform.TextOutputOptions
    package let target: Platform.InsertionTarget?

    package init(options: Platform.TextOutputOptions, target: Platform.InsertionTarget?) {
        self.options = options
        self.target = target
    }
}

package struct DesktopHostOutputState<Platform: DesktopHostPlatform>: Sendable {
    package var task: Task<Void, Never>?
    package var job: Platform.OutputJob?
    package var id: UUID?
    package var recordID: UUID?
    package var result: DesktopTextOutputResult?

    package init(
        task: Task<Void, Never>? = nil, job: Platform.OutputJob? = nil, id: UUID? = nil,
        recordID: UUID? = nil, result: DesktopTextOutputResult? = nil
    ) {
        self.task = task
        self.job = job
        self.id = id
        self.recordID = recordID
        self.result = result
    }
}

package enum DesktopHostOutputStart {
    case inserting, copying, busy, unavailable

    /// Status while the output runs; nil keeps the saved-record status.
    package var status: String? {
        switch self {
        case .inserting: return "Saved. Inserting into the original text field…"
        case .copying: return "Saved. Copying the transcript to the clipboard…"
        case .busy: return "Saved. An earlier output is still finishing; select Copy."
        case .unavailable: return nil
        }
    }
}

enum DesktopHostOutputPurpose: Sendable {
    case recording, historyPaste, phoneTranscript
}

extension DesktopHostController {
    /// Exactly one text output can be pending. A cancelled blocked
    /// provider retains its slot until it returns, while capture remains free
    /// to start and new transcripts remain safely available in History. The
    /// options belong to the submitted snapshot; current settings are never read here.
    /// The platform decides whether the options copy or insert into the target.
    func beginOutput(
        _ text: String, output: DesktopHostRecordingOutput<Platform>, recordID: UUID,
        purpose: DesktopHostOutputPurpose = .recording
    ) -> DesktopHostOutputStart {
        guard let job = Platform.makeOutputJob(options: output.options, target: output.target) else {
            return .unavailable
        }
        guard outputSlot.task == nil, !closed else { Platform.cancel(job); return .busy }
        let identifier = UUID()
        cancelCorrectionObservation()
        let learningRevision = correctionLearning.revision
        outputSlot = DesktopHostOutputState<Platform>(job: job, id: identifier, recordID: recordID)
        activeOperations += 1
        let effects = self.effects
        let worker = Task.detached(priority: .userInitiated) {
            effects.perform(job, text: text)
        }
        outputSlot.task = Task {
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                Platform.cancel(job)
                worker.cancel()
            }
            defer { finishOperation() }
            let completion = Task.isCancelled
                ? DesktopTextOutputResult(
                    .cancelled, status: "Output cancelled. Check the original field before retrying."
                )
                : result
            if case .recording = purpose {
                await saveDelivery(completion, recordID: recordID, text: text)
            }
            if outputSlot.id == identifier {
                outputSlot = DesktopHostOutputState<Platform>(recordID: recordID, result: completion)
            }
            guard !Task.isCancelled, !closed else { return }
            if case .recording = purpose {
                beginCorrectionObservation(
                    job: job, text: text, recordID: recordID, revision: learningRevision, completion: completion
                )
            }
            presentDelivery(completion, purpose: purpose, recordID: recordID)
        }
        return Platform.isClipboard(job) ? .copying : .inserting
    }

    private func presentDelivery(
        _ completion: DesktopTextOutputResult, purpose: DesktopHostOutputPurpose, recordID: UUID
    ) {
        var message = completion.disposition == .unconfirmedInsertion
            ? "\(completion.deliveryEvidence.caption) \(completion.status)" : completion.status
        switch purpose {
        case .recording:
            if history[recordID]?.openingAudioDrops != nil { message = "\(OpeningAudioLoss.warning) \(message)" }
            // A newer dictation owns the HUD by now if one started; this finishes only its own.
            finishHUD(recordID, completion.permitsAutomaticResume
                ? .success(message) : .failure(message, headline: "Check text output"))
            guard recording == nil, selectedHistoryID == recordID else { return }
        case .historyPaste:
            guard canUseHistory else { return }
        case .phoneTranscript:
            guard recording == nil else { return }
        }
        update(message, state: 0)
    }

    private func saveDelivery(_ result: DesktopTextOutputResult, recordID: UUID, text: String) async {
        guard (try? await store.recordDelivery(result.deliveryEvidence, id: recordID, for: text)) == true,
              var current = history[recordID], current.displayText == text else { return }
        current.localDelivery = result.deliveryEvidence
        indexHistory(current)
        if !closed, canUseHistory { refreshHistory() }
    }

    func cancelOutput() {
        cancelCorrectionObservation()
        if let job = outputSlot.job { Platform.cancel(job) }
        outputSlot.task?.cancel()
        // Speech is output too: recording, import and close end Read aloud.
        stopReadAloud()
    }
}

extension DesktopHostController where Platform: DesktopHostDefaultTextOutputPlatform {
    package func pasteLastHistoryItem(
        target: Platform.InsertionTarget?, request: DesktopHistoryPasteAdmission.Request? = nil
    ) {
        guard !closed else { return }
        guard canUseHistory, outputSlot.task == nil else {
            update("Finish the current recording or text output before pasting from History.")
            return
        }
        guard let record = DesktopHistorySearch.ordered(Array(history.values)).first,
              let text = record.displayText, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            update("Nothing to paste. The most recent History item has no text.")
            return
        }
        guard request?.isCurrent != false else {
            update("History paste was not sent: its captured target expired or the request was cancelled.")
            return
        }
        let output = DesktopHostRecordingOutput<Platform>(
            options: settings.textOutput ?? Platform.defaultTextOutput, target: target
        )
        switch beginOutput(text, output: output, recordID: record.id, purpose: .historyPaste) {
        case .inserting: update("Pasting the most recent History item into the captured text field…")
        case .copying: update("Copying the most recent History item to the clipboard…")
        case .busy: update("Another text output is still finishing. Try pasting from History again afterward.")
        case .unavailable:
            update("Could not paste from History. Focus a supported text field or choose clipboard-only output.")
        }
    }

    /// Inserts a final transcript sent from a paired phone at the captured
    /// focus, as the Mac receiver does. It is not saved to History: the phone
    /// keeps its own record.
    package func insertPhoneTranscript(
        _ text: String, from deviceName: String, target: Platform.InsertionTarget?
    ) async {
        guard !closed, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        // A phone can send faster than a field accepts text: wait for an earlier output.
        while let pending = outputSlot.task, !closed { await pending.value }
        guard canUseHistory, outputSlot.task == nil else {
            update("A transcript from \(deviceName) arrived while Just Speak to It was busy, so it was not inserted.")
            return
        }
        let output = DesktopHostRecordingOutput<Platform>(
            options: settings.textOutput ?? Platform.defaultTextOutput, target: target
        )
        switch beginOutput(text, output: output, recordID: UUID(), purpose: .phoneTranscript) {
        case .inserting: update("Inserting a transcript from \(deviceName)…")
        case .copying: update("Copying a transcript from \(deviceName) to the clipboard…")
        case .busy: update("A transcript from \(deviceName) arrived while another output was finishing.")
        case .unavailable:
            update("Could not insert the transcript from \(deviceName). Focus a text field and send it again.")
        }
    }
}
