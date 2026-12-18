import Foundation
import SpeakCore
import SpeakDesktop

extension DesktopHostController {
    func makeLiveSession(
        model: String, key: String, id: UUID, language: String? = nil, options: LiveClientOptions? = nil,
        azureEndpoint: String? = nil,
        input: DesktopHostRecordingInput? = nil, polish: DesktopHostLivePolishInput? = nil,
        captureSource: AudioCaptureSource? = nil
    ) async throws -> DesktopLiveSession? {
        if DesktopHostModels.isLocalLive(model) {
            let use = try localFileAdmission.beginLive()
            defer { use.preparing = false }
            // On-device streaming has no provider vocabulary, keyterms or endpoint.
            guard let client = try await Platform.makeLocalLiveClient(model, language: language, host: self)
            else { return nil }
            let session = DesktopLiveSession(
                client: client, id: id, keywordLimitation: nil, livePolish: makeLivePolish(polish, id: id)
            )
            use.session = session
            return session
        }
        guard DesktopHostModels.isLive(model) else { return nil }
        try cloudSharing.require(DesktopHostCloudSharing.transcription(model: model))
        let baseOptions = options ?? settings.configuration?.liveOptions ?? .desktopDefaults
        let hints: (keywords: [String], pronunciationWords: [String])
        if let input { hints = (input.vocabulary, input.pronunciationWords) } else {
            hints = try await recognitionVocabulary()
        }
        let recognition = DesktopHostModels.provider(for: model)?.id == "assemblyai"
            ? baseOptions.includingPronunciationWords(hints.pronunciationWords) : baseOptions
        // F56: system audio asks streaming models that can tell speakers apart for turns.
        let labels = SpeakerDiarization.shouldRequest(
            for: captureSource, enabled: settings.configuration?.identifySpeakersInSystemAudio ?? true
        )
        let options = recognition.includingVocabularyKeywords(hints.keywords).labellingSpeakers(labels)
        guard let client = effects.makeLiveClient(
            model: model, key: key, language: language,
            azureEndpoint: input?.azureEndpoint ?? azureEndpoint ?? azureResourceEndpoint(), options: options
        ) else { return nil }
        return DesktopLiveSession(
            client: client, id: id,
            keywordLimitation: options.keywords.isEmpty ? nil : DesktopTranscription.keywordLimitation(model: model),
            livePolish: makeLivePolish(polish, id: id)
        )
    }

    func monitorLive(_ session: DesktopLiveSession) {
        liveUpdates?.cancel()
        selectedHistoryID = session.snapshot().id
        transcriptVariant = .processed
        refreshHistory(selectRecord: true)
        transcript = ""
        if let id = selectedHistoryID, let record = history[id] { showTranscriptVariant(.processed, for: record) }
        liveUpdates = Task {
            var revision: UInt64?
            var displayed: String?
            var polishFailure: String?
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                let preview = session.displayPreview()
                let snapshot = preview.snapshot
                guard !closed, recording?.record.id == snapshot.id || ownedDictation?.id == snapshot.id else { return }
                if let error = snapshot.error {
                    await captureFailed(error, recordingID: snapshot.id)
                    return
                }
                guard revision != snapshot.revision || displayed != preview.text
                    || polishFailure != preview.failure else { continue }
                revision = snapshot.revision
                displayed = preview.text
                polishFailure = preview.failure
                publishLivePreview(session)
            }
        }
    }

    /// Also permits deterministic presentation tests without driving a wall-clock poll.
    func publishLivePreview(_ session: DesktopLiveSession) {
        let preview = session.displayPreview()
        let snapshot = preview.snapshot
        guard !closed, snapshot.phase == .recording || snapshot.phase == .finishing,
              recording?.record.id == snapshot.id || ownedDictation?.id == snapshot.id else { return }
        transcript = preview.text
        let buffering = recordingTail?.recordID == snapshot.id
        let hint = Platform.finishHint(
            hotKeySettings(), for: recording?.trigger ?? ownedDictation?.request.trigger ?? .other
        )
        var status = buffering ? recordingBufferStatus : "Live transcription… " + hint
            + (recording.map { profileContext($0.record) }
                ?? ownedDictation.map { profileContext($0.request.record) } ?? "")
        if let failure = preview.failure { status += " Auto-Clean: \(failure)" }
        if !buffering { status += inputCaption(for: snapshot.id) }
        update(status, transcript: preview.text, state: buffering ? 2 : 1)
        hud(snapshot.id, .recording(
            profile: recording?.profile.profileName ?? ownedDictation?.request.profile.profileName,
            liveText: preview.text
        ))
    }

    func finishLive(_ stopped: StoppedRecording, session: DesktopLiveSession) async {
        defer { capturedCleanup.removeValue(forKey: stopped.record.id) }
        var record = stopped.record
        cancellationRequested = false
        liveFinalisation = session
        defer { liveFinalisation = nil }
        update("Finishing live transcript… Audio is saved locally.", state: 2)
        hud(record.id, .transcribing(live: true))
        let snapshot = await session.finish()
        record.openingAudioDrops = session.openingAudioDrops
        record.result = liveResult(snapshot.text, record: record, duration: stopped.duration)
        record.failure = snapshot.error
        record.postProcessingFailure = stopped.profile.skippedPolishReason
        if cancellationRequested || closed || snapshot.phase == .cancelled {
            record.failure = "Live transcription cancelled. Audio and received text retained."
        }
        do {
            try await saveRecord(record)
            if record.failure == nil {
                record = try await applyVoiceCommands(record, policy: stopped.voiceCommands)
                record = try await applyVocabulary(record)
                record = await polishLiveResult(record, session: session, options: stopped.profile.postProcessing)
            } else {
                session.livePolish?.cancel()
            }
            if cancellationRequested { record.failure = "Cancelled. Completed transcription and audio retained." }
            try await saveRecord(record)
            if cancellationRequested, record.failure == nil {
                record.failure = "Cancelled. Completed transcription and audio retained."
                try await saveRecord(record)
            }
            if !closed { present(record, output: cancellationRequested ? nil : stopped.output) }
        } catch {
            record.failure = cancellationRequested || closed
                ? "Live transcription cancelled. Audio and received text retained."
                : "Live transcript retained; voice commands or corrections failed. \(error.localizedDescription)"
            do { try await saveRecord(record) } catch {
                reportFailure(
                    "Live recording retained; history could not be saved: \(error.localizedDescription)", for: record.id
                )
                return
            }
            reportFailure(
                record.failure ?? "Live transcript retained.", for: record.id
            )
        }
    }

    private func polishLiveResult(
        _ record: DesktopRecordingStore.Record, session: DesktopLiveSession, options: DesktopPostProcessing.Options
    ) async -> DesktopRecordingStore.Record {
        let polished = await applyLivePolish(record, session: session)
        if polished.livePolishResult?.succeeded == true, session.livePolish?.preferences.skipPostProcessing == true {
            return polished
        }
        return await postProcess(polished, options: options, inputText: polished.processedText)
    }

    func liveResult(
        _ text: String, record: DesktopRecordingStore.Record, duration: TimeInterval
    ) -> TranscriptionResult {
        DesktopHostRecordingStop.liveResult(text, model: record.modelIdentifier, duration: duration)
    }

    package func preferredModelIDs() -> DesktopHostModelPreferences {
        DesktopHostModelPreferences(
            batch: settings.batchModel, live: settings.liveModel, local: settings.localModel,
            localLive: settings.localLiveModel
        )
    }
}

extension DesktopLiveSession {
    struct DisplayPreview {
        let snapshot: Snapshot
        let text: String
        let failure: String?
    }

    /// A retracted draft stays empty. A polish result applies only to the source text it processed.
    func displayPreview() -> DisplayPreview {
        let raw = snapshot()
        let polished = livePolish?.snapshot()
        let text = polished?.succeeded == true && polished?.input == raw.text ? polished?.text ?? raw.text : raw.text
        return DisplayPreview(snapshot: raw, text: text, failure: polished?.failure)
    }
}
