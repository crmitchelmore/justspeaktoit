package com.justspeaktoit.android.cloud.live

import com.justspeaktoit.android.dictation.DictationFailure
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class GrokVoiceLiveSessionTest {
    private val sockets = FakeSockets()
    private val scheduler = ManualScheduler()
    private val listener = RecordingListener()
    private val session = LiveTranscription.create(liveModel("xai/grok-voice-3.0-streaming"),
        "en", listOf("unused"), listener, scheduler, sockets)
    private val socket get() = sockets.last

    private fun opened() {
        session.connect("test-key")
        socket.serverOpen()
    }

    @Test
    fun configuresOnlyInputCaptionsAndCompletesWithThePostCommitCaption() {
        opened()
        assertEquals("wss://api.x.ai/v1/realtime?model=grok-voice-3.0", socket.request.url)
        assertEquals("Bearer test-key", socket.request.headers["Authorization"])
        val config = JSONObject(socket.texts.single()).getJSONObject("session")
        assertTrue(config.isNull("turn_detection"))
        assertEquals("none", config.getJSONObject("reasoning").getString("effort"))
        val input = config.getJSONObject("audio").getJSONObject("input")
        assertEquals("grok-transcribe", input.getJSONObject("transcription").getString("model"))
        assertEquals(24_000, input.getJSONObject("format").getInt("rate"))
        session.append(pcm(100))
        assertEquals(1, socket.texts.size)
        socket.serverSends("""{"type":"session.updated"}""")
        assertEquals("input_audio_buffer.append", JSONObject(socket.texts.last()).getString("type"))
        socket.serverSends("""{"type":"conversation.item.input_audio_transcription.updated","transcript":"one"}""")
        socket.serverSends("""{"type":"conversation.item.input_audio_transcription.updated","transcript":"one two"}""")
        socket.serverSends("""{"type":"response.audio_transcript.delta","delta":"assistant output"}""")
        session.finish()
        assertEquals("input_audio_buffer.commit", JSONObject(socket.texts.last()).getString("type"))
        socket.serverSends("""{"type":"conversation.item.input_audio_transcription.completed","transcript":"One, two."}""")
        assertEquals(listOf("one", "one two", "One, two."), listener.partials)
        assertEquals(LiveOutcome.Completed("One, two."), listener.outcome)
        assertFalse(socket.texts.any { JSONObject(it).getString("type") == "response.create" })
    }

    @Test
    fun spontaneousAssistantResponseEndsRecordingWithInputRecovery() {
        opened()
        socket.serverSends("""{"type":"session.updated"}""")
        session.append(pcm(20))
        socket.serverSends("""{"type":"conversation.item.input_audio_transcription.updated","transcript":"heard"}""")
        socket.serverSends("""{"type":"response.created","response":{"text":"ignored"}}""")
        assertEquals(LiveOutcome.Failed(DictationFailure.Server, "heard"), listener.outcome)
    }

    @Test
    fun incompleteCommitKeepsCaptionsAtTheDeadline() {
        opened()
        socket.serverSends("""{"type":"session.updated"}""")
        session.append(pcm(20))
        socket.serverSends("""{"type":"conversation.item.input_audio_transcription.updated","transcript":"heard"}""")
        session.finish()
        scheduler.advanceBy(5_001)
        assertEquals(LiveOutcome.Failed(DictationFailure.NetworkTimeout, "heard"), listener.outcome)
    }
}
