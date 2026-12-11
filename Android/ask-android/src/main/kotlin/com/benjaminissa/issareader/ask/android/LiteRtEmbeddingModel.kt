package com.benjaminissa.issareader.ask.android

import com.benjaminissa.issareader.ask.EmbeddingFault
import com.benjaminissa.issareader.ask.EmbeddingMath
import com.benjaminissa.issareader.ask.EmbeddingMode
import com.benjaminissa.issareader.ask.EmbeddingModel
import com.benjaminissa.issareader.core.diagnostics.IssaLog
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File
import java.util.concurrent.atomic.AtomicInteger
import kotlin.coroutines.CoroutineContext
import kotlin.coroutines.cancellation.CancellationException
import kotlin.time.Duration

/**
 * The optional on-device search model: EmbeddingGemma, run by LiteRT-LM, with
 * the download that puts it on the device. `CoreMLEmbeddingModel`, on Android.
 *
 * Google publishes the model already built for this runtime, tokeniser
 * included, as one file. That file is not the Apple conversion and its vectors
 * are not bit for bit the Apple model's; they do not have to be, because a
 * book's vectors are made on the device that searches them and are never
 * synced. [modelId] is stored beside every vector, so vectors from one model
 * are never scored against a question embedded by another.
 *
 * What it holds to:
 *
 * - **Nothing unverified is loaded.** The file is loaded only from where
 *   [download] put it after its size and SHA-256 checks, and only while it is
 *   still that size. The engine takes the whole process down on a file cut
 *   short.
 * - **Loaded late, and let go.** The first [embed] or a [prewarm] loads the
 *   model; [unload] and [unloadIfIdle] drop it, and the next call loads it
 *   again. Loaded, it holds about 300 MB of native memory (measured on an
 *   arm64 emulator), and unloading gives all of it back, so it is not to be
 *   left loaded behind a reader who has stopped asking.
 * - **One at a time.** A load and every inference take turns, one text each,
 *   so a question's own text waits for at most one span of a book being
 *   indexed behind it. All of it runs on one background thread, never the
 *   caller's.
 * - **An unload is not a cancellation.** A call the model was unloaded or
 *   removed under fails with [EmbeddingFault.Unloaded]; only a caller that
 *   was itself cancelled sees a `CancellationException`, and a cancelled
 *   caller never loads the model.
 * - **The model failing is told apart from a text failing.** The index sets a
 *   span aside for good when the model fails on it twice, so what [embed]
 *   throws says which it was: [EmbeddingFault.Systemic] for a model that
 *   cannot work at all just now, and [EmbeddingModelError.InferenceFailed]
 *   only when the engine ran and that text was what failed.
 * - **Over-long text is cut, not refused.** See [embed].
 */
class LiteRtEmbeddingModel internal constructor(
    private val files: EmbeddingModelDownloader,
    /** The engine's compiled weights, about 70 MB, written on the first load and made again when missing. */
    private val cacheDirectory: File,
    private val runtime: EmbeddingRuntime,
    private val engineContext: CoroutineContext = Dispatchers.IO.limitedParallelism(1),
    private val nanoTime: () -> Long = System::nanoTime,
    /** How the file reaches the device: the store's pack first where there is one, then the download. */
    private val delivery: EmbeddingModelDelivery = EmbeddingModelDelivery(files, pack = null),
) : EmbeddingModel {
    /**
     * @param modelDirectory where the model's file is kept:
     *   `StorageRoot.directory("AskModels")/<MODEL_ID>/`, outside `Ask/`, so
     *   signing out of a server does not delete a download every server shares.
     * @param cacheDirectory the app's cache directory. The engine's compiled
     *   weights go in a folder of this model's own inside it; the system may
     *   clear it, and the next load makes them again.
     * @param baseUrl where the file is downloaded from, ending in the release.
     * @param pack the store's own delivery of the file, tried before the
     *   download; null where there is no store to ask.
     * @param isOnline whether the device has a connection at this moment,
     *   which decides whose fault a network failure under [pack] is.
     */
    constructor(
        modelDirectory: File,
        cacheDirectory: File,
        baseUrl: String = DEFAULT_BASE_URL,
        pack: ModelPackSource? = null,
        isOnline: () -> Boolean = { true },
    ) : this(
        files = EmbeddingModelDownloader(modelDirectory, baseUrl),
        cacheDirectory = File(cacheDirectory, "AskModels/$MODEL_ID"),
        runtime = LiteRtEmbeddingRuntime,
        pack = pack,
        isOnline = isOnline,
    )

    private constructor(
        files: EmbeddingModelDownloader,
        cacheDirectory: File,
        runtime: EmbeddingRuntime,
        pack: ModelPackSource?,
        isOnline: () -> Boolean,
    ) : this(files, cacheDirectory, runtime, delivery = EmbeddingModelDelivery(files, pack, isOnline))

    /**
     * Names this exact file, loaded with this window and these prefixes. A
     * change to any of the three changes the vectors, and has to change this.
     */
    override val modelId: String = MODEL_ID

    // Installation

    val modelDirectory: File get() = files.directory

    private val mutableState = MutableStateFlow(diskState())

    /**
     * Where the model stands. [EmbeddingModelState.Downloading] and
     * [EmbeddingModelState.Failed] come from [download]; the rest is what is
     * on disk.
     */
    val state: StateFlow<EmbeddingModelState> = mutableState.asStateFlow()

    private val downloads = AtomicInteger(0)

    /** Whether the file is there at its exact size: a `stat`, cheap enough for every launch. */
    fun isInstalledOnDisk(): Boolean = files.isInstalledOnDisk()

    /** How much of an interrupted download is waiting for [download] to continue it; 0 when none is. */
    fun partialDownloadBytes(): Long = files.partialBytes()

    /**
     * Deletes a half-finished download too old to continue (a week) or left by
     * another version of the app, and a store's pack that an earlier process
     * fetched and never got to remove. Worth calling once at launch.
     */
    suspend fun discardStaleDownload() {
        files.discardStalePart()
        delivery.discardLeftoverPack()
    }

    /**
     * Reads the disk again: after something other than this object may have
     * changed it, or to clear a [EmbeddingModelState.Failed]. Leaves a running
     * download's progress alone.
     */
    fun refreshState(): EmbeddingModelState {
        if (downloads.get() == 0) mutableState.value = diskState()
        return mutableState.value
    }

    private fun diskState(): EmbeddingModelState =
        if (files.isInstalledOnDisk()) EmbeddingModelState.Ready else EmbeddingModelState.NotInstalled

    /**
     * Fetches the model — from the store's pack where there is one and it
     * delivers, by download otherwise — verifies it and installs it; returns
     * once it is in place, at once if it already is. An ordinary suspending
     * call: cancel it to stop, and call it again to go on from where a
     * download stopped.
     *
     * @param onProgress called on a background thread with 0 to 1, in steps of
     *   a whole percent. [state] carries the same.
     * @throws EmbeddingModelError with the sentence to show; [state] is then
     *   [EmbeddingModelState.Failed] with that sentence.
     */
    suspend fun download(onProgress: ((Double) -> Unit)? = null) {
        downloads.incrementAndGet()
        try {
            delivery.deliver(
                onProgress = { progress ->
                    mutableState.value = EmbeddingModelState.Downloading(progress)
                    onProgress?.invoke(progress)
                },
                // The file under a loaded model is about to be replaced.
                beforeInstall = { unload() },
            )
            mutableState.value = EmbeddingModelState.Ready
        } catch (cancelled: CancellationException) {
            mutableState.value = diskState()
            throw cancelled
        } catch (error: EmbeddingModelError) {
            // Removed mid-download: the reader asked for that, and nothing failed.
            mutableState.value = if (error is EmbeddingModelError.Withdrawn) diskState() else EmbeddingModelState.Failed(error.userFacingMessage)
            throw error
        } catch (error: Exception) {
            IssaLog.failure("ask embedding download", error)
            val failure = EmbeddingModelError.DownloadFailed(cause = error)
            mutableState.value = EmbeddingModelState.Failed(failure.userFacingMessage)
            throw failure
        } finally {
            downloads.decrementAndGet()
        }
    }

    /**
     * Unloads the model and deletes its file, anything half-downloaded, the
     * store's pack if one is on the device, and the engine's compiled
     * weights. A download in flight is stopped with
     * [EmbeddingModelError.Withdrawn], and a call using the model fails with
     * [EmbeddingFault.Unloaded].
     */
    suspend fun remove() {
        unload()
        files.remove()
        delivery.discardPack()
        // A call that got in between the two loaded a file that is now gone.
        unload()
        withContext(Dispatchers.IO) { cacheDirectory.deleteRecursively() }
        mutableState.value = EmbeddingModelState.NotInstalled
        IssaLog.info("ask embedding model removed", mapOf("model" to MODEL_ID))
    }

    // Memory

    private val stateLock = Any()

    /** Raised by every unload. A call remembers the one it began under. */
    private var generation = 0L
    private var session: EmbeddingSession? = null

    /** One load or one text at a time, first come first served. */
    private val gate = Mutex()
    private val closer = CoroutineScope(SupervisorJob() + engineContext)
    private val inFlight = AtomicInteger(0)

    @Volatile private var lastUsed = nanoTime()

    /** The installed file's modification time when its SHA-256 was last confirmed after a failed load. */
    @Volatile private var confirmedIntact: Long? = null

    /** Whether the model is loaded. */
    val isResident: Boolean get() = synchronized(stateLock) { session != null }

    /**
     * Loads the model ahead of the first question, so the question does not
     * wait for it.
     *
     * @return whether the model is loaded: false when it is not installed, or
     *   would not load.
     */
    suspend fun prewarm(): Boolean {
        if (isResident) return true
        if (!files.isInstalledOnDisk()) return false
        return try {
            withSession(Use()) { }
            isResident
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            IssaLog.info("ask embedding prewarm skipped", mapOf("kind" to (error.cause ?: error).javaClass.simpleName))
            false
        }
    }

    /**
     * Drops the loaded model. Returns at once, from any thread: the memory is
     * given back as soon as the text being embedded, if there is one, is done.
     *
     * A call that was using the model, or loading it, fails with
     * [EmbeddingFault.Unloaded]. The next call loads it again.
     */
    fun unload() {
        val old = synchronized(stateLock) {
            generation += 1
            session.also { session = null }
        } ?: return
        closer.launch {
            // Behind whichever text it is still embedding.
            gate.withLock { close(old) }
            IssaLog.info("ask embedding model unloaded", mapOf("model" to MODEL_ID))
        }
    }

    /**
     * Unloads the model if nothing has used it for [idleFor] and nothing is
     * using it now. For a timer, or the app going to the background.
     *
     * @return whether it was unloaded.
     */
    fun unloadIfIdle(idleFor: Duration): Boolean {
        if (inFlight.get() > 0 || !isResident) return false
        if (nanoTime() - lastUsed < idleFor.inWholeNanoseconds) return false
        unload()
        return true
    }

    // EmbeddingModel

    /**
     * A live question is embedded only by a model that is already loaded. One
     * asked while it is not is answered from the keyword search, and the
     * model that [prewarm] is loading meanwhile serves the next: a question
     * never waits for a load. Swift's `CoreMLEmbeddingModel` says the same.
     */
    override suspend fun isReadyForImmediateQuery(): Boolean = isResident

    /**
     * One L2-normalised, 768-value vector per text, in order.
     *
     * A text of more tokens than the model takes is cut at its end until it
     * fits, as the Apple model cuts one at 512 tokens. The engine refuses
     * such a text instead of cutting it, and only it can count tokens, so the
     * cut is made from what it says: the text is shortened in proportion to
     * the count it reports, a little further for safety, and tried again.
     *
     * What it throws, and never a `CancellationException` unless the caller
     * was cancelled:
     *
     * - [EmbeddingFault.Unloaded] when the model was unloaded or removed
     *   while the call was loading it, embedding with it, or between two of
     *   its texts.
     * - [EmbeddingFault.Unavailable] when the model cannot work whatever the
     *   text: its file is not installed (cause
     *   [EmbeddingModelError.ModelNotInstalled]) or is damaged
     *   ([EmbeddingModelError.CorruptAsset]); the engine would not load it,
     *   ran out of memory, or has no native library for this processor
     *   ([EmbeddingModelError.InferenceFailed]); or the engine was found
     *   closed.
     * - [EmbeddingModelError.InferenceFailed] when the engine ran and this
     *   text is what failed: it threw on it, the text could not be cut to
     *   fit, or its vector is not one (not 768 values, not finite, or all
     *   but zero).
     *
     * The first two are [EmbeddingFault.Systemic], and the index never blames
     * a span for them. [EmbeddingModelError.behind] finds the cause that
     * carries the sentence to show.
     */
    override suspend fun embed(texts: List<String>, mode: EmbeddingMode): List<FloatArray> {
        if (texts.isEmpty()) return emptyList()
        val prefix = prefix(mode)
        val use = Use()
        val vectors = ArrayList<FloatArray>(texts.size)
        for (text in texts) {
            val input = capped(prefix + text)
            vectors.add(withSession(use) { session -> validated(embedFitting(session, input)) })
        }
        return vectors
    }

    /** One call's memory of the generation it began under: an unload since then is the call's to report. */
    private class Use {
        var generation: Long? = null
    }

    /**
     * Runs [block] with the loaded model, loading it first if need be, as this
     * call's turn on the engine's thread.
     */
    private suspend fun <T> withSession(use: Use, block: (EmbeddingSession) -> T): T {
        currentCoroutineContext().ensureActive()
        inFlight.incrementAndGet()
        try {
            return gate.withLock {
                // The turn may have been waited for, behind a whole load: a
                // caller cancelled meanwhile neither loads the model nor runs it.
                currentCoroutineContext().ensureActive()
                withContext(engineContext) {
                    val active = resident(use) ?: run {
                        ensureActive()
                        load(use)
                    }
                    val result = try {
                        Result.success(block(active))
                    } catch (closed: SessionClosed) {
                        // Not this text's doing: nothing can be embedded with
                        // it. Forgotten, so the next call loads the model afresh.
                        forget(active)
                        IssaLog.error("ask embedding engine found closed")
                        Result.failure(EmbeddingFault.Unavailable(closed))
                    } catch (error: Exception) {
                        Result.failure(error)
                    } catch (error: OutOfMemoryError) {
                        Result.failure(EmbeddingFault.Unavailable(error))
                    }
                    // Whatever the text came to: the model went away under it.
                    if (!isCurrent(use)) throw EmbeddingFault.Unloaded()
                    result.getOrThrow()
                }
            }
        } catch (cancelled: CancellationException) {
            // The caller's own cancellation, and nothing else: one the engine
            // threw while the caller is still running is the engine failing
            // on what it was given.
            currentCoroutineContext().ensureActive()
            throw EmbeddingModelError.InferenceFailed(cancelled)
        } catch (fault: EmbeddingFault) {
            throw fault
        } catch (error: EmbeddingModelError) {
            throw error
        } catch (error: Exception) {
            // The engine ran, and threw on this text.
            IssaLog.error("ask embedding failed", mapOf("kind" to error.javaClass.simpleName))
            throw EmbeddingModelError.InferenceFailed(error)
        } finally {
            lastUsed = nanoTime()
            inFlight.decrementAndGet()
        }
    }

    /** The loaded model, if there is one, for a call that has not been unloaded under. */
    private fun resident(use: Use): EmbeddingSession? = synchronized(stateLock) {
        val began = use.generation
        if (began != null && began != generation) throw EmbeddingFault.Unloaded()
        use.generation = generation
        session
    }

    /** Drops a session the engine closed by itself, without closing it again. */
    private fun forget(closed: EmbeddingSession) = synchronized(stateLock) {
        if (session === closed) session = null
    }

    private fun isCurrent(use: Use): Boolean = synchronized(stateLock) { use.generation == generation }

    /** Loads the model. Blocking, on the engine's thread, as the holder of the gate. */
    private fun load(use: Use): EmbeddingSession {
        if (!files.isInstalledOnDisk()) throw EmbeddingFault.Unavailable(EmbeddingModelError.ModelNotInstalled())
        val started = nanoTime()
        val loaded = try {
            cacheDirectory.mkdirs()
            runtime.open(files.modelFile, cacheDirectory)
        } catch (error: Exception) {
            throw loadFailure(use, error)
        } catch (error: LinkageError) {
            // No native library for this processor: the runtime ships 64-bit ones only.
            IssaLog.error("ask embedding runtime missing", mapOf("kind" to error.javaClass.simpleName))
            throw EmbeddingFault.Unavailable(EmbeddingModelError.InferenceFailed(error))
        } catch (error: OutOfMemoryError) {
            IssaLog.error("ask embedding model would not load", mapOf("kind" to error.javaClass.simpleName))
            throw EmbeddingFault.Unavailable(EmbeddingModelError.InferenceFailed(error))
        }
        val published = synchronized(stateLock) {
            if (use.generation == generation) {
                session = loaded
                true
            } else {
                false
            }
        }
        if (!published) {
            // Unloaded, or removed, while it loaded: never anyone's to use.
            close(loaded)
            throw EmbeddingFault.Unloaded()
        }
        IssaLog.info(
            "ask embedding model loaded",
            mapOf("model" to MODEL_ID, "ms" to ((nanoTime() - started) / 1_000_000).toString()),
        )
        return loaded
    }

    /**
     * Why a load failed: always the model's fault and no text's, with the
     * cause in the terms a reader can act on.
     *
     * The file was the right size or the load would not have been tried, so
     * it is hashed again: one that no longer matches is damaged, and is
     * deleted so the next download starts clean; one that does is the engine
     * or the device, and downloading it again would change nothing. A file
     * confirmed once is not hashed for every failure after.
     */
    private fun loadFailure(use: Use, error: Exception): EmbeddingFault {
        if (!isCurrent(use)) return EmbeddingFault.Unloaded()
        if (!files.isInstalledOnDisk()) return EmbeddingFault.Unavailable(EmbeddingModelError.ModelNotInstalled())
        IssaLog.error("ask embedding model would not load", mapOf("kind" to error.javaClass.simpleName))
        val modified = files.modelFile.lastModified()
        if (confirmedIntact == modified || files.matchesPin(files.modelFile)) {
            confirmedIntact = modified
            return EmbeddingFault.Unavailable(EmbeddingModelError.InferenceFailed(error))
        }
        files.modelFile.delete()
        val damaged = EmbeddingModelError.CorruptAsset()
        if (downloads.get() == 0) mutableState.value = EmbeddingModelState.Failed(damaged.userFacingMessage)
        return EmbeddingFault.Unavailable(damaged)
    }

    private fun close(session: EmbeddingSession) {
        try {
            session.close()
        } catch (error: Exception) {
            IssaLog.warning("ask embedding model did not close cleanly", mapOf("kind" to error.javaClass.simpleName))
        }
    }

    companion object {
        /** Stored beside every vector this model makes. */
        const val MODEL_ID = "embeddinggemma-2-text-270m-litertlm"

        /** The size of the download, for the screen that offers it: the pinned file's own. */
        val TOTAL_DOWNLOAD_BYTES: Long get() = EmbeddingModelDownloader.PINNED_FILE.sizeBytes

        /** The model's one file, by the name it has in a release and in the store's pack. */
        val FILE_NAME: String get() = EmbeddingModelDownloader.PINNED_FILE.name

        const val DEFAULT_BASE_URL: String = EmbeddingModelDownloader.DEFAULT_BASE_URL

        const val EMBEDDING_DIMENSIONS = 768

        /** EmbeddingGemma's own prompts for a passage and for a search, which it was trained apart on. */
        internal const val DOCUMENT_PREFIX = "title: none | text: "
        internal const val QUERY_PREFIX = "task: search result | query: "

        /**
         * No text is handed to the engine longer than this. Prose runs to
         * four or five characters a token, so the model's 512 tokens are
         * about 2,300 characters of it and nothing a span holds is lost here;
         * what this bounds is the tokenising of something enormous.
         */
        internal const val MAX_INPUT_CHARACTERS = 4_096

        /** How many times one text is shortened before it is given up on. */
        internal const val MAX_FITTING_ATTEMPTS = 6

        /**
         * Whether the runtime can run here at all: it ships native libraries
         * for 64-bit ARM and x86 only, so not in a 32-bit process. Offer the
         * model only where this is true.
         */
        fun isSupportedOnThisDevice(): Boolean = android.os.Process.is64Bit()

        internal fun prefix(mode: EmbeddingMode): String = when (mode) {
            EmbeddingMode.QUERY -> QUERY_PREFIX
            EmbeddingMode.DOCUMENT -> DOCUMENT_PREFIX
        }

        /** [text] cut to [MAX_INPUT_CHARACTERS], never through the middle of a character. */
        internal fun capped(text: String): String = cut(text, MAX_INPUT_CHARACTERS)

        private fun cut(text: String, length: Int): String {
            if (length >= text.length) return text
            val end = if (length > 0 && text[length - 1].isHighSurrogate()) length - 1 else length
            return text.substring(0, end)
        }

        /**
         * [text] shortened to fit, going by what the engine said of it: to the
         * share of it the limit is of its tokens, less a twentieth because
         * tokens are not spread evenly, or to half where the engine gave no
         * count. Always shorter than it was; null when nothing would be left.
         */
        internal fun shortened(text: String, tooLong: InputTooLong): String? {
            val tokens = tooLong.tokens
            val keep = if (tokens != null && tokens > tooLong.limit) {
                text.length.toLong() * tooLong.limit * 95 / (tokens.toLong() * 100)
            } else {
                text.length / 2L
            }
            val shorter = cut(text, minOf(keep.toInt(), text.length - 1))
            return shorter.takeIf { it.isNotEmpty() }
        }

        /** The vector for [input], cut from its end until the engine takes it. */
        internal fun embedFitting(session: EmbeddingSession, input: String): FloatArray {
            var text = input
            repeat(MAX_FITTING_ATTEMPTS) {
                try {
                    return session.embed(text)
                } catch (tooLong: InputTooLong) {
                    text = shortened(text, tooLong) ?: throw EmbeddingModelError.InferenceFailed(tooLong)
                }
            }
            throw EmbeddingModelError.InferenceFailed()
        }

        /**
         * The engine's vector, held to what a vector has to be before it is
         * stored or scored: 768 finite values that are not all but zero. The
         * engine is asked for a unit vector, so one of almost no length is a
         * fault and not something to scale up; what passes is normalised here
         * as well as there.
         */
        internal fun validated(raw: FloatArray): FloatArray {
            if (raw.size != EMBEDDING_DIMENSIONS) throw EmbeddingModelError.InferenceFailed()
            var sumSquares = 0f
            for (value in raw) {
                if (!value.isFinite()) throw EmbeddingModelError.InferenceFailed()
                sumSquares += value * value
            }
            if (!(sumSquares > 1e-6f) || !sumSquares.isFinite()) throw EmbeddingModelError.InferenceFailed()
            return EmbeddingMath.l2Normalize(raw)
        }
    }
}
