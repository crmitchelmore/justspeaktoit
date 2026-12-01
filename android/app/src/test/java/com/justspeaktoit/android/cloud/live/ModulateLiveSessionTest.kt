package com.justspeaktoit.android.cloud.live

import com.justspeaktoit.android.dictation.DictationFailure
import java.nio.ByteBuffer
import java.nio.ByteOrder
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ModulateLiveSessionTest {
    private val sockets = FakeSockets()
    private val scheduler = ManualScheduler()
    private val listener = RecordingListener()
    private val session = LiveTranscription.create(liveModel("modulate/velma-2-stt-streaming"),
        "en-GB", emptyList(), listener, scheduler, sockets)
    private val socket get() = sockets.last

    private fun open() {
        session.connect("a+b")
        session.append(byteArrayOf(1, 2))
        assertTrue(socket.binaries.isEmpty())
        socket.serverOpen()
    }

    @Test
    fun firstFrameHasOpenEndedWavHeaderAndOnlyAudioFollows() {
        open()
        assertTrue(socket.request.url.startsWith("wss://platform.modulate.ai/api/velma-2-stt-streaming?"))
        for (flag in listOf("speaker_diarization", "emotion_signal", "accent_signal", "pii_phi_tagging")) {
            assertTrue(socket.request.url.contains("$flag=false"))
        }
        assertTrue(socket.request.url.contains("api_key=a%2Bb"))
        assertEquals("LiveRequest(wss://platform.modulate.ai/api/velma-2-stt-streaming)", socket.request.toString())
        val first = socket.binaries.single()
        val wave = ByteBuffer.wrap(first).order(ByteOrder.LITTLE_ENDIAN)
        assertEquals("RIFF", String(first, 0, 4, Charsets.US_ASCII))
        assertEquals(-1, wave.getInt(4))
        assertEquals(16_000, wave.getInt(24))
        assertEquals(-1, wave.getInt(40))
        assertArrayEquals(byteArrayOf(1, 2), first.copyOfRange(44, first.size))
        session.append(byteArrayOf(3, 4))
        assertArrayEquals(byteArrayOf(3, 4), socket.binaries.last())
    }

    @Test
    fun repeatingAnUtteranceIdKeepsOneCopyWhileRepeatingTheWordsKeepsBoth() {
        open()
        val utterance = """{"type":"utterance","utterance":{"utterance_uuid":"A","text":"Again"}}"""
        socket.serverSends(utterance)
        socket.serverSends(utterance)
        socket.serverSends(utterance.replace("\"A\"", "\"B\""))
        assertEquals("Again Again", listener.partials.last())
        socket.queuedBytes = 4
        session.finish()
        assertTrue(socket.texts.isEmpty())
        socket.queuedBytes = 0
        scheduler.advanceBy(100)
        assertEquals(listOf(""), socket.texts)
        assertNull(listener.outcome)
        socket.serverSends("""{"type":"utterance","utterance":{"text":"Last."}}""")
        socket.serverSends("""{"type":"done","duration_ms":900}""")
        assertEquals(LiveOutcome.Completed("Again Again Last."), listener.outcome)
    }

    @Test
    fun prematureDoneFailsWithReceivedUtterances() {
        open()
        socket.serverSends("""{"type":"utterance","utterance":{"text":"Keep me."}}""")
        socket.serverSends("""{"type":"done"}""")
        assertEquals(LiveOutcome.Failed(DictationFailure.Server, "Keep me."), listener.outcome)
    }

    @Test
    fun normalClosureWithoutDoneFailsAfterStop() {
        open()
        session.finish()
        socket.serverCloses()
        assertEquals(LiveOutcome.Failed(DictationFailure.Network, ""), listener.outcome)
    }
}
