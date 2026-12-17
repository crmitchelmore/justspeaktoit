package com.justspeaktoit.android.cloud

import com.justspeaktoit.android.corrections.PersonalCorrections
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.util.Locale
import java.util.UUID

/**
 * Lets another thread abort a blocking request: [cancel] disconnects the connection, which makes
 * any blocked write or read fail immediately.
 */
class CallHandle {
    @Volatile private var connection: HttpURLConnection? = null

    @Volatile var cancelled = false
        private set

    internal fun attach(conn: HttpURLConnection) {
        connection = conn
        if (cancelled) conn.disconnect()
    }

    /** Set when the user let the request go (from Settings), as opposed to a timeout or teardown. */
    @Volatile var released = false
        private set

    fun cancel() {
        cancelled = true
        connection?.disconnect()
    }

    /** Cancels on the user's behalf; the blocked call then throws [RequestReleasedException]. */
    fun release() {
        released = true
        cancel()
    }
}

/** A request the user stopped; callers treat it as a cancel, not a failure. */
class RequestReleasedException(cause: Throwable? = null) : Exception("Request released", cause)

/** Blocking cloud requests; [CloudClient] in production. [call] lets another thread abort them. */
interface CloudService {
    /**
     * [vocabulary] is the personal dictionary's terms; each provider bounds and sends them its own way.
     * [diarize] asks models that can tell speakers apart for `Speaker N:` turns (an imported file).
     */
    fun transcribe(
        model: CloudModel,
        apiKey: String,
        audio: File,
        languageTag: String?,
        call: CallHandle,
        format: SharedAudio.Format = SharedAudio.Format("wav", "audio/wav"),
        vocabulary: List<String> = emptyList(),
        diarize: Boolean = false,
    ): String

    /** [systemPrompt] is the full cleanup instruction, built by [CleanupPolicy.systemPrompt]. */
    fun cleanup(model: CleanupModel, apiKey: String, transcript: String, systemPrompt: String, call: CallHandle): String

    /** Sends a voice edit, built by [VoiceEditPolicy], to the cleanup model's route; returns the raw reply. */
    fun rewriteSelection(
        model: CleanupModel,
        apiKey: String,
        systemPrompt: String,
        userMessage: String,
        call: CallHandle,
    ): String
}

/**
 * Blocking HTTPS client; call from a background dispatcher. OpenAI-compatible providers share one
 * route; the other batch providers go through [BatchTranscriber]. Keys go only in each provider's
 * auth header and are never logged.
 */
class CloudClient(
    private val connectTimeoutMs: Int = 15_000,
    private val readTimeoutMs: Int = 120_000,
    /** The saved Azure Speech resource endpoint ([AzureSpeechCredential.ENDPOINT_SECRET]); blank for none. */
    azureEndpoint: () -> String = { "" },
) : CloudService {
    private val batch = BatchTranscriber(
        transport = { request, call -> exchange(request, call) },
        azureEndpoint = azureEndpoint,
    )

    override fun transcribe(
        model: CloudModel,
        apiKey: String,
        audio: File,
        languageTag: String?,
        call: CallHandle,
        format: SharedAudio.Format,
        vocabulary: List<String>,
        diarize: Boolean,
    ): String {
        if (!model.provider.isOpenAICompatible) {
            return batch.transcribe(model, apiKey, audio, languageTag, call, format, vocabulary, diarize)
        }
        // Whisper and GPT-4o transcription invent text from silence (#1788): a quiet recording comes back empty.
        if (WavFormat.isQuiet(audio)) return ""
        val prompt = PersonalCorrections.vocabularyPrompt(vocabulary)
        val multipart = CloudWire.multipart(
            fields = CloudWire.transcriptionFields(model, languageTag, prompt),
            fileField = "file",
            fileName = "dictation.${format.extension}",
            mimeType = format.mimeType,
            boundary = "jsti-" + UUID.randomUUID(),
        )
        val url = "${model.provider.baseUrl}/audio/transcriptions"
        val body = post(url, apiKey, multipart.contentType, call) { conn ->
            conn.setFixedLengthStreamingMode(multipart.contentLength(audio.length()))
            conn.outputStream.use { out ->
                out.write(multipart.head)
                audio.inputStream().use { it.copyTo(out) }
                out.write(multipart.tail)
            }
        }
        return CloudWire.transcriptText(body)
    }

    /** Sends cleanup to the model's own route: its native provider, or OpenRouter. */
    override fun cleanup(
        model: CleanupModel,
        apiKey: String,
        transcript: String,
        systemPrompt: String,
        call: CallHandle,
    ): String {
        val json = CloudWire.cleanupBody(model.apiName, transcript, CloudWire.cleanupMaxTokens(model), systemPrompt)
        return CloudWire.cleanupText(chat(model, apiKey, json, call))
    }

    override fun rewriteSelection(
        model: CleanupModel,
        apiKey: String,
        systemPrompt: String,
        userMessage: String,
        call: CallHandle,
    ): String {
        val json = CloudWire.chatBody(model.apiName, systemPrompt, userMessage, CloudWire.cleanupMaxTokens(model))
        return CloudWire.rewriteText(chat(model, apiKey, json, call))
    }

    /** Posts a chat completion to the model's own route and returns the response body. */
    private fun chat(model: CleanupModel, apiKey: String, json: String, call: CallHandle): String {
        val bytes = json.toByteArray()
        return post(CloudWire.cleanupUrl(model), apiKey, "application/json", call) { conn ->
            conn.setFixedLengthStreamingMode(bytes.size)
            conn.outputStream.use { it.write(bytes) }
        }
    }

    internal fun post(
        url: String,
        apiKey: String,
        contentType: String,
        call: CallHandle,
        write: (HttpURLConnection) -> Unit,
    ): String {
        val conn = URL(url).openConnection() as HttpURLConnection
        call.attach(conn)
        try {
            conn.requestMethod = "POST"
            conn.doOutput = true
            conn.connectTimeout = connectTimeoutMs
            conn.readTimeout = readTimeoutMs
            conn.setRequestProperty("Authorization", "Bearer $apiKey")
            conn.setRequestProperty("Content-Type", contentType)
            conn.setRequestProperty("Accept", "application/json")
            write(conn)
            val status = conn.responseCode
            if (status !in 200..299) {
                val error = runCatching {
                    conn.errorStream?.use { CloudWire.readBody(it, CloudWire.MAX_ERROR_BYTES) }
                }.getOrNull().orEmpty()
                throw CloudException(CloudWire.failureForStatus(status, error), "HTTP $status")
            }
            return conn.inputStream.use { CloudWire.readBody(it) }
        } catch (e: IOException) {
            if (call.released) throw RequestReleasedException(e)
            throw CloudException(CloudWire.failureForIo(e), "Network error", e)
        } finally {
            conn.disconnect()
        }
    }

    /**
     * One request of a [BatchTranscriber] job. A non-2xx status comes back with an empty body, so
     * the caller decides whether it ends the job; transport errors throw as in [post].
     */
    internal fun exchange(request: BatchWire.Request, call: CallHandle): BatchWire.Response {
        val conn = URL(request.url).openConnection() as HttpURLConnection
        call.attach(conn)
        try {
            conn.requestMethod = request.method
            conn.instanceFollowRedirects = false
            conn.connectTimeout = connectTimeoutMs
            conn.readTimeout = readTimeoutMs
            request.headers.forEach { (name, value) -> conn.setRequestProperty(name, value) }
            when (val body = request.body) {
                BatchWire.Body.None -> Unit
                is BatchWire.Body.Json -> {
                    val bytes = body.text.toByteArray()
                    conn.doOutput = true
                    conn.setFixedLengthStreamingMode(bytes.size)
                    conn.outputStream.use { it.write(bytes) }
                }
                is BatchWire.Body.Audio -> {
                    conn.doOutput = true
                    conn.setFixedLengthStreamingMode(body.file.length())
                    conn.outputStream.use { out -> body.file.inputStream().use { it.copyTo(out) } }
                }
                is BatchWire.Body.Form -> {
                    conn.doOutput = true
                    conn.setFixedLengthStreamingMode(body.multipart.contentLength(body.file.length()))
                    conn.outputStream.use { out ->
                        out.write(body.multipart.head)
                        body.file.inputStream().use { it.copyTo(out) }
                        out.write(body.multipart.tail)
                    }
                }
                is BatchWire.Body.Base64Json -> {
                    conn.doOutput = true
                    conn.setFixedLengthStreamingMode(body.contentLength())
                    conn.outputStream.use { body.writeTo(it) }
                }
            }
            val status = conn.responseCode
            if (status !in 200..299) {
                conn.errorStream?.close()
                return BatchWire.Response(status, "")
            }
            val headers = conn.headerFields.orEmpty().entries
                .filter { (name, values) -> name != null && !values.isNullOrEmpty() }
                .associate { (name, values) -> name.lowercase(Locale.ROOT) to values.first() }
            val text = conn.inputStream.use { CloudWire.readBody(it, BatchWire.MAX_RESPONSE_BYTES) }
            return BatchWire.Response(status, text, headers)
        } catch (e: IOException) {
            if (call.released) throw RequestReleasedException(e)
            throw CloudException(CloudWire.failureForIo(e), "Network error", e)
        } finally {
            conn.disconnect()
        }
    }
}
