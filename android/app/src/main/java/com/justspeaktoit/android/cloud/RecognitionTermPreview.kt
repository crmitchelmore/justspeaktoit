package com.justspeaktoit.android.cloud

import com.justspeaktoit.android.cloud.live.LiveVocabulary

internal fun assemblyAITerms(words: List<String>): List<String> = BatchWire.bounded(words, count = 100, length = 50)

internal fun metaTerms(words: List<String>): List<String> = BatchWire.bounded(words, count = 100, length = 100)

internal data class RecognitionTermPreview(
    val sent: List<String>,
    val duplicates: List<String>,
    val invalid: List<String>,
    val overflow: List<String>,
)

/** Only preview routes whose exact wire encoder we can run without constructing a network request. */
internal fun recognitionTermPreview(model: CloudModel, words: List<String>): RecognitionTermPreview? {
    val live = model.live
    if (live != null && live.vocabularyField.isEmpty()) return null
    val encode: (List<String>) -> List<String> = when (model.provider) {
        CloudProvider.Meta -> if (live == null) ::metaTerms else LiveVocabulary::metaTerms
        CloudProvider.AssemblyAI -> if (live == null) ::assemblyAITerms else LiveVocabulary::assemblyAIKeyterms
        CloudProvider.Deepgram -> if (live == null) {
            { terms -> BatchWire.deepgramKeywords(model.apiName, terms).map { it.second } }
        } else {
            LiveVocabulary::deepgramKeyterms
        }
        CloudProvider.ElevenLabs -> if (live != null || model.apiName in setOf("scribe_v2", "scribe_v3")) {
            BatchWire::elevenLabsKeyterms
        } else {
            return null
        }
        else -> return null
    }
    val sent = encode(words)
    val seen = mutableSetOf<String>()
    val invalid = mutableListOf<String>()
    val duplicates = mutableListOf<String>()
    val overflow = mutableListOf<String>()
    words.map(String::trim).forEach { word ->
        when {
            encode(listOf(word)).isEmpty() -> invalid += word
            !seen.add(word.lowercase()) -> duplicates += word
            word !in sent -> overflow += word
        }
    }
    return RecognitionTermPreview(sent, duplicates, invalid, overflow)
}
