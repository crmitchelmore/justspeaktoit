package com.justspeaktoit.android.cloud.live

import com.justspeaktoit.android.cloud.BatchWire
import com.justspeaktoit.android.cloud.CloudModel
import com.justspeaktoit.android.dictation.DictationFailure
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

/** Solaria uses a single-use session URL, accepts raw PCM on open, and ends on end_session. */
internal class GladiaLiveSession(
    private val model: CloudModel,
    private val language: String?,
    scheduler: LiveScheduler,
    sockets: LiveSocketFactory,
    listener: LiveTranscriptListener,
    private val setup: GladiaLiveSetup = OkHttpGladiaSetup,
) : LiveSession(scheduler, sockets, listener, checkNotNull(model.live).sampleRate) {
    private val route = checkNotNull(model.live)
    private val ids = mutableSetOf<String>()
    private val finals = mutableListOf<String>()
    private var draft = ""
    override val failOnPreReadyOverflow = true
    // Stop may inherit up to two seconds of setup, within the normal ten-second connection deadline.
    override val finishDeadlineMs = 2_000L + 1_500L + route.finalizeBudgetMs

    override fun request(apiKey: String) =
        LiveRequest("https://api.gladia.io/v2/live", mapOf("x-gladia-key" to apiKey.trim()), allowRedirects = false)

    override fun prepareConnection(
        request: LiveRequest,
        callback: (Result<LiveRequest>) -> Unit,
    ): LiveScheduler.Cancellable {
        val hint = BatchWire.languageHint(model, language)
        val languages = JSONObject().put("languages", JSONArray(listOfNotNull(hint))).put("code_switching", hint == null)
        val messages = JSONObject().put("receive_partial_transcripts", true).put("receive_final_transcripts", true)
            .put("receive_lifecycle_events", true).put("receive_errors", true).put("receive_speech_events", false)
            .put("receive_pre_processing_events", false).put("receive_realtime_processing_events", false)
            .put("receive_post_processing_events", false).put("receive_acknowledgments", false)
        val body = JSONObject().put("model", model.apiName).put("encoding", "wav/pcm").put("bit_depth", 16)
            .put("sample_rate", route.sampleRate).put("channels", 1).put("language_config", languages)
            .put("messages_config", messages)
        return setup.start(request, body.toString(), callback)
    }

    override fun onSocketOpen(socket: LiveSocket) = markReady()
    override fun encode(pcm: ByteArray): List<ByteArray> {
        if (pcm.size % BYTES_PER_SAMPLE == 0) return listOf(pcm)
        fail(DictationFailure.Audio)
        return emptyList()
    }
    override fun sendAudio(socket: LiveSocket, frame: ByteArray) = socket.send(frame)

    override fun onMessage(text: String) {
        val event = try { JSONObject(text) } catch (_: JSONException) { return }
        val type = event.optString("type")
        if (type in ADD_ON_EVENTS) return
        val error = event.opt("error")
        if (type == "error" || error is JSONObject || (error is String && error.isNotEmpty())) {
            fail(DictationFailure.Server)
            return
        }
        when (type) {
            "end_session" -> if (endSignalSent) complete() else fail(DictationFailure.Server)
            "transcript" -> event.optJSONObject("data")?.let(::receiveUtterance)
        }
    }

    private fun receiveUtterance(data: JSONObject) {
        val final = data.opt("is_final") as? Boolean ?: return
        val id = data.opt("id") as? String
        val text = (data.optJSONObject("utterance")?.opt("text") as? String)?.trim() ?: return
        if (!ready || text.isEmpty() || (id != null && id in ids)) return
        if (final) {
            if (id != null) ids += id
            finals += text
            draft = ""
        } else draft = text
        publish()
    }

    override fun transcript() = (finals + draft).filter(String::isNotEmpty).joinToString(" ")
    override fun finalTranscript() = finals.joinToString(" ")
    override fun isSettled() = false

    override fun startFinish(socket: LiveSocket) = afterDrained {
        endSignalSent = socket.send("""{"type":"stop_recording"}""")
        if (endSignalSent) afterDrained { after(route.finalizeBudgetMs) { fail(DictationFailure.NetworkTimeout) } }
        else fail(DictationFailure.Network)
    }

    private companion object {
        val ADD_ON_EVENTS = setOf("translation", "named_entity_recognition", "sentiment_analysis",
            "post_transcript", "post_final_transcript", "post_chapterization", "post_summarization")
    }
}
