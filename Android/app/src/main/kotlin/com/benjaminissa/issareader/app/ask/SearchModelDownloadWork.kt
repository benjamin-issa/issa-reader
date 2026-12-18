package com.benjaminissa.issareader.app.ask

import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.content.pm.ServiceInfo
import androidx.core.app.NotificationCompat
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.Data
import androidx.work.ExistingWorkPolicy
import androidx.work.ForegroundInfo
import androidx.work.ListenableWorker
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import androidx.work.await
import com.benjaminissa.issareader.app.download.ProgressThrottle
import com.benjaminissa.issareader.app.download.WorkManagerTransferBackend
import com.benjaminissa.issareader.ask.android.EmbeddingModelError
import com.benjaminissa.issareader.core.diagnostics.IssaLog
import com.benjaminissa.issareader.ui.Symbols
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/**
 * The search model's download as work that keeps going when the reader
 * leaves the app: one unique WorkManager request running
 * [SearchModelDownloadWorker] as a foreground data-sync job, in the pattern
 * the books' downloads follow (`WorkManagerTransferBackend`), for a download
 * that is the model's own to make.
 *
 * - **One at a time.** The work has one name and is kept, never replaced: a
 *   second request while one is queued or running is that one.
 * - **It goes on from where it stopped.** The model keeps what had arrived
 *   after a failure or a stop, and the next attempt asks for the rest. A
 *   connection that drops is tried again by itself, a few times, with a wait
 *   between ([MAX_ATTEMPTS]); a worker Android stops — the network going, a
 *   quota — runs again when it may; and work a dead process left behind is
 *   picked up by the next.
 * - **The network the reader agreed to.** Asked about mobile data and
 *   agreeing, the work wants a connection and nothing more. Begun on an
 *   unmetered network they were never asked, so the work wants one of those,
 *   and waits for it if the Wi-Fi goes: 164 MB is not moved to mobile data
 *   behind the reader's back.
 * - **Cancel means stop.** A failure keeps the partial file for the next
 *   attempt. The reader's Cancel frees it: they chose to stop, and nothing in
 *   Settings would otherwise offer to remove 160 MB of half a file.
 *
 * Process-wide: the worker finds this through [active], which the app's graph
 * sets by building one before WorkManager can run anything.
 *
 * @param scope the main thread's, for reading at launch whether an earlier
 *   process left a download waiting.
 */
class SearchModelDownloadWork(
    private val context: Context,
    private val model: SearchModel,
    scope: CoroutineScope,
    private val workManager: WorkManager = WorkManager.getInstance(context),
) : SearchModelDownloads {
    private val activeState = MutableStateFlow(false)
    override val isActive: StateFlow<Boolean> = activeState.asStateFlow()

    private val failedForGoodState = MutableStateFlow(false)
    override val failedForGood: StateFlow<Boolean> = failedForGoodState.asStateFlow()

    /** Attempts inside [run] at this moment: what [cancel] waits to see reach none. */
    private val attemptsRunning = MutableStateFlow(0)

    /** Set by the reader's Cancel, so a worker that stops knows it was asked to and not stopped by Android. */
    @Volatile private var cancelRequested = false

    /** Whether [start] or [cancel] has been called: what they decided is not overruled by the launch's read. */
    private val touched = AtomicBoolean(false)

    init {
        active = this
        scope.launch {
            val waiting = runCatching { workManager.getWorkInfosForUniqueWorkFlow(WORK_NAME).first().any { !it.state.isFinished } }
                .getOrDefault(false)
            if (waiting && !touched.get()) activeState.value = true
        }
    }

    override fun start(overMeteredNetwork: Boolean) {
        touched.set(true)
        cancelRequested = false
        failedForGoodState.value = false
        activeState.value = true
        val network = if (overMeteredNetwork) NetworkType.CONNECTED else NetworkType.UNMETERED
        val request = OneTimeWorkRequestBuilder<SearchModelDownloadWorker>()
            .setConstraints(Constraints.Builder().setRequiredNetworkType(network).build())
            .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, BACKOFF_SECONDS, TimeUnit.SECONDS)
            .addTag(TAG)
            .build()
        workManager.enqueueUniqueWork(WORK_NAME, ExistingWorkPolicy.KEEP, request)
    }

    override suspend fun cancel() {
        touched.set(true)
        cancelRequested = true
        activeState.value = false
        runCatching { workManager.cancelUniqueWork(WORK_NAME).await() }
        // The attempt that was running is still on its way out: nothing is
        // freed, and nothing new begun, until it has gone.
        attemptsRunning.first { it == 0 }
        // An attempt that began as this was asked may have said it was running.
        activeState.value = false
        // Finished as it was cancelled: it is the reader's model, and stays.
        if (!withContext(Dispatchers.IO) { model.isInstalledOnDisk() }) model.remove()
        model.refreshState()
    }

    /**
     * One attempt, for the worker.
     *
     * @param report told how far it has got, at most once a second.
     */
    internal suspend fun run(runAttemptCount: Int, report: suspend (Double) -> Unit): ListenableWorker.Result {
        attemptsRunning.update { it + 1 }
        try {
            // Cancelled between being queued and running.
            if (cancelRequested) return ListenableWorker.Result.failure()
            activeState.value = true
            val progress = MutableStateFlow<Double?>(null)
            coroutineScope {
                // The model reports on its own thread, with a plain call;
                // WorkManager's copy and the notification are suspending and
                // are written far less often.
                val reporter = launch {
                    val throttle = ProgressThrottle()
                    progress.collect { fraction ->
                        if (fraction != null && throttle.shouldReport(fraction, System.nanoTime())) report(fraction)
                    }
                }
                try {
                    model.download { fraction -> progress.value = fraction }
                } finally {
                    reporter.cancel()
                }
            }
            activeState.value = false
            return ListenableWorker.Result.success()
        } catch (cancelled: CancellationException) {
            // The reader's Cancel ends it. Anything else is Android stopping
            // the worker, which runs it again later from what was kept: still
            // a download in progress.
            if (cancelRequested) activeState.value = false
            throw cancelled
        } catch (error: EmbeddingModelError) {
            val failure = error !is EmbeddingModelError.Withdrawn && !cancelRequested
            if (failure && retries(error) && runAttemptCount < MAX_ATTEMPTS - 1) {
                IssaLog.info("ask embedding download will be tried again", mapOf("attempt" to (runAttemptCount + 1).toString()))
                return ListenableWorker.Result.retry()
            }
            // Before the download is said to be over, for whatever reads that
            // to find why.
            if (failure && !retries(error)) failedForGoodState.value = true
            activeState.value = false
            return ListenableWorker.Result.failure()
        } finally {
            attemptsRunning.update { it - 1 }
        }
    }

    companion object {
        /** The one name the download is queued under. */
        const val WORK_NAME = "ask-search-model-download"
        const val TAG = "issa-search-model"

        /** How many times one request is run before the row says it failed and offers "Try again". */
        const val MAX_ATTEMPTS = 4

        /** The first wait between attempts; each one after doubles it. */
        const val BACKOFF_SECONDS = 30L

        internal const val NOTIFICATION_ID = 0x15A1

        /** The downloads the app built, for the worker to run. */
        @Volatile var active: SearchModelDownloadWork? = null
            internal set

        /**
         * Whether a failure is worth another attempt by itself: a connection
         * that dropped, no route, or a server having a bad moment. Storage
         * that is full, a file that failed its checks, or a refusal will not
         * come right by waiting.
         */
        internal fun retries(error: EmbeddingModelError): Boolean = when (error) {
            is EmbeddingModelError.Offline -> true
            is EmbeddingModelError.DownloadFailed -> error.statusCode.let { it == null || it == 408 || it == 429 || it >= 500 }
            else -> false
        }
    }
}

/** Runs one attempt at the search model's download, in the foreground so it outlasts the app's screen. */
class SearchModelDownloadWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result {
        // The app's graph builds this before WorkManager runs anything.
        val downloads = SearchModelDownloadWork.active ?: return Result.retry()
        runCatching { setForeground(foregroundInfo(null)) }
        return downloads.run(runAttemptCount) { fraction ->
            setProgress(Data.Builder().putDouble("fraction", fraction).build())
            runCatching { setForeground(foregroundInfo(fraction)) }
        }
    }

    override suspend fun getForegroundInfo(): ForegroundInfo = foregroundInfo(null)

    /** The books' own channel: to the reader these are all downloads. */
    private fun foregroundInfo(fraction: Double?): ForegroundInfo {
        val manager = applicationContext.getSystemService(NotificationManager::class.java)
        if (manager.getNotificationChannel(WorkManagerTransferBackend.CHANNEL) == null) {
            manager.createNotificationChannel(
                NotificationChannel(WorkManagerTransferBackend.CHANNEL, "Downloads", NotificationManager.IMPORTANCE_LOW),
            )
        }
        val notification = NotificationCompat.Builder(applicationContext, WorkManagerTransferBackend.CHANNEL)
            .setSmallIcon(Symbols.arrowDownCircle)
            .setContentTitle(SearchModelCopy.DOWNLOADING)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setProgress(100, ((fraction ?: 0.0) * 100).toInt(), fraction == null)
            .build()
        return ForegroundInfo(SearchModelDownloadWork.NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
    }
}
