package com.justspeaktoit.android.cloud.live

import com.justspeaktoit.android.cloud.BatchWire
import com.justspeaktoit.android.cloud.CloudModel
import com.justspeaktoit.android.dictation.DictationFailure
import java.util.UUID
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

/** Muse authorises in its first message and acknowledges readiness before accepting PCM. */
internal class MetaMuseLiveSession(
    private val model: CloudModel,
    private val language: String?,
    words: List<String>,
    scheduler: LiveScheduler,
    sockets: LiveSocketFactory,
    listener: LiveTranscriptListener,
) : LiveSession(scheduler, sockets, listener, checkNotNull(model.live).sampleRate) {
    private val route = checkNotNull(model.live)
    private val resampler = Pcm16Resampler(16_000, route.sampleRate)
    private val keywords = LiveVocabulary.bounded(words, count = 100, length = 100)
    private val turns = linkedMapOf<Long, String>()
    private var draft = ""
    private var retried = false
    override val failOnPreReadyOverflow = true
    override val finishDeadlineMs = 5_000L // MetaMuseLiveClient.finishBudget

    override fun request(apiKey: String) =
        LiveRequest("wss://api.meta.ai/v1/asr/realtime?sessionId=${UUID.randomUUID()}", emptyMap())

    override fun onSocketOpen(socket: LiveSocket) {
        val setup = JSONObject().put("authorization", JSONObject().put("accessToken", apiKey?.trim()))
            .put("audioEncoding", "PCM_${route.sampleRate / 1000}KHZ").put("model", model.apiName)
            .put("mode", "PUSH_TO_TALK").put("partialMode", "CUMULATIVE").put("emitAudioProgress", false)
        BatchWire.languageHint(model, language)?.let { setup.put(route.languageField, JSONArray(listOf(it))) }
        if (keywords.isNotEmpty()) setup.put(route.vocabularyField, JSONArray(keywords))
        if (!socket.send(setup.toString())) fail(DictationFailure.Network)
    }

    override fun retryBeforeReady(failure: DictationFailure, closeCode: Int?): Boolean {
        if (retried || failure !in setOf(DictationFailure.Network, DictationFailure.NetworkTimeout) ||
            (closeCode != null && closeCode != 1011)) return false
        retried = true
        return true
    }

    override fun encode(pcm: ByteArray): List<ByteArray> {
        if (pcm.size % BYTES_PER_SAMPLE == 0) return listOf(resampler.process(pcm))
        fail(DictationFailure.Audio)
        return emptyList()
    }

    override fun sendAudio(socket: LiveSocket, frame: ByteArray) = socket.send(frame)

    override fun onMessage(text: String) {
        val event = try { JSONObject(text) } catch (_: JSONException) { return }
        if (!event.has("type") && event.opt("sessionId") is String) {
            markReady()
            return
        }
        when (event.optString("type")) {
            "error" -> {
                val message = event.optString("message").lowercase()
                fail(when {
                    listOf("auth", "token", "credential").any(message::contains) -> DictationFailure.InvalidKey
                    listOf("rate", "quota", "concurrency").any(message::contains) -> DictationFailure.TooManyRequests
                    else -> DictationFailure.Server
                })
            }
            "transcript" -> if (ready) {
                draft = (event.opt("transcript") as? String)?.trim() ?: return
                publish()
            }
            "speechComplete" -> if (ready) {
                val id = (event.opt("turnId") as? Number)?.toLong() ?: return
                val segment = (event.opt("transcript") as? String)?.trim() ?: return
                if (turns.containsKey(id)) return
                turns[id] = segment
                draft = ""
                publish()
                if (endSignalSent) complete()
            }
        }
    }

    override fun onSocketClosed(code: Int, reason: String) {
        if (code == 1013) fail(DictationFailure.TooManyRequests) else super.onSocketClosed(code, reason)
    }

    override fun transcript() = (turns.values + draft).filter(String::isNotEmpty).joinToString(" ")
    override fun finalTranscript() = turns.values.filter(String::isNotEmpty).joinToString(" ")
    override fun isSettled() = false

    override fun startFinish(socket: LiveSocket) = afterDrained {
        endSignalSent = socket.send("""{"type":"endStream"}""")
        if (!endSignalSent) fail(DictationFailure.Network)
    }
}
