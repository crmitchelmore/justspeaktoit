package com.justspeaktoit.android.cloud.live

import com.justspeaktoit.android.dictation.DictationFailure
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class AzureLiveSessionTest {
    private val sockets = FakeSockets()
    private val scheduler = ManualScheduler()
    private val listener = RecordingListener()
    private val socket get() = sockets.last
    private fun session(name: String = "azure-speech-streaming", endpoint: String = "https://example.cognitiveservices.azure.com") =
        LiveTranscription.create(liveModel("azure/$name"), "en-GB", emptyList(), listener, scheduler, sockets, { endpoint })
    private fun type(name: String) = socket.serverSends(JSONObject().put("type", name).toString())
    private fun item(id: String, type: String, field: String, text: String) =
        socket.serverSends(JSONObject().put("type", "conversation.item.input_audio_transcription.$type")
            .put("item_id", id).put(field, text).toString())

    @Test
    fun voiceLiveWaitsForConfigurationCommitBarrierAndEveryAnnouncedItem() {
        val session = session()
        session.connect("key:eastus")
        assertEquals("key", socket.request.headers["api-key"])
        assertFalse(socket.request.allowRedirects)
        assertTrue(socket.request.url.startsWith("wss://example.cognitiveservices.azure.com/voice-live/realtime?"))
        session.append(pcm(100))
        socket.serverOpen()
        val setup = JSONObject(socket.texts.single()).getJSONObject("session")
        assertFalse(setup.getJSONObject("turn_detection").getBoolean("create_response"))
        assertEquals("azure-speech", setup.getJSONObject("input_audio_transcription").getString("model"))
        type("session.created")
        assertEquals(1, socket.texts.size)
        type("session.updated")
        assertEquals("input_audio_buffer.append", JSONObject(socket.texts.last()).getString("type"))
        socket.serverSends("""{"type":"input_audio_buffer.committed","item_id":"first"}""")
        item("first", "delta", "delta", "He")
        item("first", "intermediate", "intermediate", "llo")
        item("first", "intermediate", "intermediate", "llo!")
        session.finish()
        assertEquals(listOf("input_audio_buffer.commit", "session.update"), socket.texts.takeLast(2).map { JSONObject(it).getString("type") })
        socket.serverSends("""{"type":"input_audio_buffer.committed","item_id":"second"}""")
        item("second", "completed", "transcript", "world")
        type("session.updated")
        assertNull(listener.outcome)
        item("first", "completed", "transcript", "Hello")
        assertEquals(LiveOutcome.Completed("Hello world"), listener.outcome)
    }

    @Test
    fun dedicatedMaiUsesOneIntervalAndRequiresARealFinalAfterStop() {
        val session = session("mai-transcribe-2-streaming")
        session.connect("key:westus")
        assertEquals("wss://example.services.ai.azure.com/mai/v1/realtime?intent=transcription", socket.request.url)
        socket.serverOpen()
        val input = JSONObject(socket.texts.single()).getJSONObject("session").getJSONObject("audio").getJSONObject("input")
        assertTrue(input.isNull("turn_detection"))
        assertEquals("mai-transcribe-2-streaming", input.getJSONObject("transcription").getString("model"))
        type("session.updated")
        session.append(pcm(60))
        socket.serverSends("""{"type":"conversation.item.input_audio_transcription.delta","delta":"heard"}""")
        session.finish()
        assertEquals("input_audio_buffer.commit", JSONObject(socket.texts.last()).getString("type"))
        type("input_audio_buffer.committed")
        type("conversation.item.input_audio_transcription.completed")
        assertNull(listener.outcome)
        socket.serverSends("""{"type":"conversation.item.input_audio_transcription.completed","transcript":"Heard."}""")
        assertEquals(LiveOutcome.Completed("Heard."), listener.outcome)
    }

    @Test
    fun emptyCommitAcknowledgesOnlyThisVoiceLiveCommit() {
        val session = session("mai-transcribe-streaming")
        session.connect("key:eastus")
        socket.serverOpen()
        assertEquals("mai-transcribe", JSONObject(socket.texts.single()).getJSONObject("session")
            .getJSONObject("input_audio_transcription").getString("model"))
        type("session.updated")
        session.append(pcm(20))
        item("one", "completed", "transcript", "Earlier")
        session.finish()
        val commit = JSONObject(socket.texts[socket.texts.size - 2]).getString("event_id")
        socket.serverSends("""{"type":"error","error":{"event_id":"$commit","code":"input_audio_buffer_commit_empty"}}""")
        assertNull(listener.outcome)
        type("session.updated")
        assertEquals(LiveOutcome.Completed("Earlier"), listener.outcome)
    }

    @Test
    fun requiresAnExplicitResourceAndNeverFallsBackToRegionalBatchOrigin() {
        session(endpoint = "").connect("key:eastus")
        assertTrue(sockets.opened.isEmpty())
        assertEquals(LiveOutcome.Failed(DictationFailure.InvalidKey, ""), listener.outcome)
    }

    @Test
    fun missingConfigurationAfterStopFailsWithinReadinessAllowance() {
        val session = session()
        session.connect("key:eastus")
        session.append(pcm(50))
        session.finish()
        scheduler.advanceBy(2_001)
        assertEquals(LiveOutcome.Failed(DictationFailure.NetworkTimeout, ""), listener.outcome)
    }

    @Test
    fun unexpectedCloseAfterCommitRetainsInputOnly() {
        val session = session()
        session.connect("key:eastus")
        socket.serverOpen()
        type("session.updated")
        session.append(pcm(20))
        item("one", "delta", "delta", "heard")
        socket.serverSends("""{"type":"response.audio_transcript.delta","delta":"assistant"}""")
        session.finish()
        socket.serverCloses()
        assertEquals(LiveOutcome.Failed(DictationFailure.Network, "heard"), listener.outcome)
    }
}
