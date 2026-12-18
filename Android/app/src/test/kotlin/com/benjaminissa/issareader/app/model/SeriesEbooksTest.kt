package com.benjaminissa.issareader.app.model

import com.benjaminissa.issareader.app.AppSuite
import com.benjaminissa.issareader.app.HeldTransfer
import com.benjaminissa.issareader.app.HeldTransfers
import com.benjaminissa.issareader.app.ScriptedServer
import com.benjaminissa.issareader.app.SharedFixtures
import com.benjaminissa.issareader.app.TestMain
import com.benjaminissa.issareader.app.TestTokens
import com.benjaminissa.issareader.app.ask.AskSeriesResolution
import com.benjaminissa.issareader.app.close
import com.benjaminissa.issareader.app.mainTest
import com.benjaminissa.issareader.app.settle
import com.benjaminissa.issareader.app.temporaryDirectory
import com.benjaminissa.issareader.app.testApp
import com.benjaminissa.issareader.app.testScope
import com.benjaminissa.issareader.app.waitUntil
import com.benjaminissa.issareader.core.KeyValueStore
import com.benjaminissa.issareader.core.Session
import com.benjaminissa.issareader.core.download.BookContentService
import com.benjaminissa.issareader.core.download.DownloadManager
import com.benjaminissa.issareader.core.download.DownloadsInventory
import com.benjaminissa.issareader.core.model.Book
import com.benjaminissa.issareader.core.networking.Endpoint
import com.benjaminissa.issareader.core.networking.TokenProviding
import com.benjaminissa.issareader.core.store.LibraryStore
import com.benjaminissa.issareader.testing.Fixtures
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.util.UUID
import kotlin.time.Duration.Companion.seconds

/**
 * The hidden copies for Ask across a series (1.12.1), as the app model keeps
 * them: every row of the plan's marker table and every rule the app carries
 * out, against a server that answers the catalogue and a download manager
 * whose transfers the test finishes. Swift's `SeriesEbookTests`, with
 * Android's own for the notification-free transfer and WorkManager's waiting.
 *
 * The series is invented: three books with small ebooks, and a read-along on
 * the last. Which books are fetched is `SeriesEbookPlanTest`'s; these are
 * about what the app does with the answer.
 */
class SeriesEbooksTest : AppSuite() {
    private val ebookBytes: ByteArray by lazy { Fixtures.ask("alice.epub").readBytes() }
    private val readalongBytes: ByteArray by lazy { Fixtures.epub("readalong.epub").readBytes() }

    /** Ask's half, as the coordinator hands it over: the switches, the two lists, and the index each book takes with it. */
    private class Host(defaults: KeyValueStore) : BookIndexes, SeriesEbookHost {
        private val settings = PlaybackSettings(defaults, SignOutCentre())
        val removedIndexes = mutableListOf<String>()
        override var askOn = true
        override var seriesOn = true
        override var seriesPlaceOn = true
        override var removedByHand: List<String>
            get() = settings.askSeriesHiddenRemoved
            set(value) {
                settings.askSeriesHiddenRemoved = value
            }
        override var pending: List<String>
            get() = settings.askSeriesHiddenPending
            set(value) {
                settings.askSeriesHiddenPending = value
            }
        override var onSeriesTurnedOff: (() -> Unit)? = null
        override val seriesEbooks: SeriesEbookHost get() = this

        override fun remove(bookUuid: String) {
            removedIndexes += bookUuid
        }

        fun close() = settings.close()
    }

    /** A signed-in app whose library is [books], with a manager whose transfers wait for the test. */
    private inner class Stage(
        val books: List<Map<String, Any?>>,
        val defaults: KeyValueStore = SharedFixtures.scratchDefaults(),
        metered: Boolean = false,
        wifiOnly: Boolean = false,
    ) {
        val scope: CoroutineScope = testScope()
        val server = ScriptedServer()
        val tokens = TestTokens()
        val app = testApp(scope, keychain = tokens, defaults = defaults)
        val session = server.session(storing = "token-A", keychain = tokens)
        val backends = ArrayList<HeldTransfers>()
        val scratch: File = temporaryDirectory("issa-series-ebooks")
        val storeDirectory: File = temporaryDirectory("issa-series-store")
        val store = LibraryStore(server.url.toString(), storeDirectory)
        val directory: File = BookContentService.defaultDirectory().apply { mkdirs() }
        val host = Host(defaults)
        val manager = DownloadManager(
            baseUrl = server.url,
            tokens = session.tokenProvider,
            preferences = SharedFixtures.scratchDefaults(),
            fenceStore = null,
            dispatcher = TestMain.dispatcher,
            destinationFor = { job -> BookContentService.localUrl(directory, job.bookUuid, job.format) },
            makeBackend = { events -> HeldTransfers(events, scope).also(backends::add) },
        ).also { it.wifiOnly = wifiOnly }

        init {
            app.meteredNetworkOverride = metered
        }

        val transfers: List<HeldTransfer> get() = backends.flatMap { it.started }

        /** Signed in, the catalogue fetched whole, and the manager's leftovers known. */
        suspend fun start(reattach: Boolean = true): Stage {
            defaults.putString(AppModel.accountKey(server.url), "reader-A")
            session.restore()
            app.session = session
            app.serverAddress = server.url.toString()
            app.phase = AppModel.Phase.READY
            app.useStore(store)
            app.useDownloads(manager)
            app.installDownloadHooks(manager)
            app.ask = host
            server.answer(Endpoint.books, json = books)
            app.refreshLibrary()
            assertTrue("the catalogue should be whole", app.knowsWholeLibrary)
            if (reattach) app.seriesFetchesReattached()
            return this
        }

        fun book(uuid: String): Book = app.bookByUuid.getValue(uuid)

        /** Finishes [transfer] with the bytes its address asks for. */
        fun finish(transfer: HeldTransfer) {
            val bytes = if ("format=readaloud" in transfer.request?.url.toString()) readalongBytes else ebookBytes
            transfer.finish(File(scratch, UUID.randomUUID().toString()).apply { writeBytes(bytes) })
        }

        fun running(): List<HeldTransfer> = transfers.filter { it.state == HeldTransfer.State.RUNNING }

        fun ebook(uuid: String): File = BookContentService.localUrl(directory, uuid, BookContentService.Format.EBOOK)

        fun marker(uuid: String): File = BookContentService.seriesHiddenMarker(directory, uuid)

        fun tearDown() {
            manager.stop()
            host.close()
            server.close()
            store.close()
            scratch.deleteRecursively()
            storeDirectory.deleteRecursively()
            scope.close()
        }
    }

    private fun seriesBook(uuid: String, series: String, position: Int, ebookSize: Long = 600_000, readalong: Boolean = false): Map<String, Any?> {
        val json = ScriptedServer.book(uuid, "Book $position").toMutableMap()
        json["authors"] = listOf(mapOf("uuid" to "author-1", "name" to "Author"))
        json["series"] = listOf(mapOf("uuid" to series, "name" to "Iron Crown", "position" to position, "featured" to true))
        json["ebook"] = mapOf("uuid" to "eb-$uuid", "filepath" to "$uuid.epub", "identifiers" to emptyList<Any>(), "fileSize" to ebookSize)
        if (readalong) {
            json["readaloud"] = mapOf(
                "uuid" to "ra-$uuid", "filepath" to "$uuid-ra.epub", "identifiers" to emptyList<Any>(),
                "fileSize" to 4_000_000, "status" to "ALIGNED",
            )
        }
        return json
    }

    /** A series of [count] books, each a bare uuid as the server's are, the last with a read-along. */
    private fun series(count: Int = 3): List<Map<String, Any?>> {
        val series = UUID.randomUUID().toString()
        return (1..count).map { seriesBook(UUID.randomUUID().toString(), series, it, readalong = it == count) }
    }

    private fun uuid(json: Map<String, Any?>): String = json["uuid"] as String

    private fun stage(
        books: List<Map<String, Any?>> = series(),
        metered: Boolean = false,
        wifiOnly: Boolean = false,
        defaults: KeyValueStore = SharedFixtures.scratchDefaults(),
        body: suspend (Stage) -> Unit,
    ) = mainTest {
        val stage = Stage(books, defaults, metered = metered, wifiOnly = wifiOnly).start()
        try {
            body(stage)
        } finally {
            stage.tearDown()
        }
    }

    /** The last book's read-along downloaded where the reader sees it, and landed. */
    private suspend fun landLast(stage: Stage, last: String) {
        assertTrue(stage.app.download(stage.book(last), BookContentService.Format.READALOUD))
        val transfer = stage.running().single { last in it.request?.url.toString() }
        stage.finish(transfer)
        assertTrue("the read-along should land", waitUntil(15.seconds) { stage.app.isDownloaded(last, BookContentService.Format.READALOUD) })
    }

    /** Waits for the hidden fetch of [uuid] to start, and returns its transfer. */
    private suspend fun hiddenFetch(stage: Stage, uuid: String): HeldTransfer {
        assertTrue("the hidden fetch of $uuid should start", waitUntil(10.seconds) { stage.running().any { uuid in it.request?.url.toString() } })
        return stage.running().single { uuid in it.request?.url.toString() }
    }

    // Rule 1, 3, 5 and 6: when, which, one at a time, and unseen

    @Test
    fun `a series book that lands brings its earlier books' ebooks, nearest first and one at a time, unseen`() = stage { stage ->
        val (first, second, third) = stage.books.map(::uuid)
        val app = stage.app
        landLast(stage, third)

        // Book 2 first, and only Book 2 until it lands.
        val two = hiddenFetch(stage, second)
        assertTrue("no notification: the transfer is a quiet one", two.request?.quiet == true)
        assertTrue("the ebook, never the read-along", "format=ebook" in two.request?.url.toString())
        assertFalse("one at a time", stage.running().any { first in it.request?.url.toString() })
        assertTrue("its marker is written before it lands", stage.marker(second).exists())

        // Hidden in flight: in no reader-facing list or state.
        val job = DownloadManager.Job(second, BookContentService.Format.EBOOK)
        assertTrue(app.isSeriesFetch(job))
        assertNull(app.visibleDownloadState(job))
        assertFalse(app.downloadsPending.any { it.first == job })
        assertFalse(job in app.visibleDownloadStates(stage.manager.states.value))
        assertTrue("never a refusal", app.downloadRefusals.isEmpty())

        stage.finish(two)
        val one = hiddenFetch(stage, first)
        assertTrue(one.request?.quiet == true)
        stage.finish(one)
        assertTrue("both copies should land", waitUntil(10.seconds) { stage.ebook(first).exists() && stage.ebook(second).exists() })
        settle()

        // Unseen by the shelf, the book page, the menu and Read; seen by Ask.
        for (uuid in listOf(first, second)) {
            assertFalse(uuid in app.downloadedUuids)
            assertFalse(app.isDownloaded(uuid, BookContentService.Format.EBOOK))
            assertTrue(app.isOnDeviceForAsk(uuid, BookContentService.Format.EBOOK))
            assertTrue(stage.marker(uuid).exists())
        }
        assertEquals(setOf(third), app.downloadedUuids)
        val resolved = AskSeriesResolution.resolve(stage.book(third), app, local = null)
        assertEquals("Ask Books 1–3", resolved.buttonTitle)
        assertTrue("nothing left for the card to offer", resolved.downloadableMissing.isEmpty())
        assertTrue("the list of fetches still to make is empty", stage.host.pending.isEmpty())
        assertTrue(stage.running().isEmpty())
    }

    @Test
    fun `the series switch off fetches nothing, and turning it off removes every hidden copy`() = stage { stage ->
        val (first, second, third) = stage.books.map(::uuid)
        stage.host.seriesOn = false
        landLast(stage, third)
        settle()
        assertTrue("nothing fetched with the switch off", stage.running().isEmpty())
        assertTrue(stage.host.pending.isEmpty())

        // On, the next book that lands brings them; off again, they go.
        stage.host.seriesOn = true
        stage.app.removeDownload(third, BookContentService.Format.READALOUD)
        landLast(stage, third)
        stage.finish(hiddenFetch(stage, second))
        stage.finish(hiddenFetch(stage, first))
        assertTrue(waitUntil(10.seconds) { stage.ebook(first).exists() && stage.ebook(second).exists() })
        stage.host.seriesOn = false
        stage.host.onSeriesTurnedOff?.invoke()
        assertFalse(stage.ebook(first).exists())
        assertFalse(stage.ebook(second).exists())
        assertFalse(stage.marker(first).exists())
        assertFalse(stage.marker(second).exists())
        assertTrue("the read-along the reader downloaded stays", stage.app.isDownloaded(third, BookContentService.Format.READALOUD))
        assertTrue("and each copy's index went with it", stage.host.removedIndexes.containsAll(listOf(first, second)))
    }

    @Test
    fun `with no account on, nothing is fetched`() = stage { stage ->
        stage.host.seriesPlaceOn = false
        landLast(stage, uuid(stage.books.last()))
        settle()
        assertTrue(stage.running().isEmpty())
    }

    // Rule 4: the network

    @Test
    fun `with Wi-Fi only on a metered connection a fetch waits for Wi-Fi, writes no refusal, and goes when Wi-Fi comes`() =
        stage(metered = true, wifiOnly = true) { stage ->
            val (_, second, third) = stage.books.map(::uuid)
            // The reader's own read-along is over 20 MB? No: 4 MB, so their rule lets it through on a metered network.
            landLast(stage, third)
            settle()
            assertTrue("held, whatever the size", stage.running().none { second in it.request?.url.toString() })
            assertTrue("and listed, to go later", second in stage.host.pending)
            assertTrue("never a refusal", stage.app.downloadRefusals.isEmpty())
            assertFalse("no marker until it starts", stage.marker(second).exists())

            stage.app.meteredNetworkOverride = false
            val two = hiddenFetch(stage, second)
            assertFalse("Wi-Fi only still binds the transfer itself", two.request?.allowsMeteredNetwork == true)
        }

    @Test
    fun `a fetch held for Wi-Fi is still waiting after a relaunch`() {
        val defaults = SharedFixtures.scratchDefaults()
        val books = series()
        val (_, second, third) = books.map(::uuid)
        mainTest {
            val before = Stage(books, defaults, metered = true, wifiOnly = true).start()
            try {
                landLast(before, third)
                settle()
                assertTrue(second in before.host.pending)
            } finally {
                before.tearDown()
            }
            // The next run, on Wi-Fi: the list it kept is carried on with.
            val after = Stage(books, defaults, metered = false, wifiOnly = true).start()
            try {
                assertTrue(second in after.host.pending)
                val two = hiddenFetch(after, second)
                assertTrue(two.request?.quiet == true)
            } finally {
                after.tearDown()
            }
        }
    }

    // Rule 1 at a relaunch, with the real sign-in

    /**
     * A transfer that finished while the app was away is handed over as the
     * next launch opens its session, before the server has said whose token
     * it holds. Nothing here sets the gate by hand: the launch runs as the
     * app's does, from the stored address and sign-in, with the identity call
     * held. The landing is planned then, and its fetches start once the
     * session is signed in (the iPhone's review found its own launch threw
     * such a landing away, and left a kept list waiting for the next return
     * to the front).
     */
    @Test
    fun `a read-along that finished while the app was away brings its series' ebooks once the next launch has signed in`() = mainTest {
        val books = series()
        val (first, second, third) = books.map(::uuid)
        val scope = testScope()
        val server = ScriptedServer()
        server.answer(Endpoint.books, json = books)
        val tokens = TestTokens().apply { write("token-A", server.url.toString()) }
        val defaults = SharedFixtures.scratchDefaults().apply {
            putString(AppModel.LAST_SERVER_KEY, server.url.toString())
            putString(AppModel.accountKey(server.url), "reader-A")
        }
        // The shelf the last run kept, which a launch shows before the server answers.
        LibraryStore(server.url.toString()).apply {
            setAccount("reader-A")
            replaceCatalogue(books.map(SharedFixtures::decodeBook))
            close()
        }
        val host = Host(defaults)
        val backends = ArrayList<HeldTransfers>()
        val scratch = temporaryDirectory("issa-series-relaunch")
        val directory = BookContentService.defaultDirectory().apply { mkdirs() }
        // The process's manager, built before any session, as the app's graph builds it.
        val manager = DownloadManager(
            baseUrl = server.url,
            tokens = object : TokenProviding {
                override suspend fun currentToken(): String = "token-A"

                override suspend fun invalidate() = Unit
            },
            preferences = SharedFixtures.scratchDefaults(),
            fenceStore = null,
            dispatcher = TestMain.dispatcher,
            destinationFor = { job -> BookContentService.localUrl(directory, job.bookUuid, job.format) },
            makeBackend = { events -> HeldTransfers(events, scope).also(backends::add) },
        )
        val app = testApp(scope, keychain = tokens, defaults = defaults, makeSession = { server.sessionFor(it, tokens) })
        fun quietFetches() = backends.flatMap { it.started }.filter { it.request?.quiet == true }
        try {
            app.meteredNetworkOverride = false
            app.useDownloads(manager)
            app.ask = host

            // Book 3's read-along, carried to its end while the app was away:
            // its finish reaches the manager before anything in this run listens.
            val readalong = DownloadManager.Job(third, BookContentService.Format.READALOUD)
            manager.start(readalong, 4_000_000)
            backends.flatMap { it.started }.single().finish(File(scratch, "readalong.epub").apply { writeBytes(readalongBytes) })
            assertTrue(waitUntil(10.seconds) { manager.state(readalong) == DownloadManager.State.Finished })

            // The launch, with the server slow to say whose token this is.
            server.hold(Endpoint.user)
            scope.launch { app.restoreIfPossible() }
            assertTrue(
                "the landing should be planned as the session opens",
                waitUntil(10.seconds) { host.pending == listOf(second, first) },
            )
            assertFalse("planned before the server said who this is", app.session?.state?.value is Session.State.SignedIn)
            settle()
            assertTrue("nothing is fetched before the session is signed in", quietFetches().isEmpty())

            // Signed in: the list goes, nearest first, unseen.
            server.release(Endpoint.user)
            assertTrue(
                "the hidden fetch of Book 2 should start once signed in",
                waitUntil(10.seconds) { quietFetches().any { second in it.request?.url.toString() } },
            )
            assertTrue(app.session?.state?.value is Session.State.SignedIn)
            assertTrue("its marker is written first", BookContentService.seriesHiddenMarker(directory, second).exists())
            assertTrue("the read-along is the reader's", app.isDownloaded(third, BookContentService.Format.READALOUD))
            assertTrue(third in app.downloadedUuids)
        } finally {
            server.release(Endpoint.user)
            manager.stop()
            host.close()
            runCatching { app.store?.close() }
            server.close()
            scratch.deleteRecursively()
            scope.close()
        }
    }

    // The marker table

    @Test
    fun `a failed fetch takes its marker with it, and is tried again when the app is next in front`() = stage { stage ->
        val (_, second, third) = stage.books.map(::uuid)
        landLast(stage, third)
        val two = hiddenFetch(stage, second)
        two.fail("The Internet connection appears to be offline.")
        assertTrue("the marker goes with the failure", waitUntil(10.seconds) { !stage.marker(second).exists() })
        assertNull("and no failed row is left anywhere", stage.manager.state(DownloadManager.Job(second, BookContentService.Format.EBOOK)))
        assertTrue("it waits on the list", second in stage.host.pending)
        // The next one on the list goes meanwhile, and Book 2 is not tried
        // again before the app comes to the front.
        val (first, _, _) = stage.books.map(::uuid)
        stage.finish(hiddenFetch(stage, first))
        assertTrue(waitUntil(10.seconds) { stage.ebook(first).exists() })
        settle()
        assertFalse("not before the app comes to the front", stage.running().any { second in it.request?.url.toString() })

        stage.app.setForeground(false)
        stage.app.setForeground(true)
        val again = hiddenFetch(stage, second)
        assertTrue(again !== two)
        assertTrue(stage.marker(second).exists())
    }

    /**
     * A fetch the server can never answer (a 404, a 500) is not made again
     * at every return to the front for ever: after three failures, counted
     * across launches, the book leaves the list, and the Ask sheet's card
     * offers it as before. A wait for Wi-Fi is not a failure.
     */
    @Test
    fun `a hidden fetch that fails three times, across a relaunch, leaves the list, and the card offers the book again`() {
        val defaults = SharedFixtures.scratchDefaults()
        val books = series()
        val (first, second, third) = books.map(::uuid)
        mainTest {
            val before = Stage(books, defaults).start()
            try {
                landLast(before, third)
                hiddenFetch(before, second).fail("The server returned 404.")
                assertTrue(waitUntil(10.seconds) { !before.marker(second).exists() })
                // Book 1 goes meanwhile; Book 2 is tried again at the next return to the front.
                before.finish(hiddenFetch(before, first))
                assertTrue(waitUntil(10.seconds) { before.ebook(first).exists() })
                before.app.setForeground(false)
                before.app.setForeground(true)
                hiddenFetch(before, second).fail("The server returned 404.")
                assertTrue(waitUntil(10.seconds) { !before.marker(second).exists() })
                settle()
                assertEquals("two failures: still on the list", listOf(second), before.host.pending)
            } finally {
                before.tearDown()
            }

            // The next run starts on a metered network with Wi-Fi only on:
            // held, however often the app comes to the front, and none of it counts.
            val after = Stage(books, defaults, metered = true, wifiOnly = true).start()
            try {
                repeat(3) {
                    after.app.setForeground(false)
                    after.app.setForeground(true)
                }
                settle()
                assertTrue("held, not tried", after.running().none { second in it.request?.url.toString() })
                assertEquals(listOf(second), after.host.pending)

                // On Wi-Fi, the third try; its failure takes the book off the list.
                after.app.meteredNetworkOverride = false
                hiddenFetch(after, second).fail("The server returned 404.")
                assertTrue(
                    "after three failures the book leaves the list",
                    waitUntil(10.seconds) { second !in after.host.pending },
                )
                assertFalse(after.marker(second).exists())
                val tries = after.transfers.count { second in it.request?.url.toString() }
                after.app.setForeground(false)
                after.app.setForeground(true)
                settle()
                assertEquals("not tried again", tries, after.transfers.count { second in it.request?.url.toString() })
                assertEquals(
                    "the card offers it, as for any book not on its way",
                    listOf(second),
                    AskSeriesResolution.resolve(after.book(third), after.app, local = null).downloadableMissing.map { it.book.uuid },
                )
            } finally {
                after.tearDown()
            }
        }
    }

    @Test
    fun `wanting the ebook itself promotes a whole hidden copy, with no transfer`() = stage { stage ->
        val (first, second, third) = stage.books.map(::uuid)
        landLast(stage, third)
        stage.finish(hiddenFetch(stage, second))
        stage.finish(hiddenFetch(stage, first))
        assertTrue(waitUntil(10.seconds) { stage.ebook(first).exists() && stage.ebook(second).exists() })
        settle()
        val started = stage.transfers.size

        // Read goes by what the reader can see: Book 2's read-along is not on
        // the server, so its ebook is what Read asks for, and the copy is it.
        assertEquals(BookContentService.Format.EBOOK, stage.app.readingFormat(stage.book(second)))
        val file = stage.app.downloadAndWait(stage.book(second), BookContentService.Format.EBOOK) { _, _ -> }
        assertEquals(stage.ebook(second), file)
        assertEquals("nothing fetched", started, stage.transfers.size)
        assertFalse("promoted: its marker is gone", stage.marker(second).exists())
        assertTrue(stage.app.isDownloaded(second, BookContentService.Format.EBOOK))
        assertTrue(second in stage.app.downloadedUuids)
        // Book 1's copy stays hidden.
        assertTrue(stage.marker(first).exists())
        assertFalse(first in stage.app.downloadedUuids)
    }

    @Test
    fun `a download of the ebook while its hidden fetch is in flight adopts the fetch, with no second transfer`() = stage { stage ->
        val (_, second, third) = stage.books.map(::uuid)
        landLast(stage, third)
        val two = hiddenFetch(stage, second)
        fun forBookTwo() = stage.transfers.count { second in it.request?.url.toString() && "format=ebook" in it.request?.url.toString() }
        assertEquals(1, forBookTwo())

        assertTrue(stage.app.download(stage.book(second), BookContentService.Format.EBOOK))
        settle()
        assertEquals("no second transfer", 1, forBookTwo())
        assertFalse("adopted: the marker is gone", stage.marker(second).exists())
        val job = DownloadManager.Job(second, BookContentService.Format.EBOOK)
        assertTrue("and the reader now sees it", stage.app.downloadsPending.any { it.first == job })
        stage.finish(two)
        assertTrue(waitUntil(10.seconds) { stage.app.isDownloaded(second, BookContentService.Format.EBOOK) })
        assertTrue(second in stage.app.downloadedUuids)
    }

    // The reader's own downloads stay theirs

    /**
     * The reader's download of a book's ebook that is not finished (paused,
     * failed, or held for Wi-Fi) is never taken over as a hidden fetch.
     * Starting the job again would resume their transfer as a quiet one: its
     * row would leave Downloads, the file would land hidden, and a clean-up
     * could later delete a download the reader asked for.
     */
    private fun assertLeftToTheReader(stage: Stage, uuid: String, state: (DownloadManager.State?) -> Boolean) {
        val app = stage.app
        val job = DownloadManager.Job(uuid, BookContentService.Format.EBOOK)
        assertFalse("the reader's own download was marked as a hidden copy", stage.marker(uuid).exists())
        assertFalse(app.isSeriesFetch(job))
        assertTrue("it stays as the reader left it: ${stage.manager.state(job)}", state(stage.manager.state(job)))
        assertTrue("its row stays on Downloads", app.downloadsPending.any { it.first == job })
        assertFalse("it is not planned", uuid in stage.host.pending)
        assertTrue(
            "nothing started it unseen",
            stage.transfers.none { uuid in it.request?.url.toString() && it.request?.quiet == true },
        )
    }

    /** The reader's own transfer of [uuid]'s ebook lands, as theirs. */
    private suspend fun assertLandsAsTheReaders(stage: Stage, uuid: String) {
        val own = stage.running().single { uuid in it.request?.url.toString() && "format=ebook" in it.request?.url.toString() }
        assertFalse("the reader's, not a quiet one", own.request?.quiet == true)
        stage.finish(own)
        assertTrue(waitUntil(10.seconds) { stage.app.isDownloaded(uuid, BookContentService.Format.EBOOK) })
        assertTrue(uuid in stage.app.downloadedUuids)
        assertFalse(stage.marker(uuid).exists())
    }

    @Test
    fun `an ebook download the reader paused is not taken over by a hidden fetch, and resumes as theirs`() = stage { stage ->
        val (first, second, third) = stage.books.map(::uuid)
        val app = stage.app
        val job = DownloadManager.Job(second, BookContentService.Format.EBOOK)
        assertTrue(app.download(stage.book(second), BookContentService.Format.EBOOK))
        stage.manager.pause(job)
        assertTrue(waitUntil(10.seconds) { stage.manager.state(job) is DownloadManager.State.Paused })

        landLast(stage, third)
        settle()
        assertLeftToTheReader(stage, second) { it is DownloadManager.State.Paused }
        // Book 1 is fetched unseen all the same.
        val one = hiddenFetch(stage, first)
        assertTrue(one.request?.quiet == true)

        app.resumeDownload(job)
        assertLandsAsTheReaders(stage, second)
    }

    @Test
    fun `an ebook download that failed is not taken over by a hidden fetch, and its Try again is the reader's`() = stage { stage ->
        val (first, second, third) = stage.books.map(::uuid)
        val app = stage.app
        val job = DownloadManager.Job(second, BookContentService.Format.EBOOK)
        assertTrue(app.download(stage.book(second), BookContentService.Format.EBOOK))
        stage.running().single { second in it.request?.url.toString() }.fail("The Internet connection appears to be offline.")
        assertTrue(waitUntil(10.seconds) { stage.manager.state(job) is DownloadManager.State.Failed })

        landLast(stage, third)
        settle()
        assertLeftToTheReader(stage, second) { it is DownloadManager.State.Failed }
        hiddenFetch(stage, first)

        app.resumeDownload(job)
        assertLandsAsTheReaders(stage, second)
    }

    /**
     * Already right on Android, pinned: the fetches look at the reader's
     * refusals before anything starts, so one held by the Wi-Fi rule is left
     * to them, and coming to Wi-Fi retries it as their own download.
     */
    @Test
    fun `an ebook download held for Wi-Fi is not taken over by a hidden fetch, and Wi-Fi starts it as the reader's`() {
        val shared = UUID.randomUUID().toString()
        val books = listOf(
            seriesBook(UUID.randomUUID().toString(), shared, 1),
            // Over the 20 MB the reader's own rule holds, under the 30 MB a hidden fetch takes.
            seriesBook(UUID.randomUUID().toString(), shared, 2, ebookSize = 25_000_000),
            seriesBook(UUID.randomUUID().toString(), shared, 3, readalong = true),
        )
        stage(books, metered = true, wifiOnly = true) { stage ->
            val (first, second, third) = stage.books.map(::uuid)
            val app = stage.app
            val job = DownloadManager.Job(second, BookContentService.Format.EBOOK)
            assertFalse("held by the reader's Wi-Fi rule", app.download(stage.book(second), BookContentService.Format.EBOOK))
            assertEquals("Waiting for Wi-Fi to download this.", app.downloadRefusals[job])

            landLast(stage, third)
            settle()
            assertFalse(stage.marker(second).exists())
            assertFalse("it is not planned", second in stage.host.pending)
            assertTrue("Book 1 waits for Wi-Fi unseen", first in stage.host.pending)

            app.meteredNetworkOverride = false
            assertTrue(waitUntil(10.seconds) { stage.running().any { second in it.request?.url.toString() } })
            assertTrue("the refusal is gone", app.downloadRefusals.isEmpty())
            hiddenFetch(stage, first)
            assertLandsAsTheReaders(stage, second)
        }
    }

    /**
     * The disk is asked the moment before a mark is written, not the sets
     * the reader sees: an ebook whose removal can still be taken back is not
     * there to them, but it is the reader's file, and marking it would bring
     * it back hidden on Undo.
     */
    @Test
    fun `an ebook whose removal is still in its undo window is not marked, and Undo brings it back as the reader's`() = stage { stage ->
        val (first, second, third) = stage.books.map(::uuid)
        val app = stage.app
        assertTrue(app.download(stage.book(second), BookContentService.Format.EBOOK))
        stage.finish(stage.running().single { second in it.request?.url.toString() })
        assertTrue(waitUntil(10.seconds) { app.isDownloaded(second, BookContentService.Format.EBOOK) })
        // Book 2 landing brought Book 1's ebook, unseen.
        stage.finish(hiddenFetch(stage, first))
        assertTrue(waitUntil(10.seconds) { stage.ebook(first).exists() })
        settle()

        app.removeDownload(second, BookContentService.Format.EBOOK, "Book 2", undoWindowMillis = 600_000)
        landLast(stage, third)
        settle()
        assertFalse("the reader's ebook was marked as a hidden copy", stage.marker(second).exists())
        assertTrue(
            "nothing fetched it unseen",
            stage.transfers.none { second in it.request?.url.toString() && it.request?.quiet == true },
        )

        app.undoPendingRemoval()
        assertTrue(app.isDownloaded(second, BookContentService.Format.EBOOK))
        assertTrue(second in app.downloadedUuids)
        assertFalse(stage.marker(second).exists())
    }

    @Test
    fun `Read of a book with a read-along and a hidden ebook asks for the read-along`() {
        val shared = UUID.randomUUID().toString()
        val first = UUID.randomUUID().toString()
        val second = UUID.randomUUID().toString()
        val books = listOf(seriesBook(first, shared, 1, readalong = true), seriesBook(second, shared, 2, readalong = true))
        stage(books) { stage ->
            landLast(stage, second)
            stage.finish(hiddenFetch(stage, first))
            assertTrue(waitUntil(10.seconds) { stage.ebook(first).exists() })
            settle()
            assertEquals(
                "the hidden ebook is not the edition Read opens",
                BookContentService.Format.READALOUD, stage.app.readingFormat(stage.book(first)),
            )
            assertTrue(stage.marker(first).exists())
        }
    }

    @Test
    fun `a read-along of the book landing makes its hidden copy redundant`() {
        val shared = UUID.randomUUID().toString()
        val first = UUID.randomUUID().toString()
        val second = UUID.randomUUID().toString()
        val books = listOf(seriesBook(first, shared, 1, readalong = true), seriesBook(second, shared, 2, readalong = true))
        stage(books) { stage ->
            landLast(stage, second)
            stage.finish(hiddenFetch(stage, first))
            assertTrue(waitUntil(10.seconds) { stage.ebook(first).exists() })
            landLast(stage, first)
            assertTrue("the hidden copy goes", waitUntil(10.seconds) { !stage.ebook(first).exists() && !stage.marker(first).exists() })
            assertTrue(stage.app.isDownloaded(first, BookContentService.Format.READALOUD))
            assertFalse("its text is still here, so its index stays", first in stage.host.removedIndexes)
        }
    }

    @Test
    fun `a copy that landed while the app was away is hidden when the app next reads the disk`() = mainTest {
        // The marker is written before the fetch, so a copy that arrives with
        // no app to hear it is hidden all the same.
        val books = series()
        val (first, _, _) = books.map(::uuid)
        val directory = BookContentService.defaultDirectory().apply { mkdirs() }
        BookContentService.markSeriesHidden(first)
        BookContentService.localUrl(directory, first, BookContentService.Format.EBOOK).writeBytes(ebookBytes)
        val stage = Stage(books).start()
        try {
            stage.app.refreshDownloadedSet()
            assertFalse(first in stage.app.downloadedUuids)
            assertFalse(stage.app.isDownloaded(first, BookContentService.Format.EBOOK))
            assertTrue(stage.app.isOnDeviceForAsk(first, BookContentService.Format.EBOOK))
            assertTrue("a whole copy keeps its marker", stage.marker(first).exists())
        } finally {
            stage.tearDown()
        }
    }

    @Test
    fun `a marker with no file and no fetch is swept once the last run's transfers are known`() = mainTest {
        val books = series()
        val (first, _, _) = books.map(::uuid)
        BookContentService.markSeriesHidden(first)
        val stage = Stage(books).start(reattach = false)
        try {
            assertTrue("not before: it may be a fetch about to be adopted", stage.marker(first).exists())
            stage.app.seriesFetchesReattached()
            assertFalse(stage.marker(first).exists())
        } finally {
            stage.tearDown()
        }
    }

    // Rule 8: clean-up at commit

    @Test
    fun `removing the last book that needs them takes the hidden copies when the undo window closes, and Undo keeps them`() = stage { stage ->
        val (first, second, third) = stage.books.map(::uuid)
        landLast(stage, third)
        stage.finish(hiddenFetch(stage, second))
        stage.finish(hiddenFetch(stage, first))
        assertTrue(waitUntil(10.seconds) { stage.ebook(first).exists() && stage.ebook(second).exists() })
        settle()

        // Removed and taken back: everything stays.
        stage.app.removeDownload(third, BookContentService.Format.READALOUD, "Book 3", undoWindowMillis = 600_000)
        assertTrue(stage.ebook(first).exists() && stage.ebook(second).exists())
        stage.app.undoPendingRemoval()
        assertTrue(stage.ebook(first).exists() && stage.ebook(second).exists())

        // Removed for good: the copies go with it, and their indexes.
        stage.app.removeDownload(third, BookContentService.Format.READALOUD, "Book 3", undoWindowMillis = 600_000)
        assertTrue("not while it can be taken back", stage.ebook(first).exists())
        stage.app.commitPendingRemoval()
        assertFalse(stage.ebook(first).exists())
        assertFalse(stage.ebook(second).exists())
        assertFalse(stage.marker(first).exists())
        assertFalse(stage.marker(second).exists())
        assertTrue(stage.host.removedIndexes.containsAll(listOf(first, second)))
    }

    /**
     * A clean-up owed while the catalogue could not be fetched runs when it
     * comes back, which may be inside another removal's undo window. It goes
     * by the books on the disk, that one included: Undo brings back the book
     * and the copies it needs, and the removal's own commit takes them.
     */
    @Test
    fun `a clean-up the catalogue's return runs inside another removal's undo window keeps the copies Undo brings back`() {
        val books = series() + ScriptedServer.book(UUID.randomUUID().toString(), "A Book of Its Own")
        stage(books) { stage ->
            val (first, second, third, standalone) = stage.books.map(::uuid)
            val app = stage.app
            landLast(stage, third)
            stage.finish(hiddenFetch(stage, second))
            stage.finish(hiddenFetch(stage, first))
            assertTrue(waitUntil(10.seconds) { stage.ebook(first).exists() && stage.ebook(second).exists() })
            stage.ebook(standalone).writeBytes(ebookBytes)
            app.refreshDownloadedSet()
            settle()

            // The catalogue cannot be fetched: nothing can say what a series still needs.
            stage.server.answer(Endpoint.books, status = 500, json = mapOf("error" to "unavailable"))
            app.refreshLibrary()
            assertFalse(app.knowsWholeLibrary)
            // A removal that commits meanwhile owes its clean-up until the catalogue is back.
            app.removeDownload(standalone, BookContentService.Format.EBOOK, "A Book of Its Own", undoWindowMillis = 600_000)
            app.commitPendingRemoval()
            assertTrue(stage.ebook(first).exists() && stage.ebook(second).exists())

            // Book 3's read-along removed, Undo on offer, as the catalogue comes back.
            app.removeDownload(third, BookContentService.Format.READALOUD, "Book 3", undoWindowMillis = 600_000)
            stage.server.answer(Endpoint.books, json = stage.books)
            app.refreshLibrary()
            assertTrue(app.knowsWholeLibrary)
            assertTrue(
                "Book 3 can still be taken back, and needs them",
                stage.ebook(first).exists() && stage.ebook(second).exists(),
            )

            app.undoPendingRemoval()
            assertTrue(app.isDownloaded(third, BookContentService.Format.READALOUD))
            for (uuid in listOf(first, second)) {
                assertTrue(stage.ebook(uuid).exists())
                assertTrue(stage.marker(uuid).exists())
                assertTrue(app.isOnDeviceForAsk(uuid, BookContentService.Format.EBOOK))
            }

            // Removed for good, they go with it.
            app.removeDownload(third, BookContentService.Format.READALOUD, "Book 3", undoWindowMillis = 600_000)
            app.commitPendingRemoval()
            assertFalse(stage.ebook(first).exists())
            assertFalse(stage.ebook(second).exists())
        }
    }

    /**
     * The book page's Remove download has no undo window: the removal is
     * real at once, and the hidden copies no book still needs go with it,
     * as they do when a window closes.
     */
    @Test
    fun `Remove download on a book's page takes the hidden copies only that book needed`() = stage { stage ->
        val (first, second, third) = stage.books.map(::uuid)
        val app = stage.app
        landLast(stage, third)
        stage.finish(hiddenFetch(stage, second))
        stage.finish(hiddenFetch(stage, first))
        assertTrue(waitUntil(10.seconds) { stage.ebook(first).exists() && stage.ebook(second).exists() })
        settle()

        app.removeDownload(stage.book(third), BookContentService.Format.READALOUD)
        assertFalse(app.isDownloaded(third, BookContentService.Format.READALOUD))
        for (uuid in listOf(first, second)) {
            assertFalse("a copy needed only by Book 3 stayed", stage.ebook(uuid).exists())
            assertFalse(stage.marker(uuid).exists())
        }
        assertTrue("and each copy's index went with it", stage.host.removedIndexes.containsAll(listOf(first, second)))
        assertTrue(app.seriesHiddenUuids.isEmpty())
    }

    /**
     * The same while another removal can still be taken back: that book is
     * still on the disk, so the copies it needs stay for Undo to find.
     */
    @Test
    fun `Remove download on another book's page while a removal can still be taken back keeps the copies Undo brings back`() {
        val books = series() + ScriptedServer.book(UUID.randomUUID().toString(), "A Book of Its Own")
        stage(books) { stage ->
            val (first, second, third, standalone) = stage.books.map(::uuid)
            val app = stage.app
            landLast(stage, third)
            stage.finish(hiddenFetch(stage, second))
            stage.finish(hiddenFetch(stage, first))
            assertTrue(waitUntil(10.seconds) { stage.ebook(first).exists() && stage.ebook(second).exists() })
            stage.ebook(standalone).writeBytes(ebookBytes)
            app.refreshDownloadedSet()
            settle()

            app.removeDownload(third, BookContentService.Format.READALOUD, "Book 3", undoWindowMillis = 600_000)
            app.removeDownload(stage.book(standalone), BookContentService.Format.EBOOK)
            assertFalse(stage.ebook(standalone).exists())
            assertTrue(
                "Book 3 can still be taken back, and needs them",
                stage.ebook(first).exists() && stage.ebook(second).exists(),
            )

            app.undoPendingRemoval()
            assertTrue(app.isDownloaded(third, BookContentService.Format.READALOUD))
            for (uuid in listOf(first, second)) {
                assertTrue(stage.ebook(uuid).exists())
                assertTrue(stage.marker(uuid).exists())
            }
        }
    }

    // Rule 9: by hand

    @Test
    fun `a hidden copy removed by hand is remembered, Undo forgets it, and it is not fetched again`() = stage { stage ->
        val (first, second, third) = stage.books.map(::uuid)
        landLast(stage, third)
        stage.finish(hiddenFetch(stage, second))
        stage.finish(hiddenFetch(stage, first))
        assertTrue(waitUntil(10.seconds) { stage.ebook(first).exists() && stage.ebook(second).exists() })
        settle()

        stage.app.removeSeriesCopy(second, "Book 2", undoWindowMillis = 600_000)
        assertEquals(listOf(second), stage.host.removedByHand)
        stage.app.undoPendingRemoval()
        assertTrue(stage.host.removedByHand.isEmpty())
        assertTrue(stage.ebook(second).exists())

        stage.app.removeSeriesCopy(second, "Book 2", undoWindowMillis = 600_000)
        stage.app.commitPendingRemoval()
        assertFalse(stage.ebook(second).exists())
        assertFalse(stage.marker(second).exists())
        assertEquals(listOf(second), stage.host.removedByHand)
        assertTrue("Book 1's copy is another book's", stage.ebook(first).exists())

        // The next landing of the series does not bring it back.
        stage.app.removeDownload(third, BookContentService.Format.READALOUD)
        landLast(stage, third)
        settle()
        assertFalse(stage.running().any { second in it.request?.url.toString() })
    }

    // Downloads & storage

    @Test
    fun `Downloads and storage lists hidden copies under their own heading, and no other list does`() = stage { stage ->
        val (first, second, third) = stage.books.map(::uuid)
        landLast(stage, third)
        stage.finish(hiddenFetch(stage, second))
        stage.finish(hiddenFetch(stage, first))
        assertTrue(waitUntil(10.seconds) { stage.ebook(first).exists() && stage.ebook(second).exists() })
        settle()
        val app = stage.app

        // The Reading tab's own scan: the downloaded set, and no hidden copy.
        val reading = DownloadsInventory.scan(app.books, app.downloadedUuids, DownloadsInventory.Scope.BOOKS_ONLY)
        assertEquals(listOf(third), reading.items.map { it.book.uuid })

        // Downloads & storage: the rows above, and the copies under their heading.
        val manage = DownloadsInventory.scan(app.books, DownloadsScreen.onDisk(app.downloadedUuids, app.pendingRemoval, app.seriesHiddenUuids))
        assertEquals(listOf(third), manage.items.map { it.book.uuid })
        assertEquals(setOf(first, second), DownloadsScreen.seriesCopies(manage, app.pendingRemoval).map { it.book.uuid }.toSet())
        assertTrue("none of it is unaccounted", manage.orphans.isEmpty())

        app.removeSeriesCopy(first, "Book 1", undoWindowMillis = 600_000)
        assertEquals("the row goes while it can be taken back", listOf(second), DownloadsScreen.seriesCopies(manage, app.pendingRemoval).map { it.book.uuid })
    }

    @Test
    fun `fetches held for Wi-Fi are listed as waiting, and Remove on the middle and the last drops that book for good`() =
        stage(books = series(4), metered = true, wifiOnly = true) { stage ->
            val (first, second, third, fourth) = stage.books.map(::uuid)
            landLast(stage, fourth)
            settle()
            assertEquals("nearest first", listOf(third, second, first), stage.app.seriesFetches.map { it.book.uuid })
            assertTrue(stage.app.seriesFetchesHeld)
            assertTrue(stage.app.seriesFetches.all { it.state == null })
            assertEquals("Ebook · Waiting for Wi-Fi", com.benjaminissa.issareader.app.ui.settings.seriesFetchLine(null, held = true))
            assertEquals("Ebook · Waiting", com.benjaminissa.issareader.app.ui.settings.seriesFetchLine(null, held = false))

            // The middle row, by identity: that book goes, and only it.
            stage.app.removeSeriesFetch(second)
            assertEquals(listOf(third, first), stage.app.seriesFetches.map { it.book.uuid })
            assertEquals(listOf(second), stage.host.removedByHand)
            // The last row.
            stage.app.removeSeriesFetch(first)
            assertEquals(listOf(third), stage.app.seriesFetches.map { it.book.uuid })
            assertEquals(listOf(second, first), stage.host.removedByHand)

            // On Wi-Fi only the one left is fetched.
            stage.app.meteredNetworkOverride = false
            stage.finish(hiddenFetch(stage, third))
            settle()
            assertTrue(stage.running().none { second in it.request?.url.toString() || first in it.request?.url.toString() })
        }

    @Test
    fun `a fetch on its way is listed with how far it has come, and its Remove stops it and starts the next`() = stage { stage ->
        val (first, second, third) = stage.books.map(::uuid)
        landLast(stage, third)
        val two = hiddenFetch(stage, second)
        val row = stage.app.seriesFetches.first()
        assertEquals(second, row.book.uuid)
        assertTrue("on its way", row.state?.isActive == true)
        assertEquals(
            "Ebook · Downloading · 42%",
            com.benjaminissa.issareader.app.ui.settings.seriesFetchLine(DownloadManager.State.Downloading(0.42, 42, 100), held = false),
        )

        stage.app.removeSeriesFetch(second)
        assertFalse("its marker goes", stage.marker(second).exists())
        assertTrue("the transfer stops", waitUntil(10.seconds) { two.state != HeldTransfer.State.RUNNING })
        assertEquals(listOf(second), stage.host.removedByHand)
        hiddenFetch(stage, first)
        assertEquals(listOf(first), stage.app.seriesFetches.map { it.book.uuid })
    }

    // Rule 10: the Ask sheet

    @Test
    fun `the Ask sheet's card does not offer a book whose hidden fetch is on its way`() = stage(metered = true, wifiOnly = true) { stage ->
        val (first, second, third) = stage.books.map(::uuid)
        landLast(stage, third)
        settle()
        assertTrue(stage.host.pending.containsAll(listOf(first, second)))
        val resolved = AskSeriesResolution.resolve(stage.book(third), stage.app, local = null)
        assertTrue("both are coming unseen", resolved.downloadableMissing.isEmpty())
        // And once neither is on its way, the card offers them both again.
        stage.host.pending = emptyList()
        assertEquals(listOf(first, second), AskSeriesResolution.resolve(stage.book(third), stage.app, local = null).downloadableMissing.map { it.book.uuid })
    }
}
