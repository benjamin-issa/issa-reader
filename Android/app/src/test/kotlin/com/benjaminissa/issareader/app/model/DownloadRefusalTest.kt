package com.benjaminissa.issareader.app.model

import com.benjaminissa.issareader.app.AppSuite
import com.benjaminissa.issareader.app.HeldTransfer
import com.benjaminissa.issareader.app.HeldTransfers
import com.benjaminissa.issareader.app.ScriptedServer
import com.benjaminissa.issareader.app.SharedFixtures
import com.benjaminissa.issareader.app.TestTokens
import com.benjaminissa.issareader.app.close
import com.benjaminissa.issareader.app.mainTest
import com.benjaminissa.issareader.app.temporaryDirectory
import com.benjaminissa.issareader.app.testApp
import com.benjaminissa.issareader.app.testDownloads
import com.benjaminissa.issareader.app.testScope
import com.benjaminissa.issareader.app.waitUntil
import com.benjaminissa.issareader.core.download.BookContentService
import com.benjaminissa.issareader.core.download.DownloadManager
import com.benjaminissa.issareader.core.model.Book
import com.benjaminissa.issareader.core.networking.StorytellerError
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.File
import kotlin.time.Duration.Companion.milliseconds
import kotlin.time.Duration.Companion.seconds

/**
 * A download the Wi-Fi-only preference holds back is said so, against the
 * edition that was asked for. Ported from `DownloadRefusalTests.swift`.
 *
 * With a real `DownloadManager` on a backend of the test's own that never
 * starts a transfer — every download here is refused before it would — and
 * the connection made metered through the model's seam.
 */
class DownloadRefusalTest : AppSuite() {
    class Fixture(
        val app: AppModel,
        val server: ScriptedServer,
        val manager: DownloadManager,
        val scope: CoroutineScope,
        val directory: File,
        /** The manager's backend, whose [HeldTransfers.started] are the transfers it made, in order. */
        val backends: List<HeldTransfers>,
    ) {
        fun tearDown() {
            manager.stop()
            server.close()
            directory.deleteRecursively()
            scope.close()
        }
    }

    companion object {
        const val uuid = "44444444-4444-4444-8444-444444444444"
        val job = DownloadManager.Job(uuid, BookContentService.Format.READALOUD)
        const val expectedReason = "Waiting for Wi-Fi to download this."

        /** Wi-Fi only, on a metered connection, with a book whose read-along reports no size — which the rule takes for a large one. */
        fun fixture(scope: CoroutineScope): Fixture {
            val server = ScriptedServer()
            val tokens = TestTokens()
            val app = testApp(scope, keychain = tokens)
            val session = server.session(storing = "token-A", keychain = tokens)
            app.session = session
            val scratch = temporaryDirectory("download-refusal")
            val backends = mutableListOf<HeldTransfers>()
            val manager = testDownloads(server.url, session.tokenProvider, scope, scratch, backends = backends)
            manager.wifiOnly = true
            app.useDownloads(manager)
            app.meteredNetworkOverride = true
            app.books = listOf(SharedFixtures.book("Dracula", uuid = uuid, readaloud = true))
            app.rebuildDerived()
            return Fixture(app, server, manager, scope, scratch, backends)
        }

        /**
         * The fixture's book, reporting a size no device has room for: a retry
         * that reaches the manager's start fails at its free-space check rather
         * than sending anything to a network.
         */
        fun unfittable(app: AppModel): Book {
            val book = checkNotNull(app.bookByUuid[uuid])
            val huge = book.copy(readaloud = book.readaloud?.copy(fileSize = 1L shl 60))
            app.books = listOf(huge)
            app.rebuildDerived()
            return huge
        }
    }

    /** A refused download is listed against its edition, and the library error is left alone. */
    @Test
    fun aRefusalIsTheJobsNotTheLibrarys() = mainTest {
        val fixture = fixture(testScope())
        try {
            val app = fixture.app
            val book = checkNotNull(app.bookByUuid[uuid])

            val started = app.download(book, BookContentService.Format.READALOUD)

            assertFalse(started)
            assertNull("the refusal went to the library error, hiding half the Downloads screen", app.loadError)
            assertEquals(expectedReason, app.downloadRefusals[job])
            val row = app.downloadsPending.firstOrNull { it.first == job }
            assertEquals("the Downloads screen had nothing to show for the tap", DownloadManager.State.Failed(expectedReason), row?.second)
            assertNull("and nothing was started", fixture.manager.state(job))
        } finally {
            fixture.tearDown()
        }
    }

    /** The reader's own open, which waits for the file, says why it will not come. */
    @Test
    fun waitingForARefusedDownloadThrowsTheRefusal() = mainTest {
        val fixture = fixture(testScope())
        try {
            val app = fixture.app
            val book = checkNotNull(app.bookByUuid[uuid])
            try {
                app.downloadAndWait(book, BookContentService.Format.READALOUD) { _, _ -> }
                fail("a refused download cannot have arrived")
            } catch (error: StorytellerError.Download) {
                assertEquals(expectedReason, error.reason)
            }
            assertNull(app.loadError)
        } finally {
            fixture.tearDown()
        }
    }

    /** The row's X, which is `cancelDownload`, takes a refusal off the list as it takes a transfer. */
    @Test
    fun cancellingARefusalClearsIt() = mainTest {
        val fixture = fixture(testScope())
        try {
            val app = fixture.app
            val book = checkNotNull(app.bookByUuid[uuid])
            app.download(book, BookContentService.Format.READALOUD)
            assertNotNull(app.downloadRefusals[job])

            app.cancelDownload(job)

            assertTrue(app.downloadRefusals.isEmpty())
            assertFalse(app.downloadsPending.any { it.first == job })
        } finally {
            fixture.tearDown()
        }
    }

    /** A job is a book uuid and an edition, which the next account shares; the refusal was said to the reader who asked. */
    @Test
    fun aRefusalGoesWithTheAccount() = mainTest {
        val fixture = fixture(testScope())
        try {
            val app = fixture.app
            val book = checkNotNull(app.bookByUuid[uuid])
            app.download(book, BookContentService.Format.READALOUD)
            assertNotNull(app.downloadRefusals[job])

            app.signOut(keepDownloads = true)

            assertTrue(app.downloadRefusals.isEmpty())
            assertTrue(app.downloadsPending.isEmpty())
        } finally {
            fixture.tearDown()
        }
    }

    /** "Waiting for Wi-Fi to download this." Joining Wi-Fi has to start it. */
    @Test
    fun aRefusalIsRetriedOnAnUnmeteredConnection() = mainTest {
        val fixture = fixture(testScope())
        try {
            val app = fixture.app
            val book = unfittable(app)
            app.download(book, BookContentService.Format.READALOUD)
            assertNotNull(app.downloadRefusals[job])

            app.meteredNetworkOverride = false
            val retried = waitUntil(5.seconds) { fixture.manager.state(job) != null }

            assertTrue("the download the note said was waiting for Wi-Fi never started on Wi-Fi", retried)
            assertNull("the note still says it is waiting", app.downloadRefusals[job])
        } finally {
            fixture.tearDown()
        }
    }

    /** Switching Wi-Fi only off in Downloads is the reader lifting the rule. */
    @Test
    fun aRefusalIsRetriedWhenTheRuleIsLifted() = mainTest {
        val fixture = fixture(testScope())
        try {
            val app = fixture.app
            val book = unfittable(app)
            app.download(book, BookContentService.Format.READALOUD)
            assertNotNull(app.downloadRefusals[job])

            app.wifiOnlyDownloads = false
            val retried = waitUntil(5.seconds) { fixture.manager.state(job) != null }

            assertTrue("turning the rule off left its refusal waiting", retried)
            assertNull(app.downloadRefusals[job])
        } finally {
            fixture.tearDown()
        }
    }

    /** The control: still metered, still Wi-Fi only — nothing moves. */
    @Test
    fun aRefusalStaysWhileTheRuleApplies() = mainTest {
        val fixture = fixture(testScope())
        try {
            val app = fixture.app
            val book = unfittable(app)
            app.download(book, BookContentService.Format.READALOUD)

            app.meteredNetworkOverride = true
            app.wifiOnlyDownloads = true
            delay(300.milliseconds)

            assertNull(fixture.manager.state(job))
            assertEquals(expectedReason, app.downloadRefusals[job])
        } finally {
            fixture.tearDown()
        }
    }

    // A small book goes, and its transfer is let go

    /** The fixture's book, reporting [bytes] for its read-along. */
    private fun sized(app: AppModel, bytes: Long): Book {
        val book = checkNotNull(app.bookByUuid[uuid])
        val sized = book.copy(readaloud = book.readaloud?.copy(fileSize = bytes))
        app.books = listOf(sized)
        app.rebuildDerived()
        return sized
    }

    /**
     * The bug: the refusal let a 4 MB read-along through on mobile data, and
     * the transfer it started was kept off metered networks, so the reader
     * looked at "Starting…" until the next Wi-Fi.
     */
    @Test
    fun `under Wi-Fi only on a metered network, a small book starts, and its transfer may use the metered network`() = mainTest {
        val fixture = fixture(testScope())
        try {
            val app = fixture.app
            val book = sized(app, 4_000_000)

            val started = app.download(book, BookContentService.Format.READALOUD)

            assertTrue(started)
            assertNull(app.downloadRefusals[job])
            assertEquals(DownloadManager.State.Queued, app.downloadsPending.firstOrNull { it.first == job }?.second)
            val transfer = fixture.backends.single().started.single()
            assertEquals(
                "let through by the refusal, then held for Wi-Fi by the transfer",
                true, transfer.request?.allowsMeteredNetwork,
            )
            assertFalse(fixture.manager.isHeldOffMetered(job))
        } finally {
            fixture.tearDown()
        }
    }

    /** Over the allowance, and at zero (a size the server did not measure), the rule holds as it did. Unknown is the fixture's own book, above. */
    @Test
    fun `under Wi-Fi only on a metered network, a book over 20 MB or of no stated size is refused`() = mainTest {
        for (bytes in listOf(25_000_000L, 0L)) {
            val fixture = fixture(testScope())
            try {
                val app = fixture.app
                val book = sized(app, bytes)

                val started = app.download(book, BookContentService.Format.READALOUD)

                assertFalse("$bytes bytes", started)
                assertEquals("$bytes bytes", expectedReason, app.downloadRefusals[job])
                assertNull("$bytes bytes: and nothing was started", fixture.manager.state(job))
                assertTrue("$bytes bytes", fixture.backends.single().started.isEmpty())
            } finally {
                fixture.tearDown()
            }
        }
    }

    /**
     * What 1.12.0 left in the field: the reader's tap on a small book started
     * a transfer kept off metered networks, and every tap after found it under
     * way. Asked for again on mobile data, it is made again.
     */
    @Test
    fun `a small book's transfer an older build held off metered networks is made again when the reader asks for it`() = mainTest {
        val fixture = fixture(testScope())
        try {
            val app = fixture.app
            val book = sized(app, 4_000_000)
            // As 1.12.0 started it: with its size, and not as the reader's own.
            fixture.manager.start(job, 4_000_000)
            assertTrue(fixture.manager.isHeldOffMetered(job))

            val started = app.download(book, BookContentService.Format.READALOUD)

            assertTrue(started)
            assertEquals(DownloadManager.State.Queued, fixture.manager.state(job))
            val transfers = fixture.backends.single().started
            assertEquals("made again", 2, transfers.size)
            assertNotEquals("the old transfer was left waiting for Wi-Fi", HeldTransfer.State.RUNNING, transfers.first().state)
            assertEquals(true, transfers.last().request?.allowsMeteredNetwork)
            assertFalse(fixture.manager.isHeldOffMetered(job))
        } finally {
            fixture.tearDown()
        }
    }

    /** The control: on Wi-Fi the old transfer can run as it is, so it is not thrown away. */
    @Test
    fun `on an unmetered network, a transfer held off metered networks is left to run`() = mainTest {
        val fixture = fixture(testScope())
        try {
            val app = fixture.app
            val book = sized(app, 4_000_000)
            app.meteredNetworkOverride = false
            fixture.manager.start(job, 4_000_000)
            assertTrue(fixture.manager.isHeldOffMetered(job))

            val started = app.download(book, BookContentService.Format.READALOUD)

            assertTrue(started)
            val transfers = fixture.backends.single().started
            assertEquals("a transfer with nothing to wait for was made again", 1, transfers.size)
            assertEquals(HeldTransfer.State.RUNNING, transfers.single().state)
        } finally {
            fixture.tearDown()
        }
    }
}
