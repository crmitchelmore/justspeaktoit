package com.justspeaktoit.android.cloud.live

import com.justspeaktoit.android.cloud.CloudModel
import com.justspeaktoit.android.cloud.CloudWire
import com.justspeaktoit.android.dictation.DictationFailure
import org.json.JSONException
import org.json.JSONObject

/** Ink-2 automatic turns accept PCM immediately after the WebSocket handshake. */
internal class CartesiaLiveSession(
    private val model: CloudModel,
    scheduler: LiveScheduler,
    sockets: LiveSocketFactory,
    listener: LiveTranscriptListener,
) : LiveSession(scheduler, sockets, listener, checkNotNull(model.live).sampleRate) {
    private val route = checkNotNull(model.live)
    private val framer = PcmFramer(route.sampleRate / 5, route.sampleRate / 10)
    private val confirmed = StringBuilder()
    private var draft = ""
    private var normalClosure = false

    override val finishDeadlineMs = 1_500L + route.finalizeBudgetMs

    override fun request(apiKey: String): LiveRequest {
        val version = checkNotNull(route.apiVersion)
        val query = queryString(listOf(
            "model" to model.apiName, "encoding" to "pcm_s16le",
            "sample_rate" to route.sampleRate.toString(), "cartesia_version" to version,
        ))
        return LiveRequest("wss://api.cartesia.ai/stt/turns/websocket?$query",
            mapOf("Cartesia-Version" to version, "Authorization" to "Bearer ${apiKey.trim()}"))
    }

    override fun onSocketOpen(socket: LiveSocket) = markReady()
    override fun encode(pcm: ByteArray) = framer.push(pcm)
    override fun encodeTail() = framer.finish()
    override fun sendAudio(socket: LiveSocket, frame: ByteArray) = socket.send(frame)

    override fun onMessage(text: String) {
        val event = try { JSONObject(text) } catch (_: JSONException) { return }
        when (event.optString("type")) {
            "turn.start" -> draft = ""
            "turn.update", "transcript", "turn.eager_end" -> {
                val segment = event.transcriptText()
                if (segment.isEmpty()) return
                draft = segment
            }
            "turn.end" -> {
                val segment = event.transcriptText()
                if (segment.isNotEmpty()) {
                    if (confirmed.isNotEmpty()) confirmed.append(' ')
                    confirmed.append(segment)
                }
                draft = ""
            }
            "error" -> {
                fail(CloudWire.failureForStatus(event.optInt("status_code", 500)))
                return
            }
            else -> return
        }
        publish()
    }

    private fun JSONObject.transcriptText(): String {
        (opt("transcript") as? String)?.let { return it.trim() }
        val results = optJSONArray("results") ?: return ""
        for (index in 0 until results.length()) {
            val segment = (results.optJSONObject(index)?.opt("transcript") as? String)?.trim()
            if (!segment.isNullOrEmpty()) return segment
        }
        return ""
    }

    override fun transcript() = listOf(confirmed.toString(), draft).filter(String::isNotEmpty).joinToString(" ")
    override fun isSettled() = normalClosure

    override fun startFinish(socket: LiveSocket) {
        afterDrained {
            endSignalSent = socket.send("""{"type":"close"}""")
            if (endSignalSent) afterDrained {
                after(route.finalizeBudgetMs) { fail(DictationFailure.NetworkTimeout) }
            }
        }
    }

    override fun onSocketClosed(code: Int, reason: String) {
        normalClosure = code == NORMAL_CLOSURE
        transportEnded(DictationFailure.Network, normalClose = normalClosure)
    }
}
