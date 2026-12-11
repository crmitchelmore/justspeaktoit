package com.justspeaktoit.android.cloud.live

import com.justspeaktoit.android.cloud.AzureSpeechCredential
import com.justspeaktoit.android.cloud.CloudException
import com.justspeaktoit.android.cloud.CloudModel
import com.justspeaktoit.android.dictation.DictationFailure
import java.util.Base64
import java.util.UUID
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

/** Voice Live has multiple VAD items; the dedicated MAI endpoint has one manually committed interval. */
internal class AzureLiveSession(
    private val model: CloudModel,
    private val endpoint: () -> String,
    scheduler: LiveScheduler,
    sockets: LiveSocketFactory,
    listener: LiveTranscriptListener,
) : LiveSession(scheduler, sockets, listener, checkNotNull(model.live).sampleRate) {
    private val route = checkNotNull(model.live)
    private val dedicated = model.apiName == "mai-transcribe-2-streaming"
    private val resampler = Pcm16Resampler(16_000, route.sampleRate)
    private val eventPrefix = UUID.randomUUID().toString()
    private val commitId = "$eventPrefix-commit"
    private val items = linkedMapOf<String, Item>()
    private var setupSent = false
    private var commitAck = false
    private var barrierAck = dedicated
    override val failOnPreReadyOverflow = true
    override val finishDeadlineMs = route.finalizeBudgetMs
    override val finishReadyDeadlineMs = 2_000L

    private class Item {
        val deltas = StringBuilder()
        var intermediate = ""
        var final: String? = null
        var failed = false
        val settled get() = failed || final != null
        val display get() = if (failed) "" else final ?: (deltas.toString() + intermediate)
    }

    override fun request(apiKey: String): LiveRequest {
        val resource = endpoint()
        if (resource.isBlank()) throw CloudException(DictationFailure.InvalidKey, "Add the Azure HTTPS resource endpoint.")
        val connection = AzureSpeechCredential.connection(apiKey, resource)
        val host = connection.origin.removePrefix("https://")
        val url = if (dedicated) {
            val resourceHost = host.replace(".cognitiveservices.azure.com", ".services.ai.azure.com")
            "wss://$resourceHost/mai/v1/realtime?intent=transcription"
        } else {
            "wss://$host/voice-live/realtime?api-version=${checkNotNull(route.apiVersion)}&model=gpt-4.1"
        }
        return LiveRequest(url, mapOf("api-key" to connection.apiKey), allowRedirects = false)
    }

    override fun onSocketOpen(socket: LiveSocket) {
        val input = JSONObject().put("model", model.apiName)
        val config = if (dedicated) {
            val format = JSONObject().put("type", "audio/pcm").put("rate", route.sampleRate)
            val audio = JSONObject().put("format", format).put("transcription", input)
                .put("turn_detection", JSONObject.NULL).put("noise_reduction", JSONObject.NULL)
            JSONObject().put("type", "transcription").put("audio", JSONObject().put("input", audio))
        } else {
            JSONObject().put("modalities", JSONArray(listOf("text"))).put("input_audio_format", "pcm16")
                .put("input_audio_sampling_rate", route.sampleRate).put("input_audio_transcription", input)
                .put("turn_detection", JSONObject().put("type", "azure_semantic_vad")
                    .put("create_response", false).put("silence_duration_ms", 500))
        }
        setupSent = socket.send(update("$eventPrefix-setup", config))
        if (!setupSent) fail(DictationFailure.Network)
    }

    private fun update(id: String, config: JSONObject) =
        JSONObject().put("type", "session.update").put("event_id", id).put("session", config).toString()

    override fun encode(pcm: ByteArray): List<ByteArray> {
        if (pcm.size % BYTES_PER_SAMPLE == 0) return listOf(resampler.process(pcm))
        fail(DictationFailure.Audio)
        return emptyList()
    }
    override fun sendAudio(socket: LiveSocket, frame: ByteArray): Boolean =
        socket.send(JSONObject().put("type", "input_audio_buffer.append").put("audio", Base64.getEncoder().encodeToString(frame)).toString())

    override fun onMessage(text: String) {
        val event = try { JSONObject(text) } catch (_: JSONException) {
            fail(DictationFailure.Server)
            return
        }
        val type = event.opt("type") as? String ?: return
        val itemId = if (dedicated) "mai-input" else (event.opt("item_id") as? String)?.takeIf(String::isNotEmpty)
        when (type) {
            "session.updated" -> if (setupSent) {
                if (!ready) markReady() else if (endSignalSent) barrierAck = true
            }
            "input_audio_buffer.committed" -> {
                if (itemId != null) {
                    val _ = items.getOrPut(itemId, ::Item)
                }
                if (endSignalSent) commitAck = true
            }
            "error" -> {
                val details = event.optJSONObject("error")
                val id = details?.opt("event_id") as? String
                if (!dedicated && endSignalSent && details?.optString("code") == "input_audio_buffer_commit_empty" &&
                    (id == null || id == commitId)) commitAck = true
                else { fail(DictationFailure.Server); return }
            }
            else -> if (itemId != null && ready && type.startsWith(INPUT_PREFIX)) {
                updateItem(itemId, type.removePrefix(INPUT_PREFIX), event)
            }
        }
        settle()
    }

    private fun updateItem(id: String, type: String, event: JSONObject) {
        if (type !in setOf("delta", "intermediate", "completed", "failed")) return
        val item = items.getOrPut(id, ::Item)
        if (item.settled) return
        when (type) {
            "delta" -> {
                val delta = event.opt("delta") as? String ?: return
                if (delta.isEmpty()) return
                item.deltas.append(delta)
                item.intermediate = ""
            }
            "intermediate" -> item.intermediate = event.opt("intermediate") as? String ?: return
            "completed" -> {
                if (dedicated && event.opt("transcript") !is String) return
                if (dedicated && !endSignalSent) { fail(DictationFailure.Server); return }
                item.final = event.optString("transcript", "").trim()
            }
            "failed" -> {
                if (dedicated) { fail(DictationFailure.Server); return }
                item.failed = true
            }
        }
        publish()
    }

    private fun settle() {
        if (done || !endSignalSent || !commitAck || !barrierAck || items.values.any { !it.settled }) return
        if (dedicated && items["mai-input"]?.final == null) return
        if (finalTranscript().isEmpty() && items.values.any { it.failed }) fail(DictationFailure.Server)
        else afterDrained { complete() }
    }

    override fun transcript() = items.values.map { it.display.trim() }.filter(String::isNotEmpty).joinToString(" ")
    override fun finalTranscript() = items.values.mapNotNull { it.final }.filter(String::isNotEmpty).joinToString(" ")
    override fun isSettled() = false

    override fun startFinish(socket: LiveSocket) = afterDrained {
        val commit = JSONObject().put("type", "input_audio_buffer.commit").put("event_id", commitId)
        if (!socket.send(commit.toString())) { fail(DictationFailure.Network); return@afterDrained }
        endSignalSent = dedicated || socket.send(update("$eventPrefix-barrier", JSONObject().put("modalities", JSONArray(listOf("text")))))
        if (!endSignalSent) fail(DictationFailure.Network)
    }

    private companion object {
        const val INPUT_PREFIX = "conversation.item.input_audio_transcription."
    }
}
