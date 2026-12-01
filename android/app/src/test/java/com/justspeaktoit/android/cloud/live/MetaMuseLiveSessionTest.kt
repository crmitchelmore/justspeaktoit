package com.justspeaktoit.android.cloud.live

import com.justspeaktoit.android.dictation.DictationFailure
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class MetaMuseLiveSessionTest {
    private val sockets = FakeSockets()
    private val scheduler = ManualScheduler()
    private val listener = RecordingListener()
    private val session = LiveTranscription.create(liveModel("meta/muse-voice-transcribe-1.0-streaming"),
        "de-DE", listOf(" Briar ", "BRIAR"), listener, scheduler, sockets)

    @Test
    fun authenticatesThenResamplesAndRequiresANewFinalAfterStop() {
        session.connect("test-key")
        val socket = sockets.last
        assertFalse(socket.request.url.contains("test-key"))
        session.append(pcm(100))
        socket.serverOpen()
        val setup = JSONObject(socket.texts.single())
        assertEquals("test-key", setup.getJSONObject("authorization").getString("accessToken"))
        assertEquals("PCM_24KHZ", setup.getString("audioEncoding"))
        assertEquals("German", setup.getJSONArray("languageBias").getString(0))
        assertEquals(1, setup.getJSONArray("keywords").length())
        assertEquals("PUSH_TO_TALK", setup.getString("mode"))
        assertTrue(socket.binaries.isEmpty())
        socket.serverSends("""{"sessionId":"ack"}""")
        assertTrue(socket.binaries.single().size in 4796..4800)
        socket.serverSends("""{"type":"transcript","transcript":"o"}""")
        socket.serverSends("""{"type":"transcript","transcript":"on"}""")
        socket.serverSends("""{"type":"speechComplete","turnId":4,"transcript":"one"}""")
        session.finish()
        assertEquals("endStream", JSONObject(socket.texts.last()).getString("type"))
        socket.serverSends("""{"type":"speechComplete","turnId":4,"transcript":"one"}""")
        assertNull(listener.outcome)
        socket.serverSends("""{"type":"speechComplete","turnId":5,"transcript":"one"}""")
        assertEquals(listOf("o", "on", "one", "one one"), listener.partials)
        assertEquals(LiveOutcome.Completed("one one"), listener.outcome)
    }

    @Test
    fun transientReconnectIsOnceBeforeReadyAndRetainsPendingPcm() {
        session.connect("key")
        session.append(pcm(50))
        val first = sockets.last
        first.serverCloses(1011)
        val retry = sockets.last
        assertNotEquals(first.request.url, retry.request.url)
        first.serverSends("""{"sessionId":"old"}""")
        retry.serverOpen()
        assertTrue(retry.binaries.isEmpty())
        retry.serverSends("""{"sessionId":"new"}""")
        assertEquals(1, retry.binaries.size)
        retry.serverSends("""{"type":"transcript","transcript":"heard"}""")
        session.finish()
        retry.serverCloses()
        assertEquals(2, sockets.opened.size)
        assertEquals(LiveOutcome.Failed(DictationFailure.Network, "heard"), listener.outcome)
    }

    @Test
    fun authorizationFailureNeverRetries() {
        session.connect("key")
        sockets.last.serverFails(403)
        assertEquals(1, sockets.opened.size)
        assertEquals(LiveOutcome.Failed(DictationFailure.InvalidKey, ""), listener.outcome)
    }

    @Test
    fun stopIsBoundedEvenWithoutSetup() {
        session.connect("key")
        session.append(pcm(50))
        session.finish()
        scheduler.advanceBy(5_001)
        assertEquals(1, sockets.opened.size)
        assertEquals(LiveOutcome.Failed(DictationFailure.NetworkTimeout, ""), listener.outcome)
    }
}
