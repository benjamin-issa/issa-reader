package com.benjaminissa.issareader.app.ask

import android.app.Notification
import android.app.NotificationManager
import android.content.Context
import android.content.pm.ServiceInfo
import androidx.test.core.app.ApplicationProvider
import androidx.work.Configuration
import androidx.work.ListenableWorker
import androidx.work.NetworkType
import androidx.work.WorkInfo
import androidx.work.WorkManager
import androidx.work.testing.SynchronousExecutor
import androidx.work.testing.TestListenableWorkerBuilder
import androidx.work.testing.WorkManagerTestInitHelper
import com.benjaminissa.issareader.app.download.WorkManagerTransferBackend
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.app.model.SignOutCentre
import com.benjaminissa.issareader.ask.AskIndexStore
import com.benjaminissa.issareader.ask.android.EmbeddingModelError
import com.benjaminissa.issareader.ask.android.EmbeddingModelState
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import java.io.IOException

/**
 * The search model's download as WorkManager's work: one request at a time,
 * a failure that keeps what arrived for the attempt after it, and a Cancel
 * that frees it.
 */
@RunWith(RobolectricTestRunner::class)
class SearchModelDownloadWorkTest {
    private val context: Context = ApplicationProvider.getApplicationContext()
    private val model = FakeSearchModel()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private lateinit var workManager: WorkManager
    private lateinit var work: SearchModelDownloadWork

    @Before
    fun setUp() {
        WorkManagerTestInitHelper.initializeTestWorkManager(
            context,
            Configuration.Builder().setExecutor(SynchronousExecutor()).build(),
        )
        workManager = WorkManager.getInstance(context)
        work = SearchModelDownloadWork(context, model, scope, workManager)
    }

    @After
    fun tearDown() {
        scope.cancel()
    }

    private fun worker(attempt: Int = 0): SearchModelDownloadWorker =
        TestListenableWorkerBuilder<SearchModelDownloadWorker>(context).setRunAttemptCount(attempt).build()

    private fun infos(): List<WorkInfo> = workManager.getWorkInfosForUniqueWork(SearchModelDownloadWork.WORK_NAME).get()

    private fun waitUntil(what: String, condition: () -> Boolean) {
        val deadline = System.nanoTime() + 20_000_000_000
        while (!condition()) {
            check(System.nanoTime() < deadline) { "timed out waiting for $what" }
            Thread.sleep(10)
        }
    }

    // One attempt

    @Test
    fun `an attempt that finishes installs the model and the download is over`() = runBlocking {
        work.start(overMeteredNetwork = false)
        assertTrue(work.isActive.value)

        assertEquals(ListenableWorker.Result.success(), worker().doWork())
        assertTrue(model.installed)
        assertEquals(EmbeddingModelState.Ready, model.state.value)
        assertFalse(work.isActive.value)
    }

    @Test
    fun `an attempt reports how far it has got`() = runBlocking {
        model.onDownload = { report ->
            report(0.37)
            delay(100)
        }
        val reported = ArrayList<Double>()
        assertEquals(ListenableWorker.Result.success(), work.run(runAttemptCount = 0) { reported += it })
        assertEquals(listOf(0.37), reported)
    }

    @Test
    fun `a refusal fails the work at once and keeps what had arrived`() = runBlocking {
        model.onDownload = {
            partialBytes = 70_000_000
            throw EmbeddingModelError.DownloadFailed(statusCode = 403)
        }
        work.start(overMeteredNetwork = false)

        assertEquals(ListenableWorker.Result.failure(), worker().doWork())
        assertEquals("a failure keeps the partial file for Try again", 70_000_000, model.partialBytes)
        assertEquals(0, model.removals.get())
        assertFalse(model.installed)
        assertEquals(EmbeddingModelState.Failed(EmbeddingModelError.DownloadFailed().userFacingMessage), model.state.value)
        assertFalse("over, for the row to say why", work.isActive.value)
    }

    @Test
    fun `a dropped connection is tried again from what was kept, and gives up after the fourth attempt`() = runBlocking {
        model.onDownload = {
            partialBytes += 20_000_000
            throw EmbeddingModelError.DownloadFailed(cause = IOException("reset"))
        }
        work.start(overMeteredNetwork = false)

        for (attempt in 0 until SearchModelDownloadWork.MAX_ATTEMPTS - 1) {
            assertEquals("attempt $attempt", ListenableWorker.Result.retry(), worker(attempt).doWork())
            assertTrue("still a download in progress between attempts", work.isActive.value)
        }
        assertEquals(60_000_000, model.partialBytes)

        assertEquals(ListenableWorker.Result.failure(), worker(SearchModelDownloadWork.MAX_ATTEMPTS - 1).doWork())
        assertFalse(work.isActive.value)
        assertEquals("kept even then, for the reader's own Try again", 80_000_000, model.partialBytes)
        assertEquals(0, model.removals.get())
        assertEquals(4, SearchModelDownloadWork.MAX_ATTEMPTS)
    }

    @Test
    fun `only what waiting can mend is tried again`() {
        assertTrue(SearchModelDownloadWork.retries(EmbeddingModelError.Offline()))
        assertTrue(SearchModelDownloadWork.retries(EmbeddingModelError.DownloadFailed()))
        assertTrue(SearchModelDownloadWork.retries(EmbeddingModelError.DownloadFailed(statusCode = 503)))
        assertTrue(SearchModelDownloadWork.retries(EmbeddingModelError.DownloadFailed(statusCode = 429)))
        assertFalse(SearchModelDownloadWork.retries(EmbeddingModelError.DownloadFailed(statusCode = 404)))
        assertFalse(SearchModelDownloadWork.retries(EmbeddingModelError.InsufficientStorage()))
        assertFalse(SearchModelDownloadWork.retries(EmbeddingModelError.ChecksumMismatch()))
        assertFalse(SearchModelDownloadWork.retries(EmbeddingModelError.CorruptAsset()))
        assertFalse(SearchModelDownloadWork.retries(EmbeddingModelError.Withdrawn()))
    }

    @Test
    fun `storage that is full is not tried again by itself`() = runBlocking {
        model.onDownload = { throw EmbeddingModelError.InsufficientStorage() }
        work.start(overMeteredNetwork = false)
        assertEquals(ListenableWorker.Result.failure(), worker().doWork())
        assertEquals(EmbeddingModelState.Failed("Not enough free storage to download the search model."), model.state.value)
        assertFalse(work.isActive.value)
    }

    @Test
    fun `a model already installed is a download that has nothing to do`() = runBlocking {
        model.installed = true
        work.start(overMeteredNetwork = false)
        assertEquals(ListenableWorker.Result.success(), worker().doWork())
        assertFalse(work.isActive.value)
    }

    @Test
    fun `a worker Android stops is still a download in progress, and keeps what arrived`() = runBlocking {
        model.onDownload = {
            partialBytes = 30_000_000
            awaitCancellation()
        }
        work.start(overMeteredNetwork = false)
        val attempt = scope.async { worker().doWork() }
        waitUntil("the attempt to begin") { model.partialBytes > 0 }

        // The network went: WorkManager stops the worker and will run it again.
        attempt.cancel()
        attempt.join()
        assertTrue(work.isActive.value)
        assertEquals(30_000_000, model.partialBytes)
        assertEquals(0, model.removals.get())
    }

    @Test
    fun `with no app behind it the worker waits to be run again`() = runBlocking {
        SearchModelDownloadWork.active = null
        assertEquals(ListenableWorker.Result.retry(), worker().doWork())
        assertEquals(0, model.downloadsBegun.get())
    }

    // The notification

    @Test
    fun `the download runs in the foreground as data sync, under a notification that says what it is`() = runBlocking {
        val info = worker().getForegroundInfo()
        assertEquals(ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC, info.foregroundServiceType)
        assertEquals("Downloading search model…", info.notification.extras.getCharSequence(Notification.EXTRA_TITLE).toString())
        assertEquals("the books' own channel", WorkManagerTransferBackend.CHANNEL, info.notification.channelId)
        assertNotEquals("a book downloading at the same time keeps its own notification", WorkManagerTransferBackend.NOTIFICATION_ID, info.notificationId)
        assertTrue(info.notification.flags and Notification.FLAG_ONGOING_EVENT != 0)
        val channel = context.getSystemService(NotificationManager::class.java).getNotificationChannel(WorkManagerTransferBackend.CHANNEL)
        assertEquals("Downloads", channel.name.toString())
    }

    // The request

    @Test
    fun `asked twice there is one download`() {
        work.start(overMeteredNetwork = false)
        work.start(overMeteredNetwork = false)
        work.start(overMeteredNetwork = true)

        val queued = infos().single()
        assertEquals(WorkInfo.State.ENQUEUED, queued.state)
        assertTrue(SearchModelDownloadWork.TAG in queued.tags)
        assertTrue(work.isActive.value)
        // The one that was queued first, as it was queued: a later tap does not change its terms.
        assertEquals(NetworkType.UNMETERED, queued.constraints.requiredNetworkType)
    }

    @Test
    fun `the work wants an unmetered network unless the reader agreed to mobile data`() = runBlocking {
        work.start(overMeteredNetwork = false)
        assertEquals(NetworkType.UNMETERED, infos().single().constraints.requiredNetworkType)

        withTimeout(10_000) { work.cancel() }
        // Asked on mobile data, and agreed: any connection will do.
        work.start(overMeteredNetwork = true)
        assertEquals(NetworkType.CONNECTED, infos().single { !it.state.isFinished }.constraints.requiredNetworkType)
    }

    @Test
    fun `a download left by an earlier process is found at launch`() {
        work.start(overMeteredNetwork = false)
        // The next process: the same work, nothing yet said to this object.
        val next = SearchModelDownloadWork(context, model, scope, workManager)
        waitUntil("the waiting download to be seen") { next.isActive.value }
    }

    @Test
    fun `with nothing left waiting a new process has no download`() {
        val next = SearchModelDownloadWork(context, model, scope, workManager)
        Thread.sleep(200)
        assertFalse(next.isActive.value)
    }

    // Cancel

    @Test
    fun `Cancel before the work ever ran removes it and frees what an earlier attempt kept`() = runBlocking {
        model.partialBytes = 40_000_000
        work.start(overMeteredNetwork = false)

        withTimeout(10_000) { work.cancel() }

        assertTrue(infos().all { it.state.isFinished })
        assertFalse(work.isActive.value)
        assertEquals("Cancel left 40 MB behind with no way to remove it", 0, model.partialBytes)
        assertEquals(1, model.removals.get())
        // And a worker that runs after all — already scheduled when it was cancelled — downloads nothing.
        assertEquals(ListenableWorker.Result.failure(), worker().doWork())
        assertEquals(0, model.downloadsBegun.get())
    }

    @Test
    fun `Cancel waits for the attempt that was running to unwind before it frees anything`() = runBlocking {
        model.onDownload = {
            partialBytes = 50_000_000
            awaitCancellation()
        }
        work.start(overMeteredNetwork = false)
        val attempt = scope.async { runCatching { worker().doWork() } }
        waitUntil("the attempt to begin") { model.partialBytes > 0 }

        val cancelling = scope.async { work.cancel() }
        delay(200)
        assertFalse("freed the file under an attempt still writing it", cancelling.isCompleted)
        assertEquals(0, model.removals.get())
        assertFalse("the row has gone back already", work.isActive.value)

        // WorkManager stops the worker.
        attempt.cancel()
        withTimeout(10_000) { cancelling.await() }
        assertEquals(0, model.partialBytes)
        assertEquals(1, model.removals.get())
        assertFalse(work.isActive.value)
        assertEquals(EmbeddingModelState.NotInstalled, model.state.value)
    }

    @Test
    fun `a download that finished as it was cancelled is kept`() = runBlocking {
        model.installed = true
        work.start(overMeteredNetwork = false)
        withTimeout(10_000) { work.cancel() }
        assertTrue(model.installed)
        assertEquals(0, model.removals.get())
    }

    @Test
    fun `after a cancel the next download is queued afresh, and is the only one`() = runBlocking {
        work.start(overMeteredNetwork = false)
        withTimeout(10_000) { work.cancel() }
        work.start(overMeteredNetwork = false)

        val unfinished = infos().filter { !it.state.isFinished }
        assertEquals(1, unfinished.size)
        assertTrue(work.isActive.value)
        // And runs: the cancel before it is not held against it.
        assertEquals(ListenableWorker.Result.success(), worker().doWork())
        assertTrue(model.installed)
    }

    // Through the coordinator, as the Settings row reaches it

    @Test
    fun `the reader's Cancel in Settings frees the partial file the work had kept`() = runBlocking {
        val defaults = InMemoryKeyValueStore()
        val directory = AskHarness.temporaryDirectory()
        val main = CoroutineScope(SupervisorJob() + Dispatchers.Default.limitedParallelism(1))
        val coordinator = AskCoordinator(
            settings = PlaybackSettings(defaults, SignOutCentre()),
            platform = CountingPlatform(),
            defaults = defaults,
            scope = main,
            store = AskIndexStore(directory),
            centre = SignOutCentre(),
            searchModel = model,
            searchModelDownloads = work,
        )
        try {
            model.onDownload = {
                partialBytes = 90_000_000
                throw EmbeddingModelError.DownloadFailed()
            }
            withContext(main.coroutineContext) { coordinator.downloadSearchModel() }
            waitUntil("the work to be queued") { infos().any { !it.state.isFinished } }
            // One attempt, which drops its connection and will be tried again.
            assertEquals(ListenableWorker.Result.retry(), worker().doWork())
            assertEquals(90_000_000, model.partialBytes)
            waitUntil("the row to follow") { coordinator.searchModelState is EmbeddingModelState.Downloading }

            withContext(main.coroutineContext) { coordinator.cancelSearchModelDownload() }
            waitUntil("the cancel to settle") { coordinator.searchModelSettling() == null }

            assertEquals(0, model.partialBytes)
            assertTrue(infos().all { it.state.isFinished })
            assertEquals(EmbeddingModelState.NotInstalled, coordinator.searchModelState)
        } finally {
            coordinator.close()
            main.cancel()
            directory.deleteRecursively()
        }
    }
}
