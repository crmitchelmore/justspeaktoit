package com.justspeaktoit.android.cloud.live

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class XAISpeechLiveSessionTest {
    private val scheduler = ManualScheduler()
    private val sockets = FakeSockets()
    private val listener = RecordingListener()
    private val session = LiveTranscription.create(
        liveModel("xai/speech-to-text-streaming"), "en-US", listOf("JSTI"), listener, scheduler, sockets,
    )
    private val socket get() = sockets.last

    private fun connect() {
        session.connect("test-key")
        socket.serverOpen()
        session.append(pcm(100))
        assertTrue(socket.binaries.isEmpty())
        socket.serverSends("""{"type":"transcript.created"}""")
        assertTrue(socket.binaries.isNotEmpty())
    }

    private fun locked(start: Int) {
        socket.serverSends("""{"type":"transcript.partial","text":"hello","start":$start,"is_final":true}""")
    }

    @Test
    fun createdGatesAudioAndDoneSupersedesRepeatedFinals() {
        connect()
        assertTrue(socket.request.url.startsWith("wss://api.x.ai/v1/stt?model=grok-voice-transcribe-2.0"))
        assertTrue(socket.request.url.contains("language=en"))
        assertTrue(socket.request.url.contains("keyterm=JSTI"))
        locked(0)
        locked(0)
        locked(2)
        assertEquals("hello hello", listener.partials.last())
        session.finish()
        assertEquals(listOf("""{"type":"audio.done"}"""), socket.texts)
        socket.serverSends("""{"type":"transcript.done","text":"Hello again!"}""")
        assertEquals(LiveOutcome.Completed("Hello again!"), listener.outcome)
    }

    @Test
    fun cleanCloseBeforeDoneRetainsOnlyLockedWordsAsFailure() {
        connect()
        locked(0)
        socket.serverSends("""{"type":"transcript.partial","text":"maybe"}""")
        session.finish()
        socket.serverCloses()
        assertEquals("hello", (listener.outcome as LiveOutcome.Failed).recoveredText)
    }

    @Test
    fun emptyDoneKeepsFinals() {
        connect()
        locked(0)
        session.finish()
        socket.serverSends("""{"type":"transcript.done","text":""}""")
        assertEquals(LiveOutcome.Completed("hello"), listener.outcome)
    }

    @Test
    fun missingDoneTimesOut() {
        connect()
        locked(0)
        session.finish()
        scheduler.advanceBy(10_000)
        assertEquals("hello", (listener.outcome as LiveOutcome.Failed).recoveredText)
    }
}
