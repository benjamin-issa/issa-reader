package com.benjaminissa.issareader.app.ask

import android.content.Context
import com.benjaminissa.issareader.ask.android.EmbeddingModelError
import com.benjaminissa.issareader.ask.android.ModelPackSource
import com.benjaminissa.issareader.ask.android.PackUnavailable
import com.benjaminissa.issareader.core.diagnostics.IssaLog
import com.google.android.play.core.assetpacks.AssetPackException
import com.google.android.play.core.assetpacks.AssetPackManager
import com.google.android.play.core.assetpacks.AssetPackManagerFactory
import com.google.android.play.core.assetpacks.AssetPackState
import com.google.android.play.core.assetpacks.AssetPackStateUpdateListener
import com.google.android.play.core.assetpacks.model.AssetPackErrorCode
import com.google.android.play.core.assetpacks.model.AssetPackStatus
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import java.io.File
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlin.time.Duration.Companion.seconds

/**
 * Google Play's delivery of the search model: the on-demand asset pack the
 * app's bundle carries (`:ask_search_model`), fetched when the reader taps
 * Download.
 *
 * Play is asked first because the file is then Play's to host and to deliver
 * from wherever is nearest the reader. It can only answer for an install it
 * made itself, so everything it cannot do is said as [PackUnavailable] and the
 * app downloads the same file from this project's GitHub Release instead: an
 * APK installed by hand or by a debug build, a phone without the Play Store, an
 * error of Play's own. What Play hands over is checked exactly as a download
 * is before it is used (`EmbeddingModelDelivery`), and its pack is removed
 * once the file is in the app's own folder.
 *
 * Nothing here is touched until a download is asked for, or a pack an earlier
 * process left is cleared: no call reaches Play at launch.
 *
 * @param manager Play's client, made on first use. A test's to replace.
 */
class PlayModelPack(
    context: Context,
    private val fileName: String,
    private val packName: String = PACK_NAME,
    private val manager: () -> AssetPackManager = { AssetPackManagerFactory.getInstance(context.applicationContext) },
) : ModelPackSource {
    /** What a status and an error code from Play mean for the download. */
    sealed interface Outcome {
        /** Queued, downloading or being unpacked: more will be said. */
        data object Waiting : Outcome

        /** On the device. */
        data object Completed : Outcome

        /** Play cannot supply it here; the app downloads the file itself. */
        data class Unavailable(val reason: String) : Outcome

        /** Play says there is no room for it. Reported as that: a download would need the same room. */
        data object InsufficientStorage : Outcome

        /** The network failed under Play's download. */
        data object NetworkError : Outcome
    }

    override suspend fun fetch(onProgress: (Double) -> Unit): File {
        val play = client() ?: throw PackUnavailable("no client")
        located(play)?.let { return it }
        return suspendCancellableCoroutine { continuation ->
            val settled = AtomicBoolean(false)
            lateinit var listener: AssetPackStateUpdateListener

            fun finish(result: Result<File>) {
                if (!settled.compareAndSet(false, true)) return
                runCatching { play.unregisterListener(listener) }
                result.fold(continuation::resume, continuation::resumeWithException)
            }

            fun read(state: AssetPackState) {
                when (val outcome = classify(state.status(), state.errorCode())) {
                    Outcome.Waiting -> if (!settled.get()) onProgress(fraction(state.status(), state.bytesDownloaded(), state.totalBytesToDownload(), state.transferProgressPercentage()))
                    Outcome.Completed -> finish(located(play)?.let { Result.success(it) } ?: Result.failure(PackUnavailable("completed without the file")))
                    else -> finish(Result.failure(failure(outcome)))
                }
            }

            listener = AssetPackStateUpdateListener { state -> if (state.name() == packName) read(state) }
            try {
                play.registerListener(listener)
                play.fetch(listOf(packName))
                    .addOnSuccessListener { states ->
                        val state = states.packStates()[packName]
                        if (state == null) finish(Result.failure(PackUnavailable("no state"))) else read(state)
                    }
                    .addOnFailureListener { error ->
                        val code = (error as? AssetPackException)?.errorCode ?: AssetPackErrorCode.INTERNAL_ERROR
                        finish(Result.failure(failure(classify(AssetPackStatus.FAILED, code), error)))
                    }
            } catch (error: Exception) {
                finish(Result.failure(PackUnavailable(error.javaClass.simpleName, error)))
            }
            continuation.invokeOnCancellation {
                settled.set(true)
                runCatching { play.unregisterListener(listener) }
            }
        }
    }

    override suspend fun discard() {
        // Off the caller's thread, which for a removal is the main one.
        val play = withContext(Dispatchers.IO) {
            client()?.also { play ->
                // A download Play is still making first, or it would go on behind the reader.
                runCatching { play.cancel(listOf(packName)) }
            }
        } ?: return
        // Bounded: a Play that never answers must not hold the model's removal up.
        withTimeoutOrNull(REMOVAL_TIMEOUT) {
            suspendCancellableCoroutine { continuation ->
                play.removePack(packName).addOnCompleteListener { if (continuation.isActive) continuation.resume(Unit) }
            }
        }
    }

    /** Play's client, or null where it cannot be made at all: a phone without Play's classes, or a refusal. */
    private fun client(): AssetPackManager? = try {
        manager()
    } catch (error: Exception) {
        IssaLog.info("ask embedding delivery has no client", mapOf("kind" to error.javaClass.simpleName))
        null
    } catch (error: LinkageError) {
        IssaLog.info("ask embedding delivery has no client", mapOf("kind" to error.javaClass.simpleName))
        null
    }

    /** The model's file inside the pack, when the pack is on the device and holds it. */
    private fun located(play: AssetPackManager): File? = try {
        play.getPackLocation(packName)?.assetsPath()?.let { File(it, fileName) }?.takeIf { it.isFile }
    } catch (_: Exception) {
        null
    }

    companion object {
        /** The asset pack's name, as `:ask_search_model`'s build file gives it. `SearchModelPlatformTest` holds the two together. */
        const val PACK_NAME = "ask_search_model"

        /** How long Play is given to say a pack is removed. */
        private val REMOVAL_TIMEOUT = 20.seconds

        /**
         * What a pack's status and error code mean.
         *
         * Only three statuses are waited through. Waiting for Wi-Fi and
         * waiting for the reader's confirmation are not: the reader has
         * already been asked about mobile data by the app's own dialog, and
         * the app's download honours the answer. A status this build has
         * never heard of is not waited on either.
         */
        fun classify(status: Int, errorCode: Int): Outcome = when (status) {
            AssetPackStatus.PENDING, AssetPackStatus.DOWNLOADING, AssetPackStatus.TRANSFERRING -> Outcome.Waiting
            AssetPackStatus.COMPLETED -> Outcome.Completed
            AssetPackStatus.WAITING_FOR_WIFI -> Outcome.Unavailable("waiting for wifi")
            AssetPackStatus.REQUIRES_USER_CONFIRMATION -> Outcome.Unavailable("requires confirmation")
            AssetPackStatus.CANCELED -> Outcome.Unavailable("canceled")
            AssetPackStatus.FAILED, AssetPackStatus.NOT_INSTALLED, AssetPackStatus.UNKNOWN -> when (errorCode) {
                AssetPackErrorCode.INSUFFICIENT_STORAGE -> Outcome.InsufficientStorage
                AssetPackErrorCode.NETWORK_ERROR -> Outcome.NetworkError
                // Asked for and not begun, with nothing wrong said: Play has yet to queue it.
                AssetPackErrorCode.NO_ERROR ->
                    if (status == AssetPackStatus.NOT_INSTALLED) Outcome.Waiting else Outcome.Unavailable("status $status")
                // Not Play's app, not Play's pack, not Play's install, no Play
                // at all, or an error of its own: all one to the reader.
                else -> Outcome.Unavailable("error $errorCode")
            }
            else -> Outcome.Unavailable("status $status")
        }

        /**
         * How far a waiting pack has got, 0 to 1: nine tenths for the
         * download and the last tenth for Play's unpacking of it.
         */
        fun fraction(status: Int, bytesDownloaded: Long, totalBytes: Long, transferPercent: Int): Double = when (status) {
            AssetPackStatus.DOWNLOADING -> if (totalBytes > 0) 0.9 * (bytesDownloaded.toDouble() / totalBytes).coerceIn(0.0, 1.0) else 0.0
            AssetPackStatus.TRANSFERRING -> 0.9 + 0.1 * (transferPercent / 100.0).coerceIn(0.0, 1.0)
            else -> 0.0
        }

        /** What [ModelPackSource.fetch] throws for an outcome that ends it. */
        internal fun failure(outcome: Outcome, cause: Throwable? = null): Exception = when (outcome) {
            Outcome.InsufficientStorage -> EmbeddingModelError.InsufficientStorage()
            Outcome.NetworkError -> EmbeddingModelError.Offline(cause)
            is Outcome.Unavailable -> PackUnavailable(outcome.reason, cause)
            Outcome.Waiting, Outcome.Completed -> PackUnavailable("unsettled", cause)
        }
    }
}
