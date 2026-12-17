package com.justspeaktoit.android.local

import org.json.JSONObject
import java.util.Locale

/** A downloaded ASR pin. [catalogId] names the checkpoint, not the platform-specific weights or API. */
data class WhisperModel(
    override val catalogId: String,
    override val displayName: String,
    override val summary: String,
    val quantization: String,
    val multilingual: Boolean,
    val decoder: Decoder,
    val provenance: String,
    override val url: String,
    override val filename: String,
    override val bytes: Long,
    override val sha256: String,
    override val license: String,
    override val allowedHosts: List<String>,
    override val minimumDeviceMemoryBytes: Long?,
    val supportedLanguageCodes: Set<String> = emptySet(),
    val fallbackLanguage: String? = null,
) : PinnedModel {
    /** Stable JNI values, checked against the SpeakCore export, not enum ordinals. */
    enum class Decoder(val nativeID: Int) { Whisper(0), ParakeetTDT(1), CohereTranscribe(2) }
}

/**
 * Reads `whisper_models.json`, which `WhisperCppAndroidExportTests` generates from SpeakCore, so the
 * models, URLs and checksums are never copied by hand.
 */
object WhisperCatalog {
    const val ASSET = "whisper_models.json"

    fun parse(json: String): List<WhisperModel> {
        val document = JSONObject(json)
        require(document.getInt("version") == 3) { "Unsupported transcription catalogue version" }
        val models = document.getJSONArray("models")
        return (0 until models.length()).map { index ->
            val model = models.getJSONObject(index)
            val hosts = model.getJSONArray("allowedHosts")
            val repository = model.getString("repository")
            val revision = model.getString("revision")
            val languages = model.optJSONArray("supportedLanguageCodes")
            WhisperModel(
                catalogId = model.getString("catalogId"),
                displayName = model.getString("displayName"),
                summary = model.getString("summary"),
                quantization = model.getString("quantization"),
                multilingual = model.getBoolean("multilingual"),
                decoder = when (model.getString("decoder")) {
                    "whisper" -> WhisperModel.Decoder.Whisper
                    "parakeetTDT" -> WhisperModel.Decoder.ParakeetTDT
                    "cohereTranscribe" -> WhisperModel.Decoder.CohereTranscribe
                    else -> throw IllegalArgumentException("Unsupported transcription decoder")
                },
                provenance = model.getString("provenance"),
                url = model.getString("url"),
                filename = model.getString("filename"),
                bytes = model.getLong("bytes"),
                sha256 = model.getString("sha256").lowercase(Locale.ROOT),
                license = model.getString("license"),
                allowedHosts = (0 until hosts.length()).map(hosts::getString),
                minimumDeviceMemoryBytes = if (model.isNull("minimumDeviceMemoryBytes")) {
                    null
                } else {
                    model.getLong("minimumDeviceMemoryBytes")
                },
                supportedLanguageCodes = languages?.let { codes ->
                    (0 until codes.length()).map(codes::getString).toSet()
                }.orEmpty(),
                fallbackLanguage = if (model.isNull("fallbackLanguage")) null else model.getString("fallbackLanguage"),
            ).also {
                require(model.getInt("nativeID") == it.decoder.nativeID) { "Incorrect native decoder" }
                val cohere = it.decoder == WhisperModel.Decoder.CohereTranscribe
                PinnedModels.requireSafe(it, if (cohere) GGUF else GGML)
                if (cohere) {
                    require(it.fallbackLanguage in it.supportedLanguageCodes) { "Missing Cohere language policy" }
                }
                require(REVISION.matches(revision) && it.url == "https://huggingface.co/$repository/resolve/$revision/${it.filename}") {
                    "Model URL does not match the pinned revision"
                }
            }
        }
    }

    /** See [PinnedModels.offered]. */
    fun offered(models: List<WhisperModel>, totalMemoryBytes: Long, installed: Set<String>): List<WhisperModel> =
        PinnedModels.offered(models, totalMemoryBytes, installed)

    fun find(models: List<WhisperModel>, id: String?): WhisperModel? = PinnedModels.find(models, id)

    private val GGML = Regex("[A-Za-z0-9._-]+\\.bin")
    private val GGUF = Regex("[A-Za-z0-9._-]+\\.gguf")
    private val REVISION = Regex("[0-9a-f]{40}")
}
