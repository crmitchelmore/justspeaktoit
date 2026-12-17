package com.justspeaktoit.android.settings

import android.content.ContentResolver
import android.content.Context
import android.media.MediaExtractor
import android.media.MediaFormat
import android.net.Uri
import android.provider.OpenableColumns
import java.io.File
import java.io.IOException
import java.util.Locale
import java.util.UUID

/** A chosen sound was refused; [message] is shown to the user as is. */
class CustomSoundException(message: String) : Exception(message)

/**
 * SpeakCore's `CustomRecordingSoundPolicy` for Android: the formats SoundPool decodes reliably, and
 * the shared length and size limits. A long start cue lands on the user's first words, and in Cloud
 * mode the recording carries silence for the cue's whole length. SpeakCore's
 * `CustomRecordingSoundTests` checks [GUIDANCE] matches the shared text.
 */
object CustomRecordingSoundPolicy {
    val SUPPORTED_EXTENSIONS = listOf("wav", "ogg", "mp3")
    const val MAXIMUM_DURATION_MS = 2_000L
    const val RECOMMENDED_DURATION_MS = 1_000L
    const val MINIMUM_DURATION_MS = 50L
    const val MAXIMUM_BYTES = 1_048_576L
    const val MAXIMUM_CHANNELS = 2

    const val GUIDANCE = "Use a WAV, OGG or MP3 file up to 2 seconds and 1 MB; under 1 second works best. " +
        "Trim leading silence and normalise the volume first. " +
        "Custom sounds stay on this device and aren't synced."

    /** The cheap checks, before anything is decoded. */
    fun validateFile(extension: String, byteCount: Long) {
        val ext = extension.lowercase(Locale.ROOT)
        if (ext !in SUPPORTED_EXTENSIONS) {
            val shown = if (ext.isEmpty()) "This file" else "A .$ext file"
            throw CustomSoundException("$shown can't be used. Choose a WAV, OGG or MP3 file.")
        }
        if (byteCount <= 0) throw CustomSoundException("This file is empty. Choose a short sound.")
        if (byteCount > MAXIMUM_BYTES) {
            throw CustomSoundException("This file is ${sizeLabel(byteCount)}. Keep it under 1 MB.")
        }
    }

    /** Returns a note when the sound is accepted but longer than recommended. */
    fun validate(extension: String, byteCount: Long, durationMs: Long, channels: Int): String? {
        validateFile(extension, byteCount)
        if (durationMs <= 0) throw CustomSoundException("This sound couldn't be decoded: it has no playable audio.")
        if (durationMs < MINIMUM_DURATION_MS) {
            throw CustomSoundException("This sound is too short to hear. Use one at least 0.05 seconds long.")
        }
        // A few milliseconds of encoder padding past the cap are allowed.
        if (durationMs > MAXIMUM_DURATION_MS + 5) {
            throw CustomSoundException(
                "This sound lasts ${secondsLabel(durationMs)}. " +
                    "Keep it to 2 seconds or less so it never delays recording.",
            )
        }
        if (channels !in 1..MAXIMUM_CHANNELS) {
            throw CustomSoundException("This sound has $channels channels. Use a mono or stereo file.")
        }
        if (durationMs <= RECOMMENDED_DURATION_MS + 5) return null
        return "This sound lasts ${secondsLabel(durationMs)}. Under 1 second keeps it clear of your first words."
    }

    internal fun secondsLabel(ms: Long): String {
        val tenths = Math.round(ms / 100.0)
        val text = if (tenths % 10 == 0L) "${tenths / 10}" else String.format(Locale.ROOT, "%.1f", tenths / 10.0)
        return if (tenths == 10L) "$text second" else "$text seconds"
    }

    private fun sizeLabel(bytes: Long): String =
        if (bytes >= 1_048_576) String.format(Locale.ROOT, "%.1f MB", bytes / 1_048_576.0) else "${bytes / 1_024} KB"
}

/** The user's own start/stop cues, as the player and Settings see them. */
interface CustomSoundLibrary {
    /** The stored file for [cue], or null to play the profile's sound. */
    fun file(cue: RecordingCue): File?

    /** The name the user chose, for "Custom (chime.wav)". */
    fun displayName(cue: RecordingCue): String? = file(cue)?.name?.split("--", limit = 3)?.getOrNull(2)

    /** Validates and copies [uri] in as [cue]'s sound; returns a note, or throws [CustomSoundException]. Blocking. */
    fun import(cue: RecordingCue, uri: Uri): String?

    fun reset(cue: RecordingCue)

    /** Called after any import or reset, so the player can preload the new sound. */
    var onChange: (() -> Unit)?
}

/**
 * Copies chosen sounds into `filesDir/recording_sounds` as `<cue>--<uuid>--<name>`. Never synced:
 * the backup rules include only the iCloud sign-in token, and configuration export carries no files.
 */
class CustomRecordingSoundStore(context: Context) : CustomSoundLibrary {
    private val resolver: ContentResolver = context.applicationContext.contentResolver
    private val cache = context.applicationContext.cacheDir
    private val directory = File(context.applicationContext.filesDir, "recording_sounds")
    private val current = mutableMapOf<RecordingCue, File>()

    override var onChange: (() -> Unit)? = null

    init {
        directory.listFiles()?.sortedBy { it.name }?.forEach { file ->
            val cue = RecordingCue.entries.firstOrNull { file.name.startsWith("${prefix(it)}--") } ?: return@forEach
            current.put(cue, file)?.delete()
        }
    }

    @Synchronized
    override fun file(cue: RecordingCue): File? = current[cue]

    override fun import(cue: RecordingCue, uri: Uri): String? {
        val (name, reportedSize) = describe(uri)
        val ext = extension(name, resolver.getType(uri))
        if (reportedSize > 0) CustomRecordingSoundPolicy.validateFile(ext, reportedSize)
        val staged = File.createTempFile("custom-sound", ".$ext", cache)
        try {
            val size = copyBounded(uri, staged)
            CustomRecordingSoundPolicy.validateFile(ext, size)
            val (durationMs, channels) = probe(staged)
            val note = CustomRecordingSoundPolicy.validate(ext, size, durationMs, channels)
            install(cue, staged, sanitised(name, ext))
            return note
        } finally {
            staged.delete()
        }
    }

    override fun reset(cue: RecordingCue) {
        synchronized(this) { current.remove(cue) }?.delete() ?: return
        onChange?.invoke()
    }

    private fun install(cue: RecordingCue, staged: File, name: String) {
        if (!directory.isDirectory && !directory.mkdirs()) throw CustomSoundException("This sound couldn't be saved.")
        val destination = File(directory, "${prefix(cue)}--${UUID.randomUUID()}--$name")
        try {
            staged.copyTo(destination)
        } catch (error: IOException) {
            throw CustomSoundException("This sound couldn't be saved: ${error.message}")
        }
        synchronized(this) { current.put(cue, destination) }?.delete()
        onChange?.invoke()
    }

    private fun describe(uri: Uri): Pair<String, Long> {
        resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)
            ?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val name = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                        .takeIf { it >= 0 && !cursor.isNull(it) }?.let(cursor::getString)
                    val size = cursor.getColumnIndex(OpenableColumns.SIZE)
                        .takeIf { it >= 0 && !cursor.isNull(it) }?.let(cursor::getLong)
                    return (name ?: "sound") to (size ?: -1L)
                }
            }
        return (uri.lastPathSegment ?: "sound") to -1L
    }

    /** Stops one byte past the cap, so an oversized or unsized file is never fully read. */
    private fun copyBounded(uri: Uri, destination: File): Long {
        val input = resolver.openInputStream(uri) ?: throw CustomSoundException("This file couldn't be opened.")
        var total = 0L
        input.use { source ->
            destination.outputStream().use { sink ->
                val buffer = ByteArray(16 * 1024)
                while (true) {
                    val read = source.read(buffer)
                    if (read < 0) break
                    total += read
                    if (total > CustomRecordingSoundPolicy.MAXIMUM_BYTES) {
                        throw CustomSoundException("This file is over 1 MB. Keep it under 1 MB.")
                    }
                    sink.write(buffer, 0, read)
                }
            }
        }
        return total
    }

    private fun probe(file: File): Pair<Long, Int> {
        val extractor = MediaExtractor()
        try {
            extractor.setDataSource(file.path)
            for (track in 0 until extractor.trackCount) {
                val format = extractor.getTrackFormat(track)
                if (format.getString(MediaFormat.KEY_MIME)?.startsWith("audio/") != true) continue
                val duration = if (format.containsKey(MediaFormat.KEY_DURATION)) {
                    format.getLong(MediaFormat.KEY_DURATION) / 1_000
                } else {
                    0L
                }
                val channels = if (format.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
                    format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                } else {
                    1
                }
                return duration to channels
            }
            throw CustomSoundException("This sound couldn't be decoded: it has no audio track.")
        } catch (error: IOException) {
            throw CustomSoundException("This sound couldn't be decoded: ${error.message ?: "unsupported file"}.")
        } finally {
            extractor.release()
        }
    }

    private companion object {
        fun prefix(cue: RecordingCue) = cue.name.lowercase(Locale.ROOT)

        fun extension(name: String, mime: String?): String {
            val fromName = name.substringAfterLast('.', "").lowercase(Locale.ROOT)
            if (fromName.isNotEmpty()) return fromName
            return when (mime) {
                "audio/wav", "audio/x-wav", "audio/wave" -> "wav"
                "audio/ogg", "application/ogg", "audio/vorbis" -> "ogg"
                "audio/mpeg", "audio/mp3" -> "mp3"
                else -> ""
            }
        }

        fun sanitised(name: String, ext: String): String {
            val stem = name.substringBeforeLast('.').replace(Regex("[^A-Za-z0-9 ._()-]"), "_")
                .trim(' ', '.').take(60).ifEmpty { "sound" }
            return "$stem.$ext"
        }
    }
}
