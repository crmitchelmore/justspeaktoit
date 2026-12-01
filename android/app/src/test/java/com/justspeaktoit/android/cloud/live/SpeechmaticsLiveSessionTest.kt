package com.justspeaktoit.android.cloud.live

import com.justspeaktoit.android.dictation.DictationFailure
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class SpeechmaticsLiveSessionTest {
    private val scheduler = ManualScheduler()
    private val sockets = FakeSockets()
    private val listener = RecordingListener()
    private val session = LiveTranscription.create(
        liveModel("speechmatics/enhanced-streaming"), "fr-CA", listOf(" Speak ", "speak"), listener, scheduler, sockets,
    )
    private val socket get() = sockets.last

    private fun open() {
        session.connect("test-key")
        socket.serverOpen()
        session.append(ByteArray(3_202) { 1 })
    }

    @Test
    fun startsInTheSelectedLanguageAndCountsThePaddedTailBeforeEos() {
        open()
        assertEquals("wss://eu.rt.speechmatics.com/v2/", socket.request.url)
        assertEquals("Bearer test-key", socket.request.headers["Authorization"])
        assertEquals(1, socket.sent.size)
        val start = JSONObject(socket.texts.first())
        assertEquals("StartRecognition", start.getString("message"))
        assertEquals(16_000, start.getJSONObject("audio_format").getInt("sample_rate"))
        val config = start.getJSONObject("transcription_config")
        assertEquals("enhanced", config.getString("model"))
        assertEquals("fr", config.getString("language"))
        assertTrue(config.getBoolean("enable_partials"))
        assertEquals(1, config.getJSONArray("additional_vocab").length())
        assertEquals("Speak", config.getJSONArray("additional_vocab").getJSONObject(0).getString("content"))

        session.finish()
        assertEquals(1, socket.sent.size)
        socket.serverSends("""{"message":"RecognitionStarted"}""")
        assertEquals(listOf(3_200, 3_200), socket.binaries.map { it.size })
        assertEquals(listOf<Byte>(1, 1, 0), socket.binaries.last().take(3))
        assertEquals(2, JSONObject(socket.texts.last()).getInt("last_seq_no"))
        socket.serverSends("""{"message":"AddTranscript","metadata":{"transcript":"Oui."}}""")
        socket.serverSends("""{"message":"AddTranscript","transcript":"Oui."}""")
        assertNull(listener.outcome)
        socket.serverSends("""{"message":"EndOfTranscript"}""")
        assertEquals(LiveOutcome.Completed("Oui. Oui."), listener.outcome)
    }

    @Test
    fun earlyEndFailsWithConfirmedWordsAndDiscardsTentativeWords() {
        open()
        socket.serverSends("""{"message":"RecognitionStarted"}""")
        socket.serverSends("""{"message":"AddTranscript","transcript":"Hello!"}""")
        socket.serverSends("""{"message":"AddPartialTranscript","transcript":"may"}""")
        socket.serverSends("""{"message":"AddPartialTranscript","transcript":"maybe"}""")
        assertEquals("Hello! maybe", listener.partials.last())
        socket.serverSends("""{"message":"EndOfTranscript"}""")
        assertEquals(LiveOutcome.Failed(DictationFailure.Server, "Hello!"), listener.outcome)
    }

    @Test
    fun acknowledgedFrameIsAFloorAndMissingTerminalFrameTimesOut() {
        open()
        socket.serverSends("""{"message":"RecognitionStarted"}""")
        socket.serverSends("""{"message":"AudioAdded","seq_no":4}""")
        session.finish()
        assertEquals(4, JSONObject(socket.texts.last()).getInt("last_seq_no"))
        scheduler.advanceBy(5_001)
        assertEquals(LiveOutcome.Failed(DictationFailure.NetworkTimeout, ""), listener.outcome)
    }

    @Test
    fun providerQuotaIsNotReportedAsAConnectivityFailure() {
        open()
        socket.serverSends("""{"message":"Error","type":"quota_exceeded"}""")
        assertEquals(LiveOutcome.Failed(DictationFailure.OutOfCredit, ""), listener.outcome)
    }
}
