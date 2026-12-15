import SpeakCore

/// The words the keyboard strip shows when no live text is on it.
///
/// Show the selected model and fixed instructions, never provider error bodies.
enum KeyboardStatusCopy {
    static func direct(_ state: KeyboardDictationMachine.State) -> String {
        switch state {
        case .idle:
            return "Tap the mic and speak. Words appear as you talk."
        case .starting:
            return "Starting the microphone…"
        case .recording:
            return "Listening…"
        case .stopping:
            return "Finishing…"
        case .finished:
            return "Inserted. Tap the mic to dictate more."
        case let .failed(failure):
            return Self.failure(failure)
        }
    }

    static func blocked(_ reason: KeyboardLaunchPolicy.BlockReason) -> String {
        switch reason {
        case .fullAccessRequired:
            return "Turn on Allow Full Access for Just Speak in Settings › General › Keyboard to dictate."
        case .sharedContainerUnavailable:
            return "Open the Just Speak app once, then try this keyboard again."
        }
    }

    static func failure(_ failure: KeyboardDictationMachine.Failure) -> String {
        switch failure {
        case .microphoneUnavailable:
            return "The keyboard can't use the microphone. Allow it in Settings, "
                + "or open Just Speak and enable Instant Dictation."
        case .speechRecognitionUnavailable:
            return "Speech recognition isn't available. Allow it in Settings, then try again."
        case .audioInterrupted:
            return "Audio was interrupted. Tap the mic to try again."
        case .targetChanged:
            return "The text field changed, so dictation stopped. Tap the mic to continue here."
        case .noSpeech:
            return "No speech detected. Tap the mic and try again."
        }
    }

    static func handoff(
        _ presentation: KeyboardHandoffController.Presentation,
        endReason: InstantDictationReadinessEndReason?,
        profile: KeyboardDictationProfileOption? = nil
    ) -> String {
        switch presentation {
        case .idle:
            guard let profile else { return "Mic ready. Tap to speak." }
            let status = profile.unavailableNote ?? "Mic ready"
            return "\(profile.keyboardName) · \(profile.transcriptionSummary) · \(status)"
        case .starting:
            return "Connecting to Just Speak…"
        case .waitingForApp:
            if let profile, profile.transcribesOnDevice, endReason == nil {
                let mode = profile.transcriptionMode == .batch ? "Batch" : "Streaming"
                return "\(mode) runs on device. Open Just Speak to start the mic for this session."
            }
            return Self.connectPrompt(endReason)
        case .reconnecting:
            return "Reconnecting the microphone. Stay here."
        case .openAppManually:
            return "In Just Speak, tap Start Keyboard Session. Return here and tap the mic."
        case .recording:
            return "Listening via Just Speak…"
        case .transcribing:
            if let profile, profile.transcriptionMode == .batch,
               ModelRouting.family(for: profile.transcriptionModelIdentifier).isDownloadedLocal {
                return "Batch · Transcribing on device. The first run can take a few minutes."
            }
            return "Finishing transcript…"
        case .inserted:
            return "Inserted. Tap the mic to dictate more."
        case .unavailable:
            return "Just Speak is unavailable. Open the app once, then tap the mic to retry."
        case .cancelled:
            return "Cancelled. Nothing was inserted."
        case .targetChanged:
            return "Return to the original field to insert your dictation, or check History in Just Speak."
        case .historyUnavailable:
            return "History couldn't save this dictation. Open Just Speak to check for recoverable audio."
        case let .error(code):
            if code == .unknown, let profile,
               ModelRouting.family(for: profile.transcriptionModelIdentifier).isDownloadedLocal {
                return "Check the model in Just Speak › Settings › Transcription, then retry from Recordings."
            }
            return Self.handoffError(code)
        }
    }

    static func connectPrompt(_ endReason: InstantDictationReadinessEndReason?) -> String {
        switch endReason {
        case nil:
            return "Open Just Speak to start a keyboard session. Tap Setup for instructions."
        case .audioUnavailable:
            return "The microphone was interrupted. Tap Setup to reconnect."
        case .sessionWindowElapsed:
            return "The keyboard session expired. Tap Setup to reconnect."
        case .storeUnavailable:
            return "Just Speak disconnected. Tap Setup to reconnect."
        }
    }

    static func handoffError(_ code: KeyboardHandoffRecord.FailureCode) -> String {
        switch code {
        case .fullAccessRequired:
            return "Turn on Full Access in Settings, then try again."
        case .appUnavailable:
            // Also how a background microphone refusal arrives (issue #1469):
            // iOS only lets Just Speak take the microphone again once it has
            // been opened.
            return "Open Just Speak and start a new keyboard session. Return here and tap Speak."
        case .recordingUnavailable:
            return "Just Speak couldn't start recording. Tap the mic to retry."
        case .noSpeech:
            return "No speech detected. Nothing was inserted."
        case .unknown:
            return "Nothing was inserted. Open Just Speak to check History or look for recoverable audio."
        case .timedOut:
            return "The request expired. Tap the mic to retry."
        case .invalidRequest:
            return "The handoff ended safely. Tap the mic to retry."
        case .targetChanged:
            return "The destination changed, so nothing was inserted. Tap the mic to retry."
        case .profileUnavailable:
            // Reported both before recording (missing model or credentials,
            // nothing recorded) and after a failed polish (raw transcript saved
            // to History), so the copy must hold for either.
            return "Check the transcription and polish models in Just Speak. "
                + "If polishing failed, your original text is in History."
        }
    }
}
