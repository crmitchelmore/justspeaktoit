import Foundation
import SpeakCore
import SpeakDesktop

/// The recording HUD follows one dictation from Record to its result, keyed by
/// its record. Imports and retries never show it, and a phase reported for any
/// other record is ignored, so a late output or an import can never overwrite
/// or finish a newer dictation's HUD.
extension DesktopHostController {
    /// A recording has started: the status line and a new HUD session say so.
    func announceRecording(_ recordID: UUID, profile: DesktopProfileSession, trigger: HotKeySessionTrigger) {
        if initialInput?.id != recordID { initialInput = nil }
        let status = profileRecordingStatus(
            profile, trigger: trigger, keywordLimitation: recording?.live?.keywordLimitation
        )
        update(status + inputCaption(for: recordID), state: 1)
        beginHUD(recordID, .recording(profile: profile.profileName))
    }

    func inputCaption(for recordID: UUID) -> String {
        guard let initialInput, initialInput.id == recordID else { return "" }
        return " \(initialInput.route.caption)"
    }

    func observeInitialInput(recordID: UUID, preferred: String) async {
        guard recording?.record.id == recordID, recording?.record.captureSource == .mic else { return }
        let lookup = recording?.capture.inputLookup()
        let observed = await Task.detached(priority: .utility) { lookup?() }.value
        guard !closed, let current = recording, current.record.id == recordID,
              recordingTail?.recordID != recordID else { return }
        let route = ObservedMicrophone(preferred: preferred, observed: observed?.id, name: observed?.name)
        initialInput = (recordID, route)
        guard hudRecording == recordID else { return }
        let status = profileRecordingStatus(
            current.profile, trigger: current.trigger, keywordLimitation: current.live?.keywordLimitation
        )
        update(status + inputCaption(for: recordID), state: 1)
        hud(recordID, .recording(profile: current.profile.profileName, liveText: current.live?.displayPreview().text))
    }

    /// A dictation that ends without a result: the status line says why, and
    /// so does the HUD if it follows this recording.
    func reportFailure(_ message: String, for recordID: UUID, headline: String = "Something went wrong") {
        update(message, state: 0)
        finishHUD(recordID, .failure(message, headline: headline))
    }

    func beginHUD(_ recordID: UUID, _ state: DesktopHUDState) {
        guard !closed else { return }
        hudCaptureSource = recording?.record.id == recordID ? recording?.record.captureSource : nil
        if ownedDictation?.id == recordID { hudCaptureSource = ownedDictation?.request.record.captureSource }
        hudRecording = recordID
        hudExpanded = false
        Platform.hud(hudPresentation(state))
    }

    func hud(_ recordID: UUID, _ state: DesktopHUDState) {
        guard !closed, hudRecording == recordID else { return }
        Platform.hud(hudPresentation(state))
    }

    func finishHUD(_ recordID: UUID, _ state: DesktopHUDState) {
        guard !closed, hudRecording == recordID else { return }
        Platform.hud(hudPresentation(state))
        hudRecording = nil
        hudCaptureSource = nil
    }

    /// A dictation that could not start has no record; it replaces whatever
    /// the HUD showed.
    func failHUDStart(_ message: String) {
        guard !closed else { return }
        hudRecording = nil
        hudCaptureSource = nil
        hudExpanded = false
        Platform.hud(hudPresentation(.failure(message, headline: "Recording could not start")))
    }

    package func stopBackgroundRecording(id: UUID) async {
        guard hudRecording == id, hudCaptureSource?.includesSystemAudio == true else { return }
        if let active = recording, active.handsFree, active.record.id == id, let run = handsFreeRun {
            do { try run.stopDetector() } catch {
                await failHandsFree(error.localizedDescription, runID: run.id)
                return
            }
            handsFreeRun = nil
            _ = handsFreeMachine.handle(.userDisarmed)
            await recordingFeedback?.cancelRecording(run.id)
        }
        await stopActiveRecording(recordingID: id)
    }

    private func hudPresentation(_ state: DesktopHUDState) -> DesktopHUDState {
        let configuration = settings.configuration
        guard configuration?.enabled("showHUD") != false else { return .hidden }
        var presentation = state
        if state.phase == .recording, let initialInput, hudRecording == initialInput.id {
            presentation.subheadline = initialInput.route.caption
        }
        presentation.shortenErrorDisplay = configuration?.enabled("shortenErrorDisplay") ?? SpeechDefaults.shortErrors
        if let source = hudCaptureSource, source.includesSystemAudio, let id = hudRecording {
            presentation.backgroundRecordingID = id
            presentation.compact = true
            presentation.expanded = false
            presentation.liveText = nil
            presentation.subheadline = nil
            if state.phase == .recording { presentation.headline = source.displayName }
            return presentation
        }
        presentation.compact = configuration?.enabled("showCompactHUD") ?? SpeechDefaults.compactHUD
        if configuration?.enabled("showLiveTranscriptInHUD") == false { presentation.liveText = "" }
        let policy = configuration?.hudExpansion ?? HUDExpansionPreference.defaultValue
        hudExpanded = policy.expanded(previous: hudExpanded, transcriptCount: presentation.liveText?.count ?? 0)
        presentation.expanded = !presentation.compact && hudExpanded
        return presentation
    }

    /// The HUD's last word on a presented record: delivering while its output
    /// runs (the output finishes it), otherwise the result.
    func presentHUD(_ record: DesktopRecordingStore.Record, status: String, output: DesktopHostOutputStart) {
        switch output {
        case .inserting, .copying:
            hud(record.id, .delivering(copying: output == .copying))
        case .busy, .unavailable:
            if let failure = record.failure {
                finishHUD(record.id, .failure(failure, headline: "Transcription failed"))
            } else if record.postProcessingFailure != nil {
                finishHUD(record.id, .failure(status, headline: "Post-processing failed"))
            } else if (record.displayText ?? "").isEmpty {
                finishHUD(record.id, .success("No speech was detected."))
            } else {
                finishHUD(record.id, .success(status))
            }
        }
    }
}
