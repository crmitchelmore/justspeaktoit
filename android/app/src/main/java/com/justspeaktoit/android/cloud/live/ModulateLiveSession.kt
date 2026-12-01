package com.justspeaktoit.android.cloud.live

import com.justspeaktoit.android.cloud.CloudModel
import com.justspeaktoit.android.cloud.WavFormat
import com.justspeaktoit.android.dictation.DictationFailure
import java.nio.ByteBuffer
import java.nio.ByteOrder
import org.json.JSONException
import org.json.JSONObject

/** Mobile Velma dictation uses plain utterances with all optional analysis disabled. */
internal class ModulateLiveSession(
    model: CloudModel,
    scheduler: LiveScheduler,
    sockets: LiveSocketFactory,
    listener: LiveTranscriptListener,
) : LiveSession(scheduler, sockets, listener, checkNotNull(model.live).sampleRate) {
    private val seenIds = mutableSetOf<String>()
    private val received = StringBuilder()
    private var needsHeader = true
    override val failOnPreReadyOverflow = true
    override val finishDeadlineMs = 5_000L

    override fun request(apiKey: String): LiveRequest {
        val query = queryString(listOf(
            "api_key" to apiKey.trim(), "speaker_diarization" to "false", "emotion_signal" to "false",
            "accent_signal" to "false", "pii_phi_tagging" to "false",
        ))
        return LiveRequest("wss://platform.modulate.ai/api/velma-2-stt-streaming?$query", emptyMap())
    }

    override fun onSocketOpen(socket: LiveSocket) = markReady()
    override fun encode(pcm: ByteArray) = listOf(pcm)

    override fun sendAudio(socket: LiveSocket, frame: ByteArray): Boolean {
        if (!needsHeader) return socket.send(frame)
        needsHeader = false
        // Streaming RIFF sizes are unknown until the recording ends.
        val header = ByteBuffer.wrap(WavFormat.header(0)).order(ByteOrder.LITTLE_ENDIAN)
        header.putInt(4, -1)
        header.putInt(header.capacity() - Int.SIZE_BYTES, -1)
        return socket.send(header.array() + frame)
    }

    override fun onMessage(text: String) {
        val event = try { JSONObject(text) } catch (_: JSONException) { return }
        when (event.optString("type")) {
            "utterance" -> {
                val utterance = event.optJSONObject("utterance") ?: return
                val segment = (utterance.opt("text") as? String)?.trim().orEmpty()
                if (segment.isEmpty()) return
                val id = utterance.opt("utterance_uuid") as? String
                if (!id.isNullOrEmpty() && !seenIds.add(id)) return
                if (received.isNotEmpty()) received.append(' ')
                received.append(segment)
                publish()
            }
            "done" -> if (endSignalSent) complete() else fail(DictationFailure.Server)
            "error" -> fail(DictationFailure.Server)
        }
    }

    override fun transcript() = received.toString()
    override fun isSettled() = false

    override fun startFinish(socket: LiveSocket) {
        afterDrained { endSignalSent = socket.send("") }
    }
}
