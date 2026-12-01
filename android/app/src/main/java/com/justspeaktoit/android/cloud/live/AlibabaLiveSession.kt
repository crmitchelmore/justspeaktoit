package com.justspeaktoit.android.cloud.live

import com.justspeaktoit.android.cloud.AlibabaCredential
import com.justspeaktoit.android.cloud.BatchWire
import com.justspeaktoit.android.cloud.CloudException
import com.justspeaktoit.android.cloud.CloudModel
import com.justspeaktoit.android.dictation.DictationFailure
import java.util.TreeMap
import java.util.UUID
import org.json.JSONException
import org.json.JSONObject

/** A duplex Fun-ASR task stays on the workspace and region that issued its credential. */
internal class AlibabaLiveSession(
    private val model: CloudModel,
    scheduler: LiveScheduler,
    sockets: LiveSocketFactory,
    listener: LiveTranscriptListener,
) : LiveSession(scheduler, sockets, listener, checkNotNull(model.live).sampleRate) {
    private data class Sentence(val text: String, val final: Boolean)
    private val taskId = UUID.randomUUID().toString().replace("-", "")
    private val sentences = TreeMap<Long, Sentence>()
    private val route = checkNotNull(model.live)
    override val finishDeadlineMs = 5_000L
    override val failOnPreReadyOverflow = true

    override fun request(apiKey: String): LiveRequest {
        val credential = AlibabaCredential.parse(apiKey)
            ?: throw CloudException(DictationFailure.InvalidKey, "Enter the regional Alibaba workspace and key.")
        if (!BatchWire.alibabaSupportsRegion(model.catalogId, credential.region)) {
            throw CloudException(DictationFailure.InvalidKey, "Fun-ASR requires a Beijing or Singapore workspace.")
        }
        val host = credential.origin.removePrefix("https://")
        return LiveRequest("wss://$host/api-ws/v1/inference",
            mapOf("Authorization" to "Bearer ${credential.apiKey}"), allowRedirects = false)
    }

    private fun control(action: String): String {
        val header = JSONObject().put("action", action).put("task_id", taskId).put("streaming", "duplex")
        val payload = JSONObject().put("input", JSONObject())
        if (action == "run-task") payload.put("task_group", "audio").put("task", "asr")
            .put("function", "recognition").put("model", model.apiName)
            .put("parameters", JSONObject().put("format", "pcm").put("sample_rate", route.sampleRate))
        return JSONObject().put("header", header).put("payload", payload).toString()
    }

    override fun onSocketOpen(socket: LiveSocket) {
        if (!socket.send(control("run-task"))) fail(DictationFailure.Network)
    }

    override fun encode(pcm: ByteArray): List<ByteArray> {
        if (pcm.size % BYTES_PER_SAMPLE == 0) return listOf(pcm)
        fail(DictationFailure.Audio)
        return emptyList()
    }
    override fun sendAudio(socket: LiveSocket, frame: ByteArray) = socket.send(frame)

    override fun onMessage(text: String) {
        val event = try { JSONObject(text) } catch (_: JSONException) {
            fail(DictationFailure.Server)
            return
        }
        val header = event.optJSONObject("header")
        if (header == null || header.opt("event") !is String) {
            fail(DictationFailure.Server)
            return
        }
        if (header.optString("task_id") != taskId) return
        when (header.optString("event")) {
            "task-started" -> markReady()
            "task-failed" -> fail(DictationFailure.Server)
            "task-finished" -> {
                if (endSignalSent && sentences.values.none { !it.final && it.text.isNotEmpty() }) complete()
                else fail(DictationFailure.Server)
            }
            "result-generated" -> receiveSentence(event.optJSONObject("payload")?.optJSONObject("output")?.optJSONObject("sentence"))
        }
    }

    private fun receiveSentence(sentence: JSONObject?) {
        val begin = sentence?.opt("begin_time").nonnegativeInteger()
        val id = if (sentence?.has("sentence_id") == true) sentence.opt("sentence_id").nonnegativeInteger() else begin
        val text = sentence?.opt("text") as? String
        val final = sentence?.opt("sentence_end") as? Boolean
        if (!ready || id == null || text == null || final == null || begin == null) {
            fail(DictationFailure.Server)
            return
        }
        if (sentences[id]?.final == true && !final) return
        sentences[id] = Sentence(text.trim(), final)
        publish()
    }

    // Android's JSON decoder returns Int or Long for an in-range integer token.
    // A Double can already have lost precision before we receive it.
    private fun Any?.nonnegativeInteger(): Long? = when (this) {
        is Int -> toLong().takeIf { it >= 0 }
        is Long -> takeIf { it >= 0 }
        else -> null
    }

    override fun transcript() = sentences.values.map { it.text }.filter(String::isNotEmpty).joinToString(" ")
    override fun finalTranscript() = sentences.values.filter { it.final }.map { it.text }.filter(String::isNotEmpty).joinToString(" ")
    override fun isSettled() = false

    override fun startFinish(socket: LiveSocket) = afterDrained {
        endSignalSent = socket.send(control("finish-task"))
        if (!endSignalSent) fail(DictationFailure.Network)
    }
}
