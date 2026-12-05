package com.justspeaktoit.android.cloud.live

import com.justspeaktoit.android.cloud.BatchWire
import com.justspeaktoit.android.cloud.CloudCatalog
import com.justspeaktoit.android.cloud.CloudModel
import com.justspeaktoit.android.dictation.DictationFailure
import org.json.JSONException
import org.json.JSONObject

/** Dedicated speech-to-text socket. Grok Voice has a different protocol. */
internal class XAISpeechLiveSession(
    private val model: CloudModel,
    private val language: String?,
    private val words: List<String>,
    scheduler: LiveScheduler,
    sockets: LiveSocketFactory,
    listener: LiveTranscriptListener,
) : LiveSession(scheduler, sockets, listener, checkNotNull(model.live).sampleRate) {
    private val route = checkNotNull(model.live)
    private val resampler = Pcm16Resampler(16_000, route.sampleRate)
    private val locked = StringBuilder()
    private val seen = mutableSetOf<Pair<Int, Double>>()
    private var partial = ""

    override fun request(apiKey: String): LiveRequest {
        val items = mutableListOf(
            "model" to model.apiName,
            "encoding" to "pcm",
            "sample_rate" to route.sampleRate.toString(),
            "interim_results" to "true",
        )
        // Both xAI speech routes share the language hints exported on the batch model.
        val batch = CloudCatalog.batchTranscriptionModels.single { it.catalogId == "xai/speech-to-text" }
        BatchWire.languageHint(batch, language)?.let { items += route.languageField to it }
        items += BatchWire.xaiKeyterms(words).map { route.vocabularyField to it }
        return LiveRequest("wss://api.x.ai/v1/stt?${queryString(items)}", mapOf("Authorization" to "Bearer $apiKey"))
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
            "transcript.created" -> markReady()
            "transcript.partial" -> updateTranscript(message)
            "transcript.done" -> {
                val full = (message.opt("text") as? String).orEmpty().trim()
                if (full.isNotEmpty()) {
                    locked.clear()
                    locked.append(full)
                }
                partial = ""
                complete()
            }
            "error" -> fail(DictationFailure.Server)
        }
    }

    private fun updateTranscript(message: JSONObject) {
        val words = (message.opt("text") as? String)?.trim() ?: return
        if (message.optBoolean("is_final")) {
            val start = (message.opt("start") as? Number)?.toDouble()
            if (words.isEmpty() || (start != null && !seen.add(message.optInt("channel_index") to start))) return
            if (locked.isNotEmpty()) locked.append(' ')
            locked.append(words)
            partial = ""
        } else {
            partial = words
        }
        publish()
    }

    override fun transcript() = listOf(locked.toString(), partial).filter(String::isNotEmpty).joinToString(" ")

    override fun recoveryTranscript() = locked.toString()

    // Neither a clean close nor expiration of the finish deadline confirms a transcript.
    override fun isSettled() = false

    override fun startFinish(socket: LiveSocket) {
        if (socket.send("""{"type":"audio.done"}""")) endSignalSent = true else fail(DictationFailure.Network)
    }
}
