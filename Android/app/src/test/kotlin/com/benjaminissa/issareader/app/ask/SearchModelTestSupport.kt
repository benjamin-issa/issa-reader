package com.benjaminissa.issareader.app.ask

import com.benjaminissa.issareader.ask.AskIndexStore
import com.benjaminissa.issareader.ask.BookSource
import com.benjaminissa.issareader.ask.EmbeddingMode
import com.benjaminissa.issareader.ask.EmbeddingModel
import com.benjaminissa.issareader.ask.ParatextPolicy
import com.benjaminissa.issareader.ask.android.EmbeddingModelError
import com.benjaminissa.issareader.ask.android.EmbeddingModelState
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import java.util.Collections
import java.util.concurrent.atomic.AtomicInteger
import kotlin.time.Duration

/** An embedder that answers every text with the same small vector, and counts what it was asked by kind. */
class CountingEmbedder(override val modelId: String = "counting-emb-v1") : EmbeddingModel {
    /** Questions embedded: what a question asked with the search model does first. */
    val queries = AtomicInteger(0)

    /** Texts of a book embedded: indexing, in the background or for a question. */
    val documents = AtomicInteger(0)

    override suspend fun embed(texts: List<String>, mode: EmbeddingMode): List<FloatArray> {
        when (mode) {
            EmbeddingMode.QUERY -> queries.addAndGet(texts.size)
            EmbeddingMode.DOCUMENT -> documents.addAndGet(texts.size)
        }
        return texts.map { floatArrayOf(0.5f, 0.5f, 0.5f, 0.5f) }
    }
}

/** An embedder whose every call waits to be let go, as a model at work does, and says when it was stopped instead. */
class HeldEmbedder(override val modelId: String = "held-emb-v1") : EmbeddingModel {
    /** Calls that have begun. */
    val begun = AtomicInteger(0)

    /** Calls whose caller was cancelled while they waited. */
    val cancelled = AtomicInteger(0)

    private val gate = CompletableDeferred<Unit>()

    override suspend fun embed(texts: List<String>, mode: EmbeddingMode): List<FloatArray> {
        begun.incrementAndGet()
        try {
            gate.await()
        } catch (stopped: CancellationException) {
            cancelled.incrementAndGet()
            throw stopped
        }
        return texts.map { floatArrayOf(0.5f, 0.5f, 0.5f, 0.5f) }
    }

    /** Lets every call, waiting or still to come, finish. */
    fun releaseAll() {
        gate.complete(Unit)
    }
}

/**
 * The search model as the app's objects see it, scripted: what is installed,
 * how a download goes, and a count of everything asked of it.
 */
class FakeSearchModel(
    installed: Boolean = false,
    override val isSupported: Boolean = true,
    override val embedder: EmbeddingModel = CountingEmbedder(),
) : SearchModel {
    @Volatile var installed: Boolean = installed

    /** Bytes of a half-finished download on disk, as the real model keeps them after a failure. */
    @Volatile var partialBytes: Long = 0

    private val mutableState = MutableStateFlow(diskState())
    override val state: StateFlow<EmbeddingModelState> = mutableState.asStateFlow()
    override val downloadBytes: Long = 164_626_432

    val downloadsBegun = AtomicInteger(0)
    val removals = AtomicInteger(0)
    val unloads = AtomicInteger(0)
    val idleUnloads = AtomicInteger(0)
    val prewarms = AtomicInteger(0)
    val staleSweeps = AtomicInteger(0)

    /** The most downloads ever running at once: one, if the model is never asked for two. */
    val peakDownloads = AtomicInteger(0)
    private val downloadsRunning = AtomicInteger(0)

    @Volatile override var isResident: Boolean = false

    /** Whether [unloadIfIdle] finds the model idle. */
    @Volatile var idle: Boolean = true

    /**
     * How a download goes. Given a way to report progress; returns to
     * install, throws an [EmbeddingModelError] to fail, or waits to be
     * cancelled. Half a file arrives, then the rest, unless a test says
     * otherwise.
     */
    @Volatile var onDownload: suspend FakeSearchModel.(report: (Double) -> Unit) -> Unit = { report ->
        report(0.5)
        partialBytes = downloadBytes / 2
    }

    private fun diskState(): EmbeddingModelState = if (installed) EmbeddingModelState.Ready else EmbeddingModelState.NotInstalled

    override fun isInstalledOnDisk(): Boolean = installed

    override suspend fun discardStaleDownload() {
        staleSweeps.incrementAndGet()
    }

    override fun refreshState(): EmbeddingModelState {
        if (downloadsRunning.get() == 0) mutableState.value = diskState()
        return mutableState.value
    }

    override suspend fun download(onProgress: ((Double) -> Unit)?) {
        downloadsBegun.incrementAndGet()
        peakDownloads.accumulateAndGet(downloadsRunning.incrementAndGet(), ::maxOf)
        try {
            if (installed) {
                mutableState.value = EmbeddingModelState.Ready
                return
            }
            onDownload { fraction ->
                mutableState.value = EmbeddingModelState.Downloading(fraction)
                onProgress?.invoke(fraction)
            }
            installed = true
            partialBytes = 0
            mutableState.value = EmbeddingModelState.Ready
        } catch (cancelled: CancellationException) {
            mutableState.value = diskState()
            throw cancelled
        } catch (error: EmbeddingModelError) {
            mutableState.value = EmbeddingModelState.Failed(error.userFacingMessage)
            throw error
        } finally {
            downloadsRunning.decrementAndGet()
        }
    }

    override suspend fun remove() {
        removals.incrementAndGet()
        isResident = false
        installed = false
        partialBytes = 0
        mutableState.value = EmbeddingModelState.NotInstalled
    }

    override suspend fun prewarm(): Boolean {
        prewarms.incrementAndGet()
        if (!installed) return false
        isResident = true
        return true
    }

    override fun unload() {
        unloads.incrementAndGet()
        isResident = false
    }

    override fun unloadIfIdle(idleFor: Duration): Boolean {
        idleUnloads.incrementAndGet()
        if (!idle || !isResident) return false
        isResident = false
        return true
    }

    /** The model finds its file damaged, as a load that fails its hash does. */
    fun reportDamaged(message: String = EmbeddingModelError.CorruptAsset().userFacingMessage) {
        installed = false
        mutableState.value = EmbeddingModelState.Failed(message)
    }
}

/**
 * The download's work, scripted: queued when asked, and finished when the
 * test says how. Keeps [SearchModelDownloadWork]'s promises — one at a time,
 * and a cancel that frees what had arrived.
 */
class FakeDownloads(private val model: FakeSearchModel, active: Boolean = false) : SearchModelDownloads {
    private val activeState = MutableStateFlow(active)
    override val isActive: StateFlow<Boolean> = activeState.asStateFlow()

    private val failedForGoodState = MutableStateFlow(false)
    override val failedForGood: StateFlow<Boolean> = failedForGoodState.asStateFlow()

    val starts = AtomicInteger(0)
    val cancels = AtomicInteger(0)

    /** Whether each start was allowed a metered network, in order. */
    val startedOverMetered: MutableList<Boolean> = Collections.synchronizedList(ArrayList())

    /** Held by a test to keep a cancel from finishing, as an attempt still unwinding does. */
    @Volatile var cancelGate: CompletableDeferred<Unit>? = null

    /** What happened, in order: "start" and "cancelled". */
    val events: MutableList<String> = Collections.synchronizedList(ArrayList())

    override fun start(overMeteredNetwork: Boolean) {
        starts.incrementAndGet()
        startedOverMetered += overMeteredNetwork
        events += "start"
        failedForGoodState.value = false
        activeState.value = true
    }

    override suspend fun cancel() {
        cancels.incrementAndGet()
        activeState.value = false
        cancelGate?.await()
        if (!model.installed) model.remove()
        model.refreshState()
        events += "cancelled"
    }

    /** The work ran and the file is in place. */
    suspend fun succeed() {
        model.download(null)
        activeState.value = false
    }

    /**
     * The work gave up with [error], keeping [partial] bytes of the file: at
     * once for what waiting will not mend, after its last attempt for the
     * rest, as [SearchModelDownloadWork] does.
     */
    suspend fun fail(error: EmbeddingModelError, partial: Long = 0) {
        model.onDownload = {
            partialBytes = partial
            throw error
        }
        runCatching { model.download(null) }
        if (!SearchModelDownloadWork.retries(error)) failedForGoodState.value = true
        activeState.value = false
    }
}

/**
 * A book's index, scripted for the scheduler's loop: so many spans up to the
 * reader's chapter and so many after it, and a batch that does what the test
 * says.
 */
class FakeEmbeddingWork(
    /** Pending spans in the chapters read, per book. */
    val readPending: MutableMap<String, Int> = HashMap(),
    /** Pending spans in the chapters ahead, per book. */
    val aheadPending: MutableMap<String, Int> = HashMap(),
) : EmbeddingWork {
    /** Every batch asked for, as (book, scope, size). */
    val batches: MutableList<Triple<String, AskIndexStore.EmbeddingScope, Int>> = ArrayList()

    /** How each batch was told to treat the book's front and back matter, beside [batches]. */
    val batchParatext: MutableList<ParatextPolicy> = ArrayList()

    /** Every count asked for with a policy other than the reader's own, as (book, policy). */
    val forcedCounts: MutableList<String> = ArrayList()
    val prepared: MutableList<String> = ArrayList()

    /** Books whose index will not build. */
    val unpreparable: MutableSet<String> = HashSet()

    /** Books a batch throws for, as an earlier volume whose index has gone bad does. */
    val unembeddable: MutableSet<String> = HashSet()
    var cacheClears = 0

    /** Batches that were inside the model when their loop was stopped. */
    var cancelledBatches = 0

    /** Thrown from the next batches, as a model that cannot embed throws. */
    var batchThrows: Throwable? = null

    /** Makes a batch finish nothing while spans are still pending: an index replaced under it. */
    var settlesNothing = false

    /** When set, each batch waits here, as one inside the model does. Completing it lets that batch finish. */
    var hold: (() -> CompletableDeferred<Unit>)? = null
    val holds: MutableList<CompletableDeferred<Unit>> = ArrayList()

    /** Called once the whole book has been counted, before the loop has the answer. */
    var onCounted: (() -> Unit)? = null

    override suspend fun prepare(source: BookSource) {
        if (source.bookUuid in unpreparable) throw java.io.IOException("no index for ${source.bookUuid}")
        prepared += source.bookUuid
    }

    override suspend fun progress(
        bookUuid: String,
        modelId: String,
        upToSpine: Int?,
        ensureSpans: Boolean,
        paratext: ParatextPolicy,
    ): AskIndexStore.EmbeddingProgress {
        if (paratext == ParatextPolicy.FORCED) forcedCounts += bookUuid
        val read = readPending[bookUuid] ?: 0
        val ahead = aheadPending[bookUuid] ?: 0
        return if (upToSpine != null) {
            AskIndexStore.EmbeddingProgress(embedded = READ_SPANS - read, total = READ_SPANS)
        } else {
            AskIndexStore.EmbeddingProgress(embedded = READ_SPANS + AHEAD_SPANS - read - ahead, total = READ_SPANS + AHEAD_SPANS)
                .also { onCounted?.invoke() }
        }
    }

    override suspend fun embedNextBatch(
        bookUuid: String,
        embedder: EmbeddingModel,
        scope: AskIndexStore.EmbeddingScope,
        maxSpans: Int,
        paratext: ParatextPolicy,
    ): Int {
        batches += Triple(bookUuid, scope, maxSpans)
        batchParatext += paratext
        if (bookUuid in unembeddable) throw java.io.IOException("no vectors for $bookUuid")
        hold?.let { make ->
            val gate = make().also { holds += it }
            try {
                gate.await()
            } catch (cancelled: CancellationException) {
                cancelledBatches += 1
                throw cancelled
            }
        }
        batchThrows?.let { throw it }
        if (settlesNothing) return 0
        val pending = when (scope) {
            is AskIndexStore.EmbeddingScope.UpToSpine -> readPending
            is AskIndexStore.EmbeddingScope.AfterSpine -> aheadPending
            AskIndexStore.EmbeddingScope.All -> if ((readPending[bookUuid] ?: 0) > 0) readPending else aheadPending
        }
        val done = minOf(maxSpans, pending[bookUuid] ?: 0)
        pending[bookUuid] = (pending[bookUuid] ?: 0) - done
        return done
    }

    override suspend fun clearSpanCaches() {
        cacheClears += 1
    }

    companion object {
        const val READ_SPANS = 1_000
        const val AHEAD_SPANS = 1_000
    }
}

/** The phone's heat and power, set by the test, with the change it would announce. */
class FakeEnvironment(
    override var thermal: EmbeddingPolicy.Thermal = EmbeddingPolicy.Thermal.NOMINAL,
    override var isPowerSaveMode: Boolean = false,
    override var power: EmbeddingPolicy.PowerReading = EmbeddingPolicy.PowerReading(isCharging = true, batteryLevel = 1f),
) : EmbeddingEnvironment {
    private var listener: (() -> Unit)? = null
    var closed = false

    override fun observe(onChange: () -> Unit): AutoCloseable {
        listener = onChange
        return AutoCloseable {
            closed = true
            listener = null
        }
    }

    /** Tells whoever is listening that something changed. */
    fun announce() {
        listener?.invoke()
    }
}
