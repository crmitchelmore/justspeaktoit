package com.justspeaktoit.android.cloud.live

import com.justspeaktoit.android.dictation.DictationFailure
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class Reson8LiveSessionTest {
    private val sockets = FakeSockets()
    private val scheduler = ManualScheduler()
    private val listener = RecordingListener()

    private fun create(model: String = "rumble-2", tag: String = "ja-JP") = LiveTranscription.create(
        liveModel("reson8/$model-streaming"), tag, emptyList(), listener, scheduler, sockets,
    )

    @Test
    fun resonant1RejectsJapaneseBeforeSocketCreation() {
        val session = create("resonant-1")
        session.connect("test-key")
        assertTrue(sockets.opened.isEmpty())
        assertEquals(LiveOutcome.Failed(DictationFailure.LanguageNotSupported, ""), listener.outcome)
    }

    @Test
    fun rumble2SendsJapaneseAndFoldsRevisedFinalsUntilItsOwnFlushIsConfirmed() {
        val session = create()
        session.connect("test-key")
        val socket = sockets.last
        assertEquals("ApiKey test-key", socket.request.headers["Authorization"])
        assertTrue(socket.request.url.contains("model=rumble-2"))
        assertTrue(socket.request.url.contains("language=ja"))
        session.append(byteArrayOf(1, 2))
        assertTrue(socket.sent.isEmpty())
        socket.serverOpen()
        assertEquals(listOf(2), socket.binaries.map { it.size })
        socket.serverSends("""{"type":"transcript","text":"Draft","is_final":false}""")
        socket.serverSends("""{"type":"transcript","text":"One","is_final":true,"start_ms":0}""")
        socket.serverSends("""{"type":"transcript","text":"One!","is_final":true,"start_ms":0}""")
        socket.serverSends("""{"type":"transcript","text":"One!","is_final":true,"start_ms":300}""")
        session.finish()
        val flush = JSONObject(socket.texts.single())
        assertEquals("flush_request", flush.getString("type"))
        socket.serverSends("""{"type":"flush_confirmation","id":"wrong"}""")
        assertNull(listener.outcome)
        socket.serverSends("""{"type":"transcript","text":"maybe","is_final":false}""")
        socket.serverSends(JSONObject().put("type", "flush_confirmation").put("id", flush.getString("id")).toString())
        assertEquals(LiveOutcome.Completed("One! One!"), listener.outcome)
    }

    @Test
    fun disconnectedFinishKeepsTheReceivedDraftAndDoesNotReportSuccess() {
        val session = create("resonant-1", "en-GB")
        session.connect("test-key")
        val socket = sockets.last
        assertTrue(socket.request.url.contains("model=resonant-1"))
        socket.serverOpen()
        session.append(byteArrayOf(1, 2))
        socket.serverSends("""{"type":"transcript","text":"in progress","is_final":false}""")
        session.finish()
        socket.serverCloses()
        assertEquals(LiveOutcome.Failed(DictationFailure.Network, "in progress"), listener.outcome)
    }

    @Test
    fun missingMatchingFlushFailsAtTheDeadline() {
        val session = create()
        session.connect("test-key")
        sockets.last.serverOpen()
        session.append(byteArrayOf(1, 2))
        session.finish()
        scheduler.advanceBy(5_001)
        assertEquals(LiveOutcome.Failed(DictationFailure.NetworkTimeout, ""), listener.outcome)
    }
}
