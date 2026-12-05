package com.justspeaktoit.android.cloud.live

import com.justspeaktoit.android.dictation.DictationFailure
import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import java.util.Base64
import org.junit.Test

class MistralLiveSessionTest {
    private val scheduler = ManualScheduler()
    private val sockets = FakeSockets()
    private val listener = RecordingListener()
    private val model = liveModel("mistral/voxtral-mini-transcribe-realtime-3-0-streaming")
    private val session = LiveTranscription.create(model, "fr-FR", listOf("example"), listener, scheduler, sockets)
    private val socket get() = sockets.last
    private val audio = pcm(100)

    private fun ready() {
        session.connect("test-key")
        socket.serverOpen()
        session.append(audio)
        assertTrue(socket.sent.isEmpty())
        socket.serverSends("""{"type":"session.created"}""")
    }

    @Test
    fun configuresOnceBeforeAudioAndReturnsTheAuthoritativeRevision() {
        ready()
        assertTrue(socket.request.url.endsWith("model=voxtral-mini-transcribe-realtime-3-0"))
        assertEquals("Bearer test-key", socket.request.headers["Authorization"])
        val config = JSONObject(socket.texts.first()).getJSONObject("session")
        assertEquals(480, config.getInt("target_streaming_delay_ms"))
        assertEquals(16_000, config.getJSONObject("audio_format").getInt("sample_rate"))
        assertFalse(config.has("language"))
        val append = JSONObject(socket.texts[1])
        assertEquals("input_audio.append", append.getString("type"))
        assertArrayEquals(audio, Base64.getDecoder().decode(append.getString("audio")))
        socket.serverSends("""{"type":"session.created"}""")
        assertEquals(2, socket.texts.size)

        socket.serverSends("""{"type":"transcription.text.delta","text":"oui"}""")
        socket.serverSends("""{"type":"transcription.text.delta","text":" oui"}""")
        assertEquals("oui oui", listener.partials.last())
        socket.queuedBytes = 4
        session.finish()
        assertEquals(2, socket.texts.size)
        socket.queuedBytes = 0
        scheduler.advanceBy(50)
        assertEquals("""{"type":"input_audio.end"}""", socket.texts.last())
        assertNull(listener.outcome)
        socket.serverSends("""{"type":"transcription.done","text":"Oui."}""")
        assertEquals(LiveOutcome.Completed("Oui."), listener.outcome)
    }

    @Test
    fun aDoneBeforeTheDrainedEndCannotConfirmTheSession() {
        ready()
        socket.serverSends("""{"type":"transcription.text.delta","text":"draft"}""")
        socket.queuedBytes = 8
        session.finish()
        socket.serverSends("""{"type":"transcription.done","text":"premature"}""")
        assertEquals(LiveOutcome.Failed(DictationFailure.Server, "draft"), listener.outcome)
    }

    @Test
    fun missingDonePreservesDeltasAsUnfinished() {
        ready()
        socket.serverSends("""{"type":"transcription.text.delta","text":"draft"}""")
        session.finish()
        scheduler.advanceBy(checkNotNull(model.live).finalizeBudgetMs + 1)
        assertEquals(LiveOutcome.Failed(DictationFailure.NetworkTimeout, "draft"), listener.outcome)
    }

    @Test
    fun audioOverflowBeforeReadyFailsWithoutDroppingTheBeginning() {
        session.connect("test-key")
        session.append(ByteArray(192_000))
        assertTrue(socket.sent.isEmpty())
        assertEquals(LiveOutcome.Failed(DictationFailure.NetworkTimeout, ""), listener.outcome)
    }
}
