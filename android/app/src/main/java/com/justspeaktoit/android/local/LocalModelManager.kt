package com.justspeaktoit.android.local

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.DelicateCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File
import java.util.concurrent.ConcurrentHashMap
import kotlin.coroutines.CoroutineContext

/** Where one downloadable model stands on this phone. */
sealed interface ModelInstallState {
    /** [partialBytes] is a stopped download that the next attempt resumes. */
    data class NotDownloaded(val partialBytes: Long = 0L) : ModelInstallState

    data class Downloading(val bytes: Long) : ModelInstallState

    /** Downloads use Wi-Fi only unless mobile data is allowed, and no unmetered network is connected. */
    data object WaitingForWifi : ModelInstallState

    data class Failed(val reason: DownloadFailure, val partialBytes: Long) : ModelInstallState

    /** Downloaded and verified against the pinned size and SHA-256. */
    data object Installed : ModelInstallState
}

data class LocalModelItem<out M : PinnedModel>(
    val model: M,
    val state: ModelInstallState,
    val fitsDevice: Boolean = true,
    val partialModifiedMillis: Long? = null,
) {
    val usable: Boolean get() = fitsDevice && state == ModelInstallState.Installed
}

/** Downloaded models as Settings shows them. */
data class LocalModelsState(
    /** False when the whisper.cpp runtime is missing; Downloaded mode is then unavailable. */
    val runtimeAvailable: Boolean = false,
    /** The models this phone offers, with their state. */
    val models: List<LocalModelItem<WhisperModel>> = emptyList(),
    /** The chosen model's catalogue ID, even when it is not offered or downloaded. */
    val selectedId: String? = null,
    val downloadOnMobileData: Boolean = false,
    /** Display names for every catalogue ID, including models this phone does not offer. */
    val names: Map<String, String> = emptyMap(),
) {
    /** The friendly name for a model ID, or null when it is not a downloaded-model ID. */
    fun displayName(id: String?): String? = id?.let(names::get)

    val selected: LocalModelItem<WhisperModel>?
        get() = models.firstOrNull { it.model.catalogId == selectedId }

    /** A restored model below the memory floor can be removed but cannot run. */
    val installedIds: Set<String>
        get() = models.filter { it.usable }.mapTo(mutableSetOf()) { it.model.catalogId }
}

/** Downloaded cleanup models (#1660) as Settings shows them. */
data class CleanupModelsState(
    /** False when the llama.cpp runtime is missing; downloaded cleanup is then unavailable. */
    val runtimeAvailable: Boolean = false,
    /** The models this phone offers, with their state. */
    val models: List<LocalModelItem<LlamaModel>> = emptyList(),
    /** The chosen model's catalogue ID; null means cleanup uses a cloud model. */
    val selectedId: String? = null,
    /** Display names for every catalogue ID, including models this phone does not offer. */
    val names: Map<String, String> = emptyMap(),
) {
    fun displayName(id: String?): String? = id?.let(names::get)

    val selected: LocalModelItem<LlamaModel>?
        get() = models.firstOrNull { it.model.catalogId == selectedId }

    /** The chosen model is downloaded and offered here, and the runtime loaded. */
    val ready: Boolean
        get() = runtimeAvailable && selected?.usable == true
}

/** What downloaded cleanup adds to [LocalModelSetup]: its catalogue, its own store and the runtime. */
class LocalCleanupSetup(
    val catalog: List<LlamaModel>,
    val store: ModelStore,
    val cleaner: LocalCleaner,
    val verifier: PinnedWeightsVerifier = PinnedWeightsVerifier(),
) {
    val names: Map<String, String>
        get() = catalog.associate { it.catalogId to it.displayName }
}

/** Everything [LocalModelManager], Downloaded mode and downloaded cleanup need, so tests can pass fakes. */
class LocalModelSetup(
    val catalog: List<WhisperModel>,
    val store: ModelStore,
    val downloader: ModelDownloader,
    val totalMemoryBytes: Long,
    val network: NetworkGate,
    val transcriber: LocalTranscriber,
    /** Downloaded cleanup models; null leaves them out of the app. */
    val cleanup: LocalCleanupSetup? = null,
) {
    val names: Map<String, String>
        get() = catalog.associate { it.catalogId to it.displayName }

    fun manager(scope: CoroutineScope, io: CoroutineDispatcher) =
        LocalModelManager(catalog, store, downloader, totalMemoryBytes, network, scope, io)

    /** Cleanup models share the downloader, network rule and memory floor with transcription models. */
    fun cleanupManager(scope: CoroutineScope, io: CoroutineDispatcher) = cleanup?.let {
        LocalModelManager(it.catalog, it.store, downloader, totalMemoryBytes, network, scope, io)
    }
}

/** Whether a model download may start now. */
fun interface NetworkGate {
    fun canDownload(allowMobileData: Boolean): Boolean
}

/**
 * Downloads, verifies and removes pinned transcription and cleanup models. Each
 * download runs in [scope] on [io] while the app is open; a stopped one resumes from its partial file
 * next time. State is published through [models].
 */
class LocalModelManager<M : PinnedModel>(
    private val catalog: List<M>,
    private val store: ModelStore,
    private val downloader: ModelDownloader,
    private val totalMemoryBytes: Long,
    private val network: NetworkGate,
    private val scope: CoroutineScope,
    private val io: CoroutineDispatcher,
) {
    private val jobs = mutableMapOf<String, Job>()

    /**
     * Each model's latest download or removal. The next one waits for it, and every one finishes only after
     * the one before it, so at most one ever touches a model's files.
     */
    private val tails = mutableMapOf<String, Job>()

    /** Orders a download's progress against [cancel], so a read that ends after Cancel cannot report. */
    private val publishLock = Any()

    /** Counts each model's state changes, so [refresh] never publishes a disk read that one has overtaken. */
    private val versions = mutableMapOf<String, Long>()
    private val _models = MutableStateFlow<List<LocalModelItem<M>>>(emptyList())
    val models: StateFlow<List<LocalModelItem<M>>> = _models.asStateFlow()

    /** Reads which models are on disk, off the main thread. */
    fun refresh(): Job = scope.launch {
        val read = synchronized(publishLock) { versions.toMap() }
        val disk = withContext(io) {
            catalog.associate { it.catalogId to (diskState(it) to partialModified(it)) }
        }
        synchronized(publishLock) {
            // A download under way keeps the state it is reporting, and a state published since the disk
            // was read (a download that finished meanwhile, say) is newer than what was read.
            val kept = _models.value.filter { item ->
                val id = item.model.catalogId
                jobs[id]?.isActive == true || versions[id] != read[id]
            }.associateBy { it.model.catalogId }
            val states = disk.mapValues { it.value.first } + kept.mapValues { it.value.state }
            val installed = states.filterValues { it == ModelInstallState.Installed }.keys
            _models.value = PinnedModels.offered(catalog, totalMemoryBytes, installed).map { model ->
                kept[model.catalogId] ?: LocalModelItem(
                    model, states.getValue(model.catalogId), model.fitsDevice(totalMemoryBytes),
                    disk.getValue(model.catalogId).second,
                )
            }
        }
    }

    fun find(id: String?): M? = PinnedModels.find(catalog, id)

    /** [id]'s model and file, or null when it is not downloaded or cannot run here. Reads the disk. */
    fun installedModel(id: String): Pair<M, File>? =
        find(id)?.takeIf { it.fitsDevice(totalMemoryBytes) && store.isInstalled(it) }?.let { it to store.file(it) }

    fun isInstalled(id: String?): Boolean = find(id)?.let(store::isInstalled) == true

    /** Starts or resumes [id]'s download, unless one is running or the network does not allow it. */
    @OptIn(DelicateCoroutinesApi::class) // CoroutineStart.ATOMIC; see the job below.
    fun download(id: String, allowMobileData: Boolean) {
        val model = find(id)?.takeIf { it.fitsDevice(totalMemoryBytes) } ?: return
        if (jobs[id]?.isActive == true) return
        if (!network.canDownload(allowMobileData)) {
            set(id, ModelInstallState.WaitingForWifi)
            return
        }
        set(id, ModelInstallState.Downloading(0L))
        // A cancelled download may still be finishing its last write to the partial file, or a removal
        // deleting it.
        val previous = tails[id]
        // ATOMIC: a job cancelled before it starts still runs its body, so it still waits for the one before it.
        val job = scope.launch(start = CoroutineStart.ATOMIC) {
            val self = currentCoroutineContext()[Job]
            try {
                previous?.join()
                val failure = withContext(io) {
                    val context = currentCoroutineContext()
                    publishWhileActive(context, id, ModelInstallState.Downloading(store.partialBytes(model)))
                    var reported = 0L
                    fileLock(model).withLock {
                        downloader.download(
                            model,
                            store,
                            progress = { bytes ->
                                if (bytes - reported >= PROGRESS_STEP_BYTES || bytes == model.bytes) {
                                    reported = bytes
                                    publishWhileActive(context, id, ModelInstallState.Downloading(bytes))
                                }
                            },
                            cancelled = { !context.isActive },
                        )
                    }
                }
                val modified = if (failure == null) null else withContext(io) { partialModified(model) }
                set(
                    id,
                    when (failure) {
                        null -> ModelInstallState.Installed
                        DownloadFailure.Cancelled -> ModelInstallState.NotDownloaded(store.partialBytes(model))
                        else -> ModelInstallState.Failed(failure, store.partialBytes(model))
                    },
                    modified,
                )
            } catch (e: CancellationException) {
                withContext(NonCancellable) {
                    // Cancelled while still queued: the earlier writer must finish before this job does, or
                    // the next download, which waits only for this one, could write alongside it.
                    previous?.join()
                    // The blocking read has settled now, so report what it left on disk, unless a new
                    // download or Remove has taken this model over.
                    val (partial, modified) = withContext(io) { store.partialBytes(model) to partialModified(model) }
                    synchronized(publishLock) {
                        if (jobs[id] === self) set(id, ModelInstallState.NotDownloaded(partial), modified)
                    }
                }
                throw e
            }
        }
        synchronized(publishLock) {
            jobs[id] = job
            tails[id] = job
        }
    }

    /** Stops [id]'s download, keeping what has arrived so the next attempt resumes. */
    fun cancel(id: String) {
        val model = find(id) ?: return
        synchronized(publishLock) {
            jobs[id]?.cancel()
            set(id, ModelInstallState.NotDownloaded(store.partialBytes(model)))
        }
    }

    /** A paused-row action cannot stop a resumed download or remove installed weights. */
    fun discardPartial(id: String): Job? {
        val model = find(id) ?: return null
        val previous = synchronized(publishLock) {
            if (jobs[id]?.isActive == true) return null
            tails[id]
        }
        val discard = scope.launch {
            withContext(NonCancellable) { previous?.join() }
            withContext(io) {
                val lock = fileLock(model)
                if (lock.tryLock()) {
                    try {
                        val part = store.partial(model)
                        if (part.isFile) part.delete()
                    } finally {
                        lock.unlock()
                    }
                }
            }
            refresh().join()
        }
        synchronized(publishLock) { tails[id] = discard }
        return discard
    }

    /** Stops any download and deletes the model and its partial file. */
    fun remove(id: String): Job? {
        val model = find(id) ?: return null
        val (running, previous) = synchronized(publishLock) { jobs.remove(id) to tails[id] }
        running?.cancel()
        // Queued like a download, so a download started meanwhile waits and is not deleted by this removal.
        val removal = scope.launch {
            withContext(NonCancellable) { previous?.join() }
            withContext(io) { fileLock(model).withLock { store.remove(model) } }
            refresh().join()
        }
        synchronized(publishLock) { tails[id] = removal }
        return removal
    }

    private fun diskState(model: M): ModelInstallState = when {
        store.isInstalled(model) -> ModelInstallState.Installed
        else -> ModelInstallState.NotDownloaded(store.partialBytes(model))
    }

    private fun publishWhileActive(context: CoroutineContext, id: String, state: ModelInstallState) {
        synchronized(publishLock) { if (context.isActive) set(id, state) }
    }

    private fun partialModified(model: M): Long? = store.partial(model).lastModified().takeIf { it > 0 }

    private fun fileLock(model: M): Mutex = fileLocks.getOrPut(store.partial(model)) { Mutex() }

    private fun set(id: String, state: ModelInstallState, modified: Long? = null) = synchronized(publishLock) {
        versions[id] = (versions[id] ?: 0L) + 1
        _models.update { items ->
            items.map { if (it.model.catalogId == id) it.copy(state = state, partialModifiedMillis = modified) else it }
        }
    }

    private companion object {
        // An old activity's blocking transfer can outlive its ViewModel. Share leases for the pinned files.
        val fileLocks = ConcurrentHashMap<File, Mutex>()

        /** Progress is published about every megabyte, not for every read. */
        const val PROGRESS_STEP_BYTES = 1L shl 20
    }
}
