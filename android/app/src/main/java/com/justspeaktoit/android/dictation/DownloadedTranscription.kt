package com.justspeaktoit.android.dictation

import com.justspeaktoit.android.local.LocalTranscriber
import com.justspeaktoit.android.local.LocalTranscriptionException
import com.justspeaktoit.android.local.WhisperModel
import java.io.File

/**
 * Transcribes a recording with a downloaded model, for a session and for a History retry.
 * Nothing else is ever substituted: a model that is not downloaded is [DictationFailure.ModelMissing],
 * one that will not load is [DictationFailure.ModelCorrupt], and the caller keeps the recording.
 */
internal class DownloadedTranscription(
    /** Keep the pin with the file: the GGML extension alone cannot identify the decoder. */
    private val installed: (String) -> Pair<WhisperModel, File>?,
    private val transcriber: LocalTranscriber,
) {
    /** The transcript; throws [LocalTranscriptionException]. Cancelling the call stops the model. */
    suspend fun transcript(modelId: String?, audio: File, languageTag: String?): String {
        if (!transcriber.available) {
            throw LocalTranscriptionException(DictationFailure.LocalModelFailed, "Runtime unavailable")
        }
        val (pin, model) = modelId?.let(installed)
            ?: throw LocalTranscriptionException(DictationFailure.ModelMissing, "Model not downloaded")
        return transcriber.transcribe(pin, model, audio, languageTag)
    }

    suspend fun transcribe(modelId: String?, audio: File, languageTag: String?): DictationEvent = try {
        DictationEvent.Final(transcript(modelId, audio, languageTag))
    } catch (e: LocalTranscriptionException) {
        DictationEvent.Error(e.failure)
    }

    companion object {
        /** No runtime: every request fails visibly. Used where downloaded models are not wired. */
        val Unavailable = DownloadedTranscription(
            installed = { null },
            transcriber = object : LocalTranscriber {
                override val available = false

                override suspend fun transcribe(pin: WhisperModel, model: File, audio: File, languageTag: String?): String =
                    throw LocalTranscriptionException(DictationFailure.LocalModelFailed, "Runtime unavailable")
            },
        )
    }
}
