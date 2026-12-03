package com.justspeaktoit.android.cloud.live

import com.justspeaktoit.android.cloud.BatchWire
import com.justspeaktoit.android.cloud.CloudModel
import com.justspeaktoit.android.dictation.DictationFailure
import org.json.JSONException
import org.json.JSONObject

/** Rev AI's Reverb stream closes after EOS and the trailing final hypothesis. */
internal class RevAILiveSession(
    private val model: CloudModel,
    private val language: String?,
    scheduler: LiveScheduler,
    sockets: LiveSocketFactory,
    listener: LiveTranscriptListener,
) : LiveSession(scheduler, sockets, listener, checkNotNull(model.live).sampleRate) {
    private val route = checkNotNull(model.live)
    private val resampler = Pcm16Resampler(16_000, route.sampleRate)
    private val confirmed = StringBuilder()
    private var partial = ""
    private var serverFinished = false

    override val finishDeadlineMs = 5_000L

    override fun request(apiKey: String): LiveRequest {
        val query = mutableListOf(
            "access_token" to apiKey,
            "content_type" to "audio/x-raw;layout=interleaved;rate=${route.sampleRate};format=S16LE;channels=1",
            "transcriber" to model.apiName,
        )
        BatchWire.languageHint(model, language)?.let { query += route.languageField to it }
        return LiveRequest("wss://api.rev.ai/speechtotext/v1/stream?${queryString(query)}", emptyMap())
    }

    override fun encode(pcm: ByteArray) = listOf(resampler.process(pcm))
    override fun sendAudio(socket: LiveSocket, frame: ByteArray) = socket.send(frame)

    override fun onMessage(text: String) {
        val message = try {
            JSONObject(text)
        } catch (_: JSONException) {
            return
        }
        when (message.optString("type")) {
            "connected" -> markReady()
            "partial", "final" -> {
                val final = message.optString("type") == "final"
                val elements = message.optJSONArray("elements")
                val values = buildList {
                    for (index in 0 until (elements?.length() ?: 0)) {
                        val item = elements?.optJSONObject(index) ?: continue
                        if (final || item.optString("type", "text") == "text") {
                            (item.opt("value") as? String)?.let(::add)
                        }
                    }
                }
                if (final) {
                    val segment = values.joinToString("").trim()
                    if (segment.isNotEmpty()) {
                        if (confirmed.isNotEmpty()) confirmed.append(' ')
                        confirmed.append(segment)
                    }
                    partial = ""
                } else {
                    partial = values.joinToString(" ").trim()
                }
                publish()
            }
        }
    }

    override fun transcript() = listOf(confirmed.toString(), partial).filter(String::isNotEmpty).joinToString(" ")
    override fun finalTranscript() = confirmed.toString()
    override fun isSettled() = serverFinished

    override fun startFinish(socket: LiveSocket) {
        // OkHttp may reject this send while the peer close callback is queued. Wait for
        // that callback to report its service code; the session finish deadline still bounds the wait.
        endSignalSent = socket.send("EOS")
    }

    override fun onSocketClosed(code: Int, reason: String) {
        serverFinished = code == NORMAL_CLOSURE && !reason.contains("max session lifetime", ignoreCase = true) &&
            partial.isEmpty()
        val failure = when (code) {
            4001 -> DictationFailure.InvalidKey
            4002 -> DictationFailure.Client
            4003 -> DictationFailure.OutOfCredit
            4010, 4013 -> DictationFailure.Server
            4029 -> DictationFailure.TooManyRequests
            else -> DictationFailure.Network
        }
        transportEnded(failure, normalClose = serverFinished)
    }
}
