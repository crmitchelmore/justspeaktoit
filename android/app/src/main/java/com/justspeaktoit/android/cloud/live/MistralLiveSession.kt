package com.justspeaktoit.android.cloud.live

import com.justspeaktoit.android.cloud.CloudModel
import com.justspeaktoit.android.dictation.DictationFailure
import org.json.JSONException
import org.json.JSONObject
import java.util.Base64

/** Voxtral Realtime 3 expects session.update after session.created and ends with input_audio.end. */
internal class MistralLiveSession(
    private val model: CloudModel,
    scheduler: LiveScheduler,
    sockets: LiveSocketFactory,
    listener: LiveTranscriptListener,
) : LiveSession(scheduler, sockets, listener, checkNotNull(model.live).sampleRate) {
    private val route = checkNotNull(model.live)
    private val draft = StringBuilder()
    private var confirmed: String? = null
    override val failOnPreReadyOverflow = true
    override val finishDeadlineMs = route.finalizeBudgetMs

    override fun request(apiKey: String): LiveRequest {
        val query = queryString(listOf("model" to model.apiName))
        return LiveRequest("wss://api.mistral.ai/v1/audio/transcriptions/realtime?$query",
            mapOf("Authorization" to "Bearer $apiKey"))
    }

    override fun encode(pcm: ByteArray): List<ByteArray> {
        if (pcm.size % 2 != 0) {
            fail(DictationFailure.Audio)
            return emptyList()
        }
        if (pcm.size <= MAX_APPEND_BYTES) return listOf(pcm)
        return (pcm.indices step MAX_APPEND_BYTES).map { from ->
            pcm.copyOfRange(from, from + minOf(MAX_APPEND_BYTES, pcm.size - from))
        }
    }

    override fun sendAudio(socket: LiveSocket, frame: ByteArray): Boolean {
        val audio = Base64.getEncoder().encodeToString(frame)
        return socket.send("""{"type":"input_audio.append","audio":"$audio"}""")
    }

    override fun onMessage(text: String) {
        val frame = try { JSONObject(text) } catch (_: JSONException) { return }
        when (frame.optString("type")) {
            "session.created" -> {
                if (ready) return
                val config = JSONObject().put("type", "session.update").put("session", JSONObject()
                    .put("target_streaming_delay_ms", 480)
                    .put("audio_format", JSONObject().put("encoding", "pcm_s16le").put("sample_rate", route.sampleRate)))
                if (currentSocket?.send(config.toString()) == true) markReady() else fail(DictationFailure.Network)
            }
            "transcription.text.delta" -> {
                val fragment = frame.opt("text") as? String ?: return
                draft.append(fragment)
                publish()
            }
            "transcription.done" -> {
                val textResult = (frame.opt("text") as? String)?.trim().orEmpty()
                if (!endSignalSent) {
                    if (draft.isBlank()) draft.append(textResult)
                    fail(DictationFailure.Server)
                    return
                }
                confirmed = textResult.ifEmpty { draft.toString() }
                complete()
            }
            "error" -> fail(DictationFailure.Server)
        }
    }

    override fun transcript() = draft.toString()
    override fun finalTranscript() = confirmed ?: transcript()
    override fun isSettled() = false

    override fun startFinish(socket: LiveSocket) {
        afterDrained {
            if (socket.send("""{"type":"input_audio.end"}""")) endSignalSent = true else fail(DictationFailure.Network)
        }
    }

    private companion object {
        const val MAX_APPEND_BYTES = 262_144
    }
}
