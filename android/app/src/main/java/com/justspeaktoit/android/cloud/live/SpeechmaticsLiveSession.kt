package com.justspeaktoit.android.cloud.live

import com.justspeaktoit.android.cloud.CloudModel
import com.justspeaktoit.android.dictation.DictationFailure
import java.util.Locale
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

/** Uses the same EU realtime endpoint and 100 ms raw PCM framing as the iOS route. */
internal class SpeechmaticsLiveSession(
    private val model: CloudModel,
    private val language: String?,
    private val words: List<String>,
    scheduler: LiveScheduler,
    sockets: LiveSocketFactory,
    listener: LiveTranscriptListener,
) : LiveSession(scheduler, sockets, listener, checkNotNull(model.live).sampleRate) {
    private val route = checkNotNull(model.live)
    private val frameBytes = route.sampleRate * BYTES_PER_SAMPLE / 10
    private val framer = PcmFramer(frameBytes, frameBytes)
    private val confirmed = StringBuilder()
    private var partial = ""
    private var sentFrames = 0
    private var acknowledged = 0
    override val finishDeadlineMs = 5_000L
    override val failOnPreReadyOverflow = true

    override fun request(apiKey: String) =
        LiveRequest("wss://eu.rt.speechmatics.com/v2/", mapOf("Authorization" to "Bearer $apiKey"))

    override fun onSocketOpen(socket: LiveSocket) {
        val config = JSONObject()
            .put(route.languageField, language ?: Locale.getDefault().language.ifEmpty { "en" })
            .put("model", model.apiName)
            .put("max_delay", 0.7)
            .put("enable_partials", true)
        val vocab = LiveVocabulary.bounded(words, count = 100, length = 100)
        if (vocab.isNotEmpty()) {
            val entries = JSONArray()
            vocab.forEach { entries.put(JSONObject().put("content", it)) }
            config.put(route.vocabularyField, entries)
        }
        val audio = JSONObject().put("type", "raw").put("encoding", "pcm_s16le").put("sample_rate", route.sampleRate)
        val start = JSONObject().put("message", "StartRecognition")
            .put("audio_format", audio).put("transcription_config", config)
        if (!socket.send(start.toString())) fail(DictationFailure.Network)
    }

    override fun encode(pcm: ByteArray) = framer.push(pcm)
    override fun encodeTail() = framer.finish()

    override fun sendAudio(socket: LiveSocket, frame: ByteArray): Boolean =
        socket.send(frame).also { if (it) sentFrames++ }

    override fun onMessage(text: String) {
        val event = try { JSONObject(text) } catch (_: JSONException) { return }
        when (event.optString("message")) {
            "RecognitionStarted" -> markReady()
            "AudioAdded" -> acknowledged = maxOf(acknowledged, event.optInt("seq_no"))
            "AddPartialTranscript", "AddTranscript" -> {
                val segment = ((event.optJSONObject("metadata")?.opt("transcript") as? String)
                    ?: (event.opt("transcript") as? String))?.trim().orEmpty()
                if (segment.isEmpty()) return
                if (event.optString("message") == "AddPartialTranscript") {
                    partial = segment
                } else {
                    if (confirmed.isNotEmpty()) confirmed.append(' ')
                    confirmed.append(segment)
                    partial = ""
                }
                publish()
            }
            "EndOfTranscript" -> if (endSignalSent) complete() else fail(DictationFailure.Server)
            "Error" -> fail(when (event.optString("type").lowercase(Locale.ROOT)) {
                "not_authorised", "not_authorized", "not_allowed" -> DictationFailure.InvalidKey
                "quota_exceeded", "timelimit_exceeded" -> DictationFailure.OutOfCredit
                else -> DictationFailure.Server
            })
        }
    }

    override fun transcript() = listOf(confirmed.toString(), partial).filter(String::isNotEmpty).joinToString(" ")
    override fun finalTranscript() = confirmed.toString()
    override fun recoveryTranscript() = confirmed.toString()
    override fun isSettled() = false

    override fun startFinish(socket: LiveSocket) {
        afterDrained {
            endSignalSent = socket.send(JSONObject().put("message", "EndOfStream")
                .put("last_seq_no", maxOf(acknowledged, sentFrames)).toString())
        }
    }
}
