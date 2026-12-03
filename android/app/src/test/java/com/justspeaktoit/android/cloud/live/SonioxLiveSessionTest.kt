package com.justspeaktoit.android.cloud.live

import com.justspeaktoit.android.dictation.DictationFailure
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class SonioxLiveSessionTest {
    private val scheduler = ManualScheduler()
    private val sockets = FakeSockets()
    private val listener = RecordingListener()
    private val session = LiveTranscription.create(
        liveModel("soniox/stt-rt-v6-streaming"), "fr-FR", listOf(" Speak ", "speak"), listener, scheduler, sockets,
    )
    private val socket get() = sockets.last

    private fun open() {
        session.connect("unit-test-key")
        session.append(pcm(100))
        assertTrue(socket.sent.isEmpty())
        socket.serverOpen()
    }

    @Test
    fun configurationPrecedesAudioAndMarkersNeverDoubleOrFinishText() {
        open()
        val configuration = JSONObject(socket.sent.first() as String)
        assertEquals(mapOf("Authorization" to "Bearer unit-test-key"), socket.request.headers)
        assertFalse(socket.request.url.contains("unit-test-key"))
        assertFalse(configuration.has("api_key"))
        assertFalse(configuration.toString().contains("unit-test-key"))
        assertEquals("stt-rt-v6", configuration.getString("model"))
        assertEquals("pcm_s16le", configuration.getString("audio_format"))
        assertEquals("fr", configuration.getJSONArray("language_hints").getString(0))
        val terms = configuration.getJSONObject("context").getJSONArray("terms")
        assertEquals(1, terms.length())
        assertEquals("Speak", terms.getString(0))
        assertTrue(socket.sent[1] is ByteArray)

        socket.serverSends("""{"tokens":[{"text":"Oui","is_final":true},{"text":" non"}]}""")
        socket.serverSends("""{"tokens":[{"text":" oui","is_final":true},{"text":"<end>","is_final":true}]}""")
        assertEquals(listOf("Oui non", "Oui oui"), listener.partials)
        session.finish()
        assertEquals(listOf("""{"type":"finalize"}""", ""), socket.sent.takeLast(2))
        socket.serverSends("""{"tokens":[{"text":"<fin>","is_final":true}]}""")
        assertNull(listener.outcome)
        socket.serverSends("""{"finished":true}""")
        assertEquals(LiveOutcome.Completed("Oui oui"), listener.outcome)
    }

    @Test
    fun closeBeforeFinishedKeepsConfirmedTextOnly() {
        open()
        socket.serverSends("""{"tokens":[{"text":"A","is_final":true},{"text":" tentative"}]}""")
        session.finish()
        socket.serverCloses()
        assertEquals("A", (listener.outcome as LiveOutcome.Failed).recoveredText)
    }

    @Test
    fun missingFinishedAtTheDeadlineFails() {
        open()
        session.finish()
        scheduler.advanceBy(10_000)
        assertTrue(listener.outcome is LiveOutcome.Failed)
    }

    @Test
    fun temporaryKeysAuthenticateOnlyTheUpgrade() {
        for (key in listOf("temp:dummy-legacy", "snx_temp_dummy-current")) {
            val attempt = LiveTranscription.create(
                liveModel("soniox/stt-rt-v6-streaming"), "en-US", emptyList(), RecordingListener(), ManualScheduler(), sockets,
            )
            attempt.connect(key)
            socket.serverOpen()
            assertEquals(mapOf("Authorization" to "Bearer $key"), socket.request.headers)
            assertEquals("wss://stt-rt.soniox.com/transcribe-websocket", socket.request.url)
            val frame = socket.texts.single()
            assertFalse(JSONObject(frame).has("api_key"))
            assertFalse(frame.contains(key))
            attempt.cancel()
        }
    }

    @Test
    fun refusalQueuedBehindFailedConfigurationWinsWithoutSendingAudio() {
        session.connect("unit-test-key")
        session.append(pcm(100))
        socket.accepts = false
        socket.serverOpen()
        assertNull(listener.outcome)
        socket.serverSends("""{"error_code":429,"error_message":"private server text","request_id":"private"}""")
        scheduler.advanceBy(10_000)
        assertEquals(listOf(LiveOutcome.Failed(DictationFailure.TooManyRequests, "")), listener.outcomes)
        assertTrue(socket.sent.isEmpty())
    }

    @Test
    fun failedConfigurationCannotTurnIntoSuccessOrWaitIndefinitely() {
        for (frame in listOf(null, """{"finished":true}""")) {
            val clock = ManualScheduler()
            val events = RecordingListener()
            val attempt = LiveTranscription.create(
                liveModel("soniox/stt-rt-v6-streaming"), "en-US", emptyList(), events, clock, sockets,
            )
            attempt.connect("unit-test-key")
            socket.accepts = false
            socket.serverOpen()
            if (frame != null) socket.serverSends(frame)
            clock.advanceBy(5_000)
            assertEquals(listOf(LiveOutcome.Failed(DictationFailure.Network, "")), events.outcomes)
        }
    }

    @Test
    fun refusedCredentialsEndTheSession() {
        open()
        socket.serverSends("""{"error_code":401,"error_message":"unauthorized"}""")
        assertEquals(DictationFailure.InvalidKey, (listener.outcome as LiveOutcome.Failed).failure)
    }
}
