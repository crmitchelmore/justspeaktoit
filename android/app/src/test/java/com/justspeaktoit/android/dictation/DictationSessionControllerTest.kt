package com.justspeaktoit.android.dictation

import com.justspeaktoit.android.cloud.CaptureLevel
import com.justspeaktoit.android.cloud.CleanupModel
import com.justspeaktoit.android.cloud.CloudCatalog
import com.justspeaktoit.android.cloud.CloudProvider
import com.justspeaktoit.android.cloud.DictationStylePreset
import com.justspeaktoit.android.cloud.ObservedMicrophone
import com.justspeaktoit.android.cloud.RepoSources
import com.justspeaktoit.android.cloud.RequestReleasedException
import com.justspeaktoit.android.cloud.SharedAudio
import com.justspeaktoit.android.cloud.live.LiveOutcome
import com.justspeaktoit.android.corrections.CorrectionRule
import com.justspeaktoit.android.history.HistoryEntry
import com.justspeaktoit.android.history.HistoryStatus
import com.justspeaktoit.android.history.HistoryStore
import com.justspeaktoit.android.history.Retention
import com.justspeaktoit.android.ondevice.GeminiNanoCleanup
import com.justspeaktoit.android.ondevice.GeminiNanoFailure
import com.justspeaktoit.android.ondevice.GeminiNanoReply
import com.justspeaktoit.android.local.LocalTranscriptionException
import com.justspeaktoit.android.local.pinnedModel
import com.justspeaktoit.android.resources.SystemResourceHold
import com.justspeaktoit.android.resources.SystemResourceKind
import com.justspeaktoit.android.resources.SystemResourceRegistry
import com.justspeaktoit.android.settings.RecordingCue
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.cancel
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.job
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import org.json.JSONArray
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicLong

/** Drives the session lifecycle directly, without a ViewModel, on a single test main thread. */
class DictationSessionControllerTest {
    @get:Rule val folder = TemporaryFolder()

    private val engine = FakeEngine()
    private val recorders = FakeRecorders()
    private val cloud = FakeCloud()
    private val live = FakeLiveSessions()
    private val resources = SystemResourceRegistry()
    private val executor = Executors.newSingleThreadExecutor { Thread(it, "test-main") }
    private val main = executor.asCoroutineDispatcher()
    private val scope = CoroutineScope(SupervisorJob() + main)
    private val states = MutableStateFlow(SessionState())
    private val history = MutableStateFlow<List<HistoryEntry>>(emptyList())
    private var silenceSettings = SilenceSettings()
    private var keepAudio = false
    private var rules = emptyList<CorrectionRule>()
    private var formatting = SpokenFormatting()
    private var cleanup: CleanupModel? = null
    private val nano = FakeGeminiNano()
    private var nanoInFront = true
    private val localTranscriber = FakeLocalTranscriber()

    /** The monotonic clock the session times its capture with, in milliseconds. */
    private val clock = AtomicLong(1_000)

    /** Downloaded models on this fake phone, by catalogue ID. */
    private val downloadedModels = mutableMapOf<String, File>()
    private var localCleanupId: String? = null
    private val localCleaner = FakeCleaner()

    /** Each cue played, with how many times the Cloud recorder had been stopped when it played. */
    private val cues = CopyOnWriteArrayList<Pair<RecordingCue, Int>>()

    private lateinit var capture: CloudCapture

    private val controller by lazy {
        val cacheDir = folder.newFolder("cache")
        capture = CloudCapture(recorders, cacheDir, Dispatchers.IO, RecorderRetirement(Dispatchers.IO), resources)
        val secrets = MemorySecrets(
            "openai.apiKey" to "sk-test",
            CloudCatalog.cleanupModels.first().cloudProvider.credentialId to "sk-cleanup",
        )
        DictationSessionController(
            engine = engine,
            capture = capture,
            requests = SessionRequests(
                cloud,
                secrets,
                capture,
                Dispatchers.IO,
                DictationTimings(),
                onDevice = GeminiNanoCleanup(nano, isTopApp = { nanoInFront }),
            ) { _, _ -> },
            history = DictationHistory(
                HistoryStore(MemoryHistoryFile(), deleteAudio = { File(it).delete() }),
                File(folder.root, "recordings"),
                scope,
                Dispatchers.IO,
            ) { entries, _ -> history.value = entries },
            resources = resources,
            scope = scope,
            cacheDir = cacheDir,
            settings = object : SessionSettings {
                override val silence get() = silenceSettings
                override val retention = Retention.Month
                override val keepAudioOnCancel get() = keepAudio
                override val cleanupModel get() = cleanup
                override val localCleanupModelId get() = localCleanupId
                override val corrections get() = rules
                override val spokenFormatting get() = formatting
            },
            cues = { cue ->
                cues += cue to (recorders.created.lastOrNull()?.stops ?: 0)
                CUE_MS
            },
            publish = { states.value = it },
            liveSessions = live,
            downloaded = DownloadedTranscription({ id -> downloadedModels[id]?.let { pinnedModel(id) to it } }, localTranscriber),
            downloadedCleanup = DownloadedCleanup(
                installed = { id -> downloadedModels[id]?.let { pinnedModel(id) to it } },
                verify = { _, _ -> true },
                cleaner = localCleaner,
                io = Dispatchers.IO,
                timeoutMs = ViewModelHarness.TIMEOUT_MS,
            ),
            clockMs = clock::get,
        )
    }

    @After
    fun tearDown() {
        scope.cancel()
        main.close()
    }

    private fun <T> onMain(block: () -> T): T = runBlocking { withContext(main) { block() } }

    private fun <T> await(flow: StateFlow<T>, predicate: (T) -> Boolean): T =
        runBlocking { withTimeout(ViewModelHarness.TIMEOUT_MS) { flow.first(predicate) } }

    private fun holds(kind: SystemResourceKind): List<SystemResourceHold> =
        resources.holds.value.filter { it.kind == kind }

    private fun startCloud(): FakeRecorder {
        onMain { controller.start(SessionPlan.Cloud(CloudCatalog.defaultTranscriptionModel, "en-GB")) }
        await(states) { it.dictation is DictationState.Listening }
        return recorders.last
    }

    @Test
    fun testFirstInputObservationOnlyBelongsToItsRecording() {
        val recorder = startCloud()
        val observed = ObservedMicrophone("USB", true)
        recorder.onLevel(CaptureLevel(0f, 0.6, 0.1, observed))
        await(states) { it.initialInput == observed }
        recorder.onLevel(CaptureLevel(0f, 0.6, 0.2, ObservedMicrophone("Built-in", false)))
        assertEquals(observed, onMain { states.value.initialInput })
        onMain { controller.cancel() }
        await(states) { !it.releasingMicrophone && it.dictation is DictationState.Idle }
        startCloud()
        recorder.onLevel(CaptureLevel(0f, 0.6, 0.3, observed))
        assertNull(onMain { states.value.initialInput })
    }

    @Test
    fun testRecognizerPlan_startsTheEngineInItsLanguage_andHoldsTheMicrophoneUntilTheResult() {
        onMain { controller.start(SessionPlan.Recognizer(RecognitionMode.SpeechService, "fr-FR")) }

        assertEquals(listOf(RecognitionMode.SpeechService), engine.started.toList())
        assertEquals(listOf("fr-FR"), engine.startedLanguages.toList())
        val microphone = holds(SystemResourceKind.Microphone).single()
        assertEquals("Listening through the speech recognition service", microphone.reason)

        onMain { checkNotNull(engine.onEvent)(DictationEvent.Final("bonjour")) }

        assertEquals(DictationState.Done(RecognitionMode.SpeechService, "bonjour"), states.value.dictation)
        assertTrue(holds(SystemResourceKind.Microphone).isEmpty())
        val entry = await(history) { it.isNotEmpty() }.single()
        assertEquals("bonjour", entry.text)
        assertNull("a recogniser session records no cloud model", entry.model)
    }

    @Test
    fun testRecognizerSession_recordsHowLongItListened_withoutTheWaitForItsResult() {
        onMain { controller.start(SessionPlan.Recognizer(RecognitionMode.SpeechService, "en-GB")) }
        clock.addAndGet(700)
        onMain { checkNotNull(engine.onEvent)(DictationEvent.Ready) }
        clock.addAndGet(12_500)
        onMain { checkNotNull(engine.onEvent)(DictationEvent.EndOfSpeech) }
        clock.addAndGet(3_000)
        assertTrue("the result is still pending", states.value.dictation is DictationState.Listening)
        onMain { checkNotNull(engine.onEvent)(DictationEvent.Final("twelve and a half seconds")) }

        val entry = await(history) { it.isNotEmpty() }.single()
        assertEquals(12.5, checkNotNull(entry.durationSeconds), 1e-9)
    }

    @Test
    fun testCloudSession_recordsCaptureTimeWithoutPausesOrTheUpload() {
        startCloud()
        clock.addAndGet(4_000)
        onMain { controller.pause() }
        clock.addAndGet(9_000)
        onMain { controller.resume() }
        clock.addAndGet(2_000)
        onMain { controller.stop() }
        clock.addAndGet(30_000)
        await(states) { it.dictation is DictationState.Done }

        val entry = await(history) { it.isNotEmpty() }.single()
        assertEquals(6.0, checkNotNull(entry.durationSeconds), 1e-9)
    }

    @Test
    fun testCloudSession_playsStartOverSilencedAudio_andStopOnlyAfterTheMicrophoneStops() {
        val rec = startCloud()
        assertEquals(listOf(RecordingCue.Start to 0), cues.toList())
        assertEquals(CUE_MS, rec.mutedFor)

        onMain { controller.stop() }
        await(states) { it.dictation is DictationState.Done }

        assertEquals(listOf(RecordingCue.Start to 0, RecordingCue.Stop to 1), cues.toList())
    }

    @Test
    fun testCancelledCloudSession_playsNoStopCue() {
        startCloud()

        onMain { controller.cancel() }
        await(states) { it.dictation == DictationState.Idle && !it.releasingMicrophone }

        assertEquals(listOf(RecordingCue.Start), cues.map { it.first })
    }

    @Test
    fun testRecognizerSession_playsStartWhenListening_andStopWhenItEnds_butNotOnFailure() {
        onMain { controller.start(SessionPlan.Recognizer(RecognitionMode.SpeechService, "en-GB")) }
        assertTrue("no cue before the recogniser is ready", cues.isEmpty())
        onMain { checkNotNull(engine.onEvent)(DictationEvent.Ready) }
        onMain { controller.stop() }
        onMain { checkNotNull(engine.onEvent)(DictationEvent.Final("done")) }
        assertEquals(
            "the final after a stop plays no second Stop",
            listOf(RecordingCue.Start, RecordingCue.Stop),
            cues.map { it.first },
        )

        cues.clear()
        onMain { controller.start(SessionPlan.Recognizer(RecognitionMode.SpeechService, "en-GB")) }
        onMain { checkNotNull(engine.onEvent)(DictationEvent.Partial("hello")) }
        onMain { checkNotNull(engine.onEvent)(DictationEvent.Final("hello")) }
        assertEquals("a recogniser that ends after a pause plays Stop", RecordingCue.Stop, cues.last().first)

        cues.clear()
        onMain { controller.start(SessionPlan.Recognizer(RecognitionMode.SpeechService, "en-GB")) }
        onMain { checkNotNull(engine.onEvent)(DictationEvent.Ready) }
        onMain { checkNotNull(engine.onEvent)(DictationEvent.Error(DictationFailure.Network)) }
        assertEquals(listOf(RecordingCue.Start), cues.map { it.first })
    }

    @Test
    fun testCancelWhileTheRecorderStopStalls_holdsTheMicrophoneUntilItReallyStops() {
        val gate = CountDownLatch(1)
        recorders.stopGate = gate
        val rec = startCloud()

        onMain { controller.cancel() }
        ViewModelHarness.await(rec.stopEntered)
        assertEquals(SessionState(DictationState.Idle, releasingMicrophone = true), states.value)
        assertEquals(1, holds(SystemResourceKind.Microphone).size)

        gate.countDown()
        await(states) { !it.releasingMicrophone }
        assertTrue(holds(SystemResourceKind.Microphone).isEmpty())
        assertFalse(rec.file.exists())
        assertEquals(1, rec.stops)
    }

    @Test
    fun testReleasingTheMicrophoneFromSettings_cancelsTheCaptureAndKeepsItsAudio() {
        keepAudio = true
        val rec = startCloud()
        val hold = holds(SystemResourceKind.Microphone).single()
        clock.addAndGet(3_000)

        onMain { resources.release(hold.id) }

        val kept = await(history) { it.isNotEmpty() }.single()
        assertEquals(HistoryStatus.Cancelled, kept.status)
        assertEquals(3.0, checkNotNull(kept.durationSeconds), 1e-9)
        assertTrue(File(checkNotNull(kept.audioPath)).exists())
        assertEquals(DictationState.Idle, states.value.dictation)
        assertEquals(1, rec.stops)
        assertTrue(holds(SystemResourceKind.Microphone).isEmpty())
    }

    @Test
    fun testReleasingTheUploadFromSettings_isACancelThatKeepsTheRecording() {
        keepAudio = true
        val entered = CountDownLatch(1)
        cloud.onTranscribe = { call ->
            entered.countDown()
            while (!call.released) Thread.sleep(5)
            throw RequestReleasedException()
        }
        startCloud()
        onMain { controller.stop() }
        ViewModelHarness.await(entered)
        assertTrue("the microphone is free during the upload", holds(SystemResourceKind.Microphone).isEmpty())

        resources.release(holds(SystemResourceKind.ProviderConnection).single().id)

        await(states) { it.dictation == DictationState.Idle }
        val kept = await(history) { it.isNotEmpty() }.single()
        assertEquals(HistoryStatus.Cancelled, kept.status)
        assertEquals(CloudCatalog.defaultTranscriptionModel.catalogId, kept.model)
        assertTrue(File(checkNotNull(kept.audioPath)).exists())
        assertTrue(holds(SystemResourceKind.ProviderConnection).isEmpty())
    }

    @Test
    fun testSpokenFormatting_onlyFormatsFinalSpeechBeforeCorrectionsAndCleanup() {
        formatting = SpokenFormatting(true, DictationStylePreset.Casual)
        rules = listOf(CorrectionRule("New Line", listOf("publisher")))
        cleanup = CloudCatalog.cleanupModels.first()
        cloud.onCleanup = { "Published by New Line." }
        onMain { controller.start(SessionPlan.Recognizer(RecognitionMode.SpeechService, "en-GB")) }
        formatting = SpokenFormatting(enabled = false)
        val speech = "hello comma publisher full stop"
        onMain { checkNotNull(engine.onEvent)(DictationEvent.Partial(speech)) }
        assertEquals(speech, (states.value.dictation as DictationState.Listening).partial)
        onMain { checkNotNull(engine.onEvent)(DictationEvent.Final(speech)) }
        await(states) { it.cleanup == CleanupStatus.Applied }
        assertEquals("Hello, New Line", cloud.cleanups.single())
        assertEquals("Hello, New Line", states.value.originalTranscript)
        assertEquals("Published by New Line.", await(history) { it.firstOrNull()?.cleanedUp == true }.single().text)
    }

    @Test
    fun testSpokenFormatting_leavesSharedAudioLiteral() {
        formatting = SpokenFormatting(enabled = true)
        val speech = "Speaker 1: hello comma world\nSpeaker 2: new line"
        onMain { controller.start(SessionPlan.Recognizer(RecognitionMode.SpeechService, "en-GB")) }
        onMain { controller.cancel() }
        cloud.onTranscribe = { speech }
        onMain {
            controller.transcribeSharedAudio(CloudCatalog.defaultTranscriptionModel, "en-GB") { file ->
                file.writeBytes(byteArrayOf(1))
                SharedAudio.Format("mp3", "audio/mpeg")
            }
        }
        assertEquals(speech, await(history) { it.isNotEmpty() }.single().text)
    }

    @Test
    fun testPersonalCorrections_fixEveryFinalAndBiasTheCloudModel() {
        rules = listOf(CorrectionRule("Kubernetes", listOf("cooper netties")))
        onMain { controller.start(SessionPlan.Recognizer(RecognitionMode.SpeechService, "en-GB")) }
        onMain { checkNotNull(engine.onEvent)(DictationEvent.Final("ship Cooper Netties")) }
        assertEquals(DictationState.Done(RecognitionMode.SpeechService, "ship Kubernetes"), states.value.dictation)
        await(history) { it.isNotEmpty() }

        cloud.onTranscribe = { "cooper netties works" }
        startCloud()
        onMain { controller.stop() }
        await(states) { it.dictation.text() == "Kubernetes works" }
        assertEquals(listOf("Kubernetes"), cloud.transcriptions.single().vocabulary)
    }

    @Test
    fun testCleanupThatRestoresAMisheardWord_isCorrectedAgain() {
        rules = listOf(CorrectionRule("Kubernetes", listOf("cooper netties")))
        cleanup = CloudCatalog.cleanupModels.first()
        cloud.onCleanup = { "Ship Cooper Netties." }
        onMain { controller.start(SessionPlan.Recognizer(RecognitionMode.SpeechService, "en-GB")) }
        onMain { checkNotNull(engine.onEvent)(DictationEvent.Final("ship cooper netties")) }
        await(states) { it.cleanup == CleanupStatus.Applied }
        assertEquals("ship Kubernetes", cloud.cleanups.single())
        assertEquals("Ship Kubernetes.", states.value.dictation.text())
        assertFalse(states.value.cleanupOnDevice)
    }

    @Test
    fun testDownloadedCleanupModel_cleansUpOnThePhone_insteadOfTheCloudModel() {
        rules = listOf(CorrectionRule("Kubernetes", listOf("cooper netties")))
        cleanup = CloudCatalog.cleanupModels.first()
        localCleanupId = CLEANUP_MODEL
        downloadedModels[CLEANUP_MODEL] = folder.newFile("model.gguf")
        localCleaner.reply = { "Ship Cooper Netties." }
        onMain { controller.start(SessionPlan.Recognizer(RecognitionMode.SpeechService, "en-GB")) }
        onMain { checkNotNull(engine.onEvent)(DictationEvent.Final("ship cooper netties")) }

        await(states) { it.cleanup == CleanupStatus.Applied }
        assertEquals("Ship Kubernetes.", states.value.dictation.text())
        assertEquals("ship Kubernetes", states.value.originalTranscript)
        assertTrue(localCleaner.calls.single().user.contains("ship Kubernetes"))
        assertTrue("No cloud request is made", cloud.cleanups.isEmpty())
        assertTrue("The note says the cleanup ran on this phone", states.value.cleanupOnDevice)
    }

    @Test
    fun testDownloadedCleanupFailure_keepsTheOriginal_withNoCloudFallback() {
        cleanup = CloudCatalog.cleanupModels.first()
        localCleanupId = CLEANUP_MODEL
        localCleaner.reply = { "Never used: the model is not downloaded." }
        onMain { controller.start(SessionPlan.Recognizer(RecognitionMode.SpeechService, "en-GB")) }
        onMain { checkNotNull(engine.onEvent)(DictationEvent.Final("ship it")) }

        await(states) { it.cleanup == CleanupStatus.Failed }
        assertEquals("ship it", states.value.dictation.text())
        assertTrue(localCleaner.calls.isEmpty())
        assertTrue(cloud.cleanups.isEmpty())
    }

    @Test
    fun testDownloadedCleanup_skipsEmptyText_withoutLoadingTheModel() {
        localCleanupId = CLEANUP_MODEL
        downloadedModels[CLEANUP_MODEL] = folder.newFile("model.gguf")
        onMain { controller.start(SessionPlan.Recognizer(RecognitionMode.SpeechService, "en-GB")) }
        onMain { checkNotNull(engine.onEvent)(DictationEvent.Final("[BLANK_AUDIO]")) }

        assertEquals(CleanupStatus.None, onMain { states.value.cleanup })
        assertTrue(localCleaner.calls.isEmpty())
    }

    @Test
    fun testOnDeviceCleanup_runsOnThePhoneAndNeverCallsTheCloud() {
        cleanup = CloudCatalog.geminiNano
        nano.reply = GeminiNanoReply("Ship it.", truncated = false)
        onMain { controller.start(SessionPlan.Recognizer(RecognitionMode.SpeechService, "en-GB")) }
        onMain { checkNotNull(engine.onEvent)(DictationEvent.Final("ship it")) }

        val state = await(states) { it.cleanup == CleanupStatus.Applied }
        assertTrue(state.cleanupOnDevice)
        assertEquals("Ship it.", state.dictation.text())
        assertTrue(cloud.cleanups.isEmpty())
    }

    @Test
    fun testOnDeviceCleanupFailure_keepsTheOriginalAndSaysWhyWithoutACloudFallback() {
        cleanup = CloudCatalog.geminiNano
        nanoInFront = false
        onMain { controller.start(SessionPlan.Recognizer(RecognitionMode.SpeechService, "en-GB")) }
        onMain { checkNotNull(engine.onEvent)(DictationEvent.Final("ship it")) }

        val state = await(states) { it.cleanup == CleanupStatus.Failed }
        assertEquals(GeminiNanoFailure.NotInForeground, state.cleanupFailure)
        assertEquals("ship it", state.dictation.text())
        assertTrue(cloud.cleanups.isEmpty())
        assertEquals(0, nano.generated)
    }

    @Test
    fun testDownloadedPlan_transcribesTheRecordingOnThePhone_andNeverUploadsIt() {
        val model = folder.newFile("ggml-base.bin")
        downloadedModels[BASE_MODEL] = model
        onMain { controller.start(SessionPlan.Local(BASE_MODEL, "fr-FR")) }
        await(states) { it.dictation is DictationState.Listening }
        val microphone = holds(SystemResourceKind.Microphone).single()
        assertEquals("Recording audio for a downloaded model on this phone", microphone.reason)

        onMain { controller.stop() }

        val done = await(states) { it.dictation is DictationState.Done }.dictation
        assertEquals(DictationState.Done(RecognitionMode.Downloaded, "local words"), done)
        val call = localTranscriber.calls.single()
        assertEquals(model, call.model)
        assertEquals("fr-FR", call.languageTag)
        assertTrue("a downloaded model never falls back to the cloud", cloud.transcriptions.isEmpty())
        val entry = await(history) { it.isNotEmpty() }.single()
        assertEquals(RecognitionMode.Downloaded.name, entry.mode)
        assertEquals(BASE_MODEL, entry.model)
        assertFalse("the recording is deleted after a successful transcription", recorders.last.file.exists())
    }

    @Test
    fun testDownloadedPlan_stopsOnSilenceAndTranscribesLocally() {
        silenceSettings = SilenceSettings(enabled = true, durationSeconds = 1.0)
        downloadedModels[BASE_MODEL] = folder.newFile("ggml-base.bin")
        onMain { controller.start(SessionPlan.Local(BASE_MODEL, "fr-FR")) }
        await(states) { it.dictation is DictationState.Listening }
        val recorder = recorders.last
        recorder.onLevel(CaptureLevel(0f, 0.6, 0.1))
        recorder.onLevel(CaptureLevel(0f, 0.01, 0.2))
        recorder.onLevel(CaptureLevel(0f, 0.01, 1.3))

        val done = await(states) { it.dictation is DictationState.Done }.dictation
        assertEquals(DictationState.Done(RecognitionMode.Downloaded, "local words"), done)
        assertEquals(1, recorder.stops)
        assertEquals(1, localTranscriber.calls.size)
        assertTrue(cloud.transcriptions.isEmpty())
    }

    @Test
    fun testDownloadedPlan_withAMissingModel_failsVisiblyAndKeepsTheRecordingInHistory() {
        onMain { controller.start(SessionPlan.Local(BASE_MODEL, "en-GB")) }
        await(states) { it.dictation is DictationState.Listening }

        onMain { controller.stop() }

        val failed = await(states) { it.dictation is DictationState.Failed }.dictation as DictationState.Failed
        assertEquals(RecognitionMode.Downloaded, failed.mode)
        assertEquals(DictationFailure.ModelMissing, failed.failure)
        assertTrue(localTranscriber.calls.isEmpty())
        assertTrue("nothing is substituted for the missing model", cloud.transcriptions.isEmpty())
        assertTrue(engine.started.isEmpty())
        val entry = await(history) { it.isNotEmpty() }.single()
        assertEquals(HistoryStatus.Failed, entry.status)
        assertEquals(BASE_MODEL, entry.model)
        assertTrue("the recording is kept for a retry", File(checkNotNull(entry.audioPath)).exists())
    }

    @Test
    fun testDownloadedPlan_whoseModelWillNotLoad_keepsTheRecordingInHistory() {
        downloadedModels[BASE_MODEL] = folder.newFile("ggml-base.bin")
        localTranscriber.onTranscribe = {
            throw LocalTranscriptionException(DictationFailure.ModelCorrupt, "Model did not load")
        }
        onMain { controller.start(SessionPlan.Local(BASE_MODEL, "en-GB")) }
        await(states) { it.dictation is DictationState.Listening }

        onMain { controller.stop() }

        val failed = await(states) { it.dictation is DictationState.Failed }.dictation as DictationState.Failed
        assertEquals(DictationFailure.ModelCorrupt, failed.failure)
        val entry = await(history) { it.isNotEmpty() }.single()
        assertTrue(File(checkNotNull(entry.audioPath)).exists())
    }

    @Test
    fun testDownloadedPlan_thatHearsNothing_failsAsNoSpeechAndKeepsTheRecordingInHistory() {
        downloadedModels[BASE_MODEL] = folder.newFile("ggml-base.bin")
        localTranscriber.onTranscribe = { "  " }
        onMain { controller.start(SessionPlan.Local(BASE_MODEL, "en-GB")) }
        await(states) { it.dictation is DictationState.Listening }

        onMain { controller.stop() }

        val failed = await(states) { it.dictation is DictationState.Failed }.dictation as DictationState.Failed
        assertEquals(DictationFailure.NoSpeech, failed.failure)
        val entry = await(history) { it.isNotEmpty() }.single()
        assertTrue("the recording is kept for a retry", File(checkNotNull(entry.audioPath)).exists())
    }

    private fun startLive(provider: CloudProvider, awaitListening: Boolean = true): FakeLiveClient {
        val model = CloudCatalog.liveTranscriptionModels.first { it.provider == provider }
        onMain { controller.start(SessionPlan.Cloud(model, "en-GB")) }
        if (awaitListening) await(states) { it.dictation is DictationState.Listening }
        return live.last
    }

    @Test
    fun testRevisionReplay_keepsTheVisibleDraftInFailedHistory() {
        val client = startLive(CloudProvider.OpenAI)
        ViewModelHarness.await(client.connected)
        val steps = JSONArray(RepoSources.transcriptRevisions())
        repeat(steps.length()) { index ->
            val step = steps.getJSONObject(index)
            val text = step.getString("text")
            val visible = step.getString("visible")
            when (step.getString("event")) {
                "erase" -> client.listener.onRetraction()
                "failure" -> {
                    client.listener.onEnd(LiveOutcome.Failed(DictationFailure.Network, text))
                    val failed = await(states) { it.dictation is DictationState.Failed }.dictation as DictationState.Failed
                    assertEquals(visible, failed.unfinishedText)
                    assertEquals(visible, await(history) { it.isNotEmpty() }.single().text)
                    return@repeat
                }
                else -> client.listener.onPartial(text)
            }
            onMain { assertEquals(visible, (states.value.dictation as DictationState.Listening).partial) }
        }
    }

    @Test
    fun testLiveModel_streamsCaptureShowsPartialsAndFinishesWithoutAnUpload() {
        rules = listOf(CorrectionRule("Kubernetes", listOf("cooper netties")))
        val client = startLive(CloudProvider.OpenAI)
        ViewModelHarness.await(client.connected)
        assertEquals("sk-test", client.key)
        assertEquals(listOf("Kubernetes"), client.words)

        checkNotNull(recorders.last.sink)(byteArrayOf(1, 2))
        assertEquals(listOf(listOf<Byte>(1, 2)), client.appended.map { it.toList() })
        client.listener.onPartial("hello")
        await(states) { (it.dictation as? DictationState.Listening)?.partial == "hello" }

        onMain { controller.stop() }
        ViewModelHarness.await(client.finished)
        assertEquals(
            "a live session plays Stop once the microphone has stopped",
            listOf(RecordingCue.Start to 0, RecordingCue.Stop to 1),
            cues.toList(),
        )
        client.listener.onEnd(LiveOutcome.Completed("hello cooper netties"))

        val done = await(states) { it.dictation is DictationState.Done }.dictation
        assertEquals(DictationState.Done(RecognitionMode.Cloud, "hello Kubernetes"), done)
        assertTrue("a live session never falls back to an upload", cloud.transcriptions.isEmpty())
        assertEquals(client.model.catalogId, await(history) { it.isNotEmpty() }.single().model)
        assertFalse(recorders.last.file.exists())
    }

    @Test
    fun testClosingWhileALiveFinishIsPending_keepsTheRecordingForRecovery() {
        val client = startLive(CloudProvider.OpenAI)
        ViewModelHarness.await(client.connected)
        onMain { controller.stop() }
        ViewModelHarness.await(client.finished)
        val file = recorders.last.file

        onMain { controller.close() }
        runBlocking { scope.coroutineContext.job.cancelAndJoin() }

        assertTrue("the unsettled stream's audio is kept", file.exists())
        assertEquals(listOf(file), capture.recoverable())
    }

    @Test
    fun testLiveFailureWhileRecording_keepsTheHeardTextAndReleasesTheMicrophone() {
        val client = startLive(CloudProvider.OpenAI)
        ViewModelHarness.await(client.connected)

        client.listener.onEnd(LiveOutcome.Failed(DictationFailure.Network, "half a sentence"))

        val failed = await(states) { it.dictation is DictationState.Failed }.dictation
        assertEquals(DictationState.Failed(RecognitionMode.Cloud, DictationFailure.Network, "half a sentence"), failed)
        await(states) { !it.releasingMicrophone }
        assertTrue(holds(SystemResourceKind.Microphone).isEmpty())
        assertTrue(client.cancelled)
        assertTrue(cloud.transcriptions.isEmpty())
        assertEquals(HistoryStatus.Failed, await(history) { it.isNotEmpty() }.single().status)
    }

    @Test
    fun testLiveFailureWhileRecording_clearsProvisionalTextWhenNothingIsRecoverable() {
        assertLiveOutcomeClearsPartial(LiveOutcome.Failed(DictationFailure.Network, ""), stopping = false)
    }

    @Test
    fun testLiveFailureDuringStop_clearsProvisionalTextWhenNothingIsRecoverable() {
        assertLiveOutcomeClearsPartial(LiveOutcome.Failed(DictationFailure.Network, ""), stopping = true)
    }

    @Test
    fun testLiveEmptyFinal_doesNotSaveAnEarlierInterimToHistory() {
        assertLiveOutcomeClearsPartial(LiveOutcome.Completed(""), stopping = true)
    }

    private fun assertLiveOutcomeClearsPartial(outcome: LiveOutcome, stopping: Boolean) {
        val client = startLive(CloudProvider.OpenAI)
        ViewModelHarness.await(client.connected)
        client.listener.onPartial("tentative")
        await(states) { (it.dictation as? DictationState.Listening)?.partial == "tentative" }
        if (stopping) {
            onMain { controller.stop() }
            ViewModelHarness.await(client.finished)
        }
        client.listener.onEnd(outcome)
        val failed = await(states) { it.dictation is DictationState.Failed }.dictation as DictationState.Failed
        assertEquals("", failed.unfinishedText)
        val entry = await(history) { it.isNotEmpty() }.single()
        assertEquals(HistoryStatus.Failed, entry.status)
        assertEquals("", entry.text)
    }

    @Test
    fun testLiveModelWithoutAKey_failsAtOnceWithoutConnecting() {
        // The key read is quick, so the session may already have failed by the time Listening is checked.
        val client = startLive(CloudProvider.Deepgram, awaitListening = false)

        val failed = await(states) { it.dictation is DictationState.Failed }.dictation
        assertEquals(DictationState.Failed(RecognitionMode.Cloud, DictationFailure.MissingKey, ""), failed)
        assertNull(client.key)
        assertTrue(client.cancelled)
    }

    @Test
    fun testCancellingALiveSession_cancelsTheStream() {
        val client = startLive(CloudProvider.OpenAI)

        onMain { controller.cancel() }

        assertEquals(DictationState.Idle, states.value.dictation)
        assertTrue(client.cancelled)
    }

    @Test
    fun testSharedAudioWithALiveModel_failsRatherThanSubstitutingABatchModel() {
        val model = CloudCatalog.liveTranscriptionModels.first { it.provider == CloudProvider.OpenAI }

        onMain { controller.transcribeSharedAudio(model, "en-GB") { SharedAudio.Format("mp3", "audio/mpeg") } }

        val failed = await(states) { it.dictation is DictationState.Failed }.dictation
        assertEquals(DictationState.Failed(RecognitionMode.Cloud, DictationFailure.LiveOnlyModel, ""), failed)
        assertTrue(cloud.transcriptions.isEmpty())
    }

    private fun DictationState.text() = (this as? DictationState.Done)?.transcript

    private companion object {
        const val CUE_MS = 150L
        const val BASE_MODEL = "local/whisperkit/base"
        const val CLEANUP_MODEL = "local/post-processing/smollm2-360m-instruct-q4"
    }
}
