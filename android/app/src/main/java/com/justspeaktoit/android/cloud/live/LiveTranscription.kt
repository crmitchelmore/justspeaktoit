package com.justspeaktoit.android.cloud.live

import com.justspeaktoit.android.cloud.CloudModel
import com.justspeaktoit.android.cloud.CloudProvider
import com.justspeaktoit.android.corrections.PersonalCorrections
import java.util.Locale

/** Creates a live session for a streaming [CloudModel]; each provider keeps its own protocol. */
object LiveTranscription {
    /**
     * [languageTag] is the session's BCP 47 language; providers receive the language form their protocol accepts.
     * [words] are personal vocabulary, sent the way each provider accepts it.
     */
    fun create(
        model: CloudModel,
        languageTag: String,
        words: List<String>,
        listener: LiveTranscriptListener,
        scheduler: LiveScheduler = ExecutorLiveScheduler(),
        sockets: LiveSocketFactory = OkHttpLiveSocketFactory(),
        azureEndpoint: () -> String = { "" },
    ): LiveTranscriber {
        val route = requireNotNull(model.live) { "${model.catalogId} is not a live model" }
        val language = Locale.forLanguageTag(languageTag).language
            .takeIf { it.isNotEmpty() && route.languageField.isNotEmpty() }
        return when (model.provider) {
            CloudProvider.Alibaba -> AlibabaLiveSession(model, scheduler, sockets, listener)
            CloudProvider.Azure -> AzureLiveSession(model, azureEndpoint, scheduler, sockets, listener)
            CloudProvider.Cartesia -> CartesiaLiveSession(model, scheduler, sockets, listener)
            CloudProvider.Deepgram -> DeepgramLiveSession(model, language, words, scheduler, sockets, listener)
            CloudProvider.AssemblyAI -> AssemblyAILiveSession(model, words, scheduler, sockets, listener)
            CloudProvider.OpenAI -> OpenAIRealtimeLiveSession(
                model,
                language,
                PersonalCorrections.vocabularyPrompt(words),
                scheduler,
                sockets,
                listener,
            )
            CloudProvider.ElevenLabs -> ElevenLabsLiveSession(model, language, words, scheduler, sockets, listener)
            CloudProvider.Gladia -> GladiaLiveSession(model, language, scheduler, sockets, listener)
            CloudProvider.Google -> GeminiLiveSession(model, languageTag, words, scheduler, sockets, listener)
            CloudProvider.Meta -> MetaMuseLiveSession(model, language, words, scheduler, sockets, listener)
            CloudProvider.Mistral -> MistralLiveSession(model, scheduler, sockets, listener)
            CloudProvider.Modulate -> ModulateLiveSession(model, scheduler, sockets, listener)
            CloudProvider.Reson8 -> Reson8LiveSession(model, language, scheduler, sockets, listener)
            CloudProvider.RevAI -> RevAILiveSession(model, language, scheduler, sockets, listener)
            CloudProvider.Speechmatics -> SpeechmaticsLiveSession(model, language, words, scheduler, sockets, listener)
            CloudProvider.Soniox -> SonioxLiveSession(model, language, words, scheduler, sockets, listener)
            CloudProvider.XAI -> if (route.inputTranscriptionModel != null) {
                GrokVoiceLiveSession(model, scheduler, sockets, listener)
            } else XAISpeechLiveSession(model, language, words, scheduler, sockets, listener)
            else -> throw IllegalArgumentException("${model.provider} has no live client")
        }
    }
}
