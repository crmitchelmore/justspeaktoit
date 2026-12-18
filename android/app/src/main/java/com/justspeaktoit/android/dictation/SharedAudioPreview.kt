package com.justspeaktoit.android.dictation

import android.media.MediaCodecList
import android.media.MediaExtractor
import android.media.MediaFormat
import com.justspeaktoit.android.cloud.BatchWire
import com.justspeaktoit.android.cloud.CloudException
import com.justspeaktoit.android.cloud.CloudModel
import com.justspeaktoit.android.cloud.CloudProvider
import com.justspeaktoit.android.cloud.GeneratedCloudCatalog
import com.justspeaktoit.android.cloud.OpenRouterTranscriptionSelection
import com.justspeaktoit.android.cloud.SharedAudio
import java.io.File
import java.io.IOException
import java.util.Locale

/** Only the private staged copy is inspected. The sharing app may supply a single-use stream. */
data class SharedAudioPreview(
    val format: SharedAudio.Format,
    val durationUs: Long? = null,
    val channels: Int? = null,
    val codec: String? = null,
    val decoderAvailable: Boolean = false,
    val failure: DictationFailure? = null,
) {
    internal fun estimate(modelId: String): String? {
        val micros = GeneratedCloudCatalog.importRateMicrosPerHour[modelId] ?: return null
        val duration = durationUs?.takeIf { it > 0 } ?: return null
        val amount = duration.toDouble() * micros / 3_600_000_000_000_000.0
        return if (amount < 0.0001) "<\$0.0001" else String.format(Locale.US, "\$%.4f", amount)
    }

    internal companion object {
        fun inspect(file: File, format: SharedAudio.Format, model: CloudModel): SharedAudioPreview {
            val failure = try {
                checkUpload(file, format, model)
            } catch (error: CloudException) {
                error.failure
            } catch (_: IOException) {
                DictationFailure.Audio
            }
            val preview = SharedAudioPreview(format, failure = failure)
            // Lack of a local decoder doesn't prevent sending the original encoded bytes.
            return runCatching {
                val extractor = MediaExtractor()
                try {
                    extractor.setDataSource(file.absolutePath)
                    val audio = (0 until extractor.trackCount).map(extractor::getTrackFormat)
                        .first { it.getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true }
                    preview.copy(
                        durationUs = runCatching { audio.getLong(MediaFormat.KEY_DURATION) }.getOrNull()?.takeIf { it > 0 },
                        channels = runCatching { audio.getInteger(MediaFormat.KEY_CHANNEL_COUNT) }.getOrNull(),
                        codec = audio.getString(MediaFormat.KEY_MIME),
                        decoderAvailable = runCatching {
                            MediaCodecList(MediaCodecList.REGULAR_CODECS).findDecoderForFormat(audio) != null
                        }.getOrDefault(false),
                    )
                } finally {
                    extractor.release()
                }
            }.getOrDefault(preview)
        }

        private fun checkUpload(file: File, format: SharedAudio.Format, model: CloudModel): DictationFailure? {
            if (model.live != null) return DictationFailure.LiveOnlyModel
            if (file.length() == 0L) return DictationFailure.NoSpeech
            if (model.requiresPCM16WAV) {
                when (model.provider) {
                    CloudProvider.Alibaba -> BatchWire.requirePcm16Wav(
                        file, BatchWire.alibabaMaxSeconds(model.catalogId), BatchWire.ALIBABA_MAX_AUDIO_BYTES + 1,
                        DictationFailure.AlibabaAudioLimit,
                    )
                    CloudProvider.OpenRouter -> BatchWire.requirePcm16Wav(
                        file, BatchWire.INKLING_MAX_SECONDS, BatchWire.OPENROUTER_MAX_AUDIO_BYTES,
                        DictationFailure.InklingAudioLimit,
                    )
                    else -> BatchWire.requirePcm16Wav(
                        file, BatchWire.META_MAX_SECONDS, BatchWire.META_MAX_AUDIO_BYTES, DictationFailure.WavAudioLimit,
                    )
                }
            }
            val supported = when (model.provider) {
                CloudProvider.XAI -> format.extension != "webm"
                CloudProvider.StepFun -> BatchWire.stepFunFormat(format) != null
                CloudProvider.OpenRouter -> if (OpenRouterTranscriptionSelection.modelId(model.catalogId) != null) {
                    BatchWire.openRouterSpeechToTextFormat(format) != null
                } else {
                    BatchWire.openRouterFormat(format) != null
                }
                else -> true
            }
            return if (supported) null else DictationFailure.UnsupportedAudio
        }
    }
}
