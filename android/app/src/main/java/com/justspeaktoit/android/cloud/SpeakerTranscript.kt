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

    /** Number speakers by first nonblank turn, or return null for fewer than two voices with text. */
    fun labelled(pieces: List<Piece>): String? {
        val turns = mutableListOf<Pair<String, StringBuilder>>()
        var leading = ""
        for (piece in pieces) {
            val raw = piece.speaker?.trim().orEmpty()
            if (raw.isNotEmpty()) {
                if (turns.lastOrNull()?.first == raw) {
                    turns.last().second.append(piece.text)
                } else {
                    turns += raw to StringBuilder(leading + piece.text)
                    leading = ""
                }
            } else if (turns.isEmpty()) {
                leading += piece.text
            } else {
                turns.last().second.append(piece.text)
            }
        }
        if (turns.size < 2) return null
        val order = mutableMapOf<String, Int>()
        val lines = turns.mapNotNull { (speaker, text) ->
            val body = text.toString().trim()
            if (body.isEmpty()) return@mapNotNull null
            val number = order.getOrPut(speaker) { order.size + 1 }
            "Speaker $number: $body"
        }
        return if (order.size > 1) lines.joinToString("\n") else null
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

    fun wouldMerge(label: String, name: String, speakers: List<String>): Boolean =
        validName(name)?.let { it != label && it in speakers } == true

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

    /** History only: synced speakers can come from models Android cannot request. */
    fun labelsSpeakers(catalogId: String?): Boolean {
        val id = catalogId ?: return false
        return id in GeneratedCloudCatalog.speakerHistoryModelIds ||
            (!id.endsWith("-streaming") && GeneratedCloudCatalog.legacySpeakerHistoryPrefixes.any { id.startsWith(it) })
    }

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
