package com.justspeaktoit.android.cloud.live

import com.justspeaktoit.android.cloud.CloudModel
import com.justspeaktoit.android.dictation.DictationFailure
import java.util.Base64
import org.json.JSONException
import org.json.JSONObject

/** Manual-turn Grok Voice input captions. Dedicated xAI STT uses a different endpoint and protocol. */
internal class GrokVoiceLiveSession(
    private val model: CloudModel,
    scheduler: LiveScheduler,
    sockets: LiveSocketFactory,
    listener: LiveTranscriptListener,
) : LiveSession(scheduler, sockets, listener, checkNotNull(model.live).sampleRate) {
    private val route = checkNotNull(model.live)
    private val resampler = Pcm16Resampler(16_000, route.sampleRate)
    private var current = ""
    private var confirmed = ""
    private var setupSent = false
    override val finishDeadlineMs = 5_000L
    override val failOnPreReadyOverflow = true

    override fun request(apiKey: String): LiveRequest {
        val query = queryString(listOf("model" to model.apiName))
        return LiveRequest("wss://api.x.ai/v1/realtime?$query", mapOf("Authorization" to "Bearer ${apiKey.trim()}"), false)
    }

    override fun onSocketOpen(socket: LiveSocket) {
        val input = JSONObject().put("format", JSONObject().put("type", "audio/pcm").put("rate", route.sampleRate))
            .put("transport", "json").put("transcription", JSONObject().put("model", checkNotNull(route.inputTranscriptionModel)))
        val config = JSONObject().put("reasoning", JSONObject().put("effort", "none"))
            .put("turn_detection", JSONObject.NULL).put("audio", JSONObject().put("input", input))
        setupSent = socket.send(JSONObject().put("type", "session.update").put("session", config).toString())
        if (!setupSent) fail(DictationFailure.Network)
    }

    override fun encode(pcm: ByteArray): List<ByteArray> {
        if (pcm.size % BYTES_PER_SAMPLE == 0) return listOf(resampler.process(pcm))
        fail(DictationFailure.Audio)
        return emptyList()
    }

    override fun sendAudio(socket: LiveSocket, frame: ByteArray) = socket.send(JSONObject()
        .put("type", "input_audio_buffer.append").put("audio", Base64.getEncoder().encodeToString(frame)).toString())

    override fun onMessage(text: String) {
        val event = try { JSONObject(text) } catch (_: JSONException) { return }
        when (event.optString("type")) {
            "session.updated" -> if (setupSent) markReady()
            "conversation.item.input_audio_transcription.updated" -> if (ready) {
                current = (event.opt("transcript") as? String)?.trim() ?: return
                publish()
            }
            "conversation.item.input_audio_transcription.completed" -> if (ready) {
                val caption = (event.opt("transcript") as? String)?.trim() ?: return
                confirmed = caption
                current = caption
                publish()
                if (endSignalSent) complete()
            }
            "error", "response.created" -> fail(DictationFailure.Server)
        }
    }

    override fun transcript() = current
    override fun finalTranscript() = confirmed
    override fun isSettled() = false

    override fun startFinish(socket: LiveSocket) = afterDrained {
        endSignalSent = socket.send("""{"type":"input_audio_buffer.commit"}""")
        if (!endSignalSent) fail(DictationFailure.Network)
    }
}
