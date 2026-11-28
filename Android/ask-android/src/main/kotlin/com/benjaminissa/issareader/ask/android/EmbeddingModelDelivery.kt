package com.benjaminissa.issareader.ask.android

import com.benjaminissa.issareader.core.diagnostics.IssaLog
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import kotlin.time.Duration
import kotlin.time.Duration.Companion.minutes

/**
 * A store's own delivery of the search model's file: on a phone, the Google
 * Play asset pack the app's bundle carries. An interface with nothing of the
 * store in it, so the rules below are held by suites that have no store, and
 * the library that talks to Play stays in the app.
 *
 * What it hands over is only ever a candidate. The file is installed, and
 * loaded, from the app's own folder after the same size and SHA-256 check a
 * download gets ([EmbeddingModelDownloader.adopt]); the pack's copy is then
 * discarded.
 */
interface ModelPackSource {
    /**
     * Brings the pack onto the device and answers the model's file inside
     * it; at once when it is already here. Cancelling the caller stops the
     * wait, and [discard] is what stops the store.
     *
     * @param onProgress 0 to 1 of the store's own delivery, as often as the
     *   store says anything.
     * @throws PackUnavailable when the store cannot supply the file here, for
     *   any reason: the app downloads it instead.
     * @throws EmbeddingModelError [EmbeddingModelError.InsufficientStorage]
     *   when the store says there is no room for it, and
     *   [EmbeddingModelError.Offline] when the network failed under it.
     */
    suspend fun fetch(onProgress: (Double) -> Unit): File

    /**
     * Stops a delivery under way and deletes the store's copy of the pack.
     * Does nothing where there is neither.
     */
    suspend fun discard()
}

/**
 * The store cannot supply the file on this install: one it did not install or
 * does not recognise, a pack it does not have, an error of its own, or a
 * delivery waiting on something the reader was already asked about here.
 *
 * @param reason for the log: a status or an error code, never anything of the reader's.
 */
class PackUnavailable(val reason: String, cause: Throwable? = null) : Exception(reason, cause)

/**
 * How the search model's file reaches the device: from the store's pack where
 * there is one and it delivers, and otherwise by the app's own download of
 * the same file ([EmbeddingModelDownloader]).
 *
 * - **The pack first.** It is the store's to deliver and costs this project's
 *   release host nothing.
 * - **One check for both.** A file from the pack is moved, or copied, into
 *   the model's own folder and held there to the pinned size and SHA-256, as
 *   a download is. It is never loaded from where the store put it.
 * - **Stored once.** Once the file is installed, or the pack has been given
 *   up on, the pack is discarded. A note beside the model says a pack may be
 *   on the device, and [discardLeftoverPack] removes one a process that died
 *   left behind.
 * - **The download is the fallback for everything but three things.** A store
 *   that cannot supply the file, an error of its own, a delivery that says
 *   nothing for [stallTimeout], bytes that fail the check: all of them end in
 *   the app's own download. A store that says there is no room is reported
 *   as no room, since the download would need the same. A network that
 *   failed under the store is reported as no connection, for the work to try
 *   again; a second such failure while the phone says it is online is the
 *   store's, and the download takes over. And a caller that is cancelled is
 *   cancelled: the store's delivery is stopped, and nothing is downloaded in
 *   its place.
 */
internal class EmbeddingModelDelivery(
    private val files: EmbeddingModelDownloader,
    private val pack: ModelPackSource?,
    private val isOnline: () -> Boolean = { true },
    private val stallTimeout: Duration = STALL_TIMEOUT,
) {
    /** Written before the store is asked for anything, and deleted once its pack is known to be gone. */
    private val packNote = File(files.directory, "${files.file.name}.pack")

    /** How many times in a row the network has failed under the store's delivery, in this process. */
    private val packNetworkFailures = AtomicInteger(0)

    /** One delivery at a time, and no sweep of a leftover pack under one. */
    private val turn = Mutex()

    /**
     * Installs the file, from the pack or by download; returns once it is in
     * place, at once if it already is.
     *
     * @param onProgress 0 to 1 in whole percents, and 1 once the file is
     *   installed. It starts again from nothing when a delivery is given up
     *   on and the download takes over.
     * @throws EmbeddingModelError as [EmbeddingModelDownloader.download] does.
     */
    suspend fun deliver(onProgress: (Double) -> Unit = {}, beforeInstall: suspend () -> Unit = {}) {
        turn.withLock {
            if (pack != null && !files.isInstalledOnDisk() && fromPack(pack, onProgress, beforeInstall)) return
            files.download(onProgress, beforeInstall)
            discardNoted()
        }
    }

    /**
     * Removes a pack that an earlier attempt, or an earlier process, left on
     * the device. Does nothing unless one may be there, so it costs a launch
     * one `stat`; and nothing while a delivery is running, whose pack is not
     * left over: work an earlier process queued can be fetching it by the
     * time the launch gets here.
     */
    suspend fun discardLeftoverPack() {
        if (!turn.tryLock()) return
        try {
            discardNoted()
        } finally {
            turn.unlock()
        }
    }

    private suspend fun discardNoted() {
        val pack = pack ?: return
        if (withContext(Dispatchers.IO) { packNote.exists() }) discard(pack)
    }

    /** Stops the store's delivery and removes its pack, wherever either had got to: for a removal of the model. */
    suspend fun discardPack() {
        discard(pack ?: return)
    }

    /** @return whether the file is installed; false means the download is to be tried. */
    private suspend fun fromPack(pack: ModelPackSource, onProgress: (Double) -> Unit, beforeInstall: suspend () -> Unit): Boolean {
        val percent = WholePercent(onProgress)
        val source = try {
            withContext(Dispatchers.IO) {
                files.directory.mkdirs()
                runCatching { packNote.writeText("") }
            }
            fetchUnlessStalled(pack) { fraction -> percent.at(fraction) }
        } catch (cancelled: CancellationException) {
            // The reader's Cancel, or the system stopping the work because
            // its network went: the store must not go on with the delivery by
            // itself, least of all onto mobile data nobody agreed to.
            withContext(NonCancellable) { discard(pack) }
            throw cancelled
        } catch (stalled: Stalled) {
            IssaLog.info("ask embedding delivery gave way to the download", mapOf("why" to "stalled"))
            discard(pack)
            return false
        } catch (unavailable: PackUnavailable) {
            IssaLog.info("ask embedding delivery gave way to the download", mapOf("why" to unavailable.reason))
            discard(pack)
            return false
        } catch (full: EmbeddingModelError.InsufficientStorage) {
            discard(pack)
            throw full
        } catch (offline: EmbeddingModelError.Offline) {
            if (packNetworkFailures.incrementAndGet() >= NETWORK_FAILURES_BEFORE_FALLBACK && isOnline()) {
                IssaLog.info("ask embedding delivery gave way to the download", mapOf("why" to "network"))
                discard(pack)
                return false
            }
            throw offline
        } catch (error: Exception) {
            IssaLog.info("ask embedding delivery gave way to the download", mapOf("why" to error.javaClass.simpleName))
            discard(pack)
            return false
        }
        packNetworkFailures.set(0)

        try {
            files.adopt(source, beforeInstall)
        } catch (cancelled: CancellationException) {
            withContext(NonCancellable) { discard(pack) }
            throw cancelled
        } catch (error: EmbeddingModelError) {
            discard(pack)
            // A removal landing on it is the reader's own.
            if (error is EmbeddingModelError.Withdrawn) throw error
            // Not the pinned file, or it could not be read, or there was no
            // room for a second copy beside the pack's — which the pack going
            // has just made. The download's to fetch, and to refuse if there
            // is still no room.
            IssaLog.warning("ask embedding delivery gave way to the download", mapOf("why" to error.javaClass.simpleName))
            return false
        }
        // Installed in the model's own folder: the store's copy is a second one.
        discard(pack)
        percent.done()
        return true
    }

    /**
     * [ModelPackSource.fetch], given up on once it has said nothing new for
     * [stallTimeout]. The timer is the caller's own, so a suite runs it on
     * its own clock.
     */
    private suspend fun fetchUnlessStalled(pack: ModelPackSource, onProgress: (Double) -> Unit): File = coroutineScope {
        val beats = AtomicInteger(0)
        val last = AtomicReference<Double?>(null)
        val fetching = async {
            pack.fetch { fraction ->
                // The same figure again is not news.
                if (last.getAndSet(fraction) != fraction) beats.incrementAndGet()
                onProgress(fraction)
            }
        }
        val watchdog = launch {
            var seen = beats.get()
            while (true) {
                delay(stallTimeout)
                val now = beats.get()
                if (now == seen) {
                    fetching.cancel(CancellationException("the delivery stalled"))
                    return@launch
                }
                seen = now
            }
        }
        try {
            fetching.await()
        } catch (cancelled: CancellationException) {
            // The caller's own cancellation is passed on; the watchdog's is a stall.
            currentCoroutineContext().ensureActive()
            throw Stalled()
        } finally {
            watchdog.cancel()
        }
    }

    private class Stalled : Exception("the delivery stalled")

    /** Best effort, and the note goes only when the store did not object: a pack that would not go is tried again at the next launch. */
    private suspend fun discard(pack: ModelPackSource) {
        try {
            pack.discard()
            withContext(Dispatchers.IO) { packNote.delete() }
        } catch (cancelled: CancellationException) {
            if (!currentCoroutineContext().isActive) throw cancelled
        } catch (error: Exception) {
            IssaLog.warning("ask embedding delivery not discarded", mapOf("kind" to error.javaClass.simpleName))
        }
    }

    /** Progress in whole percents: 99 at most until the file is in place, as the download reports it. */
    private class WholePercent(private val report: (Double) -> Unit) {
        private var last = -1

        fun at(fraction: Double) {
            val percent = (fraction.coerceIn(0.0, 1.0) * 100).toInt().coerceIn(0, 99)
            if (percent == last) return
            last = percent
            report(percent / 100.0)
        }

        fun done() {
            last = 100
            report(1.0)
        }
    }

    companion object {
        /**
         * How long the store may say nothing new before the app downloads the
         * file itself. The store reports every few hundred kilobytes, so two
         * minutes of silence is a delivery that is not moving: queued behind
         * the store's own work, or waiting on a connection it will not use.
         */
        val STALL_TIMEOUT: Duration = 2.minutes

        /** The store's second network failure in a row, with the phone online, is the store's own. */
        const val NETWORK_FAILURES_BEFORE_FALLBACK = 2
    }
}
