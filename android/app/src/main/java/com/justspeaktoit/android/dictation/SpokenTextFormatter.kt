package com.justspeaktoit.android.dictation

import com.justspeaktoit.android.cloud.DictationStylePreset
import com.justspeaktoit.android.cloud.GeneratedCloudCatalog
import com.justspeaktoit.android.corrections.CorrectionRule
import com.justspeaktoit.android.corrections.PersonalCorrections
import java.text.BreakIterator
import java.util.Locale

data class SpokenFormatting(
    val enabled: Boolean = GeneratedCloudCatalog.SPOKEN_FORMATTING_ENABLED,
    val style: DictationStylePreset = DictationStylePreset.entries.first {
        it.id == GeneratedCloudCatalog.DEFAULT_DICTATION_STYLE
    },
) {
    /** A correction may itself contain a command word. Only interpret the recogniser's words. */
    internal fun finalText(raw: String, corrections: List<CorrectionRule>): String {
        val text = if (enabled) SpokenTextFormatter.format(raw, style) else raw
        return PersonalCorrections.apply(text, corrections)
    }
}

/** The traversal in SpeakCore's SpokenTextFormatter, with its ordered rules generated from the same source. */
internal object SpokenTextFormatter {
    private val email = Regex(GeneratedCloudCatalog.SPOKEN_EMAIL)
    private val dot = Regex(GeneratedCloudCatalog.SPOKEN_DOT)
    private val handle = Regex(GeneratedCloudCatalog.SPOKEN_HANDLE)
    private val bullet = Regex(GeneratedCloudCatalog.SPOKEN_BULLET)
    private val numberGuards = GeneratedCloudCatalog.spokenNumberGuards.map(::Regex)
    private val numberedItems = compile(GeneratedCloudCatalog.spokenNumberedItems)
    private val punctuation = compile(GeneratedCloudCatalog.spokenPunctuation)
    private val spacing = compile(GeneratedCloudCatalog.spokenSpacing)
    private val notes = Regex(GeneratedCloudCatalog.SPOKEN_NOTES)

    private fun compile(rules: List<Pair<String, String>>) = rules.map { (pattern, text) -> Regex(pattern) to text }

    private fun String.applying(rules: List<Pair<Regex, String>>) =
        rules.fold(this) { text, (pattern, replacement) -> pattern.replace(text, replacement) }

    fun format(input: String, style: DictationStylePreset): String {
        val addresses = email.replace(input.trim()) { match ->
            val (local, domain, suffix) = match.destructured
            "${local.lowercase().replace(dot, ".")}@${domain.lowercase().replace(dot, ".")}.${suffix.lowercase()}"
        }
        val handles = handle.replace(addresses, "@$1")
        var text = bullet.replace(handles, "\n• ").removePrefix("\n")
        if (numberGuards.all { it.containsMatchIn(text) }) {
            text = text.applying(numberedItems).removePrefix("\n")
        }
        val normalized = capitalizeSentences(text.applying(punctuation).applying(spacing))
        return when (style) {
            DictationStylePreset.Verbatim, DictationStylePreset.Polished -> normalized
            DictationStylePreset.Casual -> casual(normalized)
            DictationStylePreset.Notes -> notes.replace(normalized, "• ")
        }.trim()
    }

    private fun capitalizeSentences(text: String) = buildString(text.length) {
        var capitalize = true
        var afterTerminator = false
        var index = 0
        while (index < text.length) {
            val point = text.codePointAt(index)
            index += Character.charCount(point)
            if (capitalize && Character.isLetter(point)) {
                append(String(Character.toChars(point)).uppercase())
                capitalize = false
                afterTerminator = false
                continue
            }
            appendCodePoint(point)
            val whitespace = Character.isWhitespace(point) || Character.isSpaceChar(point)
            when {
                point == '\n'.code || (afterTerminator && whitespace) -> {
                    capitalize = true
                    afterTerminator = false
                }
                point == '.'.code || point == '!'.code || point == '?'.code -> afterTerminator = true
                !whitespace && point != '•'.code && point != '"'.code && point != '('.code -> {
                    capitalize = false
                    afterTerminator = false
                }
            }
        }
    }

    private fun casual(text: String): String {
        if (!text.endsWith('.')) return text
        val body = text.dropLast(1)
        if (body.any { it in ".!?\n" }) return text
        // Swift counts characters, not UTF-16 code units.
        if (text.length > GeneratedCloudCatalog.CASUAL_LIMIT) {
            val characters = BreakIterator.getCharacterInstance(Locale.ROOT)
            characters.setText(text)
            if (characters.next(GeneratedCloudCatalog.CASUAL_LIMIT + 1) != BreakIterator.DONE) return text
        }
        return body
    }
}
