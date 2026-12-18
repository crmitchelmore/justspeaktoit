package com.justspeaktoit.android.history

import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import java.io.File
import java.io.IOException

/**
 * [Cancelled] is a recording the user cancelled while "Keep audio when a recording is cancelled"
 * was on. Its audio stays at [HistoryEntry.audioPath] until it is transcribed or deleted.
 */
enum class HistoryStatus { Completed, Failed, Cancelled }

/**
 * One finished dictation. Failed sessions are kept too, with any unfinished words, so they can be
 * recovered and are never mistaken for completed transcripts.
 */
data class HistoryEntry(
    val id: String,
    val createdAtMs: Long,
    val mode: String,
    val model: String?,
    val status: HistoryStatus,
    val text: String,
    val failure: String? = null,
    val cleanedUp: Boolean = false,
    /** App-private audio kept for a later transcription; null when there is none. */
    val audioPath: String? = null,
    /** The transcript before cleanup, when [cleanedUp] replaced it; null when unknown. */
    val rawText: String? = null,
    /** The recording's length in seconds, when known (History sync carries it between devices). */
    val durationSeconds: Double? = null,
    /** The platform a synced copy came from (for example "macos"); null for an entry made here. */
    val originPlatform: String? = null,
)

/** How long history is kept. [Off] stores nothing and deletes existing entries. */
enum class Retention(val days: Int?) {
    Off(0),
    Week(7),
    Month(30),
    Forever(null),
}

object HistoryPolicy {
    const val MAX_ENTRIES = 500
    private const val DAY_MS = 24L * 60 * 60 * 1000

    /** Newest first, within the retention window and the entry cap. */
    fun prune(entries: List<HistoryEntry>, nowMs: Long, retention: Retention): List<HistoryEntry> {
        val days = retention.days
        if (days == 0) return emptyList()
        val cutoff = if (days == null) Long.MIN_VALUE else nowMs - days * DAY_MS
        return entries.filter { it.createdAtMs >= cutoff }
            .sortedByDescending { it.createdAtMs }
            .take(MAX_ENTRIES)
    }
}

object HistoryCodec {
    private const val VERSION = 1

    fun encode(entries: List<HistoryEntry>): String {
        val items = JSONArray()
        entries.forEach { e ->
            items.put(
                JSONObject()
                    .put("id", e.id)
                    .put("createdAtMs", e.createdAtMs)
                    .put("mode", e.mode)
                    .put("model", e.model ?: JSONObject.NULL)
                    .put("status", e.status.name)
                    .put("text", e.text)
                    .put("failure", e.failure ?: JSONObject.NULL)
                    .put("cleanedUp", e.cleanedUp)
                    .put("audioPath", e.audioPath ?: JSONObject.NULL)
                    .put("rawText", e.rawText ?: JSONObject.NULL)
                    .put("durationSeconds", e.durationSeconds?.takeIf { it.isFinite() } ?: JSONObject.NULL)
                    .put("originPlatform", e.originPlatform ?: JSONObject.NULL),
            )
        }
        return JSONObject().put("version", VERSION).put("entries", items).toString()
    }

    /** Skips entries it cannot read rather than discarding the whole history. */
    fun decode(text: String): List<HistoryEntry> {
        val items = try {
            JSONObject(text).optJSONArray("entries") ?: return emptyList()
        } catch (e: JSONException) {
            return emptyList()
        }
        return (0 until items.length()).mapNotNull { i -> items.optJSONObject(i)?.let(::entry) }
    }

    private fun entry(o: JSONObject): HistoryEntry? {
        val id = o.opt("id") as? String ?: return null
        val mode = o.opt("mode") as? String ?: return null
        val text = o.opt("text") as? String ?: return null
        val status = HistoryStatus.entries.firstOrNull { it.name == o.opt("status") } ?: return null
        val created = (o.opt("createdAtMs") as? Number)?.toLong() ?: return null
        return HistoryEntry(
            id = id,
            createdAtMs = created,
            mode = mode,
            model = o.opt("model") as? String,
            status = status,
            text = text,
            failure = o.opt("failure") as? String,
            cleanedUp = o.opt("cleanedUp") == true,
            audioPath = o.opt("audioPath") as? String,
            rawText = o.opt("rawText") as? String,
            durationSeconds = (o.opt("durationSeconds") as? Number)?.toDouble()?.takeIf { it.isFinite() },
            originPlatform = o.opt("originPlatform") as? String,
        )
    }
}

/** Durable bytes for the history; production uses an atomic file in app-private storage. */
interface HistoryFile {
    fun read(): String?

    fun write(text: String)

    fun delete()
}

/**
 * Keeps history in memory and writes it through on every change. Callers serialise access (the
 * ViewModel runs these on a single-threaded dispatcher), so no locking is needed here.
 *
 * The cache is updated before each write. If a write fails the cache stays authoritative (it is
 * "dirty"): additions, replacements and deletions remain as made, and every later change or
 * refresh retries the write instead of re-reading the stale file.
 */
class HistoryStore(
    private val file: HistoryFile,
    /** Deletes kept audio that no remaining entry refers to, so removing an entry leaves no orphan. */
    private val deleteAudio: (String) -> Unit = {},
    private val now: () -> Long = System::currentTimeMillis,
) {
    private var entries: List<HistoryEntry>? = null
    private var dirty = false

    /** The entries as last changed, including any not yet persisted. */
    val cached: List<HistoryEntry> get() = entries.orEmpty()

    /**
     * Reads the file and applies [retention]. It rewrites only when something was pruned, but
     * always deletes the file when retention is Off or nothing in it could be read.
     */
    fun load(retention: Retention): List<HistoryEntry> {
        if (dirty) return save(HistoryPolicy.prune(cached, now(), retention))
        val stored = file.read()
        val loaded = stored?.let(HistoryCodec::decode).orEmpty()
        val pruned = HistoryPolicy.prune(loaded, now(), retention)
        val mustRewrite = pruned != loaded || (stored != null && loaded.isEmpty())
        return if (mustRewrite) save(pruned, considered = loaded) else pruned.also { entries = it }
    }

    fun add(entry: HistoryEntry, retention: Retention): List<HistoryEntry> {
        val candidates = listOf(entry) + current(retention)
        return save(HistoryPolicy.prune(candidates, now(), retention), considered = candidates)
    }

    /** Replaces an existing entry (for example after cleanup); does nothing if it has gone. */
    fun replace(entry: HistoryEntry, retention: Retention): List<HistoryEntry> {
        val current = current(retention)
        if (current.none { it.id == entry.id }) return current
        return save(HistoryPolicy.prune(current.map { if (it.id == entry.id) entry else it }, now(), retention))
    }

    fun remove(id: String, retention: Retention): List<HistoryEntry> =
        save(HistoryPolicy.prune(current(retention).filterNot { it.id == id }, now(), retention))

    /** Called on the History writer. Never delete from a stale UI snapshot or a failed write. */
    internal fun removeRecording(expected: HistoryEntry, directory: File, references: Int): List<HistoryEntry> {
        val before = cached
        val item = before.singleOrNull { it.id == expected.id } ?: throw IOException("History entry changed")
        val path = item.audioPath ?: throw IOException("Recording link changed")
        val audio = File(path)
        val canonical = audio.canonicalFile
        if (path != expected.audioPath || item.text.isBlank() || item.originPlatform != null ||
            canonical.parentFile != directory.canonicalFile || canonical.name != audio.name || !audio.isFile
        ) throw IOException("Could not verify recording ownership")
        val others = before.count { other ->
            other.id != item.id && other.audioPath?.let { File(it).canonicalFile == canonical } == true
        }
        if (others != references) throw IOException("Recording references changed")
        if (others == 0 && audio.absoluteFile != File(directory, "${item.id}.wav").absoluteFile) {
            throw IOException("Could not verify recording ownership")
        }
        val next = before.map { if (it.id == item.id) it.copy(audioPath = null) else it }
        file.write(HistoryCodec.encode(next))
        entries = next
        dirty = false
        if (others == 0) {
            deleteAudio(path)
            if (audio.exists()) {
                entries = before
                dirty = true
                file.write(HistoryCodec.encode(before))
                dirty = false
                throw IOException("Could not remove recording")
            }
        }
        return next
    }

    fun clear(): List<HistoryEntry> = save(emptyList())

    /** Clears every entry except those holding a recording, which on Android lives only in History. */
    fun clearKeepingRecordings(retention: Retention): List<HistoryEntry> =
        save(current(retention).filter { it.audioPath != null })

    /**
     * Replaces History in one write, for an import. Unlike the other changes the file is written
     * before the cache changes, so a failed write throws and leaves History exactly as it was.
     */
    fun replaceAll(retention: Retention, change: (List<HistoryEntry>) -> List<HistoryEntry>): List<HistoryEntry> {
        val before = current(retention)
        val next = HistoryPolicy.prune(change(before), now(), retention)
        if (next.isEmpty()) file.delete() else file.write(HistoryCodec.encode(next))
        entries = next
        dirty = false
        HistoryAudio.released(before, next).forEach(deleteAudio)
        return next
    }

    /** The current entries, or the cache when the file cannot be read. */
    fun snapshot(retention: Retention): List<HistoryEntry> = try {
        current(retention)
    } catch (_: IOException) {
        cached
    }

    /** The current entries, loading them first if needed. */
    fun entries(retention: Retention): List<HistoryEntry> = current(retention)

    /** Replaces every entry at once, for example with changes received from iCloud. */
    fun replaceAll(next: List<HistoryEntry>, retention: Retention): List<HistoryEntry> {
        val considered = current(retention)
        return save(HistoryPolicy.prune(next, now(), retention), considered = considered + next)
    }

    private fun current(retention: Retention) = entries ?: load(retention)

    /**
     * Audio referred to by [considered] but by nothing in [next] is deleted even if the write fails,
     * because the cache (which no longer refers to it) stays authoritative.
     */
    private fun save(next: List<HistoryEntry>, considered: List<HistoryEntry> = cached): List<HistoryEntry> {
        entries = next
        dirty = true
        try {
            if (next.isEmpty()) file.delete() else file.write(HistoryCodec.encode(next))
            dirty = false
        } finally {
            HistoryAudio.released(considered, next).forEach(deleteAudio)
        }
        return next
    }
}

object HistoryAudio {
    /** Audio paths referred to by [before] that no entry in [after] still refers to. */
    fun released(before: List<HistoryEntry>, after: List<HistoryEntry>): List<String> {
        val kept = after.mapNotNullTo(mutableSetOf()) { it.audioPath }
        return before.mapNotNull { it.audioPath }.filterNot { it in kept }.distinct()
    }

    /** Stored audio file names that no entry refers to, for example after a crash mid-save. */
    fun orphans(storedPaths: List<String>, entries: List<HistoryEntry>): List<String> {
        val kept = entries.mapNotNullTo(mutableSetOf()) { it.audioPath }
        return storedPaths.filterNot { it in kept }
    }
}
