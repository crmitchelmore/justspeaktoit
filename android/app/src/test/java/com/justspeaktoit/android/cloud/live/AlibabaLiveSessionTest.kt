package com.justspeaktoit.android.cloud.live

import com.justspeaktoit.android.dictation.DictationFailure
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class AlibabaLiveSessionTest {
    private val sockets = FakeSockets()
    private val scheduler = ManualScheduler()
    private val listener = RecordingListener()
    private val session = LiveTranscription.create(liveModel("alibaba/fun-asr-realtime-streaming"),
        "en", listOf("unused"), listener, scheduler, sockets)
    private val socket get() = sockets.last
    private lateinit var taskId: String
    private fun connect(region: String = "ap-southeast-1") {
        session.connect("""{"region":"$region","workspace":"llm-example","apiKey":"test-key"}""")
    }
    private fun event(name: String, payload: JSONObject = JSONObject(), id: String = taskId) {
        socket.serverSends(JSONObject().put("header", JSONObject().put("event", name).put("task_id", id))
            .put("payload", payload).toString())
    }
    private fun sentence(id: Int, value: String, final: Boolean) {
        event("result-generated", JSONObject().put("output", JSONObject().put("sentence", JSONObject()
            .put("sentence_id", id).put("text", value).put("begin_time", id * 200).put("sentence_end", final))))
    }
    private fun opened() {
        socket.serverOpen()
        taskId = JSONObject(socket.texts.single()).getJSONObject("header").getString("task_id")
    }

    @Test
    fun taskEventsAreScopedToWorkspaceAndIdAndRevisedSentencesReplaceInOrder() {
        connect()
        assertEquals("wss://llm-example.ap-southeast-1.maas.aliyuncs.com/api-ws/v1/inference", socket.request.url)
        assertEquals("Bearer test-key", socket.request.headers["Authorization"])
        assertFalse(socket.request.allowRedirects)
        session.append(byteArrayOf(1, 2))
        opened()
        val payload = JSONObject(socket.texts.single()).getJSONObject("payload")
        assertEquals("fun-asr-realtime", payload.getString("model"))
        assertEquals(16_000, payload.getJSONObject("parameters").getInt("sample_rate"))
        event("task-started", id = "other")
        assertTrue(socket.binaries.isEmpty())
        event("task-started")
        assertArrayEquals(byteArrayOf(1, 2), socket.binaries.single())
        sentence(2, "again", false)
        sentence(1, "go", true)
        sentence(1, "late", false)
        sentence(1, "Go.", true)
        sentence(2, "Go.", true)
        assertEquals("Go. Go.", listener.partials.last())
        session.finish()
        val header = JSONObject(socket.texts.last()).getJSONObject("header")
        assertEquals("finish-task", header.getString("action"))
        assertEquals(taskId, header.getString("task_id"))
        event("task-finished", id = "other")
        assertNull(listener.outcome)
        event("task-finished")
        assertEquals(LiveOutcome.Completed("Go. Go."), listener.outcome)
    }

    @Test
    fun fractionalSentenceIdFailsWithoutOverwritingTheEarlierFinal() {
        invalidIdentityFails(JSONObject().put("sentence_id", 1.9).put("begin_time", 200))
    }

    @Test
    fun outOfRangeTimestampCannotBecomeAFallbackIdentity() {
        invalidIdentityFails(JSONObject().put("begin_time", 1e25))
    }

    private fun invalidIdentityFails(fields: JSONObject) {
        connect()
        opened()
        event("task-started")
        session.append(pcm(20))
        sentence(1, "Keep this.", true)
        fields.put("text", "Untrusted").put("sentence_end", true)
        event("result-generated", JSONObject().put("output", JSONObject().put("sentence", fields)))
        assertEquals(LiveOutcome.Failed(DictationFailure.Server, "Keep this."), listener.outcome)
    }

    @Test
    fun unsupportedRegionRefusesBeforeSocketOrAudio() {
        connect("eu-central-1")
        session.append(pcm(20))
        assertTrue(sockets.opened.isEmpty())
        assertEquals(LiveOutcome.Failed(DictationFailure.InvalidKey, ""), listener.outcome)
    }

    @Test
    fun unfinishedSentenceAtTaskFinishedStaysRecovery() {
        connect("cn-beijing")
        opened()
        event("task-started")
        session.append(pcm(20))
        sentence(1, "heard", false)
        session.finish()
        event("task-finished")
        assertEquals(LiveOutcome.Failed(DictationFailure.Server, "heard"), listener.outcome)
    }

    @Test
    fun stopWhileConnectingEndsAtDeadlineWithoutMovingRegions() {
        connect()
        session.append(pcm(20))
        session.finish()
        scheduler.advanceBy(5_001)
        assertEquals(LiveOutcome.Failed(DictationFailure.NetworkTimeout, ""), listener.outcome)
        assertEquals(1, sockets.opened.size)
    }
}
