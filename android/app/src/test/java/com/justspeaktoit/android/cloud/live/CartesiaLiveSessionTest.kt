package com.justspeaktoit.android.cloud.live

import com.justspeaktoit.android.dictation.DictationFailure
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CartesiaLiveSessionTest {
    private val sockets = FakeSockets()
    private val scheduler = ManualScheduler()
    private val listener = RecordingListener()
    private val session = LiveTranscription.create(liveModel("cartesia/ink-2-streaming"),
        "ja-JP", listOf("unused"), listener, scheduler, sockets)
    private val socket get() = sockets.last

    private fun connect() {
        session.connect(" sample-key ")
        session.append(ByteArray(3_201) { 7 })
        socket.serverOpen()
    }

    @Test
    fun sendsRawPcmOnOpenAndPaddedTailBeforeClose() {
        connect()
        assertTrue(socket.request.url.startsWith("wss://api.cartesia.ai/stt/turns/websocket?"))
        assertTrue(socket.request.url.contains("model=ink-2&encoding=pcm_s16le&sample_rate=16000"))
        assertTrue(socket.request.url.contains("cartesia_version=2026-03-01"))
        assertFalse(socket.request.url.contains("sample-key"))
        assertFalse(socket.request.url.contains("language"))
        assertEquals("Bearer sample-key", socket.request.headers["Authorization"])
        assertEquals("2026-03-01", socket.request.headers["Cartesia-Version"])
        assertEquals(listOf(3_200), socket.binaries.map { it.size })
        session.finish()
        assertEquals(listOf(3_200, 1_600), socket.binaries.map { it.size })
        assertEquals(listOf<Byte>(7, 0), socket.binaries.last().take(2))
        assertEquals(listOf("""{"type":"close"}"""), socket.texts)
        assertNull(listener.outcome)
        socket.serverCloses()
        assertEquals(LiveOutcome.Completed(""), listener.outcome)
    }

    @Test
    fun cumulativeUpdatesAndTwoIdenticalTurnsKeepTheirOrderAndTrailingWords() {
        connect()
        socket.serverSends("""{"type":"turn.update","transcript":"Hel"}""")
        socket.serverSends("""{"type":"turn.eager_end","transcript":"Hello"}""")
        socket.serverSends("""{"type":"turn.resume"}""")
        socket.serverSends("""{"type":"turn.end","transcript":"Hello!"}""")
        socket.serverSends("""{"type":"turn.start"}""")
        socket.serverSends("""{"type":"turn.end","transcript":"Hello!"}""")
        session.finish()
        socket.serverSends("""{"type":"turn.update","results":[{"transcript":"Goodbye"}]}""")
        assertEquals("Hello! Hello! Goodbye", listener.partials.last())
        socket.serverCloses()
        assertEquals(LiveOutcome.Completed("Hello! Hello! Goodbye"), listener.outcome)
    }

    @Test
    fun closureBeforeStopFailsWithRecovery() {
        connect()
        socket.serverSends("""{"type":"turn.update","transcript":"Keep this"}""")
        socket.serverCloses()
        assertEquals(LiveOutcome.Failed(DictationFailure.Network, "Keep this"), listener.outcome)
    }

    @Test
    fun timeoutWithoutPeerCloseKeepsTheLastTurnAsRecovery() {
        connect()
        session.finish()
        socket.serverSends("""{"type":"turn.end","transcript":"Last word"}""")
        scheduler.advanceBy(1_499)
        assertNull(listener.outcome)
        scheduler.advanceBy(1)
        assertEquals(LiveOutcome.Failed(DictationFailure.NetworkTimeout, "Last word"), listener.outcome)
    }

    @Test
    fun responseBudgetStartsWhenAdmittedAudioAndCloseHaveDrained() {
        connect()
        socket.queuedBytes = 2
        session.finish()
        scheduler.advanceBy(750)
        assertTrue(socket.texts.isEmpty())
        socket.queuedBytes = 0
        scheduler.advanceBy(50)
        assertEquals(listOf("""{"type":"close"}"""), socket.texts)
        scheduler.advanceBy(1_499)
        assertNull(listener.outcome)
        scheduler.advanceBy(1)
        assertEquals(LiveOutcome.Failed(DictationFailure.NetworkTimeout, ""), listener.outcome)
    }

    @Test
    fun quotaErrorKeepsTheErroredOutcome() {
        connect()
        socket.serverSends("""{"type":"error","status_code":402}""")
        assertEquals(LiveOutcome.Failed(DictationFailure.OutOfCredit, ""), listener.outcome)
    }
}
