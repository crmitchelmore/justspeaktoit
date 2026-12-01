package com.justspeaktoit.android.cloud.live

import com.justspeaktoit.android.cloud.BatchWire
import com.justspeaktoit.android.cloud.CloudModel
import com.justspeaktoit.android.cloud.CloudWire
import com.justspeaktoit.android.dictation.DictationFailure
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

/** Mirrors SonioxLiveProtocol. Confirmed tokens append verbatim and each new token frame replaces the partial tail. */
internal class SonioxLiveSession(
    private val model: CloudModel,
    private val language: String?,
    private val words: List<String>,
    scheduler: LiveScheduler,
    sockets: LiveSocketFactory,
    listener: LiveTranscriptListener,
) : LiveSession(scheduler, sockets, listener, checkNotNull(model.live).sampleRate) {
    private val route = checkNotNull(model.live)
    private val resampler = Pcm16Resampler(16_000, route.sampleRate)
    private val confirmed = StringBuilder()
    private var partial = ""

    private var configurationRejected = false

    override fun request(apiKey: String) = LiveRequest(
        "wss://stt-rt.soniox.com/transcribe-websocket", mapOf("Authorization" to "Bearer $apiKey"),
    )

    override fun onSocketOpen(socket: LiveSocket) {
        val config = JSONObject()
            .put("model", model.apiName)
            .put("audio_format", "pcm_s16le")
            .put("sample_rate", route.sampleRate)
            .put("num_channels", 1)
        language?.let { config.put(route.languageField, JSONArray().put(it)) }
        val terms = BatchWire.budgeted(words, maxBytes = 7_500)
        if (terms.isNotEmpty()) config.put("context", JSONObject().put("terms", JSONArray(terms)))
        if (socket.send(config.toString())) {
            markReady()
        } else {
            // OkHttp may already have received a refusal when it declines to enqueue this frame.
            configurationRejected = true
            after(5_000) { fail(DictationFailure.Network) }
        }
    }

    override fun encode(pcm: ByteArray) = listOf(resampler.process(pcm))

    override fun sendAudio(socket: LiveSocket, frame: ByteArray) = socket.send(frame)

    override fun onMessage(text: String) {
        val response = try {
            JSONObject(text)
        } catch (_: JSONException) {
            return
        }
        if (response.has("error_code")) {
            fail(CloudWire.failureForStatus(response.optInt("error_code")))
            return
        }
        if (configurationRejected) {
            fail(DictationFailure.Network)
            return
        }
        response.optJSONArray("tokens")?.let { tokens ->
            partial = buildString {
                for (index in 0 until tokens.length()) {
                    val token = tokens.optJSONObject(index) ?: continue
                    val value = token.opt("text") as? String ?: continue
                    if (value == "<fin>" || value == "<end>") continue
                    if (token.optBoolean("is_final")) confirmed.append(value) else append(value)
                }
            }
            publish()
        }
        if (response.optBoolean("finished")) complete()
    }

    override fun transcript() = confirmed.toString() + partial
    override fun finalTranscript() = confirmed.toString()
    override fun recoveryTranscript() = confirmed.toString()
    override fun isSettled() = false

    override fun startFinish(socket: LiveSocket) {
        if (socket.send("""{"type":"finalize"}""") && socket.send("")) {
            endSignalSent = true
        } else {
            fail(DictationFailure.Network)
        }
    }
}
