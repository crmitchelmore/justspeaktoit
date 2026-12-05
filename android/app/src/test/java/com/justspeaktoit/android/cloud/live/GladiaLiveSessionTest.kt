package com.justspeaktoit.android.cloud.live

import com.justspeaktoit.android.cloud.CloudException
import com.justspeaktoit.android.dictation.DictationFailure
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class GladiaLiveSessionTest {
    private val sockets = FakeSockets()
    private val scheduler = ManualScheduler()
    private val listener = RecordingListener()
    private var cancelled = false
    private lateinit var body: JSONObject
    private lateinit var request: LiveRequest
    private lateinit var respond: (Result<LiveRequest>) -> Unit
    private val model = liveModel("gladia/solaria-1-streaming")
    private fun session(language: String = "fr") =
        GladiaLiveSession(model, language, scheduler, sockets, listener, GladiaLiveSetup { r, b, callback ->
            request = r
            body = JSONObject(b)
            respond = callback
            LiveScheduler.Cancellable { cancelled = true }
        })

    private fun connected(): FakeSocket {
        respond(Result.success(GladiaLiveSetup.socketRequest("""{"url":"wss://live.gladia.io/stream?token=temp"}""")))
        return sockets.last.also { it.serverOpen() }
    }

    private fun FakeSocket.words(id: String, text: String, final: Boolean) {
        serverSends(JSONObject().put("type", "transcript").put("data", JSONObject().put("id", id)
            .put("is_final", final).put("utterance", JSONObject().put("text", text))).toString())
    }

    @Test
    fun sessionKeyStaysOnBootstrapAndDelayedConnectionDrainsBeforeStop() {
        val session = session()
        session.connect("account-key")
        assertEquals("https://api.gladia.io/v2/live", request.url)
        assertEquals("account-key", request.headers["x-gladia-key"])
        assertFalse(request.allowRedirects)
        val config = body.getJSONObject("language_config")
        assertEquals("fr", config.getJSONArray("languages").getString(0))
        assertFalse(config.getBoolean("code_switching"))
        assertTrue(body.getJSONObject("messages_config").getBoolean("receive_lifecycle_events"))
        session.append(byteArrayOf(1, 2))
        assertTrue(sockets.opened.isEmpty())
        val socket = connected()
        assertTrue(socket.request.headers.isEmpty())
        assertFalse(socket.request.allowRedirects)
        assertFalse(socket.request.toString().contains("temp"))
        assertArrayEquals(byteArrayOf(1, 2), socket.binaries.single())
        socket.words("a", "go", false)
        socket.words("a", "Go.", true)
        socket.words("a", "stale", false)
        socket.words("a", "Go.", true)
        socket.queuedBytes = 2
        session.finish()
        assertTrue(socket.texts.isEmpty())
        socket.queuedBytes = 0
        scheduler.advanceBy(50)
        assertEquals("stop_recording", JSONObject(socket.texts.single()).getString("type"))
        socket.words("b", "Go.", true)
        assertNull(listener.outcome)
        socket.serverSends("""{"type":"end_session"}""")
        assertEquals(LiveOutcome.Completed("Go. Go."), listener.outcome)
    }

    @Test
    fun untrustedSessionAddressesFailBeforeWebsocketCreation() {
        for (url in listOf("ws://api.gladia.io/live", "wss://notgladia.io", "wss://gladia.io.example",
            "wss://user@live.gladia.io/x")) {
            assertThrows(CloudException::class.java) {
                GladiaLiveSetup.socketRequest(JSONObject().put("url", url).toString())
            }
        }
    }

    @Test
    fun cancelWhileCreatingSessionIgnoresALateSuccess() {
        val session = session("xx")
        session.connect("key")
        assertTrue(body.getJSONObject("language_config").getBoolean("code_switching"))
        session.cancel()
        assertTrue(cancelled)
        respond(Result.success(LiveRequest("wss://api.gladia.io", emptyMap())))
        assertTrue(sockets.opened.isEmpty())
        assertNull(listener.outcome)
    }

    @Test
    fun missingEndSessionFailsWithHeardTextAndNoReconnect() {
        val session = session()
        session.connect("key")
        val socket = connected()
        session.append(pcm(20))
        socket.words("a", "heard", false)
        session.finish()
        socket.serverSends("""{"type":"post_summarization","error":"unused extra failed"}""")
        scheduler.advanceBy(1_501)
        assertEquals(LiveOutcome.Failed(DictationFailure.NetworkTimeout, "heard"), listener.outcome)
        assertEquals(1, sockets.opened.size)
    }

    @Test
    fun activeSetupMayTakeLongerThanTheStopReadinessAllowance() {
        val session = session()
        session.connect("key")
        scheduler.advanceBy(2_500)
        assertNull(listener.outcome)
        session.append(pcm(20))
        val socket = connected()
        assertEquals(1, socket.binaries.size)
        session.finish()
        socket.serverSends("""{"type":"end_session"}""")
        assertEquals(LiveOutcome.Completed(""), listener.outcome)
    }

    @Test
    fun refusedBootstrapPublishesTypedFailureAndDoesNotSendAudio() {
        val session = session()
        session.connect("wrong")
        session.append(pcm(20))
        respond(Result.failure(CloudException(DictationFailure.InvalidKey, "refused")))
        assertEquals(LiveOutcome.Failed(DictationFailure.InvalidKey, ""), listener.outcome)
        assertTrue(sockets.opened.isEmpty())
    }
}
