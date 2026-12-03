package com.justspeaktoit.android.cloud.live

import com.justspeaktoit.android.cloud.BatchWire
import com.justspeaktoit.android.cloud.CloudModel
import com.justspeaktoit.android.dictation.DictationFailure
import java.util.UUID
import org.json.JSONException
import org.json.JSONObject

/** Rumble-2 and Resonant-1 complete only when the server confirms this session's flush ID. */
internal class Reson8LiveSession(
    private val model: CloudModel,
    private val language: String?,
    scheduler: LiveScheduler,
    sockets: LiveSocketFactory,
    listener: LiveTranscriptListener,
) : LiveSession(scheduler, sockets, listener, checkNotNull(model.live).sampleRate) {
    private val route = checkNotNull(model.live)
    private val finals = mutableListOf<String>()
    private val positions = mutableMapOf<Double, Int>()
    private var draft = ""
    private val flushId = UUID.randomUUID().toString()
    override val finishDeadlineMs = route.finalizeBudgetMs
    override val failOnPreReadyOverflow = true

    override fun request(apiKey: String): LiveRequest {
        val items = mutableListOf("model" to model.apiName, "encoding" to "pcm_s16le",
            "sample_rate" to route.sampleRate.toString(), "channels" to "1",
            "include_interim" to "true", "include_timestamps" to "true")
        BatchWire.reson8Language(model, language)?.let { items += route.languageField to it }
        return LiveRequest("wss://api.reson8.dev/v1/speech-to-text/realtime?${queryString(items)}",
            mapOf("Authorization" to "ApiKey ${apiKey.trim()}"))
    }

    override fun onSocketOpen(socket: LiveSocket) = markReady()
    override fun encode(pcm: ByteArray): List<ByteArray> {
        if (pcm.size % BYTES_PER_SAMPLE == 0) return listOf(pcm)
        fail(DictationFailure.Audio)
        return emptyList()
    }

    override fun sendAudio(socket: LiveSocket, frame: ByteArray) = socket.send(frame)

    override fun onMessage(text: String) {
        if (text.length > MAX_MESSAGE_BYTES || text.toByteArray(Charsets.UTF_8).size > MAX_MESSAGE_BYTES) {
            fail(DictationFailure.Server)
            return
        }
        val event = try { JSONObject(text) } catch (_: JSONException) {
            fail(DictationFailure.Server)
            return
        }
        when (event.optString("type")) {
            "flush_confirmation" -> if (endSignalSent && event.optString("id") == flushId) complete()
            "transcript" -> acceptTranscript(event)
            "error" -> fail(DictationFailure.Server)
        }
    }

    private fun acceptTranscript(event: JSONObject) {
        val value = (event.opt("text") as? String)?.trim()
        val final = event.opt("is_final") as? Boolean
        if (value == null || final == null) {
            fail(DictationFailure.Server)
            return
        }
        if (final) {
            val start = (event.opt("start_ms") as? Number)?.toDouble()
            val index = start?.let(positions::get)
            if (index == null) {
                if (start != null) positions[start] = finals.size
                finals += value
            } else {
                finals[index] = value
            }
            draft = ""
        } else {
            draft = value
        }
        publish()
    }

    override fun transcript() = (finals + draft).filter(String::isNotEmpty).joinToString(" ")
    override fun finalTranscript() = finals.filter(String::isNotEmpty).joinToString(" ")
    override fun isSettled() = false

    override fun startFinish(socket: LiveSocket) {
        afterDrained {
            endSignalSent = socket.send(JSONObject().put("type", "flush_request").put("id", flushId).toString())
        }
    }

    private companion object {
        const val MAX_MESSAGE_BYTES = 1_048_576
    }
}
