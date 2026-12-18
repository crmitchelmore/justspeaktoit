package com.justspeaktoit.android.dictation

import android.app.Application
import android.net.Uri
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory
import com.justspeaktoit.android.JustSpeakApplication
import com.justspeaktoit.android.cloud.AndroidAudioInputs
import com.justspeaktoit.android.cloud.AzureSpeechCredential
import com.justspeaktoit.android.cloud.AudioInputSource
import com.justspeaktoit.android.cloud.BalanceDirectory
import com.justspeaktoit.android.cloud.CleanupModel
import com.justspeaktoit.android.cloud.CloudCatalog
import com.justspeaktoit.android.cloud.CloudClient
import com.justspeaktoit.android.cloud.CloudException
import com.justspeaktoit.android.cloud.CloudModel
import com.justspeaktoit.android.cloud.CloudSharedDataKind
import com.justspeaktoit.android.cloud.DictationStylePreset
import com.justspeaktoit.android.cloud.CloudSharingConsent
import com.justspeaktoit.android.cloud.CloudSharingRequest
import com.justspeaktoit.android.cloud.CloudProvider
import com.justspeaktoit.android.cloud.CloudService
import com.justspeaktoit.android.cloud.NoAudioInputs
import com.justspeaktoit.android.cloud.OpenRouterDiscovery
import com.justspeaktoit.android.cloud.OpenRouterDiscoveryStore
import com.justspeaktoit.android.cloud.ProviderBalanceClient
import com.justspeaktoit.android.cloud.ProviderBalanceClients
import com.justspeaktoit.android.cloud.ProviderBalanceStore
import com.justspeaktoit.android.cloud.RecorderFactory
import com.justspeaktoit.android.cloud.SpeakerTranscript
import com.justspeaktoit.android.cloud.WavRecorder
import com.justspeaktoit.android.corrections.AutoCorrectionLearner
import com.justspeaktoit.android.corrections.CorrectionRule
import com.justspeaktoit.android.history.AtomicHistoryFile
import com.justspeaktoit.android.history.HistoryEntry
import com.justspeaktoit.android.history.HistoryStore
import com.justspeaktoit.android.history.Retention
import com.justspeaktoit.android.ondevice.GeminiNanoAvailability
import com.justspeaktoit.android.ondevice.GeminiNanoCleanup
import com.justspeaktoit.android.ondevice.GeminiNanoException
import com.justspeaktoit.android.ondevice.GeminiNanoFailure
import com.justspeaktoit.android.ondevice.GeminiNanoModel
import com.justspeaktoit.android.ondevice.MlKitGeminiNano
import com.justspeaktoit.android.local.AndroidLocalModels
import com.justspeaktoit.android.local.CleanupModelsState
import com.justspeaktoit.android.local.LocalModelSetup
import com.justspeaktoit.android.local.LocalModelsState
import com.justspeaktoit.android.readaloud.PronunciationDictionary
import com.justspeaktoit.android.readaloud.PronunciationEntry
import com.justspeaktoit.android.readaloud.VoiceSelection
import com.justspeaktoit.android.readaloud.readVoiceCatalog
import com.justspeaktoit.android.resources.SystemResourceRegistry
import com.justspeaktoit.android.security.KeystoreSecretStore
import com.justspeaktoit.android.security.SecretStore
import com.justspeaktoit.android.settings.AppAppearance
import com.justspeaktoit.android.settings.AppPreferences
import com.justspeaktoit.android.settings.CustomRecordingSoundStore
import com.justspeaktoit.android.settings.CustomSoundException
import com.justspeaktoit.android.settings.CustomSoundLibrary
import com.justspeaktoit.android.settings.DictationPreferences
import com.justspeaktoit.android.settings.DictationProfile
import com.justspeaktoit.android.settings.RawConfigurationValues
import com.justspeaktoit.android.settings.RecordingCue
import com.justspeaktoit.android.settings.RecordingSoundProfile
import com.justspeaktoit.android.settings.RecordingSoundSettings
import com.justspeaktoit.android.sync.AndroidHistorySync
import com.justspeaktoit.android.sync.HistorySyncAvailability
import com.justspeaktoit.android.sync.HistorySyncService
import com.justspeaktoit.android.sync.HistorySyncStatus
import com.justspeaktoit.android.sync.SyncHistoryEntries
import com.justspeaktoit.android.transfer.BackupVerification
import com.justspeaktoit.android.transfer.ConfigArchiveException
import com.justspeaktoit.android.transfer.ConfigExporter
import com.justspeaktoit.android.transfer.ConfigImportApplier
import com.justspeaktoit.android.transfer.ConfigImporter
import com.justspeaktoit.android.transfer.ConfigTransferFiles
import com.justspeaktoit.android.transfer.ConfigTransferState
import com.justspeaktoit.android.transfer.ImportPlan
import com.justspeaktoit.android.transfer.TransferOutcome
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.security.GeneralSecurityException
import java.security.ProviderException

/**
 * The dictation screen's state. It projects its owners into one [DictationUiState] and routes the
 * screen's actions to them: [DictationEngineSelector] chooses the mode and checks availability,
 * [DictationSessionController] runs sessions and holds the microphone, [DictationHistory] writes
 * History, [HistoryRetry] transcribes kept audio and [SharedAudioImporter] copies shared audio. Every
 * collaborator is injected ([Factory] wires the production ones), and all calls run on the main thread
 * of [scope]; blocking work moves to [io] through [CloudCapture].
 *
 * While a session captures or saves its audio, [foreground] runs a microphone foreground service so
 * the session keeps going with the screen off or another app in front, and [interruptions] reports
 * calls, audio focus changes and microphone route changes.
 */
class DictationViewModel internal constructor(
    private val engine: SpeechEngine,
    recorders: RecorderFactory,
    cloud: CloudService,
    private val secrets: SecretStore,
    private val prefs: DictationPreferences,
    history: HistoryStore,
    private val sharedAudioSource: SharedAudioSource,
    cacheDir: File,
    recordingsDir: File,
    // The same context viewModelScope uses; closed with the ViewModel.
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate),
    private val io: CoroutineDispatcher = Dispatchers.IO,
    timings: DictationTimings = DictationTimings(),
    // Process-wide, so a recreated ViewModel shares the lane that releases its predecessor's microphone.
    retirement: RecorderRetirement = RecorderRetirement.shared,
    // Process-wide, so Settings and the keyboard list every hold the app has.
    private val resources: SystemResourceRegistry = SystemResourceRegistry.shared,
    private val interruptions: AudioInterruptions = NoAudioInterruptions,
    private val foreground: ForegroundSession = NoForegroundSession,
    // Told when a dictation produces a transcript; only its mode and model are passed, never the text.
    private val onTranscriptionSucceeded: (RecognitionMode, CloudModel) -> Unit = { _, _ -> },
    private val sounds: RecordingSoundOutput? = null,
    // The user's own start/stop cues, kept on this device; null offers none.
    private val customSounds: CustomSoundLibrary? = null,
    // The microphones Settings offers; the recorder factory routes to the chosen one itself.
    private val audioInputs: AudioInputSource = NoAudioInputs,
    // provider_balances.json and Android's billing transports; empty shows no balance lines.
    balanceDirectory: BalanceDirectory = BalanceDirectory.EMPTY,
    balanceClients: List<ProviderBalanceClient> = emptyList(),
    handsFreeMicrophone: HandsFreeMicrophone = NoHandsFreeMicrophone,
    // Builds opt-in History sync over this ViewModel's History; null leaves sync out of the app.
    historySync: (SyncHistoryEntries) -> HistorySyncService? = { null },
    // Downloads OpenRouter's public model list for the browsers; tests pass a fake.
    openRouterFetch: (String) -> String = OpenRouterDiscovery::download,
    // SpeakCore's shared pronunciation defaults, from voice_catalog.json.
    private val pronunciationDefaults: List<PronunciationEntry> = emptyList(),
    // Gemini Nano through ML Kit for on-device cleanup; null leaves it unavailable (tests pass a fake).
    private val geminiNano: GeminiNanoModel? = null,
    // Downloaded transcription and cleanup models; null leaves both out of the app.
    localModelSetup: LocalModelSetup? = null,
) : ViewModel(AutoCloseable { scope.cancel() }) {
    /** Hands-free dictation (#1632): its recordings take their audio from its microphone, pre-roll first. */
    private val handsFree = HandsFreeDictation(
        microphone = handsFreeMicrophone,
        resources = resources,
        scope = scope,
        onSpeech = ::onHandsFreeSpeech,
        onChanged = ::onHandsFreeChanged,
    )

    private val capture = CloudCapture(
        { file, onLevel, onLimitReached, onCaptureFailed ->
            handsFree.recorder(file, onLevel, onLimitReached, onCaptureFailed)
                ?: recorders.create(file, onLevel, onLimitReached, onCaptureFailed)
        },
        cacheDir,
        io,
        retirement,
        resources,
    )
    private val sharedAudioImporter = SharedAudioImporter(capture, timings.importMs)
    private val sharedAudioCache = cacheDir
    private var inspection: Job? = null
    private var stagedShare: Pair<File, CloudModel>? = null
    private val localModels = localModelSetup?.manager(scope, io)

    /** Transcribes with a downloaded model; never substitutes another engine. */
    private val downloaded = localModelSetup?.let { setup ->
        DownloadedTranscription({ id -> localModels?.installedModel(id) }, setup.transcriber)
    } ?: DownloadedTranscription.Unavailable
    private val localTranscriber = localModelSetup?.transcriber

    /** Downloaded cleanup models (#1660), stored apart from transcription models. */
    private val cleanupSetup = localModelSetup?.cleanup
    private val cleanupModels = localModelSetup?.cleanupManager(scope, io)

    /** Cleans up with a downloaded model; a failure keeps the transcript and nothing else is tried. */
    private val downloadedCleanup = cleanupSetup?.let { setup ->
        DownloadedCleanup(
            installed = { id -> cleanupModels?.installedModel(id) },
            verify = setup.verifier::verify,
            cleaner = setup.cleaner,
            io = io,
            timeoutMs = timings.localCleanupMs,
        )
    } ?: DownloadedCleanup.Unavailable
    private val historyRetry = HistoryRetry(cloud, secrets, capture, io, timings.transcribeMs, downloaded)

    /** Shares the keyboard's preferences, so edits it learned appear on [refreshLearnedCorrections]. */
    private val learner = AutoCorrectionLearner(prefs)

    private val selector: DictationEngineSelector = DictationEngineSelector(
        engine,
        secrets,
        prefs,
        scope,
        timings,
        sessionActive = { session.state.dictation.isActive },
        downloadedStatus = { id ->
            localModels?.let {
                val local = _state.value.localModels
                RecognizerAvailability.downloadedStatus(
                    local.runtimeAvailable,
                    id != null && id in local.installedIds,
                )
            }
        },
        publish = ::onSelection,
    )

    private val _state: MutableStateFlow<DictationUiState> = MutableStateFlow(
        DictationUiState(
            cleanupEnabled = prefs.cleanupEnabled,
            cleanupModel = CloudCatalog.cleanupModel(prefs.cleanupModelId),
            cleanupModelDiscoveryEnabled = prefs.cleanupModelDiscoveryEnabled,
            retention = prefs.retention,
            keepAudioOnCancel = prefs.keepAudioOnCancel,
            silence = prefs.silence,
            handsFreeEnabled = prefs.handsFreeEnabled,
            keyboardLiveCloudEnabled = prefs.keyboardLiveCloudEnabled,
            keepRecordings = prefs.keepRecordings,
            corrections = prefs.corrections,
            spokenFormatting = prefs.spokenFormatting,
            pronunciations = prefs.pronunciations ?: pronunciationDefaults,
            readAloudVoice = VoiceSelection.parse(prefs.readAloudVoice).encoded,
            learnCorrections = prefs.learnCorrections,
            correctionPromotionThreshold = prefs.correctionPromotionThreshold,
            correctionCandidates = learner.pending(),
            cleanupPrompt = prefs.cleanupPrompt,
            profiles = prefs.profiles,
            recordingSounds = prefs.recordingSounds,
            customSounds = customSoundNames(),
            audioInputId = prefs.audioInputId,
            audioInputs = audioInputs.inputs(),
            appearance = prefs.appearance,
            dynamicColor = prefs.dynamicColor,
            azureEndpoint = readAzureEndpoint(),
            localModels = LocalModelsState(
                downloadOnMobileData = prefs.downloadedModelsOnMobileData,
                names = localModelSetup?.names.orEmpty(),
            ),
            localCleanup = CleanupModelsState(
                selectedId = prefs.localCleanupModelId,
                names = localModelSetup?.cleanup?.names.orEmpty(),
            ),
            cloudSharingAllowed = prefs.cloudSharingConsent.allowed,
        ).withSelection(selector.selection),
    )
    val state: StateFlow<DictationUiState> = _state.asStateFlow()

    private val balances = ProviderBalanceStore(
        directory = balanceDirectory,
        clients = balanceClients,
        readKey = secrets::read,
        scope = scope,
        io = io,
        publish = { entries -> _state.update { it.copy(balances = entries) } },
    )

    /** Live OpenRouter models, cached on the device; a saved discovered model resolves once it is read. */
    private val discovery = OpenRouterDiscoveryStore(
        cacheDir = File(cacheDir, "openrouter"),
        scope = scope,
        io = io,
        fetch = openRouterFetch,
        publish = { found ->
            _state.update {
                it.copy(
                    openRouterDiscovery = found,
                    cleanupModel = CloudCatalog.findCleanupModel(it.cleanupModel.selectionId) ?: it.cleanupModel,
                )
            }
        },
    )

    init {
        discovery.restore()
        discovery.setCleanupEnabled(prefs.cleanupModelDiscoveryEnabled)
    }

    init {
        _state.update {
            it.copy(
                balanceAccounts = balanceDirectory.accounts.associateBy { account -> account.primaryCredentialId },
                checkableBalances = balanceDirectory.accounts.filter(balances::canCheck).map { account -> account.id }
                    .toSet(),
            )
        }
    }

    private val historyOwner = DictationHistory(
        history,
        recordingsDir,
        scope,
        io,
        onLocalChange = { requestHistorySync() },
    ) { entries, failed ->
        _state.update { it.copy(history = entries, historyError = failed) }
    }

    // One thread owns the transfer files, so dismissing an import never deletes a newer one's files.
    @OptIn(ExperimentalCoroutinesApi::class)
    private val transferIo = io.limitedParallelism(1)
    private val transferFiles = ConfigTransferFiles(File(cacheDir, "config-transfer"))
    // An export can run while an unrelated import preview still owns its staged audio.
    private val verificationFiles = ConfigTransferFiles(File(cacheDir, "config-verification"))
    private val verification = MutableStateFlow<BackupVerification?>(null)
    internal val backupVerification = verification.asStateFlow()
    private var reopenExport: (() -> InputStream?)? = null
    private val importApplier = ConfigImportApplier(prefs, secrets, recordingsDir, transferIo) { retention, change ->
        historyOwner.importEntries(retention, change)
    }

    /** The import the preview describes, applied only when the user confirms it. */
    private var pendingImport: ImportPlan? = null
    private var pronunciationEdits = 0

    private val sync: HistorySyncService? = historySync(
        object : SyncHistoryEntries {
            override suspend fun snapshot(): List<HistoryEntry> = historyOwner.syncSnapshot(_state.value.retention)

            override suspend fun <T> update(transform: (List<HistoryEntry>) -> Pair<List<HistoryEntry>, T>): T =
                historyOwner.syncUpdate(_state.value.retention, transform)
        },
    )

    /** History sync's sign-in and progress, for Settings. */
    val historySyncStatus: StateFlow<HistorySyncStatus> =
        sync?.status ?: MutableStateFlow(HistorySyncStatus(HistorySyncAvailability.MissingToken)).asStateFlow()

    private var historySignIn: Job? = null
    private var pendingHistorySync: Job? = null

    private val interruptionWatch = SessionInterruptionWatch(interruptions) { session }

    private val session: DictationSessionController = DictationSessionController(
        engine = engine,
        capture = capture,
        requests = SessionRequests(
            cloud,
            secrets,
            capture,
            io,
            timings,
            onDevice = geminiNano?.let { GeminiNanoCleanup(it, isTopApp = { appInFront }) },
            onKeyFailure = { provider, failure ->
                _state.update {
                    it.copy(
                        keyErrors = it.keyErrors + provider,
                        rejectedKeys = if (failure == DictationFailure.InvalidKey) {
                            it.rejectedKeys + provider
                        } else {
                            it.rejectedKeys
                        },
                    )
                }
            },
        ),
        history = historyOwner,
        resources = resources,
        scope = scope,
        cacheDir = cacheDir,
        settings = object : SessionSettings {
            override val retention: Retention get() = _state.value.retention
            override val keepAudioOnCancel: Boolean get() = _state.value.keepAudioOnCancel
            override val keepRecordings: Boolean get() = _state.value.keepRecordings
            override val cleanupModel: CleanupModel?
                get() = _state.value.let {
                    if (it.cleanupReady && it.sessionLocalCleanupModelId == null) it.sessionCleanupModel else null
                }
            override val localCleanupModelId: String? get() = _state.value.sessionDownloadedCleanupModelId
            override val cleanupPrompt: String? get() = _state.value.sessionCleanupPrompt
            override val corrections: List<CorrectionRule> get() = _state.value.corrections
            override val spokenFormatting get() = _state.value.spokenFormatting
            // A hands-free recording always ends on silence, after the user's silence duration.
            override val silence: SilenceSettings
                get() = _state.value.silence.let { if (handsFree.startingUtterance) it.copy(enabled = true) else it }
        },
        downloaded = downloaded,
        downloadedCleanup = downloadedCleanup,
        cues = { cue ->
            val choice = _state.value.recordingSounds
            // Hands-free plays no cues, as on the desktop: they would be heard by the listening microphone.
            if (choice.enabled && !handsFree.armed) sounds?.play(cue, choice.profile, choice.gain) ?: 0L else 0L
        },
        publish = { s ->
            // Before the screen sees the change, so the service and watching are in step with it.
            onSessionChanged(s)
            val finished = s.dictation as? DictationState.Done
            if (finished != null && _state.value.dictation !is DictationState.Done) {
                // The session's own model: a profile can override the Settings one for a single session.
                onTranscriptionSucceeded(finished.mode, CloudCatalog.transcriptionModel(session.sessionModelId))
            }
            _state.update {
                it.copy(
                    dictation = s.dictation,
                    initialInput = s.initialInput,
                    cleanup = s.cleanup,
                    cleanupOnDevice = s.cleanupOnDevice,
                    cleanupFailure = s.cleanupFailure,
                    originalTranscript = s.originalTranscript,
                    releasingMicrophone = s.releasingMicrophone,
                    paused = s.paused,
                )
            }
        },
    )

    /** Kept separate so microphone level updates only recompose the level indicator. */
    val level: StateFlow<Float> = session.level

    private var autoStartPending = false

    private val inputWatch = audioInputs.watch { _state.update { it.copy(audioInputs = audioInputs.inputs()) } }
    /** Speech started while availability was being checked; the recording starts once it settles. */
    private var handsFreeStartPending = false

    private var appVisible = true

    /** Resumed: the top foreground app, which AICore requires before it runs Gemini Nano. */
    private var appInFront = false
    private var geminiNanoDownload: Job? = null
    private var foregroundPhase: ForegroundPhase? = null

    /** True while Android lets the foreground service keep the session running off screen. */
    private var foregroundActive = false

    private val foregroundListener = object : ForegroundDictation.Listener {
        // Stop ends a hands-free recording and keeps listening; while only listening, it turns hands-free off.
        override fun onStopRequested() = if (session.isCapturing || !handsFree.armed) stop() else turnOffHandsFree()

        override fun onForegroundRefused() {
            foregroundActive = false
            foreground.hide()
            if (!appVisible) {
                session.leaveApp()
                if (handsFree.armed) handsFree.disarm(failed = true)
            }
        }
    }

    init {
        scope.launch {
            resources.holds.collect { holds -> _state.update { it.copy(resourcesInUse = holds) } }
        }
        historyOwner.load(prefs.retention, capture::recoverable)
        watchLocalModels()
        watchCleanupModels()
        sync?.let { service ->
            scope.launch {
                service.prepare()
                service.sync()
            }
        }
    }

    /**
     * Publishes the downloaded models and, when one is installed or removed or the runtime loads,
     * rechecks availability so Downloaded mode's status follows.
     */
    private fun watchLocalModels() {
        val manager = localModels ?: return
        val transcriber = localTranscriber ?: return
        scope.launch {
            // Loading the native library reads the APK, so it happens off the main thread.
            val runtime = withContext(io) { transcriber.available }
            _state.update { it.copy(localModels = it.localModels.copy(runtimeAvailable = runtime)) }
            // An availability check that ran before the runtime loaded reported Downloaded as not provided.
            selector.refresh()
            manager.refresh()
            manager.models.collect { items ->
                val before = _state.value.localModels.installedIds
                _state.update { it.copy(localModels = it.localModels.copy(models = items)) }
                if (_state.value.localModels.installedIds != before) selector.refresh()
            }
        }
    }

    /** Publishes the downloaded cleanup models and whether the llama.cpp runtime loaded. */
    private fun watchCleanupModels() {
        val manager = cleanupModels ?: return
        val cleaner = cleanupSetup?.cleaner ?: return
        scope.launch {
            // Loading the native library reads the APK, so it happens off the main thread.
            val runtime = withContext(io) { cleaner.available }
            _state.update { it.copy(localCleanup = it.localCleanup.copy(runtimeAvailable = runtime)) }
            manager.refresh()
            manager.models.collect { items ->
                _state.update { it.copy(localCleanup = it.localCleanup.copy(models = items)) }
            }
        }
    }

    /** Called whenever the screen starts, so newly installed models, services or keys are noticed. */
    fun refreshAvailability() = selector.refresh()

    /**
     * Starts dictation as soon as availability is known, for the Quick Settings tile, shortcut and
     * permission grant. If the chosen mode is unusable nothing starts and its reason stays visible.
     */
    fun requestAutoStart() {
        if (_state.value.dictation.isActive) return
        autoStartPending = true
        maybeAutoStart()
    }

    private fun maybeAutoStart() {
        if (!autoStartPending || _state.value.checkingAvailability) return
        autoStartPending = false
        start()
    }

    private fun onSelection(selection: EngineSelection) {
        _state.update { it.withSelection(selection) }
        if (!selection.checking && handsFree.armed && _state.value.activeMode != RecognitionMode.Cloud) {
            // Only Cloud recordings can keep the pre-roll.
            handsFree.disarm()
        } else if (!selection.checking && handsFreeStartPending) {
            startHandsFreeUtterance()
        }
        // An auto-start waits only for an availability check, so any settled selection may start it.
        maybeAutoStart()
    }

    /**
     * Audio shared by another app is only uploaded after the user confirms, so no app can spend
     * the user's cloud credit by sending audio here.
     */
    fun offerSharedAudio(uri: Uri, mimeType: String?) {
        if (_state.value.dictation.isActive || _state.value.cloudSharingPrompt != null) return
        dismissSharedAudio()
        if (!sharedAudioSource.accepts(uri)) {
            session.rejectSharedAudio(_state.value.sessionCloudModel)
            return
        }
        val offer = SharedAudioOffer(uri, mimeType)
        val model = _state.value.sessionCloudModel
        _state.update { it.copy(sharedAudio = offer) }
        inspection = scope.launch {
            val file = File(sharedAudioCache, "preview-${java.util.UUID.randomUUID()}")
            var retained = false
            try {
                val format = sharedAudioImporter.import(
                    mimeType, file, providerType = { sharedAudioSource.type(uri) }, open = { sharedAudioSource.open(uri) },
                )
                val preview = withContext(io) { SharedAudioPreview.inspect(file, format, model) }
                if (_state.value.sharedAudio !== offer) return@launch
                stagedShare = file to model
                retained = true
                _state.update { it.copy(sharedAudio = offer.copy(preview = preview)) }
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                val failure = (error as? CloudException)?.failure ?: DictationFailure.Audio
                if (_state.value.sharedAudio === offer) {
                    _state.update { it.copy(sharedAudio = offer.copy(error = failure)) }
                }
            } finally {
                if (!retained) capture.delete(file)
            }
        }
    }

    fun dismissSharedAudio() {
        inspection?.cancel()
        stagedShare?.first?.let { file -> scope.launch { capture.delete(file) } }
        stagedShare = null
        _state.update { it.copy(sharedAudio = null) }
    }

    fun confirmSharedAudio() {
        val offer = _state.value.sharedAudio ?: return
        val preview = offer.preview ?: return
        if (preview.failure != null) return
        val (staged, model) = stagedShare ?: return
        val selected = _state.value.sessionCloudModel
        if (model != selected) {
            // A sharing app can hand out a single-use URI. Recheck the same bytes, not the sender.
            val checking = offer.copy(preview = null)
            _state.update { it.copy(sharedAudio = checking) }
            inspection = scope.launch {
                val revised = withContext(io) { SharedAudioPreview.inspect(staged, preview.format, selected) }
                if (_state.value.sharedAudio !== checking) return@launch
                stagedShare = staged to selected
                _state.update { it.copy(sharedAudio = checking.copy(preview = revised)) }
            }
            return
        }
        _state.update { it.copy(sharedAudio = null) }
        val requests = _state.value.cloudSharingRequests(audioToCloud = true)
        if (asksCloudSharing(requests, PendingCloudSend.SharedAudio(offer))) return
        // Confirming takes priority over an optional cleanup; the transcript is already in History.
        session.cancelCleanup()
        val current = _state.value
        stagedShare = null
        session.transcribeSharedAudio(model, current.languageTag, staged) { preview.format }
    }

    fun chooseMode(mode: RecognitionMode) = selector.chooseMode(mode)

    fun chooseCloudModel(model: CloudModel) = selector.chooseCloudModel(model)

    fun chooseLanguage(id: String) = selector.chooseLanguage(id)

    /** Saves [rules] in order; they apply from the next final transcript. */
    fun setCorrections(rules: List<CorrectionRule>) {
        prefs.corrections = rules
        _state.update { it.copy(corrections = rules) }
    }

    fun setSpokenFormatting(formatting: SpokenFormatting) {
        prefs.spokenFormatting = formatting
        _state.update { it.copy(spokenFormatting = formatting) }
    }

    /** Saves the whole pronunciation dictionary; read aloud uses it from the next reading. */
    fun setPronunciations(entries: List<PronunciationEntry>) {
        if (PronunciationDictionary.validate(entries) != null) return
        // A previewed import was planned against the old dictionary; applying it would undo this edit.
        pronunciationEdits++
        if (pendingImport != null) dismissConfigurationImport()
        prefs.pronunciations = entries
        _state.update { it.copy(pronunciations = entries) }
    }

    /** Saves the read-aloud voice; a cloud voice uses the provider key already saved for it. */
    fun setReadAloudVoice(selection: VoiceSelection) {
        prefs.readAloudVoice = selection.encoded
        _state.update { it.copy(readAloudVoice = selection.encoded) }
    }

    /** Saves the shared start/stop sound settings; they apply from the next cue. */
    fun setRecordingSounds(choice: RecordingSoundSettings) {
        prefs.recordingSounds = choice
        _state.update { it.copy(recordingSounds = choice) }
    }

    /** Plays the chosen profile's start cue so the user can hear the profile and volume. */
    fun previewRecordingSound() {
        previewRecordingCue(RecordingCue.Start)
    }

    /** Plays [cue] as a recording would: the custom sound if there is one, otherwise the profile's. */
    fun previewRecordingCue(cue: RecordingCue) {
        val choice = _state.value.recordingSounds
        sounds?.play(cue, choice.profile, choice.gain)
    }

    /** Validates and stores [uri] as [cue]'s sound, then plays it; a refused file shows why. */
    fun importCustomSound(cue: RecordingCue, uri: Uri) {
        val library = customSounds ?: return
        scope.launch {
            val result = withContext(io) { runCatching { library.import(cue, uri) } }
            val message = result.fold(
                onSuccess = { note -> (note ?: "Custom ${cue.name.lowercase()} sound saved.") to false },
                onFailure = { error ->
                    (if (error is CustomSoundException) error.message else null)
                        .orEmpty().ifEmpty { "This sound couldn't be used." } to true
                },
            )
            _state.update { it.copy(customSounds = customSoundNames(), customSoundMessage = message) }
            // SoundPool decodes asynchronously; a cue still loading is skipped rather than played late.
            if (result.isSuccess) previewRecordingCue(cue)
        }
    }

    fun resetCustomSound(cue: RecordingCue) {
        customSounds?.reset(cue)
        _state.update {
            it.copy(
                customSounds = customSoundNames(),
                customSoundMessage = "${cue.name} sound reset to the profile sound." to false,
            )
        }
    }

    private fun customSoundNames(): Map<RecordingCue, String> =
        RecordingCue.entries.mapNotNull { cue -> customSounds?.displayName(cue)?.let { cue to it } }.toMap()

    fun setLearnCorrections(enabled: Boolean) {
        prefs.learnCorrections = enabled
        _state.update { it.copy(learnCorrections = enabled) }
    }

    fun setCorrectionPromotionThreshold(threshold: Int) {
        prefs.correctionPromotionThreshold = threshold
        _state.update { it.copy(correctionPromotionThreshold = prefs.correctionPromotionThreshold) }
    }

    /** Adds a learned edit to the personal corrections now. */
    fun acceptCorrectionCandidate(id: String) {
        learner.accept(id)
        refreshLearnedCorrections()
    }

    /** Hides a learned edit; the same edit is not suggested again. */
    fun dismissCorrectionCandidate(id: String) {
        learner.dismiss(id)
        refreshLearnedCorrections()
    }

    fun clearCorrectionCandidates() {
        learner.clear()
        refreshLearnedCorrections()
    }

    /**
     * Re-reads what the keyboard may have learned while the app was elsewhere: new candidates and
     * corrections promoted from them.
     */
    fun refreshLearnedCorrections() {
        _state.update { it.copy(corrections = prefs.corrections, correctionCandidates = learner.pending()) }
    }

    fun chooseCleanupModel(model: CleanupModel) {
        prefs.cleanupModelId = model.selectionId
        _state.update { it.copy(cleanupModel = model) }
    }

    /**
     * Checks whether this phone offers Gemini Nano, when Settings or a cleanup picker opens; never at app
     * start, so a phone that never looks at it never binds to AICore. A model AICore is already
     * downloading reports its progress.
     */
    fun checkGeminiNano() {
        val model = geminiNano
        if (model == null) {
            _state.update { it.copy(geminiNano = GeminiNanoAvailability.Unavailable(GeminiNanoFailure.Unavailable)) }
            return
        }
        when (_state.value.geminiNano) {
            GeminiNanoAvailability.Checking, GeminiNanoAvailability.Available, is GeminiNanoAvailability.Downloading ->
                return
            else -> Unit
        }
        _state.update { it.copy(geminiNano = GeminiNanoAvailability.Checking) }
        scope.launch {
            val checked = try {
                GeminiNanoAvailability.of(model.status())
            } catch (e: GeminiNanoException) {
                GeminiNanoAvailability.Unavailable(e.failure)
            }
            _state.update { it.copy(geminiNano = checked) }
            if (checked is GeminiNanoAvailability.Downloading) downloadGeminiNano()
        }
    }

    /** Downloads Gemini Nano through AICore, showing progress beside it; a failed download can be retried. */
    fun downloadGeminiNano() {
        val model = geminiNano ?: return
        if (geminiNanoDownload?.isActive == true) return
        _state.update { it.copy(geminiNano = GeminiNanoAvailability.Downloading(0, 0)) }
        geminiNanoDownload = scope.launch {
            model.download().collect { update ->
                _state.update { it.copy(geminiNano = GeminiNanoAvailability.after(update, it.geminiNano)) }
            }
            // A download that ended without a final status is checked again rather than left showing progress.
            if (_state.value.geminiNano is GeminiNanoAvailability.Downloading) {
                _state.update { it.copy(geminiNano = GeminiNanoAvailability.Unchecked) }
                checkGeminiNano()
            }
        }
    }

    fun setCleanupEnabled(enabled: Boolean) {
        prefs.cleanupEnabled = enabled
        _state.update { it.copy(cleanupEnabled = enabled) }
    }

    /** Chooses a transcription model by ID, including a live OpenRouter one from the browser. */
    fun chooseTranscriptionModel(id: String) {
        CloudCatalog.findTranscriptionModel(id)?.let(::chooseCloudModel)
    }

    /** Opt-in live discovery of OpenAI cleanup models; a saved discovered model stays selected when off. */
    fun setCleanupModelDiscovery(enabled: Boolean) {
        prefs.cleanupModelDiscoveryEnabled = enabled
        _state.update { it.copy(cleanupModelDiscoveryEnabled = enabled) }
        discovery.setCleanupEnabled(enabled)
    }

    /** [force] is a Refresh press, which skips the fresh-cache check but not the one-minute floor. */
    fun refreshTranscriptionModels(force: Boolean) = discovery.refreshTranscription(force)

    fun refreshCleanupModels(force: Boolean) = discovery.refreshCleanup(force)

    /** A blank prompt restores the built-in one. Applies from the next cleanup. */
    fun setCleanupPrompt(prompt: String) {
        val saved = prompt.takeIf { it.isNotBlank() }
        prefs.cleanupPrompt = saved
        _state.update { it.copy(cleanupPrompt = saved) }
    }

    /** Adds [profile], or replaces the saved one with its id. Applies from the next session. */
    fun saveProfile(profile: DictationProfile) {
        val current = prefs.profiles
        val updated = if (current.any { it.id == profile.id }) {
            current.map { if (it.id == profile.id) profile else it }
        } else {
            current + profile
        }
        storeProfiles(updated)
    }

    /** Deleting the active profile leaves no profile chosen. */
    fun deleteProfile(id: String) {
        if (prefs.activeProfileId == id) prefs.activeProfileId = null
        storeProfiles(prefs.profiles.filterNot { it.id == id })
    }

    /** Ignored while dictating, so a running session keeps the settings it started with. */
    fun chooseProfile(id: String?) = selector.chooseProfile(id)

    private fun storeProfiles(profiles: List<DictationProfile>) {
        prefs.profiles = profiles
        _state.update { it.copy(profiles = profiles) }
        selector.refresh()
    }

    fun setKeepAudioOnCancel(enabled: Boolean) {
        prefs.keepAudioOnCancel = enabled
        _state.update { it.copy(keepAudioOnCancel = enabled) }
    }

    /**
     * Applies validated raw-configuration changes (see [RawConfiguration]) through the same paths as the
     * Settings controls, all of them or, while a dictation is running, none: returns false then.
     */
    fun applyConfiguration(changes: Map<String, Any?>): Boolean {
        if (_state.value.dictation.isActive) return false
        changes.forEach { (key, value) ->
            when (key) {
                "chosen_mode" -> selector.chooseMode((value as String?)?.let(RecognitionMode::valueOf))
                "downloadedTranscriptionModel" -> selector.chooseDownloadedModel(value as String?)
                "downloadedModelsOnMobileData" -> setDownloadModelsOnMobileData(value as Boolean)
                "localCleanupModel" -> chooseLocalCleanupModel(value as String?)
                "cloud_model" -> chooseCloudModel(CloudCatalog.transcriptionModel(value as String))
                "preferredLocale" -> chooseLanguage(value as String)
                "personal_corrections" ->
                    setCorrections(RawConfigurationValues.corrections(value as Map<*, *>, _state.value.corrections))
                "spokenFormattingEnabled" ->
                    setSpokenFormatting(_state.value.spokenFormatting.copy(enabled = value as Boolean))
                "dictationStylePreset" -> setSpokenFormatting(
                    _state.value.spokenFormatting.copy(style = DictationStylePreset.entries.first { it.id == value }),
                )
                "cleanup_enabled" -> setCleanupEnabled(value as Boolean)
                "cleanup_model" -> chooseCleanupModel(CloudCatalog.cleanupModel(value as String))
                "cleanupModelDiscoveryEnabled" -> setCleanupModelDiscovery(value as Boolean)
                "keepAudioOnCancel" -> setKeepAudioOnCancel(value as Boolean)
                "handsFreeDictationEnabled" -> setHandsFree(value as Boolean)
                "keyboardLiveCloudEnabled" -> setKeyboardLiveCloud(value as Boolean)
                "history_retention" -> setRetention(Retention.valueOf(value as String))
                "keepRecordingsInHistory" -> setKeepRecordings(value as Boolean)
                "silenceDetectionEnabled" -> setSilence(_state.value.silence.copy(enabled = value as Boolean))
                "silenceThreshold" -> setSilence(_state.value.silence.copy(threshold = value as Double))
                "silenceDuration" -> setSilence(_state.value.silence.copy(durationSeconds = value as Double))
                "autoCorrectionsEnabled" -> setLearnCorrections(value as Boolean)
                "autoCorrectionsPromotionThreshold" -> setCorrectionPromotionThreshold((value as Long).toInt())
                "recordingSoundsEnabled" ->
                    setRecordingSounds(_state.value.recordingSounds.copy(enabled = value as Boolean))
                "recordingSoundProfile" -> setRecordingSounds(
                    _state.value.recordingSounds.copy(profile = RecordingSoundProfile.fromId(value as String)),
                )
                "recordingSoundVolume" ->
                    setRecordingSounds(_state.value.recordingSounds.copy(volume = (value as Double).toFloat()))
                "appearance" -> setAppearance(AppAppearance.fromRawValue(value as String), _state.value.dynamicColor)
                "dynamicColor" -> setAppearance(_state.value.appearance, value as Boolean)
                else -> error("No raw-configuration binding for $key")
            }
        }
        return true
    }

    /** Applies from the next Cloud recording; one under way keeps the settings it started with. */
    fun setSilence(settings: SilenceSettings) {
        val clamped = SilenceSettings.of(settings.enabled, settings.threshold, settings.durationSeconds)
        prefs.silence = clamped
        _state.update { it.copy(silence = clamped) }
    }

    /** The `AudioInput.id` the next Cloud recording uses, or null for the system default. */
    fun setAudioInput(id: String?) {
        prefs.audioInputId = id
        _state.update { it.copy(audioInputId = id, audioInputs = audioInputs.inputs()) }
    }

    /** Turning hands-free off also stops it listening; turning it on takes effect from the next tap. */
    fun setHandsFree(enabled: Boolean) {
        prefs.handsFreeEnabled = enabled
        _state.update { it.copy(handsFreeEnabled = enabled) }
        if (!enabled) handsFree.disarm()
    }

    /** Lets the dictation keyboard stream to the live Cloud model; it reads this when a session starts. */
    fun setKeyboardLiveCloud(enabled: Boolean) {
        prefs.keyboardLiveCloudEnabled = enabled
        _state.update { it.copy(keyboardLiveCloudEnabled = enabled) }
    }

    fun setAppearance(appearance: AppAppearance, dynamicColor: Boolean) {
        prefs.appearance = appearance
        prefs.dynamicColor = dynamicColor
        _state.update { it.copy(appearance = appearance, dynamicColor = dynamicColor) }
    }

    /** Applies from the next Cloud recording; recordings already in History stay until removed. */
    fun setKeepRecordings(enabled: Boolean) {
        prefs.keepRecordings = enabled
        _state.update { it.copy(keepRecordings = enabled) }
    }

    fun saveKey(provider: CloudProvider, key: String) {
        if (updateKeys(provider) { secrets.write(provider.credentialId, key.trim()) }) {
            balances.refresh(provider.credentialId)
        }
    }

    fun removeKey(provider: CloudProvider) {
        updateKeys(provider) { secrets.remove(provider.credentialId) }
    }

    /** Saves an Azure Speech resource endpoint; one that is not a Speech resource origin is ignored. */
    fun saveAzureEndpoint(endpoint: String) {
        val value = endpoint.trim()
        if (AzureSpeechCredential.resourceOrigin(value) == null) return
        if (updateKeys(CloudProvider.Azure) { secrets.write(AzureSpeechCredential.ENDPOINT_SECRET, value) }) {
            _state.update { it.copy(azureEndpoint = value) }
        }
    }

    fun clearAzureEndpoint() {
        if (updateKeys(CloudProvider.Azure) { secrets.remove(AzureSpeechCredential.ENDPOINT_SECRET) }) {
            _state.update { it.copy(azureEndpoint = "") }
        }
    }

    private fun readAzureEndpoint(): String = try {
        secrets.read(AzureSpeechCredential.ENDPOINT_SECRET).orEmpty()
    } catch (e: GeneralSecurityException) {
        ""
    } catch (e: ProviderException) {
        ""
    }

    /** Checks every saved key's balance, as the Apple key pages do when they open. */
    fun refreshBalances() = balances.refreshSaved(_state.value.savedKeys.map { it.credentialId }.toSet())

    fun checkBalance(provider: CloudProvider) = balances.refresh(provider.credentialId)

    private fun updateKeys(provider: CloudProvider, change: () -> Unit): Boolean {
        balances.credentialChanged(provider.credentialId)
        val ok = try {
            change()
            true
        } catch (e: GeneralSecurityException) {
            false
        } catch (e: ProviderException) {
            false
        }
        _state.update {
            it.copy(
                keyStoreError = !ok,
                keyErrors = if (ok) it.keyErrors - provider else it.keyErrors + provider,
                rejectedKeys = if (ok) it.rejectedKeys - provider else it.rejectedKeys,
            )
        }
        refreshAvailability()
        return ok
    }

    fun downloadOnDeviceModel() = selector.downloadOnDeviceModel()

    /** Chooses the downloaded model Downloaded mode uses; a running session keeps its own. */
    fun chooseDownloadedModel(id: String?) {
        if (id != null && localModels?.find(id) == null) return
        selector.chooseDownloadedModel(id)
    }

    /** Starts or resumes a model download; on mobile data only when the user allows it. */
    fun downloadLocalModel(id: String) {
        localModels?.download(id, _state.value.localModels.downloadOnMobileData)
    }

    /** Stops a model download; what has arrived is kept so the next attempt resumes. */
    fun cancelLocalModelDownload(id: String) {
        localModels?.cancel(id)
    }

    /** Deletes a downloaded model; Downloaded mode then needs a model again if it was the chosen one. */
    fun removeLocalModel(id: String) {
        localModels?.remove(id)
    }

    fun discardLocalPartial(id: String) {
        localModels?.discardPartial(id)
    }

    /**
     * Cleans up with a downloaded model instead of the cloud one, from the next cleanup; null goes back to
     * the cloud model. A profile's own cloud cleanup model still wins for its sessions.
     */
    fun chooseLocalCleanupModel(id: String?) {
        if (id != null && cleanupModels?.find(id) == null) return
        prefs.localCleanupModelId = id
        _state.update { it.copy(localCleanup = it.localCleanup.copy(selectedId = id)) }
    }

    /** Starts or resumes a cleanup model download; on mobile data only when the user allows it. */
    fun downloadCleanupModel(id: String) {
        cleanupModels?.download(id, _state.value.localModels.downloadOnMobileData)
    }

    fun cancelCleanupModelDownload(id: String) {
        cleanupModels?.cancel(id)
    }

    /** Deletes a downloaded cleanup model; it stays chosen, and cleanup is skipped until it is back. */
    fun removeCleanupModel(id: String) {
        cleanupModels?.remove(id)
    }

    fun discardCleanupPartial(id: String) {
        cleanupModels?.discardPartial(id)
    }

    fun setDownloadModelsOnMobileData(allowed: Boolean) {
        prefs.downloadedModelsOnMobileData = allowed
        _state.update { it.copy(localModels = it.localModels.copy(downloadOnMobileData = allowed)) }
    }

    /** Records now or, with hands-free on in Cloud mode, starts listening for speech. */
    fun start() {
        val current = _state.value
        val mode = current.activeMode ?: return
        if (!current.canStart || handsFree.armed) return
        // Asked before the microphone opens, so no recording waits on the answer.
        val requests = current.cloudSharingRequests(audioToCloud = mode == RecognitionMode.Cloud)
        if (asksCloudSharing(requests, PendingCloudSend.Recording)) return
        if (current.armsHandsFree) {
            session.clearResult()
            handsFree.arm()
        } else {
            session.start(selector.plan(mode))
        }
    }

    /** Stops listening; a hands-free recording under way stops and is transcribed. */
    fun turnOffHandsFree() = handsFree.disarm()

    private fun onHandsFreeSpeech() {
        if (_state.value.checkingAvailability) handsFreeStartPending = true else startHandsFreeUtterance()
    }

    private fun startHandsFreeUtterance() {
        handsFreeStartPending = false
        if (!handsFree.startingUtterance) return
        val current = _state.value
        if (!current.canStart || current.activeMode != RecognitionMode.Cloud) {
            handsFree.disarm(failed = true)
            return
        }
        // Consent withdrawn while listening: stop rather than send.
        if (asksCloudSharing(current.cloudSharingRequests(audioToCloud = true), PendingCloudSend.Recording)) {
            handsFree.disarm(failed = true)
            return
        }
        session.start(selector.plan(RecognitionMode.Cloud))
        // A recording that could not start leaves the session failed, which turns hands-free off.
        if (handsFree.recordingUtterance) handsFree.utteranceStarted() else handsFree.disarm(failed = true)
    }

    private fun onHandsFreeChanged(status: HandsFreeStatus) {
        val wasRecording = _state.value.handsFree == HandsFreeStatus.Recording
        _state.update { it.copy(handsFree = status) }
        if (!handsFree.armed) {
            handsFreeStartPending = false
            // Its audio stopped with the microphone, so transcribe what it has.
            if (wasRecording && session.isCapturing) session.stop()
        }
        syncForeground(session.state)
    }

    /** After a hands-free recording settles, listens again; a failure or cancel turns hands-free off. */
    private fun followHandsFreeSession(s: SessionState) {
        if (handsFree.status != HandsFreeStatus.Recording) return
        when (val dictation = s.dictation) {
            is DictationState.Done ->
                if (s.cleanup != CleanupStatus.Running && !s.releasingMicrophone) handsFree.resumeListening()
            // A recording too short to send is not an error: listen for the next one.
            is DictationState.Failed -> when {
                dictation.failure != DictationFailure.NoSpeech -> handsFree.disarm(failed = true)
                !s.releasingMicrophone -> handsFree.resumeListening()
            }
            DictationState.Idle -> handsFree.disarm()
            else -> Unit
        }
    }

    /**
     * Shows the consent prompt when [requests] include a provider or kind the user has not allowed (#1805),
     * holding [pending] to run once allowed. True when it asked, so the caller sends nothing.
     */
    private fun asksCloudSharing(requests: List<CloudSharingRequest>, pending: PendingCloudSend): Boolean {
        val missing = prefs.cloudSharingConsent.missing(requests)
        if (missing.isEmpty()) return false
        _state.update { it.copy(cloudSharingPrompt = CloudSharingPrompt(missing, pending)) }
        return true
    }

    /** Allows the prompt's providers and runs the send that waited for them. */
    fun allowCloudSharing() {
        val prompt = _state.value.cloudSharingPrompt ?: return
        val consent = prefs.cloudSharingConsent.granting(prompt.requests)
        prefs.cloudSharingConsent = consent
        _state.update { it.copy(cloudSharingPrompt = null, cloudSharingAllowed = consent.allowed) }
        when (val pending = prompt.pending) {
            PendingCloudSend.Recording -> start()
            is PendingCloudSend.SharedAudio -> {
                _state.update { it.copy(sharedAudio = pending.offer) }
                confirmSharedAudio()
            }
            is PendingCloudSend.HistoryEntry -> transcribeHistoryEntry(pending.id)
        }
    }

    /**
     * Keeps the content on the phone instead: an on-device recogniser for audio, and no cloud cleanup.
     * Nothing starts; the next tap records with the new choice.
     */
    fun useOnDeviceInsteadOfCloud() {
        val prompt = _state.value.cloudSharingPrompt ?: return
        _state.update { it.copy(cloudSharingPrompt = null) }
        val kinds = prompt.requests.flatMap { it.kinds }.toSet()
        if (CloudSharedDataKind.TranscriptText in kinds) setCleanupEnabled(false)
        if (CloudSharedDataKind.Audio in kinds) {
            val options = _state.value.options
            val onDevice = listOf(RecognitionMode.OnDevice, RecognitionMode.Downloaded)
                .firstOrNull { mode -> options.any { it.mode == mode && it.usable } } ?: RecognitionMode.OnDevice
            chooseMode(onDevice)
        }
    }

    /** Not now: nothing is sent; shared audio is offered again and History keeps its recording for a retry. */
    fun dismissCloudSharing() {
        val pending = _state.value.cloudSharingPrompt?.pending
        _state.update {
            it.copy(
                cloudSharingPrompt = null,
                sharedAudio = (pending as? PendingCloudSend.SharedAudio)?.offer ?: it.sharedAudio,
            )
        }
    }

    /** Rereads the providers allowed, which read aloud may have changed outside this model. */
    fun refreshCloudSharing() {
        _state.update { it.copy(cloudSharingAllowed = prefs.cloudSharingConsent.allowed) }
    }

    /** Stops sending [providerId] anything until the user allows it again. */
    fun withdrawCloudSharing(providerId: String) {
        val consent = prefs.cloudSharingConsent.withdrawing(providerId)
        prefs.cloudSharingConsent = consent
        _state.update { it.copy(cloudSharingAllowed = consent.allowed) }
    }

    fun stop() = session.stop()

    fun cancel() = session.cancel()

    /** Asks the owner of a hold shown in Settings to let it go. */
    fun releaseResource(id: String) {
        resources.release(id)
    }

    /** Stops recordings and requests; nothing standing is held on Android, so this frees everything. */
    fun releaseEverything() {
        resources.releaseAll()
    }

    fun setRetention(retention: Retention) {
        if (pendingImport != null) dismissConfigurationImport()
        prefs.retention = retention
        _state.update { it.copy(retention = retention) }
        historyOwner.refresh(retention, capture::recoverable)
    }

    fun deleteHistoryRecording(entry: HistoryEntry, references: Int) {
        val current = _state.value
        if (current.dictation.isActive || current.transcribingEntryId != null) return
        historyOwner.removeRecording(entry, references)
    }

    fun deleteHistoryEntry(id: String) {
        val retention = _state.value.retention
        val service = sync
        if (service == null) {
            historyOwner.remove(id, retention)
            return
        }
        // Recorded first, so iCloud deletes the entry even if the app stops straight after.
        scope.launch {
            service.recordDeletions(listOf(id))
            historyOwner.remove(id, retention)
        }
    }

    /** Names [label] in an entry's transcript (and the text cleanup replaced); the change syncs. */
    fun renameSpeaker(id: String, label: String, name: String) {
        historyOwner.edit(id, _state.value.retention) { entry ->
            val text = SpeakerTranscript.renaming(label, name, entry.text)
            val raw = entry.rawText?.let { SpeakerTranscript.renaming(label, name, it) }
            if (text == entry.text && raw == entry.rawText) null else entry.copy(text = text, rawText = raw)
        }
    }

    /** Clears History; [keepRecordings] keeps the entries that hold a recording. */
    fun clearHistory(keepRecordings: Boolean = false) {
        val retention = _state.value.retention
        val service = sync
        if (service == null) {
            historyOwner.clear(keepRecordings, retention)
            return
        }
        // Only the entries this clears are deleted from iCloud.
        val ids = _state.value.history.filter { !keepRecordings || it.audioPath == null }.map { it.id }
        scope.launch {
            service.recordDeletions(ids)
            historyOwner.clear(keepRecordings, retention)
        }
    }

    suspend fun previewHistorySync() = sync?.resumePreview()

    /** Opens Apple's sign-in page with [openBrowser], then syncs History with iCloud. */
    fun signInToHistorySync(openBrowser: (String) -> Boolean) {
        val service = sync ?: return
        if (historySignIn?.isActive == true) return
        historySignIn = scope.launch { service.signIn(openBrowser) }
    }

    fun signOutOfHistorySync() {
        val service = sync ?: return
        historySignIn?.cancel()
        historySignIn = null
        pendingHistorySync?.cancel()
        scope.launch { service.signOut() }
    }

    /** Syncs now, for Sync now and when the app comes to the foreground. */
    fun syncHistory() {
        val service = sync ?: return
        pendingHistorySync?.cancel()
        pendingHistorySync = null
        scope.launch { service.sync() }
    }

    /** A local History change; waits briefly so a burst of changes is sent in one pass. */
    private fun requestHistorySync() {
        val service = sync ?: return
        if (!service.status.value.signedIn) return
        pendingHistorySync?.cancel()
        pendingHistorySync = scope.launch {
            delay(HISTORY_SYNC_DELAY_MS)
            service.sync()
        }
    }

    /** Re-reads and prunes history so the retention cutoff holds while the app stays open. */
    fun refreshHistory() {
        historyOwner.refresh(_state.value.retention, capture::recoverable)
    }

    fun onEnteredApp() {
        appVisible = true
    }

    /** MainActivity's onResume: the app is the top foreground app, so Gemini Nano may run. */
    fun onAppResumed() {
        appInFront = true
    }

    /** MainActivity's onPause: AICore refuses Gemini Nano requests from an app that is not on top. */
    fun onAppPaused() {
        appInFront = false
    }

    /**
     * A session protected by the foreground service carries on; without it, capture cannot continue
     * once the app is hidden (see [DictationSessionController.leaveApp]).
     */
    fun onLeftApp() {
        appVisible = false
        // A tile or shortcut start that has not happened yet must not start once the app is hidden.
        autoStartPending = false
        if (foregroundActive) return
        session.leaveApp()
        if (handsFree.armed) handsFree.disarm(failed = true)
    }

    fun clearResult() = session.clearResult()

    fun showOriginal() = session.showOriginal()

    /**
     * Transcribes a recording kept in History with the current cloud model and saved key or, for a
     * Downloaded recording, with the chosen downloaded model; that audio is never uploaded instead.
     * Success replaces the entry with the transcript and deletes the audio; a failure keeps both.
     */
    fun transcribeHistoryEntry(id: String) {
        val current = _state.value
        if (current.dictation.isActive || current.transcribingEntryId != null) return
        val entry = current.history.firstOrNull { it.id == id } ?: return
        if (entry.audioPath == null) return
        val model = current.sessionCloudModel
        val language = current.languageTag
        val local = HistoryRetry.usesDownloadedModel(entry, current.activeMode)
        val upload = if (local) emptyList() else listOf(CloudSharingConsent.request(model.provider, CloudSharedDataKind.Audio))
        if (asksCloudSharing(upload, PendingCloudSend.HistoryEntry(id))) return
        _state.update { it.copy(transcribingEntryId = id) }
        scope.launch {
            val updated = if (local) {
                historyRetry.transcribeLocal(
                    entry,
                    current.localModels.selectedId,
                    language,
                    current.corrections,
                    current.keepRecordings,
                    current.spokenFormatting,
                )
            } else {
                historyRetry.transcribe(
                    entry, model, language, current.corrections, current.keepRecordings, current.spokenFormatting,
                )
            }
            val retention = _state.value.retention
            // Cleared with the updated entry, so Transcribe never reappears on the stale one.
            try {
                historyOwner.replace(updated, retention)
            } finally {
                _state.update { it.copy(transcribingEntryId = null) }
            }
        }
    }

    fun setExportCredentials(enabled: Boolean) = updateTransfer { it.copy(exportCredentials = enabled) }

    fun setImportCredentials(enabled: Boolean) = updateTransfer { it.copy(importCredentials = enabled) }

    fun setImportTurnOffHistory(enabled: Boolean) {
        val plan = pendingImport ?: return
        val keep = plan.keepingHistory ?: return
        updateTransfer { it.copy(preview = if (enabled) plan.preview else keep.preview) }
    }

    /**
     * Writes the configuration archive to the stream [open] returns. If the export does not finish,
     * [discard] removes the partly written file so it is never mistaken for a backup.
     */
    fun exportConfiguration(open: () -> OutputStream?, discard: () -> Unit) {
        exportConfiguration(open, discard, reopen = null)
    }

    internal fun exportConfiguration(open: () -> OutputStream?, discard: () -> Unit, reopen: (() -> InputStream?)?) {
        val transfer = _state.value.transfer
        if (transfer.busy) return
        dismissBackupVerification()
        updateTransfer { it.copy(busy = true, outcome = null, detail = null) }
        scope.launch {
            val history = historyOwner.snapshot(_state.value.retention)
            val ok = withContext(transferIo) {
                val written = try {
                    val output = open() ?: throw IOException("The file could not be created.")
                    output.use {
                        ConfigExporter.export(it, prefs, history, secrets, transfer.exportCredentials, System.currentTimeMillis())
                    }
                    true
                } catch (_: IOException) {
                    false
                } catch (_: SecurityException) {
                    false
                } catch (_: GeneralSecurityException) {
                    false
                } catch (_: ProviderException) {
                    false
                }
                if (!written) discard()
                written
            }
            if (ok && reopen != null) {
                reopenExport = reopen
                verification.value = BackupVerification.Offered
            }
            updateTransfer {
                it.copy(busy = false, outcome = if (ok) TransferOutcome.Exported else TransferOutcome.ExportFailed)
            }
        }
    }

    internal fun dismissBackupVerification() {
        reopenExport = null
        verification.value = null
    }

    internal fun verifySavedBackup() {
        val open = reopenExport ?: return
        if (_state.value.transfer.busy) return
        reopenExport = null
        verification.value = BackupVerification.Reading
        updateTransfer { it.copy(busy = true) }
        scope.launch {
            val report = withContext(transferIo) {
                try {
                    verificationFiles.verify(open)
                } catch (_: ConfigArchiveException) {
                    BackupVerification.Unreadable
                } catch (_: IllegalArgumentException) {
                    BackupVerification.Unreadable
                } catch (_: IOException) {
                    BackupVerification.Unreadable
                } catch (_: SecurityException) {
                    BackupVerification.Unreadable
                }
            }
            verification.compareAndSet(BackupVerification.Reading, report)
            updateTransfer { it.copy(busy = false) }
        }
    }

    /** Reads the archive [open] returns and shows what importing it would change; nothing changes yet. */
    fun inspectConfiguration(open: () -> InputStream?) {
        val current = _state.value
        if (current.transfer.busy || current.dictation.isActive) return
        pendingImport = null
        updateTransfer { it.copy(busy = true, preview = null, importCredentials = false, outcome = null, detail = null) }
        val edits = pronunciationEdits
        scope.launch {
            val history = historyOwner.snapshot(_state.value.retention)
            var detail: String? = null
            val plan = withContext(transferIo) {
                try {
                    val contents = transferFiles.read(open)
                    ConfigImporter.plan(
                        contents,
                        prefs,
                        history,
                        secrets.names(),
                        System.currentTimeMillis(),
                        pronunciationDefaults,
                        localCleanupIds = cleanupSetup?.names?.keys.orEmpty(),
                        localTranscriptionIds = _state.value.localModels.names.keys,
                    )
                } catch (e: ConfigArchiveException) {
                    detail = e.message
                    null
                } catch (_: IOException) {
                    null
                } catch (_: SecurityException) {
                    null
                }
            }
            if (plan != null && (edits != pronunciationEdits || current.retention != _state.value.retention)) {
                // The dictionary or retention changed while the archive was read.
                updateTransfer { it.copy(busy = false) }
                withContext(transferIo) { transferFiles.clear() }
                return@launch
            }
            pendingImport = plan
            updateTransfer {
                it.copy(
                    busy = false,
                    preview = plan?.keepingHistory?.preview ?: plan?.preview,
                    outcome = if (plan == null) TransferOutcome.Unreadable else null,
                    detail = detail,
                )
            }
        }
    }

    /** Applies the previewed import all or nothing. Refused while dictating, so a session keeps its settings. */
    fun applyConfigurationImport() {
        val pending = pendingImport ?: return
        val current = _state.value
        if (current.transfer.busy || current.dictation.isActive) return
        val plan = when (current.transfer.preview) {
            null -> return
            pending.preview -> pending
            pending.keepingHistory?.preview -> pending.keepingHistory
            else -> return
        }
        pendingImport = null
        val includeCredentials = current.transfer.importCredentials
        val previousRetention = prefs.retention
        updateTransfer { it.copy(busy = true) }
        scope.launch {
            val ok = importApplier.applyPlan(plan, includeCredentials)
            withContext(transferIo) { transferFiles.clear() }
            if (ok) reloadAfterImport(previousRetention)
            updateTransfer {
                it.copy(
                    busy = false,
                    preview = null,
                    importCredentials = false,
                    outcome = if (ok) plan.successOutcome(includeCredentials) else TransferOutcome.ImportFailed,
                    generation = if (ok) it.generation + 1 else it.generation,
                )
            }
        }
    }

    fun dismissConfigurationImport() {
        if (_state.value.transfer.busy) return
        pendingImport = null
        updateTransfer { it.copy(preview = null, importCredentials = false) }
        scope.launch { withContext(transferIo) { transferFiles.clear() } }
    }

    private fun reloadAfterImport(previousRetention: Retention) {
        _state.update {
            it.copy(
                cleanupEnabled = prefs.cleanupEnabled,
                cleanupModel = CloudCatalog.cleanupModel(prefs.cleanupModelId),
                retention = prefs.retention,
                keepAudioOnCancel = prefs.keepAudioOnCancel,
                corrections = prefs.corrections,
                spokenFormatting = prefs.spokenFormatting,
                pronunciations = prefs.pronunciations ?: pronunciationDefaults,
                cleanupPrompt = prefs.cleanupPrompt,
                profiles = prefs.profiles,
                localModels = it.localModels.copy(downloadOnMobileData = prefs.downloadedModelsOnMobileData),
                localCleanup = it.localCleanup.copy(selectedId = prefs.localCleanupModelId),
            )
        }
        selector.reload()
        if (prefs.retention != previousRetention) historyOwner.refresh(prefs.retention, capture::recoverable)
    }

    private fun updateTransfer(change: (ConfigTransferState) -> ConfigTransferState) {
        _state.update { it.copy(transfer = change(it.transfer)) }
    }

    /** Keeps the foreground service and interruption watching in step with the session. */
    private fun onSessionChanged(s: SessionState) {
        interruptionWatch.onSessionChanged(s)
        followHandsFreeSession(s)
        syncForeground(s)
        if (!s.dictation.isActive) selector.sessionEnded()
    }

    /** Shows the service while a session needs it and, between hands-free recordings, while listening. */
    private fun syncForeground(s: SessionState) {
        val phase = foregroundPhase(s) ?: ForegroundPhase.Listening.takeIf { handsFree.armed }
        foreground.preview(foregroundPreview(s))
        if (phase == foregroundPhase) return
        foregroundPhase = phase
        if (phase == null) {
            foregroundActive = false
            foreground.hide()
            if (ForegroundDictation.listener === foregroundListener) ForegroundDictation.listener = null
        } else {
            ForegroundDictation.listener = foregroundListener
            foregroundActive = foreground.show(phase)
        }
    }

    override fun onCleared() {
        inspection?.cancel()
        stagedShare?.first?.delete()
        handsFree.disarm()
        interruptionWatch.stop()
        if (foregroundPhase != null) foreground.hide()
        if (ForegroundDictation.listener === foregroundListener) ForegroundDictation.listener = null
        engine.close()
        session.close()
        sounds?.close()
        inputWatch.close()
        geminiNano?.close()
    }

    companion object {
        private const val HISTORY_SYNC_DELAY_MS = 2_000L

        /** Wires the production collaborators. */
        val Factory: ViewModelProvider.Factory = viewModelFactory {
            initializer {
                val application = checkNotNull(this[ViewModelProvider.AndroidViewModelFactory.APPLICATION_KEY])
                create(application)
            }
        }

        private fun create(application: Application): DictationViewModel {
            val prefs = AppPreferences(application)
            val balanceDirectory = loadBalanceDirectory(application)
            val inputs = AndroidAudioInputs(application)
            val secrets = KeystoreSecretStore.create(application)
            val customSoundStore = CustomRecordingSoundStore(application)
            return DictationViewModel(
                engine = AndroidSpeechEngine(application),
                recorders = { file, onLevel, onLimitReached, onCaptureFailed ->
                    // A saved microphone that is not connected records from the system default, as Settings says.
                    val preferred = prefs.audioInputId
                    WavRecorder(
                        file, onLevel, onLimitReached, onCaptureFailed,
                        input = preferred?.let(inputs::route), preferredInputId = preferred,
                    )
                },
                cloud = CloudClient(
                    azureEndpoint = { secrets.read(AzureSpeechCredential.ENDPOINT_SECRET).orEmpty() },
                ),
                secrets = secrets,
                prefs = prefs,
                history = HistoryStore(
                    AtomicHistoryFile(File(application.filesDir, "history.json")),
                    deleteAudio = { File(it).delete() },
                ),
                sharedAudioSource = ContentSharedAudioSource(application),
                cacheDir = application.cacheDir,
                recordingsDir = File(application.filesDir, "recordings"),
                interruptions = AndroidAudioInterruptions(application),
                foreground = AndroidForegroundSession(application),
                onTranscriptionSucceeded = { mode, model ->
                    (application as? JustSpeakApplication)?.telemetry?.transcriptionSucceeded(mode, model)
                },
                sounds = RecordingSoundPlayer(application, customSoundStore),
                customSounds = customSoundStore,
                audioInputs = inputs,
                balanceDirectory = balanceDirectory,
                balanceClients = ProviderBalanceClients.defaults(balanceDirectory),
                handsFreeMicrophone = AudioRecordMicrophone(),
                historySync = { entries ->
                    AndroidHistorySync.create(application, KeystoreSecretStore.create(application), entries, Dispatchers.IO)
                },
                pronunciationDefaults = loadPronunciationDefaults(application),
                geminiNano = MlKitGeminiNano(),
                localModelSetup = AndroidLocalModels.setup(
                    application,
                    Dispatchers.IO,
                    cleanupTimeoutMs = DictationTimings().localCleanupMs,
                ),
            )
        }

        /** A missing or unreadable asset leaves the dictionary empty rather than stopping the app. */
        private fun loadPronunciationDefaults(application: Application): List<PronunciationEntry> = try {
            readVoiceCatalog(application).pronunciationDefaults
        } catch (e: java.io.IOException) {
            emptyList()
        } catch (e: org.json.JSONException) {
            emptyList()
        } catch (e: IllegalStateException) {
            emptyList()
        }

        /** A missing or unreadable asset hides balances rather than stopping the app. */
        private fun loadBalanceDirectory(application: Application): BalanceDirectory = try {
            application.assets.open(BalanceDirectory.ASSET).bufferedReader().use {
                BalanceDirectory.parse(it.readText())
            }
        } catch (e: java.io.IOException) {
            BalanceDirectory.EMPTY
        } catch (e: org.json.JSONException) {
            BalanceDirectory.EMPTY
        } catch (e: IllegalArgumentException) {
            BalanceDirectory.EMPTY
        }
    }
}

private fun DictationUiState.withSelection(selection: EngineSelection) = copy(
    chosenMode = selection.chosenMode,
    cloudModel = selection.cloudModel,
    languageId = selection.languageId,
    languageTag = selection.languageTag,
    onDeviceLanguageTag = selection.onDeviceLanguageTag,
    savedKeys = selection.savedKeys,
    options = selection.options,
    checkingAvailability = selection.checking,
    profile = selection.profile,
    localModels = localModels.copy(selectedId = selection.downloadedModelId),
)
