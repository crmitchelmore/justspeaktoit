package com.justspeaktoit.android.dictation

import android.net.Uri
import com.justspeaktoit.android.cloud.AudioInput
import com.justspeaktoit.android.cloud.AudioInputChoice
import com.justspeaktoit.android.cloud.BalanceAccount
import com.justspeaktoit.android.cloud.BalanceEntry
import com.justspeaktoit.android.cloud.CleanupModel
import com.justspeaktoit.android.cloud.CloudCatalog
import com.justspeaktoit.android.cloud.CloudModel
import com.justspeaktoit.android.cloud.CloudProvider
import com.justspeaktoit.android.cloud.CloudSharingRequest
import com.justspeaktoit.android.cloud.OpenRouterDiscoveryState
import com.justspeaktoit.android.cloud.ObservedMicrophone
import com.justspeaktoit.android.corrections.AutoCorrectionCandidate
import com.justspeaktoit.android.corrections.AutoCorrectionLearningPolicy
import com.justspeaktoit.android.corrections.CorrectionRule
import com.justspeaktoit.android.history.HistoryEntry
import com.justspeaktoit.android.history.Retention
import com.justspeaktoit.android.local.CleanupModelsState
import com.justspeaktoit.android.local.LocalModelsState
import com.justspeaktoit.android.ondevice.GeminiNanoAvailability
import com.justspeaktoit.android.ondevice.GeminiNanoFailure
import com.justspeaktoit.android.readaloud.PronunciationEntry
import com.justspeaktoit.android.readaloud.VoiceSelection
import com.justspeaktoit.android.resources.SystemResourceHold
import com.justspeaktoit.android.settings.AppAppearance
import com.justspeaktoit.android.settings.AppPreferences
import com.justspeaktoit.android.settings.DictationProfile
import com.justspeaktoit.android.settings.RecordingCue
import com.justspeaktoit.android.settings.RecordingSoundSettings
import com.justspeaktoit.android.transfer.ConfigTransferState
import java.util.Locale

data class SharedAudioOffer(
    val uri: Uri,
    val mimeType: String?,
    val preview: SharedAudioPreview? = null,
    val error: DictationFailure? = null,
)

/**
 * Optional cleanup of a final transcript by a cloud model, Gemini Nano or a downloaded model on the phone.
 * A failure keeps the original text.
 */
enum class CleanupStatus { None, Running, Applied, Failed }

data class DictationUiState(
    val dictation: DictationState = DictationState.Idle,
    val options: List<ModeAvailability> = emptyList(),
    /** The user's explicit choice; null means "use the best available on-device or device mode". */
    val chosenMode: RecognitionMode? = null,
    /** The saved `DictationLanguages` choice; [languageTag] is what it resolves to now. */
    val languageId: String = DictationLanguages.AUTOMATIC,
    val languageTag: String = Locale.getDefault().toLanguageTag(),
    val onDeviceLanguageTag: String = languageTag,
    val checkingAvailability: Boolean = true,
    val cloudModel: CloudModel = CloudCatalog.defaultTranscriptionModel,
    val savedKeys: Set<CloudProvider> = emptySet(),
    val cleanupEnabled: Boolean = false,
    val cleanupModel: CleanupModel = CloudCatalog.cleanupModel(null),
    /** Whether the cleanup browser also lists OpenAI models OpenRouter offers today. */
    val cleanupModelDiscoveryEnabled: Boolean = false,
    /** Live OpenRouter models for the transcription and cleanup browsers. */
    val openRouterDiscovery: OpenRouterDiscoveryState = OpenRouterDiscoveryState(),
    val cleanup: CleanupStatus = CleanupStatus.None,
    /** The running or last cleanup ran on this phone: Gemini Nano or a downloaded model. */
    val cleanupOnDevice: Boolean = false,
    /** Why Gemini Nano kept the original transcript, when [cleanup] is [CleanupStatus.Failed]. */
    val cleanupFailure: GeminiNanoFailure? = null,
    /** Whether this phone offers Gemini Nano for cleanup; checked when Settings or the picker opens. */
    val geminiNano: GeminiNanoAvailability = GeminiNanoAvailability.Unchecked,
    val originalTranscript: String? = null,
    /** Set when a key could not be saved or removed securely. */
    val keyStoreError: Boolean = false,
    /** The saved Azure Speech resource endpoint, or empty to use the key's region. */
    val azureEndpoint: String = "",
    /** Providers whose key last failed to save, be read or be accepted, for the Errors filter. */
    val keyErrors: Set<CloudProvider> = emptySet(),
    /** Balance accounts keyed by the credential whose card shows the balance. */
    val balanceAccounts: Map<String, BalanceAccount> = emptyMap(),
    /** Accounts whose balance Android can read once their key is saved. */
    val checkableBalances: Set<String> = emptySet(),
    /** Checked or checking balances by account id; never holds a key. */
    val balances: Map<String, BalanceEntry> = emptyMap(),
    /** Providers that refused their saved key, a subset of [keyErrors]; saving or removing the key clears it. */
    val rejectedKeys: Set<CloudProvider> = emptySet(),
    /** True until a discarded recording has released the microphone. */
    val releasingMicrophone: Boolean = false,
    /** A Cloud recording paused while another app holds audio focus. */
    val paused: Boolean = false,
    /** Newest first. */
    val history: List<HistoryEntry> = emptyList(),
    val retention: Retention = Retention.Month,
    /** The last history change could not be written; it is retried with the next change. */
    val historyError: Boolean = false,
    /** Audio another app shared, waiting for the user to confirm the upload. */
    val sharedAudio: SharedAudioOffer? = null,
    /** A send waiting for consent to its provider (#1805); shown on every screen until answered. */
    val cloudSharingPrompt: CloudSharingPrompt? = null,
    /** The providers the user allowed, for Settings > Privacy to list and withdraw. */
    val cloudSharingAllowed: List<CloudSharingRequest> = emptyList(),
    /** Cancelled Cloud recordings are kept in History for a later transcription. */
    val keepAudioOnCancel: Boolean = AppPreferences.DEFAULT_KEEP_AUDIO_ON_CANCEL,
    /** Whether a Cloud recording stops by itself after a pause. */
    val silence: SilenceSettings = SilenceSettings(),
    /** Whether the record button arms hands-free dictation; Cloud mode only. */
    val handsFreeEnabled: Boolean = false,
    /** Whether the dictation keyboard may stream to the live Cloud model; an explicit opt-in. */
    val keyboardLiveCloudEnabled: Boolean = false,
    val handsFree: HandsFreeStatus = HandsFreeStatus.Off,
    /** Finished Cloud recordings stay in History to play back or transcribe again. */
    val keepRecordings: Boolean = false,
    /** The History entry whose kept audio is being transcribed, if any. */
    val transcribingEntryId: String? = null,
    /** Personal corrections, in the order they apply. */
    val corrections: List<CorrectionRule> = emptyList(),
    val spokenFormatting: SpokenFormatting = SpokenFormatting(),
    /** The read-aloud pronunciation dictionary in effect, the shared defaults until edited. */
    val pronunciations: List<PronunciationEntry> = emptyList(),
    /** The read-aloud voice, a `VoiceSelection` encoding. */
    val readAloudVoice: String = VoiceSelection.SYSTEM,
    /** Whether the keyboard learns corrections from the user's edits. */
    val learnCorrections: Boolean = AutoCorrectionLearningPolicy.ENABLED_BY_DEFAULT,
    /** Edits seen before one becomes a correction automatically. */
    val correctionPromotionThreshold: Int = AutoCorrectionLearningPolicy.DEFAULT_PROMOTION_THRESHOLD,
    /** Learned edits waiting for review, dismissed ones excluded. */
    val correctionCandidates: List<AutoCorrectionCandidate> = emptyList(),
    /** System resources the app holds now, oldest first (#1473). */
    val resourcesInUse: List<SystemResourceHold> = emptyList(),
    /** The user's base cleanup prompt; null means the built-in one. */
    val cleanupPrompt: String? = null,
    /** Every saved profile, in the user's order. */
    val profiles: List<DictationProfile> = emptyList(),
    /** The active profile; its choices override the user's own for new sessions. */
    val profile: DictationProfile? = null,
    val recordingSounds: RecordingSoundSettings = RecordingSoundSettings(),
    /** The user's own cue names by cue; a missing cue plays the profile's sound. Device-local. */
    val customSounds: Map<RecordingCue, String> = emptyMap(),
    /** The latest custom sound import or reset result, with whether it was refused. */
    val customSoundMessage: Pair<String, Boolean>? = null,
    /** The microphone Cloud and Downloaded recordings use; null is the system default. */
    val audioInputId: String? = null,
    val initialInput: ObservedMicrophone? = null,
    val audioInputs: List<AudioInput> = emptyList(),
    /** Light, dark or the phone's; the Activity themes itself from this. */
    val appearance: AppAppearance = AppAppearance.System,
    /** Wallpaper colours instead of the brand palette, where the phone supports them. */
    val dynamicColor: Boolean = false,
    /** Exporting and importing the configuration archive. */
    val transfer: ConfigTransferState = ConfigTransferState(),
    /** Downloaded transcription models, their state on this phone and the one Downloaded mode uses. */
    val localModels: LocalModelsState = LocalModelsState(),
    /** Downloaded cleanup models (#1660) and the one cleanup uses instead of a cloud model. */
    val localCleanup: CleanupModelsState = CleanupModelsState(),
) {
    val audioInputChoice: AudioInputChoice get() = AudioInputChoice.resolve(audioInputId, audioInputs)

    /** The cloud model a new Cloud session uses: the profile's, else the user's. */
    val sessionCloudModel: CloudModel get() = profile?.cloudModel ?: cloudModel

    val sessionCleanupEnabled: Boolean get() = profile?.cleanupEnabled ?: cleanupEnabled

    val sessionCleanupModel: CleanupModel get() = profile?.cleanupModel ?: cleanupModel

    /** The active profile's downloaded cleanup model, which wins over every cleanup choice of the user's. */
    val profileLocalCleanupModelId: String?
        get() = profile?.takeIf { it.cleanupModel == null }?.downloadedCleanupModelId(localCleanup.names.keys)

    /**
     * The downloaded model a session's cleanup uses: the profile's, else the user's unless the profile names
     * a cloud cleanup model. Null means cleanup uses [sessionCleanupModel].
     */
    val sessionLocalCleanupModelId: String?
        get() = if (profile?.cleanupModel != null) null else profileLocalCleanupModelId ?: localCleanup.selectedId

    /**
     * The downloaded model a session hands to cleanup. A profile's model is always handed over while cleanup
     * is on, so a missing or unverified one fails visibly and keeps the original. The user's own is handed
     * over only when it is on the phone: one that is not downloaded turns cleanup off, as Settings says. A
     * runtime that did not load still gets it, so cleanup fails visibly.
     */
    val sessionDownloadedCleanupModelId: String?
        get() = when {
            !sessionCleanupEnabled -> null
            profileLocalCleanupModelId != null -> profileLocalCleanupModelId
            else -> sessionLocalCleanupModelId?.takeIf { localCleanup.selected?.usable == true }
        }

    /** The base cleanup prompt a session uses: the profile's, else the user's, else null for the built-in one. */
    val sessionCleanupPrompt: String?
        get() = profile?.prompt ?: cleanupPrompt?.takeIf { it.isNotBlank() }

    /** The mode a new session would use. */
    val activeMode: RecognitionMode?
        get() = chosenMode ?: RecognizerAvailability.defaultMode(options)

    /** While a session runs, its own mode, so a refresh can never relabel its privacy. */
    val displayedMode: RecognitionMode?
        get() = when (dictation) {
            is DictationState.Starting -> dictation.mode
            is DictationState.Listening -> dictation.mode
            is DictationState.Finishing -> dictation.mode
            else -> activeMode
        }

    val activeAvailability: ModeAvailability?
        get() = options.firstOrNull { it.mode == displayedMode }

    /** Starting waits for a coherent availability result for the current language. */
    val canStart: Boolean
        get() = !dictation.isActive && !checkingAvailability && !releasingMicrophone &&
            cleanup != CleanupStatus.Running && options.firstOrNull { it.mode == activeMode }?.usable == true

    /** True while hands-free holds the microphone, listening or recording. */
    val handsFreeArmed: Boolean
        get() = handsFree == HandsFreeStatus.Listening || handsFree == HandsFreeStatus.Recording

    /** Tapping record arms hands-free rather than recording at once. */
    val armsHandsFree: Boolean
        get() = handsFreeEnabled && activeMode == RecognitionMode.Cloud

    /**
     * Cleanup runs only when switched on (by the profile or the user) and its model can run: a downloaded
     * model must be on the phone with its runtime, a cloud model's provider must have a key. Gemini Nano
     * needs no key; when the phone cannot run it, the session says why and keeps the transcript. A
     * profile's downloaded model always runs, so a missing one says so and keeps the transcript.
     */
    val cleanupReady: Boolean
        get() = sessionCleanupEnabled && if (profileLocalCleanupModelId != null) {
            true
        } else if (sessionLocalCleanupModelId != null) {
            localCleanup.ready
        } else {
            sessionCleanupModel.let { it.isOnDevice || it.cloudProvider in savedKeys }
        }
}

/** Deadlines and polling for the session's blocking work; tests shorten them. */
internal data class DictationTimings(
    val transcribeMs: Long = 180_000L,
    val cleanupMs: Long = 60_000L,
    /** Loading and running a downloaded cleanup model on the phone, as the desktop's native deadline. */
    val localCleanupMs: Long = 120_000L,
    val importMs: Long = 60_000L,
    val downloadCheckIntervalMs: Long = 5_000L,
    val downloadChecks: Int = 60,
)
