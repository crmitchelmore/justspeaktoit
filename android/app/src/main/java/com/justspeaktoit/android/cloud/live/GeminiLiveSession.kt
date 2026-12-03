package com.justspeaktoit.android.cloud.live

import com.justspeaktoit.android.cloud.BatchWire
import com.justspeaktoit.android.cloud.CloudModel
import com.justspeaktoit.android.cloud.CloudWire
import com.justspeaktoit.android.dictation.DictationFailure
import java.util.Base64
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

/** Direct Google transcription consumes only the server's input transcription channel. */
internal class GeminiLiveSession(
    private val model: CloudModel,
    language: String,
    words: List<String>,
    scheduler: LiveScheduler,
    sockets: LiveSocketFactory,
    listener: LiveTranscriptListener,
) : LiveSession(scheduler, sockets, listener, checkNotNull(model.live).sampleRate) {
    private val route = checkNotNull(model.live)
    private val languages = BatchWire.geminiLanguageCodes(language)
    private val vocabulary = words.asSequence().map(String::trim).filter(String::isNotEmpty).take(1_000).toList()
    private val segments = mutableListOf<String>()
    private var draft = ""
    private var activityStarted = false
    private var reconnects = 0
    override val failOnPreReadyOverflow = true
    override val finishDeadlineMs = 4_000L // GeminiLiveClient.finishBudgetSeconds

    override fun request(apiKey: String): LiveRequest {
        val endpoint = "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"
        return LiveRequest("$endpoint?${queryString(listOf("key" to apiKey.trim()))}", emptyMap())
    }

    override fun onSocketOpen(socket: LiveSocket) {
        val input = JSONObject().put(route.languageField, JSONArray(languages)).put("mode", "VERBATIM")
        if (vocabulary.isNotEmpty()) input.put(route.vocabularyField, JSONArray(vocabulary))
        val setup = JSONObject().put("model", "models/${model.apiName}")
            .put("generationConfig", JSONObject().put("responseModalities", JSONArray(listOf("TEXT"))))
            .put("inputAudioTranscription", input)
            .put("realtimeInputConfig", JSONObject().put("automaticActivityDetection", JSONObject().put("disabled", true)))
        if (!socket.send(JSONObject().put("setup", setup).toString())) fail(DictationFailure.Network)
    }

    override fun encode(pcm: ByteArray): List<ByteArray> {
        if (pcm.size % BYTES_PER_SAMPLE == 0) return listOf(pcm)
        fail(DictationFailure.Audio)
        return emptyList()
    }

    override fun sendAudio(socket: LiveSocket, frame: ByteArray): Boolean {
        // A recording is one client-delimited turn. Only Stop can end it.
        if (!activityStarted) {
            if (!socket.send("""{"realtimeInput":{"activityStart":{}}}""")) return false
            activityStarted = true
        }
        val audio = JSONObject().put("mimeType", "audio/pcm;rate=${route.sampleRate}")
            .put("data", Base64.getEncoder().encodeToString(frame))
        return socket.send(JSONObject().put("realtimeInput", JSONObject().put("audio", audio)).toString())
    }

    override fun onMessage(text: String) {
        val event = try { JSONObject(text) } catch (_: JSONException) { return }
        event.optJSONObject("error")?.let {
            val status = (it.opt("status") as? String ?: it.opt("code") as? String).orEmpty().uppercase()
            fail(when (status) {
                "UNAUTHENTICATED", "PERMISSION_DENIED", "AUTHENTICATION" -> DictationFailure.InvalidKey
                "RESOURCE_EXHAUSTED", "RATE_LIMIT_EXCEEDED", "QUOTA_EXCEEDED", "TOO_MANY_REQUESTS" -> DictationFailure.TooManyRequests
                else -> CloudWire.failureForStatus(it.optInt("code", 500))
            })
            return
        }
        if (event.optJSONObject("setupComplete") != null) markReady()
        if (event.optJSONObject("goAway") != null) {
            if (activityStarted || reconnects >= 3) fail(DictationFailure.Network) else {
                reconnects++
                reconnectAfterGoAway()
            }
            return
        }
        if (!ready) return
        val content = event.optJSONObject("serverContent") ?: return
        val final = content.optJSONObject("inputTranscription")?.optString("text")?.trim().orEmpty()
        val interim = content.optJSONObject("interimInputTranscription")?.optString("text")?.trim().orEmpty()
        if (final.isNotEmpty()) {
            segments += final
            draft = ""
            publish()
        } else if (interim.isNotEmpty()) {
            draft = interim
            publish()
        }
        if (endSignalSent && content.optJSONObject("inputTranscription") != null) complete()
    }

    override fun transcript() = (segments + draft).filter(String::isNotEmpty).joinToString(" ")
    override fun finalTranscript() = segments.joinToString(" ")
    override fun isSettled() = false

    override fun startFinish(socket: LiveSocket) = afterDrained {
        endSignalSent = socket.send("""{"realtimeInput":{"activityEnd":{}}}""")
        if (!endSignalSent) fail(DictationFailure.Network)
    }
}
