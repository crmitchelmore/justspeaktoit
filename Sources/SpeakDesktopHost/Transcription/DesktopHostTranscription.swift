import Foundation
import SpeakCore
import SpeakDesktop

extension DesktopHostController {
    /// Output is the recording's own authority; imports and retries pass nil.
    package func transcribe( // swiftlint:disable:this function_body_length cyclomatic_complexity
        _ original: DesktopRecordingStore.Record, duration: TimeInterval, output: DesktopHostRecordingOutput<Platform>?,
        profile: DesktopProfileSession? = nil, azureEndpoint: String? = nil,
        input: DesktopHostRecordingInput? = nil, voiceCommands: DesktopHostVoiceCommandPolicy? = nil
    ) async {
        // existing owned transcription orchestration; no behavior change.
        var record = original
        defer { capturedCleanup.removeValue(forKey: original.id) }
        if capturedCleanup[record.id] == nil {
            capturedCleanup[record.id] = captureCleanup(profile?.postProcessing ?? settings.postProcessing ?? .init())
        }
        cancellationRequested = false
        // The record's on-device model, a profile's or the app's, stays in use until this finishes.
        let localModel = beginLocalUse(record.modelIdentifier)
        defer { endLocalUse(localModel) }
        let session = profile ?? .defaults(
            modelIdentifier: record.modelIdentifier, postProcessing: settings.postProcessing ?? .init(),
            language: record.languageIdentifier
        ).capturingModulateFeatures(settings.configuration?.modulateBatchFeatures ?? .init())
        let options = session.transcriptionOptions ?? settings.configuration?.liveOptions ?? .desktopDefaults
        let modulateFeatures = session.modulateBatchFeatures
        do {
            guard !closed else { throw CancellationError() }
            try requireCloudSharing([DesktopHostCloudSharing.transcription(model: record.modelIdentifier)])
            let key: String
            if let input { key = input.key } else { key = try transcriptionKey(for: record.modelIdentifier) }
            let audio = try await store.audioURL(for: record)
            guard !closed else { throw CancellationError() }
            try checkUploadSize(audio, model: record.modelIdentifier)
            update(transcribingStatus(for: record.modelIdentifier), state: 2)
            hud(record.id, .transcribing())
            let hints: (keywords: [String], pronunciationWords: [String])
            if let input { hints = (input.vocabulary, input.pronunciationWords) } else {
                hints = try await recognitionVocabulary()
            }
            let keywords = batchKeywords(
                for: record.modelIdentifier, options: options.includingPronunciationWords(hints.pronunciationWords)
            )
            var request = DesktopHostTranscriptionRequest(
                audio: audio, model: record.modelIdentifier, key: key, duration: duration, language: session.language,
                keywords: keywords + hints.keywords, azureEndpoint: input?.azureEndpoint ?? azureEndpoint
            )
            request.modulateFeatures = modulateFeatures
            noteKeywordLimitation(&record, keywords: request.keywords)
            let effects = self.effects
            let diarize = SpeakerDiarization.shouldRequest(
                for: record.captureSource, importedFile: record.importedFile == true,
                enabled: settings.configuration?.identifySpeakersInSystemAudio ?? true
            )
            noteSpeakerLimitation(&record, requested: diarize)
            let task = Task {
                try Task.checkCancellation()
                return try await SpeakerDiarization.$isRequested.withValue(diarize) {
                    try await effects.transcribe(request, with: self)
                }
            }
            transcriptionTask = task
            defer { transcriptionTask = nil }
            // A Cancel while the audio was being found had no request to cancel yet.
            if cancellationRequested { task.cancel() }
            let result = try await task.value
            record = recordWithResult(result, replacing: record, skippedPolishReason: session.skippedPolishReason)
            try await saveRecord(record)
            record = try await applyVoiceCommands(record, policy: voiceCommands)
            record = try await applyVocabulary(record)
            record = await postProcess(record, options: session.postProcessing)
            if cancellationRequested { record.failure = "Cancelled. Completed transcription and audio retained." }
            try await saveRecord(record)
            // A response already received is still durably saved during shutdown,
            // but closing must never insert text or update a destroyed window.
            guard !closed else { return }
            present(record, output: output)
        } catch {
            if cancellationRequested {
                record.failure = record.result == nil
                    ? "Transcription cancelled. Audio retained."
                    : "Cancelled. Completed transcription and audio retained."
            } else {
                record.failure = error.localizedDescription
            }
            do { try await saveRecord(record) } catch {
                reportFailure("History could not be saved: \(error.localizedDescription)", for: record.id)
                return
            }
            let failure = record.failure ?? "Audio retained in History."
            reportFailure(failure, for: record.id, headline: "Transcription failed")
        }
    }

    func batchKeywords(for model: String, options: LiveClientOptions?) -> [String] {
        let snapshot = options ?? settings.configuration?.liveOptions ?? .desktopDefaults
        return DesktopTranscription.provider(for: model)?.id == "assemblyai"
            ? snapshot.assemblyAIKeyterms : snapshot.keywords
    }

    /// System audio or an imported file with a model that can't tell speakers apart says so, once.
    private func noteSpeakerLimitation(_ record: inout DesktopRecordingStore.Record, requested: Bool) {
        guard requested, !SpeakerDiarization.supports(modelID: record.modelIdentifier) else { return }
        let name = DesktopHostModels.all.first { $0.id == record.modelIdentifier }?.displayName
            ?? record.modelIdentifier
        let notice = SpeakerDiarization.unsupportedWarning(modelName: name)
        record.profileNotes?.removeAll { $0 == notice }
        record.profileNotes = (record.profileNotes ?? []) + [notice]
        update("Transcribing… " + notice, state: 2)
    }

    private func noteKeywordLimitation(_ record: inout DesktopRecordingStore.Record, keywords: [String]) {
        guard let notice = DesktopTranscription.keywordLimitation(model: record.modelIdentifier) else { return }
        record.profileNotes?.removeAll { $0 == notice }
        guard !keywords.isEmpty else { return }
        record.profileNotes = (record.profileNotes ?? []) + [notice]
        update("Transcribing… " + notice, state: 2)
    }

    private func recordWithResult(
        _ result: TranscriptionResult, replacing original: DesktopRecordingStore.Record, skippedPolishReason: String?
    ) -> DesktopRecordingStore.Record {
        var record = original
        record.result = result
        record.localDelivery = nil
        record.openingAudioDrops = nil
        record.failure = nil
        record.processedText = nil
        record.correctedText = nil
        record.lexiconSummary = nil
        record.lexiconDirectives = nil
        record.lexiconContextTags = nil
        record.postProcessingModelIdentifier = nil
        record.postProcessingFailure = skippedPolishReason
        record.livePolishResult = nil
        return record
    }

    /// Shows a saved record. Work finishing after `close()` never reaches the
    /// window: its record is already saved, and nothing is output.
    func present(_ record: DesktopRecordingStore.Record, output: DesktopHostRecordingOutput<Platform>?) {
        guard !closed else { return }
        noteTranscriptionSucceeded(record)
        selectedHistoryID = record.id
        transcriptVariant = .processed
        refreshHistory(selectRecord: true)
        transcript = record.displayText ?? ""
        var status = record.failure ?? "Saved to History. Select Copy to use the transcript."
        if let failure = record.postProcessingFailure {
            status = "Original transcript saved; post-processing failed. \(failure)"
        }
        var start = DesktopHostOutputStart.unavailable
        if let output, !transcript.isEmpty, record.failure == nil, record.postProcessingFailure == nil {
            start = beginOutput(transcript, output: output, recordID: record.id)
            if let started = start.status { status = started }
        }
        if record.openingAudioDrops != nil { status = "\(OpeningAudioLoss.warning) \(status)" }
        presentHUD(record, status: status, output: start)
        if selectedHistoryID == record.id {
            Platform.recordingState(0)
            Platform.historyPresentation(record, variant: .processed, status: status + profileContext(record))
        } else {
            // An active search keeps its rows; the result is still shown here.
            status += " This recording is hidden by the current History search."
            update(status + profileContext(record), transcript: transcript, state: 0)
        }
    }

    // Retain captured audio instead of sending cancelled recordings for transcription.
    // Revalidate queued native requests on actor admission, before touching the current run.
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    package func cancelTranscription(
        fromEscape: Bool = false, ifCurrent: @Sendable () -> Bool = { true }
    ) async {
        guard !closed, ifCurrent() else { return }
        if voiceEdit.active != nil {
            cancelVoiceEdit()
            return
        }
        guard !fromEscape ||
            (settings.configuration?.cancelRecordingOnEscape ?? SpeechDefaults.cancelRecordingOnEscape) else { return }
        if ownedDictation == nil, let admission = ownedDictationAdmission {
            cancellationRequested = true
            admission.operation.cancel()
            return
        }
        if let active = ownedDictation {
            cancellationRequested = true
            cancelRecordingTail()
            transcriptionTask?.cancel()
            voiceCommandTask?.cancel()
            postProcessingTask?.cancel()
            liveFinalisation?.cancel()
            noteUserCancelledRecording(active.id)
            requestOwnedDictationStop(requestID: active.id, reason: Self.userCancelledRecordingReason)
            return
        }
        if ownedCaptureStartup != nil {
            requestOwnedStartupAbort()
            return
        }
        if let active = recording, !busy, !active.handsFree {
            cancellationRequested = true
            beginBusyOperation()
            defer { finishBusyOperation() }
            noteUserCancelledRecording(active.record.id)
            await captureFailed(Self.userCancelledRecordingReason, recordingID: active.record.id)
            return
        }
        if let inspection = migrationWork.inspectionWorker {
            inspection.cancel()
            update("Stopping backup inspection... No application data will be changed.", state: 2)
            return
        }
        if migrationWork.restoreWorker != nil || migrationWork.restoreApplyWorker != nil {
            migrationWork.restoreWorker?.cancel()
            migrationWork.restoreApplyWorker?.cancel()
            update("Stopping restore... Any change is put back.", state: 2)
            return
        }
        if let export = migrationWork.exportWorker {
            export.cancel()
            update("Stopping History backup... Existing files will be kept.", state: 2)
            return
        }
        if let cleanup = audioCleanupTask {
            cleanup.cancel()
            update("Stopping audio cleanup... Remaining audio and History will be kept.", state: 2)
            return
        }
        if historyDeletionInProgress {
            cancellationRequested = true
            update("Stopping History deletion… Remaining recordings will be kept.", state: 2)
            return
        }
        if let runID = handsFreeRun?.id {
            if let active = recording, active.handsFree { noteUserCancelledRecording(active.record.id) }
            Task {
                guard self.handsFreeRun?.id == runID else { return }
                await self.disarmHandsFree()
            }
        } else if handsFreeMachine.isArmed {
            _ = handsFreeMachine.handle(.userDisarmed)
        }
        cancelOutput()
        guard busy else { return }
        cancellationRequested = true
        if let tail = recordingTail { noteUserCancelledRecording(tail.recordID) }
        recordingTail?.task.cancel()
        transcriptionTask?.cancel()
        voiceCommandTask?.cancel()
        postProcessingTask?.cancel()
        liveFinalisation?.cancel()
        update("Cancelling… Saved audio and completed results will be retained.", state: 2)
    }
}

extension DesktopHostController {
    /// Counts a first successful transcription for opted-in analytics: only the
    /// provider family and engine type, never the model, text or audio.
    func noteTranscriptionSucceeded(_ record: DesktopRecordingStore.Record) {
        guard record.failure == nil, record.result?.text.isEmpty == false else { return }
        let model = record.modelIdentifier
        let local = DesktopHostModels.isLocal(model)
        let id = DesktopHostModels.provider(for: model)?.id ?? ""
        let provider = local ? AnalyticsProviderType.local
            : LiveTranscriptionProviderID(rawValue: id).map(AnalyticsProviderType.init(liveProvider:))
                ?? AnalyticsProviderType(rawValue: id) ?? .other
        let telemetry = self.telemetry
        Task { await telemetry.transcriptionSucceeded(provider: provider, engine: local ? .onDevice : .cloud) }
    }
}
