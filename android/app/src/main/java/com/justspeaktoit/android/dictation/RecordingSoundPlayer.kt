package com.justspeaktoit.android.dictation

import android.content.Context
import android.media.AudioAttributes
import android.media.MediaMetadataRetriever
import android.media.SoundPool
import com.justspeaktoit.android.settings.CustomSoundLibrary
import com.justspeaktoit.android.settings.RecordingCue
import com.justspeaktoit.android.settings.RecordingSoundProfile
import java.io.File
import java.util.concurrent.ConcurrentHashMap

/** Plays the start and stop cues; [RecordingSoundPlayer] in production. */
interface RecordingSoundOutput {
    /** Plays [cue] from [profile] at [gain] (0 to 1) and returns how long it lasts in milliseconds. */
    fun play(cue: RecordingCue, profile: RecordingSoundProfile, gain: Float): Long

    fun close()
}

/**
 * Plays the shared cue files through [SoundPool], preloaded so a cue starts without decoding delay.
 * A cue the user imported into [custom] replaces the profile's file and is preloaded the same way.
 * Cues are sonification, so they follow the system's notification-style volume rules and never take
 * audio focus from music the user is playing.
 */
class RecordingSoundPlayer(
    context: Context,
    private val custom: CustomSoundLibrary? = null,
) : RecordingSoundOutput {
    private val context = context.applicationContext
    private val pool = SoundPool.Builder()
        .setMaxStreams(2)
        .setAudioAttributes(
            AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_ASSISTANCE_SONIFICATION)
                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                .build(),
        )
        .build()
    private val loaded = ConcurrentHashMap<Int, Int>()
    private val durations = ConcurrentHashMap<Int, Long>()
    private val ready = ConcurrentHashMap.newKeySet<Int>()
    private val customSamples = ConcurrentHashMap<String, Int>()
    private val customDurations = ConcurrentHashMap<String, Long>()

    init {
        pool.setOnLoadCompleteListener { _, sampleId, status -> if (status == 0) ready += sampleId }
        val resources = RecordingSoundProfile.entries.flatMap { profile -> RecordingCue.entries.map(profile::sound) }
        resources.forEach(::load)
        // Read off the main thread, so the first cue need not wait for a metadata parse.
        Thread({
            resources.forEach {
                val _ = durations.getOrPut(it) { duration(it) }
            }
        }, "jsti-cue-durations").start()
        custom?.onChange = ::preloadCustom
        preloadCustom()
    }

    override fun play(cue: RecordingCue, profile: RecordingSoundProfile, gain: Float): Long {
        custom?.file(cue)?.let { file -> return playCustom(file, gain) }
        val resource = profile.sound(cue)
        val sample = load(resource)
        // A cue still decoding is skipped: a late start sound would land on the user's first words.
        if (sample !in ready) return 0
        val volume = gain.coerceIn(0f, 1f)
        if (pool.play(sample, volume, volume, 1, 0, 1f) == 0) return 0
        return durations.getOrPut(resource) { duration(resource) }
    }

    override fun close() {
        custom?.onChange = null
        pool.release()
    }

    private fun playCustom(file: File, gain: Float): Long {
        val sample = loadCustom(file)
        if (sample !in ready) return 0
        val volume = gain.coerceIn(0f, 1f)
        if (pool.play(sample, volume, volume, 1, 0, 1f) == 0) return 0
        return customDurations.getOrPut(file.path) { customDuration(file) }
    }

    /** Decodes imported cues ahead of the next recording, and unloads replaced ones. */
    private fun preloadCustom() {
        val files = RecordingCue.entries.mapNotNull { custom?.file(it) }
        val keep = files.map { it.path }.toSet()
        customSamples.keys.filter { it !in keep }.forEach { path ->
            customSamples.remove(path)?.let { sample ->
                ready -= sample
                pool.unload(sample)
            }
            customDurations.remove(path)
        }
        files.forEach { file ->
            loadCustom(file)
            Thread({
                val _ = customDurations.getOrPut(file.path) { customDuration(file) }
            }, "jsti-cue-duration").start()
        }
    }

    private fun loadCustom(file: File): Int = customSamples.getOrPut(file.path) { pool.load(file.path, 1) }

    private fun customDuration(file: File): Long = runCatching {
        MediaMetadataRetriever().use { retriever ->
            retriever.setDataSource(file.path)
            retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull()
        }
    }.getOrNull() ?: CUSTOM_FALLBACK_DURATION_MS

    private fun load(resource: Int): Int = loaded.getOrPut(resource) { pool.load(context, resource, 1) }

    private fun duration(resource: Int): Long = runCatching {
        context.resources.openRawResourceFd(resource).use { fd ->
            MediaMetadataRetriever().use { retriever ->
                retriever.setDataSource(fd.fileDescriptor, fd.startOffset, fd.length)
                retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull()
            }
        }
    }.getOrNull() ?: FALLBACK_DURATION_MS

    private companion object {
        /** Longer than every shared cue, so an unreadable duration still covers the sound. */
        const val FALLBACK_DURATION_MS = 400L

        /** The longest custom cue allowed, so an unreadable duration still covers the sound. */
        const val CUSTOM_FALLBACK_DURATION_MS = 2_000L
    }
}
