#if os(iOS)
import Foundation
import SpeakCore

/// Values `AppSettings` reads once at launch whose loading is more than a
/// single stored-value lookup.
extension AppSettings {
    struct TranscriptionLaunch {
        let selected: String
        let mode: IOSTranscriptionMode
        let remote: IOSTranscriptionMode
        let memory: LiveTranscriptionSelection

        @MainActor
        init(defaults: UserDefaults) {
            let selected = AppSettings.storedSelectedModel(in: defaults)
            let mode = IOSTranscriptionMode(
                rawValue: defaults.string(forKey: DefaultsKey.transcriptionMode.rawValue) ?? ""
            ) ?? .streaming
            var selection = LiveTranscriptionSelection(defaults: defaults)
            // Existing installs remember their active model for its placement only.
            selection.rememberIfMissing(selected)
            self.memory = selection
            self.selected = selected
            self.mode = mode
            self.remote = IOSTranscriptionMode(
                rawValue: defaults.string(forKey: DefaultsKey.rememberedRemoteTranscriptionMode.rawValue) ?? ""
            ) ?? mode
        }
    }

    struct RecordingSounds {
        let enabled: Bool
        let profile: RecordingFeedbackProfile
        let volume: Double

        init(defaults: UserDefaults) {
            enabled = defaults.object(forKey: ApplicationPreferenceKey.recordingSoundsEnabled.rawValue) as? Bool
                ?? RecordingFeedbackDefaults.enabled
            profile = defaults.string(forKey: ApplicationPreferenceKey.recordingSoundProfile.rawValue)
                .flatMap(RecordingFeedbackProfile.init(rawValue:)) ?? RecordingFeedbackDefaults.profile
            let value = defaults.double(forKey: ApplicationPreferenceKey.recordingSoundVolume.rawValue)
            volume = RecordingFeedbackDefaults.volumeRange.contains(value) ? value : RecordingFeedbackDefaults.volume
        }
    }

    /// Normalise to canonical catalogue ids. Keep only models that this iOS
    /// target can actually run; a previously stored macOS-only model falls
    /// back to Apple Speech instead of leaking into the iPhone picker.
    static func storedSelectedModel(in defaults: UserDefaults) -> String {
        let selectedRaw = Shared.liveTranscriptionModel.iOS.value(in: defaults)
        let selectableLiveIDs = Self.selectableLiveModelIDs
        if AppleLocalModels.isAppleSpeechModel(selectedRaw) {
            return selectedRaw
        } else if selectableLiveIDs.contains(selectedRaw) {
            return selectedRaw
        } else if selectedRaw.hasPrefix("apple/") {
            return selectedRaw
        } else if selectedRaw.hasPrefix("deepgram/") {
            return "deepgram/nova-3-streaming"
        } else if selectedRaw.hasPrefix("elevenlabs/") {
            return "elevenlabs/scribe-v2-streaming"
        } else if selectedRaw.hasPrefix("openai/") {
            return "openai/gpt-realtime-whisper-streaming"
        }
        return AppleLocalModels.preferredSpeechModelID
    }

    static func storedClipboardPolicy(in defaults: UserDefaults) -> TranscriptClipboardPolicy {
        TranscriptClipboardPolicy(
            storedLifetime: defaults.object(forKey: DefaultsKey.transcriptClipboardLifetimeSeconds.rawValue),
            storedAllowsUniversalClipboard: defaults.object(forKey: DefaultsKey.transcriptUniversalClipboard.rawValue)
        )
    }

    /// Only an exact numeric 1 records the acknowledged notice.
    static func storedClipboardNoticeVersion(in defaults: UserDefaults) -> Int {
        let storedClipboardNotice = defaults.object(forKey: DefaultsKey.transcriptClipboardNoticeVersion.rawValue)
        if let number = storedClipboardNotice as? NSNumber,
           CFGetTypeID(number) != CFBooleanGetTypeID(),
           number.intValue == 1,
           number.doubleValue == 1 {
            return 1
        }
        return 0
    }

    /// Hardware trigger destination (Action Button, Siri, Shortcuts).
    /// `.auto` is the default only for users who never made a choice: an
    /// explicitly stored value is always honoured (issue #1008). Auto is a
    /// superset of the old default — it copies to the clipboard except when
    /// the Just Speak keyboard is demonstrably open in a text field, where
    /// the words go into that field instead.
    ///
    /// A stored value this build cannot parse is *not* the same thing as no
    /// stored value: it means a malformed, downgraded or migrated
    /// preference, and defaulting it to Auto would silently opt that user
    /// into suppressing the clipboard whenever a targeted keyboard offer
    /// exists. Missing keeps the new default; unrecognised keeps the
    /// pre-Auto behaviour it was last known to have.
    static func storedHardwareTriggerDestination(in defaults: UserDefaults) -> HardwareTriggerDestination {
        if let hardwareDestRaw = defaults.string(forKey: DefaultsKey.hardwareTriggerDestination.rawValue) {
            return HardwareTriggerDestination(rawValue: hardwareDestRaw) ?? .clipboard
        }
        return .auto
    }

    /// The normalised cleanup model when this build can run it, else the catalogue default.
    func persistPostProcessingSystemPrompt() {
        defaults.set(postProcessingSystemPrompt, forKey: DefaultsKey.postProcessingSystemPrompt.rawValue)
    }

    func persistCleanupModelDiscovery() {
        defaults.set(cleanupModelDiscoveryEnabled, forKey: Shared.cleanupModelDiscoveryEnabled.iOS.key)
    }

    nonisolated public static func storedPostProcessingSystemPrompt(in defaults: UserDefaults = .standard) -> String {
        defaults.string(forKey: DefaultsKey.postProcessingSystemPrompt.rawValue) ?? ""
    }

    static func storedPostProcessingModel(in defaults: UserDefaults) -> String {
        let normalizedPostModel = Shared.postProcessingModel.iOS.value(in: defaults)
        return (Self.postProcessingModels.contains { $0.id == normalizedPostModel }
            || CleanupModelSelection.modelID(from: normalizedPostModel) != nil
            || IOSLocalCleanupModels.isCleanupModelID(normalizedPostModel))
            ? normalizedPostModel
            : ModelCatalog.defaultPostProcessingModel
    }

    /// An install that has never seen this setting gets the default window,
    /// not the zero `double(forKey:)` returns for a missing key — which the
    /// clamp would raise to the floor anyway, but reading it explicitly
    /// keeps the stored value and the default from ever disagreeing.
    static func storedAutoStopSilenceSeconds(in defaults: UserDefaults) -> TimeInterval {
        CaptureEndPointingPolicy.silenceWindow(
            configured: defaults.object(forKey: DefaultsKey.autoStopSilenceSeconds.rawValue) as? TimeInterval
                ?? CaptureEndPointingPolicy.defaultSilenceWindowSeconds
        )
    }
}
#endif
