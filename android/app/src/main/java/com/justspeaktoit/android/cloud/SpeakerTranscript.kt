package com.justspeaktoit.android.cloud

/**
 * SpeakCore's `SpeakerDiarization.labelledTranscript` and `SpeakerTranscript`: speaker turns laid out
 * as `Speaker N: text` lines, and the naming rules History uses. Names live in the transcript text,
 * so a renamed speaker syncs with it and shows on every platform. Keep in step with
 * `Sources/SpeakCore/Transcription/SpeakerTranscript.swift`.
 */
object SpeakerTranscript {
    const val YOU_NAME = "You"
    const val MAXIMUM_NAME_LENGTH = 40

    /** Swift's `Character.isNewline` set, so both platforms accept the same names. */
    private const val NEWLINES = "\n\r\u000B\u000C\u0085\u2028\u2029"

    /** One fragment of a transcript; `text` carries its own leading spacing, a null speaker continues. */
    data class Piece(val speaker: String?, val text: String)

    /** `Speaker N: text` lines, numbered by first appearance, or null for fewer than two speakers. */
    fun labelled(pieces: List<Piece>): String? {
        val order = LinkedHashMap<String, Int>()
        val turns = mutableListOf<Pair<Int, StringBuilder>>()
        var leading = ""
        for (piece in pieces) {
            val raw = piece.speaker?.trim().orEmpty()
            if (raw.isNotEmpty()) {
                val index = order.getOrPut(raw) { order.size + 1 }
                if (turns.lastOrNull()?.first == index) {
                    turns.last().second.append(piece.text)
                } else {
                    turns += index to StringBuilder(leading + piece.text)
                    leading = ""
                }
            } else if (turns.isEmpty()) {
                leading += piece.text
            } else {
                turns.last().second.append(piece.text)
            }
        }
        if (order.size < 2) return null
        return turns.mapNotNull { (speaker, text) ->
            text.toString().trim().takeIf { it.isNotEmpty() }?.let { "Speaker $speaker: $it" }
        }.joinToString("\n")
    }

    /** Distinct labels in order of appearance, or empty when [text] is not speaker-labelled. */
    fun speakers(text: String): List<String> {
        val labels = mutableListOf<String>()
        for (line in text.split("\n")) {
            val trimmed = line.trim(' ', '\t')
            if (trimmed.isBlank()) continue
            val label = label(trimmed) ?: return emptyList()
            if (label !in labels) labels += label
        }
        return if (labels.size > 1) labels else emptyList()
    }

    fun validName(name: String): String? {
        val trimmed = name.trim()
        if (trimmed.isEmpty() || trimmed.length > MAXIMUM_NAME_LENGTH || ':' in trimmed ||
            trimmed.any { it in NEWLINES }
        ) {
            return null
        }
        return trimmed
    }

    /** Replaces [label] at the start of each of its lines with [name]; anything invalid is unchanged. */
    fun renaming(label: String, name: String, text: String): String {
        val valid = validName(name) ?: return text
        if (valid == label || label !in speakers(text)) return text
        return text.split("\n").joinToString("\n") { line ->
            val leading = line.takeWhile { it == ' ' || it == '\t' }
            val rest = line.drop(leading.length)
            if (rest.startsWith("$label: ")) leading + valid + rest.drop(label.length) else line
        }
    }

    /** Whether [catalogId]'s Android batch route returns `Speaker N:` turns for an imported file. */
    fun labelsSpeakers(catalogId: String?): Boolean {
        val id = catalogId ?: return false
        return id in SPEAKER_MODELS || SPEAKER_PROVIDERS.any { id.startsWith(it) && !id.endsWith("-streaming") }
    }

    // Android's own diarizing routes plus models other platforms label with, whose entries arrive by sync.
    private val SPEAKER_PROVIDERS = listOf(
        "deepgram/", "assemblyai/", "elevenlabs/", "speechmatics/", "gladia/", "azure/", "revai/",
    )
    private val SPEAKER_MODELS = setOf(
        "mistral/voxtral-mini-transcribe-3-0", "mistral/voxtral-small-transcribe-3-0", "modulate/velma-2-stt-batch",
        "soniox/stt-async-v6", "google/gemini-3.5-transcribe", "openai/gpt-4o-transcribe-diarize",
        "xai/speech-to-text", "mistral/voxtral-mini-latest", "modulate/velma-2-stt-streaming",
    )

    fun isProviderLabel(label: String): Boolean =
        label.startsWith("Speaker ") && label.length > "Speaker ".length &&
            label.drop("Speaker ".length).all { it.isDigit() }

    /**
     * Speakers to offer for naming: the polished transcript's, or the raw one's when cleanup dropped
     * them. Text known to hold several voices (an imported file) always counts; otherwise only while a
     * `Speaker N` label or a speaker marked You remains, so notes like `Note: …` are never offered.
     */
    fun namingCandidates(raw: String?, polished: String?, knownMultiSpeaker: Boolean): List<String> {
        val fromPolished = speakers(polished.orEmpty())
        val found = fromPolished.ifEmpty { speakers(raw.orEmpty()) }
        if (!knownMultiSpeaker && found.none { isProviderLabel(it) || it == YOU_NAME }) return emptyList()
        return found
    }

    /**
     * Cleanup output that keeps [raw]'s speaker turns: unchanged when every label survived in order,
     * relabelled when it returned one line per turn, otherwise [raw].
     */
    fun keepingTurns(raw: String, cleaned: String): String {
        if (speakers(raw).size < 2) return cleaned
        val rawLabels = lines(raw).mapNotNull(::label)
        val output = lines(cleaned)
        if (output.size == rawLabels.size && output.mapNotNull(::label) == rawLabels) return cleaned
        // Labels kept but moved, or turns merged or split: who said what is no longer trustworthy.
        if (output.size != rawLabels.size || output.any { label(it) != null }) return raw
        return rawLabels.zip(output).joinToString("\n") { (label, line) ->
            val body = if (line.startsWith("$label: ")) line.drop(label.length + 2) else line
            "$label: ${body.trim(' ', '\t')}"
        }
    }

    private fun lines(text: String): List<String> =
        text.split("\n").map { it.trim(' ', '\t') }.filter { it.isNotEmpty() }

    private fun label(line: String): String? {
        val index = line.indexOf(": ")
        if (index < 0) return null
        val label = line.substring(0, index)
        if (validName(label) != label || line.substring(index + 2).isBlank()) return null
        return label
    }
}
