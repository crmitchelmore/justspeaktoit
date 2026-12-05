package com.justspeaktoit.android.cloud.live

import com.justspeaktoit.android.dictation.DictationFailure
import java.net.URI
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class RevAILiveSessionTest {
    private val scheduler = ManualScheduler()
    private val sockets = FakeSockets()
    private val listener = RecordingListener()
    private val session = LiveTranscription.create(
        liveModel("revai/machine-v2-streaming"), "zh-CN", emptyList(), listener, scheduler, sockets,
    )
    private val socket get() = sockets.last

    private fun ready() {
        session.connect("test-secret")
        session.append(pcm(100))
        socket.serverOpen()
        assertTrue(socket.sent.isEmpty())
        socket.serverSends("""{"type":"connected"}""")
        assertTrue(socket.sent.single() is ByteArray)
    }

    @Test
    fun sendsCanonicalConfigurationAndReturnsAllFinalsOnTheClosingHandshake() {
        ready()
        val query = URI(socket.request.url).query
        assertTrue(query.contains("language=cmn"))
        assertTrue(query.contains("transcriber=machine_v2"))
        assertTrue(query.contains("access_token=test-secret"))
        assertTrue(query.contains("format=S16LE"))
        assertFalse(socket.request.toString().contains("test-secret"))
        socket.serverSends("""{"type":"partial","elements":[{"value":"one"},{"value":"two"}]}""")
        assertEquals("one two", listener.partials.last())
        val final = """{"type":"final","elements":[{"value":"One"},{"type":"punct","value":"!"}]}"""
        socket.serverSends(final)
        session.finish()
        assertEquals("EOS", socket.sent.last())
        socket.serverSends(final)
        assertNull(listener.outcome)
        socket.serverCloses()
        assertEquals(LiveOutcome.Completed("One! One!"), listener.outcome)
    }

    @Test
    fun aCleanCloseWithUnconfirmedWordsIsIncomplete() {
        ready()
        session.finish()
        socket.serverSends("""{"type":"partial","elements":[{"value":"wait"}]}""")
        socket.serverCloses()
        assertEquals("wait", (listener.outcome as LiveOutcome.Failed).recoveredText)
    }

    @Test
    fun aMissingCloseTimesOutEvenAfterAFinal() {
        ready()
        session.finish()
        socket.serverSends("""{"type":"final","elements":[{"value":"confirmed"}]}""")
        scheduler.advanceBy(5_001)
        assertEquals(LiveOutcome.Failed(DictationFailure.NetworkTimeout, "confirmed"), listener.outcome)
    }

    @Test
    fun rejectedEosStillReportsThePeerCloseReason() {
        ready()
        socket.accepts = false
        session.finish()
        assertNull(listener.outcome)
        socket.serverCloses(4029)
        assertEquals(LiveOutcome.Failed(DictationFailure.TooManyRequests, ""), listener.outcome)
    }

    @Test
    fun rejectedEosWithoutAnyPeerCallbackStillEndsAtTheDeadline() {
        ready()
        socket.accepts = false
        session.finish()
        scheduler.advanceBy(5_001)
        assertEquals(LiveOutcome.Failed(DictationFailure.NetworkTimeout, ""), listener.outcome)
    }

    @Test
    fun exhaustedCreditIsReportedSeparatelyFromAuthentication() {
        ready()
        socket.serverCloses(4003)
        assertEquals(DictationFailure.OutOfCredit, (listener.outcome as LiveOutcome.Failed).failure)
    }
}
