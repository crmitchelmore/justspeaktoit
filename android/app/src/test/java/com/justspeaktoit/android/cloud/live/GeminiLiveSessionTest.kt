package com.justspeaktoit.android.cloud.live

import com.justspeaktoit.android.dictation.DictationFailure
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class GeminiLiveSessionTest {
    private val sockets = FakeSockets()
    private val scheduler = ManualScheduler()
    private val listener = RecordingListener()
    private val session = LiveTranscription.create(liveModel("google/gemini-3.5-transcribe-live"),
        "en_GB", listOf("  ", "Briar"), listener, scheduler, sockets)
    private fun FakeSocket.ready() {
        serverOpen()
        serverSends("""{"setupComplete":{}}""")
    }

    @Test
    fun sendsVerbatimInputOnlyAndKeepsRepeatedDictatedSegments() {
        session.connect("test-key")
        val socket = sockets.last
        assertTrue(socket.request.url.endsWith("key=test-key"))
        assertFalse(socket.request.toString().contains("test-key"))
        session.append(byteArrayOf(1, 2))
        socket.serverOpen()
        val setup = JSONObject(socket.texts.single()).getJSONObject("setup")
        assertTrue(setup.getJSONObject("realtimeInputConfig").getJSONObject("automaticActivityDetection").getBoolean("disabled"))
        val input = setup.getJSONObject("inputAudioTranscription")
        assertEquals("models/gemini-3.5-transcribe-live", setup.getString("model"))
        assertEquals("VERBATIM", input.getString("mode"))
        assertEquals("en-GB", input.getJSONArray("languageCodes").getString(0))
        assertEquals("Briar", input.getJSONArray("customVocabulary").getString(0))
        assertFalse(setup.has("outputAudioTranscription"))
        socket.serverSends("""{"setupComplete":{}}""")
        assertTrue(JSONObject(socket.texts[1]).getJSONObject("realtimeInput").has("activityStart"))
        val audio = JSONObject(socket.texts.last()).getJSONObject("realtimeInput").getJSONObject("audio")
        assertEquals("AQI=", audio.getString("data"))
        assertEquals("audio/pcm;rate=16000", audio.getString("mimeType"))
        socket.serverSends("""{"serverContent":{"interimInputTranscription":{"text":"w"}}}""")
        socket.serverSends("""{"serverContent":{"interimInputTranscription":{"text":"wait"}}}""")
        socket.serverSends("""{"serverContent":{"inputTranscription":{"text":"Wait."},"turnComplete":true}}""")
        socket.serverSends("""{"serverContent":{"outputTranscription":{"text":"assistant"}}}""")
        assertNull(listener.outcome)
        session.finish()
        assertTrue(JSONObject(socket.texts.last()).getJSONObject("realtimeInput").has("activityEnd"))
        socket.serverSends("""{"serverContent":{"inputTranscription":{"text":"Wait."}}}""")
        assertEquals(listOf("w", "wait", "Wait.", "Wait. Wait."), listener.partials)
        assertEquals(LiveOutcome.Completed("Wait. Wait."), listener.outcome)
    }

    @Test
    fun goAwayRequiresNewSetupAndIgnoresRetiredSocketCallbacks() {
        session.connect("key")
        val old = sockets.last
        old.ready()
        old.serverSends("""{"serverContent":{"inputTranscription":{"text":"First"}}}""")
        old.serverSends("""{"goAway":{"timeLeft":"2s"}}""")
        val next = sockets.last
        assertTrue(old.cancelled)
        session.append(pcm(20))
        old.serverCloses()
        old.serverSends("""{"serverContent":{"inputTranscription":{"text":"stale"}}}""")
        next.ready()
        assertEquals(3, next.texts.size)
        session.finish()
        next.serverSends("""{"serverContent":{"turnComplete":true}}""")
        assertNull(listener.outcome)
        next.serverSends("""{"serverContent":{"inputTranscription":{"text":"Second"}}}""")
        assertEquals(LiveOutcome.Completed("First Second"), listener.outcome)
    }

    @Test
    fun goAwayAfterPcmLeftDeviceFailsAndKeepsHeardText() {
        session.connect("key")
        val socket = sockets.last
        socket.ready()
        socket.serverSends("""{"serverContent":{"interimInputTranscription":{"text":"Heard"}}}""")
        session.append(pcm(20))
        assertEquals(0L, socket.queuedBytes)
        socket.serverSends("""{"goAway":{}}""")
        assertEquals(1, sockets.opened.size)
        assertEquals(LiveOutcome.Failed(DictationFailure.Network, "Heard"), listener.outcome)
    }

    @Test
    fun prematureCloseNeverCompletesAndMissingFinalTimesOut() {
        session.connect("key")
        sockets.last.ready()
        session.append(pcm(20))
        session.finish()
        scheduler.advanceBy(4_001)
        assertEquals(LiveOutcome.Failed(DictationFailure.NetworkTimeout, ""), listener.outcome)
        sockets.last.serverCloses()
        assertEquals(1, listener.outcomes.size)
    }

    @Test
    fun mapsStringQuotaErrorsWithoutConsumingResponseText() {
        session.connect("key")
        sockets.last.serverSends("""{"error":{"code":"RESOURCE_EXHAUSTED"}}""")
        assertEquals(LiveOutcome.Failed(DictationFailure.TooManyRequests, ""), listener.outcome)
    }
}
