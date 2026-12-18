package com.benjaminissa.issareader.app.reader

import com.benjaminissa.issareader.app.Answer
import com.benjaminissa.issareader.app.AppSuite
import com.benjaminissa.issareader.app.HeldTransfer
import com.benjaminissa.issareader.app.HeldTransfers
import com.benjaminissa.issareader.app.LocalFixtures
import com.benjaminissa.issareader.app.SharedFixtures
import com.benjaminissa.issareader.app.SilentAudio
import com.benjaminissa.issareader.app.StubServer
import com.benjaminissa.issareader.app.TestEpub
import com.benjaminissa.issareader.app.TestMain
import com.benjaminissa.issareader.app.TestTokens
import com.benjaminissa.issareader.app.close
import com.benjaminissa.issareader.app.local.LocalReaderOpenTest
import com.benjaminissa.issareader.app.mainTest
import com.benjaminissa.issareader.app.model.AppModel
import com.benjaminissa.issareader.app.settle
import com.benjaminissa.issareader.app.temporaryDirectory
import com.benjaminissa.issareader.app.testApp
import com.benjaminissa.issareader.app.testScope
import com.benjaminissa.issareader.app.testServices
import com.benjaminissa.issareader.app.ui.reader.ChapterNotices
import com.benjaminissa.issareader.app.waitUntil
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import com.benjaminissa.issareader.core.Session
import com.benjaminissa.issareader.core.download.BookContentService
import com.benjaminissa.issareader.core.download.DownloadManager
import com.benjaminissa.issareader.core.download.ReadAlongOffer
import com.benjaminissa.issareader.core.download.ReadAlongTipPolicy
import com.benjaminissa.issareader.core.model.Book
import com.benjaminissa.issareader.core.model.ReadiumLocator
import com.benjaminissa.issareader.core.model.StoredPosition
import com.benjaminissa.issareader.playback.AudioExtraction
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.net.URI
import java.util.UUID
import kotlin.time.Duration.Companion.milliseconds
import kotlin.time.Duration.Companion.seconds

/**
 * The read-along, reached from inside a book open as its ebook. Ported from
 * `ReadAlongInReaderTests.swift`.
 *
 * Resume opens an ebook that is on the device rather than fetching the
 * read-along, and until this build that left the reader with no way to the
 * narration but to leave the book. These run the real `open`, the real
 * `DownloadManager` over a backend whose transfers the test carries by hand,
 * and the real switch of edition; the words and the order of the offer itself
 * are `ReadAlongOfferTest`, in `:core`.
 *
 * The Swift suite downloads from a server on the loopback through the
 * system's background session. Here the manager's backend is the seam the
 * other download suites drive ([HeldTransfers]): a transfer waits until the
 * test hands its file over, which is also what lets a download be caught
 * half-way.
 */
class ReadAlongInReaderTest : AppSuite() {
    // An app, a server and a book

    /**
     * A signed-in app over a server that has the book's read-along, with the
     * ebook already on the device.
     *
     * @param statedReadaloudBytes the size the catalogue gives the
     *   read-along, when not the file's own. The Wi-Fi rule lets a small
     *   file through, so a test of it says large.
     */
    private class Stage(
        val scope: CoroutineScope,
        ebookOnDevice: Boolean = true,
        readaloudOnDevice: Boolean = false,
        readaloudOnServer: Boolean = true,
        statedReadaloudBytes: Long? = null,
    ) {
        val ebook: ByteArray = edition(narrated = false)
        val readaloud: ByteArray = edition(narrated = true)

        /** Answers nothing: a book never opened has no position, and no file is ever asked of it. */
        val server = StubServer { Answer(404) }
        val backends = mutableListOf<HeldTransfers>()
        val scratch: File = temporaryDirectory("readalong-in-reader")
        val session: Session
        val app: AppModel
        val manager: DownloadManager
        val book: Book
        val ebookUrl: File
        val readaloudUrl: File

        init {
            val uuid = UUID.randomUUID().toString()
            book = book(uuid, ebook.size.toLong(), if (readaloudOnServer) statedReadaloudBytes ?: readaloud.size.toLong() else null)
            val directory = BookContentService.defaultDirectory().apply { mkdirs() }
            ebookUrl = BookContentService.localUrl(directory, uuid, BookContentService.Format.EBOOK)
            readaloudUrl = BookContentService.localUrl(directory, uuid, BookContentService.Format.READALOUD)
            if (ebookOnDevice) ebookUrl.writeBytes(ebook)
            if (readaloudOnDevice) readaloudUrl.writeBytes(readaloud)

            val tokens = TestTokens()
            session = server.session(storing = "readalong-token", keychain = tokens)
            app = testApp(scope, keychain = tokens)
            app.session = session
            app.meteredNetworkOverride = false
            manager = DownloadManager(
                baseUrl = server.url,
                tokens = session.tokenProvider,
                preferences = SharedFixtures.scratchDefaults(),
                fenceStore = null,
                dispatcher = TestMain.dispatcher,
                destinationFor = { job -> BookContentService.localUrl(directory, job.bookUuid, job.format) },
                makeBackend = { events -> HeldTransfers(events, scope).also { backends.add(it) } },
            )
            manager.wifiOnly = false
            manager.onFinished = { app.refreshDownloadedSet() }
            app.useDownloads(manager)
            app.books = listOf(book)
            app.rebuildDerived()
            app.refreshDownloadedSet()
        }

        val readaloudJob get() = DownloadManager.Job(book.uuid, BookContentService.Format.READALOUD)

        /**
         * A reader for the book, as the app's own would be but for its
         * writes: positions are taken and go nowhere, and nothing is
         * published to the widget.
         *
         * @param opening the book as the reader is handed it: [book], or it
         *   with a stored place.
         */
        fun reader(opening: Book = book): ReaderModel {
            val reader = ReaderModel(opening, session, testServices(scope))
            reader.downloadHost = app
            reader.enqueuePosition = { _, _, _ -> true }
            reader.publishReading = {}
            reader.setReaderVisible(true)
            return reader
        }

        /** Every transfer the manager has asked its backend for the read-along with. */
        val readaloudTransfers: List<HeldTransfer>
            get() = backends.flatMap { it.started }.filter { "format=readaloud" in (it.request?.url?.toString() ?: "") }

        /** The read-along's bytes where a backend would hand them over. */
        fun arrived(): File = File(scratch, "arrived-${UUID.randomUUID()}.epub").apply { writeBytes(readaloud) }

        /** The read-along arrives: the transfer the reader's ask started hands its file over. */
        fun deliver() = readaloudTransfers.single().finish(arrived())

        fun tearDown() {
            manager.stop()
            server.close()
            scratch.deleteRecursively()
            for (format in listOf(BookContentService.Format.EBOOK, BookContentService.Format.READALOUD)) {
                BookContentService.removeDownload(book.uuid, format)
            }
            BookContentService.unmarkSeriesHidden(book.uuid)
            AudioExtraction.removeExtractedAudio(book.uuid)
            scope.close()
        }
    }

    private fun staged(
        ebookOnDevice: Boolean = true,
        readaloudOnDevice: Boolean = false,
        readaloudOnServer: Boolean = true,
        statedReadaloudBytes: Long? = null,
        body: suspend (Stage) -> Unit,
    ) = mainTest {
        val stage = Stage(testScope(), ebookOnDevice, readaloudOnDevice, readaloudOnServer, statedReadaloudBytes)
        try {
            body(stage)
        } finally {
            stage.tearDown()
        }
    }

    /** Three taps on one spot of the page, inside a second. */
    private fun threeTaps(reader: ReaderModel, from: Double): List<Boolean> =
        listOf(0.0, 0.4, 0.8).map { reader.middleTapAsksForReadAlong(140.0, 100.0, uptime = from + it) }

    // End to end

    /**
     * The whole of it. Before this build the open at step one fetched the
     * read-along, and there was no step three.
     */
    @Test
    fun `an ebook on the device opens with no request, its read-along downloads from the reader, and Listen reopens the same place in it and starts the voice`() = staged { stage ->
        val reader = stage.reader()

        // 1. The ebook opens, and nothing is asked of the server for the read-along.
        assertEquals(BookContentService.Format.EBOOK, stage.app.readingFormat(stage.book))
        reader.open(pageSize)
        assertEquals("the ebook should open", ReaderModel.Phase.Ready, reader.phase)
        assertEquals(BookContentService.Format.EBOOK, reader.openedFormat)
        assertEquals(stage.ebookUrl, reader.fileUrl)
        assertFalse(reader.hasNarration)
        assertTrue("opening a downloaded ebook fetched the read-along", stage.readaloudTransfers.isEmpty())
        assertTrue(
            "opening a downloaded ebook asked the server for a file: ${stage.server.requests()}",
            stage.server.requests().none { "format=" in it.query },
        )

        // 2. The reader offers it, by its size.
        assertEquals(ReadAlongOffer.Available(stage.readaloud.size.toLong()), reader.readAlongOffer)
        assertTrue(reader.offersReadAlong)
        assertEquals("Download Read-Along", reader.readAlongOffer.menuTitle)

        // The reader reads on, into the second chapter and past its first page.
        reader.go(toChapter = 1)
        reader.nextPage()
        reader.nextPage()
        assertEquals(1, reader.chapterIndex)
        assertEquals("the page is too large for the test to mean anything", 2, reader.pageIndex)
        val pageBefore = reader.currentPageText
        val lineOnScreen = checkNotNull(sentences[1].firstOrNull { it in pageBefore }) { "no whole sentence on the page: $pageBefore" }

        // 3. Asked for, it is arriving at once: the row cancels, the ring is drawn.
        reader.downloadReadAlong()
        assertTrue("the download asked for is not in flight: ${reader.readAlongOffer}", reader.readAlongOffer is ReadAlongOffer.Downloading)
        assertEquals("Cancel Download", reader.readAlongOffer.menuTitle)
        assertNotNull(reader.readAlongOffer.ringFraction)
        // And as it arrives the ring and the words follow it.
        val transfer = stage.readaloudTransfers.single()
        stage.manager.onProgress(transfer, 420, 420, 1_000)
        assertTrue(
            "the offer never heard the transfer's progress: ${reader.readAlongOffer}",
            waitUntil { reader.readAlongOffer == ReadAlongOffer.Downloading(0.42, 420, 1_000) },
        )
        assertEquals("Read-along downloading, 42 percent", reader.readAlongOffer.spokenProgress)
        assertNull("a download's own progress says nothing", reader.chapterNotice)

        // 4. Then on the device, the ebook still open, and said so with Listen.
        stage.deliver()
        assertTrue(
            "the read-along never arrived: ${reader.readAlongOffer} ${stage.manager.states.value}",
            waitUntil(15.seconds) { reader.readAlongOffer == ReadAlongOffer.Ready },
        )
        assertEquals(1, stage.readaloudTransfers.size)
        assertEquals("the ebook stays open until the reader says otherwise", BookContentService.Format.EBOOK, reader.openedFormat)
        assertEquals("Switch to Read-Along", reader.readAlongOffer.menuTitle)
        assertTrue("nothing said the read-along was ready", waitUntil(5.seconds) { reader.chapterNotice != null })
        assertEquals("Read-along ready", reader.chapterNotice?.message)
        assertEquals(ReaderModel.ChapterNotice.Action.LISTEN_TO_READ_ALONG, reader.chapterNotice?.action)

        // 5. Listen: the read-along, at the same place, with the voice started.
        reader.switchToReadAlong()
        try {
            assertEquals("the read-along should open", ReaderModel.Phase.Ready, reader.phase)
            assertEquals(BookContentService.Format.READALOUD, reader.openedFormat)
            assertEquals(stage.readaloudUrl, reader.fileUrl)
            assertEquals("the switch lost the chapter", 1, reader.chapterIndex)
            assertTrue(
                "the switch lost the place: wanted $lineOnScreen, on ${reader.currentPageText}",
                lineOnScreen in reader.currentPageText,
            )
            assertEquals(ReadAlongOffer.None, reader.readAlongOffer)
            assertFalse("the read-along is open; there is nothing left to offer", reader.offersReadAlong)
            assertTrue("the read-along opened without its narration", reader.hasNarration)
            val voice = checkNotNull(reader.readalong?.activeEntry) { "Listen did not start the narration" }
            assertEquals("the voice started in another chapter", "OEBPS/c2.xhtml", voice.textHref)
            val spoken = checkNotNull(voice.fragmentId.removePrefix("c2-s").toIntOrNull()?.let { sentences[1].getOrNull(it) }) {
                "the voice is on no sentence of the chapter: ${voice.fragmentId}"
            }
            assertTrue("the voice started off the page: ${voice.fragmentId}", spoken in reader.currentPageText)
            assertTrue("Listen left the voice silent", reader.isPlaying)
        } finally {
            reader.readalong?.player?.pause()
        }
    }

    /**
     * The menu's own row after the notice has gone: the same switch, and the
     * place is kept without a server to ask. The position write here is
     * refused, as it is offline with a queue that cannot drain.
     */
    @Test
    fun `the switch lands on the page that was on screen, not on whatever the server last heard`() = staged { stage ->
        val reader = stage.reader()
        reader.enqueuePosition = { _, _, _ -> false }
        reader.open(pageSize)
        assertEquals(ReaderModel.Phase.Ready, reader.phase)
        reader.go(toChapter = 1)
        reader.nextPage()
        val pageBefore = reader.currentPageText
        val lineOnScreen = checkNotNull(sentences[1].firstOrNull { it in pageBefore }) { "no whole sentence on the page: $pageBefore" }

        // The read-along arrives by another route: the book's own screen.
        stage.readaloudUrl.writeBytes(stage.readaloud)
        stage.app.refreshDownloadedSet()
        assertEquals(ReadAlongOffer.Ready, reader.readAlongOffer)

        reader.performReadAlong(ReadAlongOffer.Intent.SWITCH_TO_READ_ALONG)
        try {
            assertEquals(BookContentService.Format.READALOUD, reader.openedFormat)
            assertEquals(1, reader.chapterIndex)
            assertTrue("wanted $lineOnScreen, on ${reader.currentPageText}", lineOnScreen in reader.currentPageText)
        } finally {
            reader.readalong?.player?.pause()
        }
    }

    /**
     * Listen's reopen runs on the app's scope and outlives the screen. A
     * reader who went back while the read-along was opening had the voice
     * start over the library.
     */
    @Test
    fun `a reader closed while Listen reopens the read-along is not spoken to`() = staged { stage ->
        val reader = stage.reader()
        reader.open(pageSize)
        assertEquals(ReaderModel.Phase.Ready, reader.phase)
        stage.readaloudUrl.writeBytes(stage.readaloud)
        stage.app.refreshDownloadedSet()
        assertEquals(ReadAlongOffer.Ready, reader.readAlongOffer)

        // Back, while the read-along's narration is being made ready.
        reader.whilePreparingNarration = { reader.setReaderVisible(false) }
        reader.switchToReadAlong()
        try {
            assertEquals("the read-along should still open", ReaderModel.Phase.Ready, reader.phase)
            assertEquals(BookContentService.Format.READALOUD, reader.openedFormat)
            assertTrue("the read-along opened without its narration", reader.hasNarration)
            assertFalse("the voice started for a reader who had closed the book", reader.isPlaying)
            assertNull(reader.readalong?.activeEntry)
        } finally {
            reader.readalong?.player?.pause()
        }
    }

    /**
     * Listen was for the attempt it was pressed for. A reopen that failed on
     * its way out — a read-along whose chapters would not open — left it
     * set, and the Try Again that then opened the book started talking.
     */
    @Test
    fun `a Listen whose reopen fails does not start the voice on Try Again`() = staged { stage ->
        val reader = stage.reader()
        reader.open(pageSize)
        reader.go(toChapter = 1)
        assertEquals(ReaderModel.Phase.Ready, reader.phase)
        stage.readaloudUrl.writeBytes(withoutChapters(stage.readaloud))
        stage.app.refreshDownloadedSet()
        assertEquals(ReadAlongOffer.Ready, reader.readAlongOffer)

        reader.switchToReadAlong()
        assertTrue("a read-along with no chapters opened: ${reader.phase}", reader.phase is ReaderModel.Phase.Failed)

        // The file mended, and Try Again.
        stage.readaloudUrl.writeBytes(stage.readaloud)
        reader.retryOpen(pageSize)
        try {
            assertEquals(ReaderModel.Phase.Ready, reader.phase)
            assertEquals(BookContentService.Format.READALOUD, reader.openedFormat)
            assertTrue("the read-along opened without its narration", reader.hasNarration)
            assertFalse("Try Again started a voice nobody asked for", reader.isPlaying)
        } finally {
            reader.readalong?.player?.pause()
        }
    }

    /**
     * A book last listened to — in the car — with only its ebook here. The
     * ebook has no overlay to place an audio position by, and landed on a
     * guess that the first page turn saved over the real place. Read fetches
     * the read-along instead, as it did before the ebook came first; a place
     * in the text still opens the ebook.
     */
    @Test
    fun `a book last listened to opens as its read-along though its ebook is on the device`() = staged { stage ->
        val listened = placed(stage.book, "audio/mp4")
        assertEquals(BookContentService.Format.READALOUD, stage.app.readingFormat(listened))
        assertEquals(BookContentService.Format.EBOOK, stage.app.readingFormat(placed(stage.book, "application/xhtml+xml")))
        assertEquals(BookContentService.Format.EBOOK, stage.app.readingFormat(stage.book))

        val reader = ReaderModel(listened, stage.session, testServices(stage.scope))
        reader.downloadHost = stage.app
        reader.enqueuePosition = { _, _, _ -> true }
        reader.publishReading = {}
        reader.setReaderVisible(true)
        val opening = stage.scope.launch { reader.open(pageSize) }
        assertTrue(
            "the open never asked for the read-along: ${reader.phase}",
            waitUntil { stage.readaloudTransfers.size == 1 && reader.phase is ReaderModel.Phase.Downloading },
        )
        stage.deliver()
        assertTrue("the read-along never opened: ${reader.phase}", waitUntil(15.seconds) { reader.phase == ReaderModel.Phase.Ready })
        opening.join()
        try {
            assertEquals(BookContentService.Format.READALOUD, reader.openedFormat)
            assertEquals(stage.readaloudUrl, reader.fileUrl)
        } finally {
            reader.readalong?.player?.pause()
        }
    }

    // Offline, with the ebook already here

    /**
     * Opens [opening] for a read-along whose transfer then fails, as one does
     * with no connection, and waits for the reader to settle.
     */
    private suspend fun openWithTheReadAlongFailing(stage: Stage, opening: Book): ReaderModel {
        val reader = stage.reader(opening)
        val open = stage.scope.launch { reader.open(pageSize) }
        assertTrue(
            "the open never asked for the read-along: ${reader.phase}",
            waitUntil { stage.readaloudTransfers.size == 1 && reader.phase is ReaderModel.Phase.Downloading },
        )
        stage.readaloudTransfers.single().fail("The Internet connection appears to be offline.")
        assertTrue("the ebook never opened: ${reader.phase}", waitUntil(15.seconds) { reader.phase == ReaderModel.Phase.Ready })
        open.join()
        return reader
    }

    /**
     * The ebook here is a hidden copy for Ask across a series, which no list
     * a reader reads from counts, so Read asks for the read-along. When that
     * will not come, the copy is the book: the reader opens it, and it is
     * theirs from then on. Swift's `SeriesEbookTests`, "when the read-along
     * will not come, the hidden ebook is opened and becomes the reader's".
     */
    @Test
    fun `when the read-along will not come, a hidden series ebook is opened and becomes the reader's, with nothing fetched`() = staged { stage ->
        assertTrue(BookContentService.markSeriesHidden(stage.book.uuid))
        stage.app.refreshDownloadedSet()
        assertFalse(stage.app.isDownloaded(stage.book, BookContentService.Format.EBOOK))
        assertFalse(stage.book.uuid in stage.app.downloadedUuids)
        assertEquals(BookContentService.Format.READALOUD, stage.app.readingFormat(stage.book))

        val reader = openWithTheReadAlongFailing(stage, stage.book)

        assertEquals(BookContentService.Format.EBOOK, reader.openedFormat)
        assertEquals(stage.ebookUrl, reader.fileUrl)
        assertFalse("promoted: its marker is gone", BookContentService.isSeriesHidden(stage.book.uuid))
        assertFalse(stage.book.uuid in stage.app.seriesHiddenUuids)
        assertTrue(stage.app.isDownloaded(stage.book, BookContentService.Format.EBOOK))
        assertTrue("now in the downloaded set a reader sees", stage.book.uuid in stage.app.downloadedUuids)
        assertEquals(
            "nothing fetched: the one transfer is the read-along that failed",
            listOf(stage.readaloudTransfers.single()), stage.backends.flatMap { it.started },
        )
        assertTrue("the copy's own bytes, untouched", stage.ebookUrl.readBytes().contentEquals(stage.ebook))
        assertFalse(stage.readaloudUrl.exists())
    }

    /** The same fallback for the reader's own ebook, as it was before hidden copies. */
    @Test
    fun `when the read-along will not come, the reader's own ebook is opened as before`() = staged { stage ->
        // Last listened to, so Read asks for the read-along though the ebook is here.
        val listened = placed(stage.book, "audio/mp4")
        assertEquals(BookContentService.Format.READALOUD, stage.app.readingFormat(listened))
        assertTrue(stage.app.isDownloaded(stage.book, BookContentService.Format.EBOOK))

        val reader = openWithTheReadAlongFailing(stage, listened)

        assertEquals(BookContentService.Format.EBOOK, reader.openedFormat)
        assertEquals(stage.ebookUrl, reader.fileUrl)
        assertFalse("never a hidden copy", BookContentService.isSeriesHidden(stage.book.uuid))
        assertTrue(stage.app.isDownloaded(stage.book, BookContentService.Format.EBOOK))
        assertTrue(stage.book.uuid in stage.app.downloadedUuids)
        assertEquals(listOf(stage.readaloudTransfers.single()), stage.backends.flatMap { it.started })
    }

    /** The transfer is the app's from the moment it is asked for. */
    @Test
    fun `a download asked for in the reader goes on after the reader is closed, and the book opens as its read-along the next time`() = staged { stage ->
        val reader = stage.reader()
        reader.open(pageSize)
        reader.downloadReadAlong()
        assertTrue(reader.readAlongOffer is ReadAlongOffer.Downloading)

        // The reader's screen goes, and the app lets the model go with it.
        reader.setReaderVisible(false)
        reader.release()
        settle()
        assertEquals("closing the book stopped its read-along's download", HeldTransfer.State.RUNNING, stage.readaloudTransfers.single().state)
        assertEquals(true, stage.manager.state(stage.readaloudJob)?.isActive)

        stage.deliver()
        assertTrue(
            "the read-along never landed: ${stage.manager.states.value}",
            waitUntil(15.seconds) { stage.app.isDownloaded(stage.book, BookContentService.Format.READALOUD) },
        )
        settle()
        assertNull("nothing is said to a reader who has closed the book", reader.chapterNotice)

        assertEquals(BookContentService.Format.READALOUD, stage.app.readingFormat(stage.book))
        val reopened = stage.reader()
        reopened.open(pageSize)
        try {
            assertEquals(ReaderModel.Phase.Ready, reopened.phase)
            assertEquals(BookContentService.Format.READALOUD, reopened.openedFormat)
            assertEquals(stage.readaloudUrl, reopened.fileUrl)
            assertTrue("the reopened book must carry its narration", reopened.hasNarration)
            assertEquals(ReadAlongOffer.None, reopened.readAlongOffer)
        } finally {
            reopened.readalong?.player?.pause()
        }
    }

    /** The watch stops with the screen; coming back looks afresh, and what happened meanwhile is not news. */
    @Test
    fun `a reader that was away while its read-along arrived is told nothing on coming back, and finds the row as it stands`() = staged { stage ->
        val reader = stage.reader()
        reader.open(pageSize)
        reader.downloadReadAlong()
        reader.setReaderVisible(false)

        stage.deliver()
        assertTrue(waitUntil(15.seconds) { stage.app.isDownloaded(stage.book, BookContentService.Format.READALOUD) })
        settle()
        assertNull(reader.chapterNotice)

        reader.setReaderVisible(true)
        settle()
        assertNull("a download that finished while the book was closed was announced on coming back", reader.chapterNotice)
        assertEquals(ReadAlongOffer.Ready, reader.readAlongOffer)
        assertTrue(reader.offersReadAlong)
    }

    // No offer

    @Test
    fun `a book opened as its read-along has nothing to offer`() = staged(readaloudOnDevice = true) { stage ->
        val reader = stage.reader()
        assertEquals(BookContentService.Format.READALOUD, stage.app.readingFormat(stage.book))

        reader.open(pageSize)
        try {
            assertEquals(ReaderModel.Phase.Ready, reader.phase)
            assertEquals(BookContentService.Format.READALOUD, reader.openedFormat)
            assertEquals(ReadAlongOffer.None, reader.readAlongOffer)
            assertFalse(reader.offersReadAlong)
            reader.downloadReadAlong()
            assertTrue(stage.readaloudTransfers.isEmpty())
            assertEquals(listOf(false, false, false), threeTaps(reader, from = 10.0))
        } finally {
            reader.readalong?.player?.pause()
        }
    }

    @Test
    fun `an ebook whose book has no read-along on the server has nothing to offer`() = staged(readaloudOnServer = false) { stage ->
        val reader = stage.reader()

        reader.open(pageSize)

        assertEquals(BookContentService.Format.EBOOK, reader.openedFormat)
        assertEquals(ReadAlongOffer.None, reader.readAlongOffer)
        assertFalse(reader.offersReadAlong)
        assertEquals("taps in a book with nothing to offer are never counted", listOf(false, false, false), threeTaps(reader, from = 10.0))
    }

    @Test
    fun `a book from the reader's own files has nothing to offer, and its edition is not a server's`() = mainTest {
        val scope = testScope()
        val local = LocalFixtures(scope)
        try {
            val (app, book) = LocalReaderOpenTest.added("alice", local, scope)
            val reader = app.reader(book, local.library)

            reader.open(PageSize(340.0, 560.0))

            assertEquals(ReaderModel.Phase.Ready, reader.phase)
            assertNull(reader.openedFormat)
            assertEquals(ReadAlongOffer.None, reader.readAlongOffer)
            assertFalse(reader.offersReadAlong)
        } finally {
            local.tearDown()
            scope.close()
        }
    }

    // Cancel, and the Wi-Fi rule

    @Test
    fun `Cancel Download stops the transfer, leaves nothing on the device and goes back to the offer`() = staged { stage ->
        val reader = stage.reader()
        reader.open(pageSize)
        assertEquals(ReaderModel.Phase.Ready, reader.phase)
        val size = stage.readaloud.size.toLong()

        reader.downloadReadAlong()
        assertEquals(ReadAlongOffer.Intent.CANCEL, reader.readAlongOffer.intent)
        val transfer = stage.readaloudTransfers.single()
        reader.cancelReadAlongDownload()

        assertEquals(ReadAlongOffer.Available(size), reader.readAlongOffer)
        // A file already on its way when Cancel was pressed is turned away,
        // and long enough is waited for one that was not to land.
        stage.manager.onFinishedDownloading(transfer, stage.arrived())
        assertTrue("the transfer was left running", waitUntil { transfer.state == HeldTransfer.State.COMPLETED })
        delay(300.milliseconds)
        settle()
        assertFalse("a cancelled read-along landed on the device", stage.readaloudUrl.exists())
        assertEquals(ReadAlongOffer.Available(size), reader.readAlongOffer)
        assertNull("a cancel is the reader's own; there is nothing to say", reader.chapterNotice)
        assertEquals(BookContentService.Format.EBOOK, reader.openedFormat)
    }

    /**
     * A row chosen as its words went stale. "Cancel Download" on a download
     * that has since finished must not throw the read-along away.
     */
    @Test
    fun `a stale Cancel Download does not remove a read-along that has arrived`() = staged { stage ->
        val reader = stage.reader()
        reader.open(pageSize)
        stage.readaloudUrl.writeBytes(stage.readaloud)
        assertEquals(ReadAlongOffer.Ready, reader.readAlongOffer)

        reader.performReadAlong(ReadAlongOffer.Intent.CANCEL)

        assertTrue(stage.readaloudUrl.exists())
        assertEquals(ReadAlongOffer.Ready, reader.readAlongOffer)
    }

    @Test
    fun `held back by the Wi-Fi rule, the row says so, the page says so, and nothing is fetched`() = staged(statedReadaloudBytes = 312_000_000) { stage ->
        val reader = stage.reader()
        reader.open(pageSize)
        assertEquals(ReaderModel.Phase.Ready, reader.phase)
        stage.manager.wifiOnly = true
        stage.app.meteredNetworkOverride = true
        val sentence = "Waiting for Wi-Fi to download this."

        reader.downloadReadAlong()

        assertEquals(ReadAlongOffer.WaitingForWiFi(sentence, 312_000_000), reader.readAlongOffer)
        assertEquals("Download Read-Along", reader.readAlongOffer.menuTitle)
        assertEquals(sentence, reader.readAlongOffer.menuSubtitle)
        assertEquals("a tap the Wi-Fi rule refused said nothing", sentence, reader.chapterNotice?.message)
        assertTrue(stage.readaloudTransfers.isEmpty())
        // Waiting is a download already asked for: taps do not bring the tip up over it.
        assertEquals(listOf(false, false, false), threeTaps(reader, from = 10.0))

        // Asked again, refused again in the same words: said again, as a new
        // notice, rather than a tap that does nothing.
        val first = checkNotNull(reader.chapterNotice)
        reader.dismissChapterNotice(first)
        reader.downloadReadAlong()
        assertEquals(sentence, reader.chapterNotice?.message)
        assertNotEquals(first.id, reader.chapterNotice?.id)
        assertTrue(stage.readaloudTransfers.isEmpty())
        // And the watch, hearing the same refusal a turn later, does not say it a third time.
        val second = checkNotNull(reader.chapterNotice)
        settle()
        assertEquals(second.id, reader.chapterNotice?.id)
    }

    /**
     * The rule is asked of the device, and the device can change under a
     * download: an ebook fetched meanwhile for another purpose would turn its
     * answer to the ebook, and Cancel would stop nothing while the read-along
     * it was pressed for went on arriving.
     */
    @Test
    fun `Cancel on the opening download stops the edition that open set out to read`() = staged(ebookOnDevice = false) { stage ->
        val reader = stage.reader()
        assertEquals(BookContentService.Format.READALOUD, stage.app.readingFormat(stage.book))
        val opening = stage.scope.launch { reader.open(pageSize) }
        assertTrue(
            "the open never asked for the read-along: ${reader.phase}",
            waitUntil { stage.readaloudTransfers.size == 1 && reader.phase is ReaderModel.Phase.Downloading },
        )

        stage.ebookUrl.writeBytes(stage.ebook)
        stage.app.refreshDownloadedSet()
        assertEquals("the rule now answers the ebook", BookContentService.Format.EBOOK, stage.app.readingFormat(stage.book))

        reader.cancelDownload()

        assertNull("Cancel left the read-along arriving", stage.manager.state(stage.readaloudJob))
        assertTrue(waitUntil { stage.readaloudTransfers.single().state == HeldTransfer.State.COMPLETED })
        opening.join()
        assertTrue("the book is closed: ${reader.phase}", reader.phase is ReaderModel.Phase.Failed)
        assertFalse(stage.readaloudUrl.exists())
    }

    // The tip

    @Test
    fun `three taps on one spot of an ebook with a read-along to fetch bring up the tip, and the bar it points at`() = staged { stage ->
        val reader = stage.reader()
        val store = InMemoryKeyValueStore()
        var now = 1_800_000_000.0
        reader.readAlongTipStore = store
        reader.readAlongTipClock = { now }
        reader.open(pageSize)
        reader.toggleChrome()
        assertFalse(reader.chromeVisible)

        assertEquals(listOf(false, false, true), threeTaps(reader, from = 10.0))
        reader.presentReadAlongTip()
        assertTrue(reader.showsReadAlongTip)
        assertTrue("the tip hangs from the bar's menu button, and the bar was away", reader.chromeVisible)
        // While it is up, taps are not counted towards another.
        assertEquals(listOf(false, false, false), threeTaps(reader, from = 20.0))

        // Dismissed, by any route: an hour's quiet, kept for every book.
        reader.dismissReadAlongTip()
        assertFalse(reader.showsReadAlongTip)
        assertEquals(now, store.getString(ReadAlongTipPolicy.DISMISSED_AT_KEY)?.toDoubleOrNull())
        now += 60
        assertEquals("more tapping does nothing special inside the hour", listOf(false, false, false), threeTaps(reader, from = 30.0))
        assertEquals("the row works the whole time", ReadAlongOffer.Intent.DOWNLOAD, reader.readAlongOffer.intent)

        // Another book's reader, over the same preferences, is quiet too.
        val other = stage.reader()
        other.readAlongTipStore = store
        other.readAlongTipClock = { now }
        other.open(pageSize)
        assertEquals(listOf(false, false, false), threeTaps(other, from = 40.0))

        // When the hour ends, the next burst can show it again, with no limit on how often.
        now += ReadAlongTipPolicy.QUIET_PERIOD
        assertEquals(listOf(false, false, true), threeTaps(reader, from = 50.0))
        // A dismissal of a tip that is not up starts no quiet hour.
        reader.dismissReadAlongTip()
        assertEquals(listOf(false, false, true), threeTaps(reader, from = 60.0))
    }

    @Test
    fun `no tip with double-tap to play switched off, or for taps too slow or too far apart`() = staged { stage ->
        val reader = stage.reader()
        reader.open(pageSize)

        // Slow: a tap every second and a half is a reader showing and hiding the bars.
        assertTrue((0 until 8).none { reader.middleTapAsksForReadAlong(140.0, 100.0, uptime = 10 + it * 1.5) })
        // Walking away from the first tap.
        assertTrue((0 until 5).none { reader.middleTapAsksForReadAlong(40.0 + it * 30, 100.0, uptime = 100 + it * 0.3) })

        reader.style = reader.style.copy(tapToPlay = false)
        assertEquals("the taps were not asking for narration", listOf(false, false, false), threeTaps(reader, from = 200.0))
        reader.style = reader.style.copy(tapToPlay = true)
        assertEquals(listOf(false, false, true), threeTaps(reader, from = 300.0))
    }

    @Test
    fun `the tip's Download takes the tip down, asks for the read-along and starts the quiet hour`() = staged { stage ->
        val reader = stage.reader()
        val store = InMemoryKeyValueStore()
        reader.readAlongTipStore = store
        reader.readAlongTipClock = { 1_800_000_000.0 }
        reader.open(pageSize)
        reader.presentReadAlongTip()

        reader.downloadFromReadAlongTip()

        assertFalse(reader.showsReadAlongTip)
        assertEquals(1_800_000_000.0, store.getString(ReadAlongTipPolicy.DISMISSED_AT_KEY)?.toDoubleOrNull())
        assertTrue("the tip's button asked for nothing", waitUntil { reader.readAlongOffer is ReadAlongOffer.Downloading })
        assertEquals(1, stage.readaloudTransfers.size)
        // A running download never shows the tip: that is a state, not a timer.
        reader.readAlongTipClock = { 1_800_000_000.0 + 7_200 }
        assertEquals(listOf(false, false, false), threeTaps(reader, from = 10.0))
    }

    // What a download came to

    /** A reader on screen, with an offer that can be turned by hand. */
    private fun watched(scope: CoroutineScope): ReaderModel {
        val reader = ReaderModel(
            book(UUID.randomUUID().toString(), ebookBytes = 10, readaloudBytes = 20),
            Session(URI("https://library.example"), TestTokens()),
            testServices(scope),
        )
        reader.setReaderVisible(true)
        return reader
    }

    private fun watching(body: (ReaderModel) -> Unit) = mainTest {
        val scope = testScope()
        try {
            body(watched(scope))
        } finally {
            scope.close()
        }
    }

    @Test
    fun `a download seen arriving and then ready is said, with Listen`() = watching { reader ->
        reader.stagedReadAlongOffer = ReadAlongOffer.Available(20)
        reader.stagedReadAlongOffer = arriving
        assertNull(reader.chapterNotice)
        assertTrue(reader.offersReadAlong)

        reader.stagedReadAlongOffer = ReadAlongOffer.Ready

        assertEquals(ReadAlongOffer.READY_NOTICE, reader.chapterNotice?.message)
        assertEquals(ReaderModel.ChapterNotice.Action.LISTEN_TO_READ_ALONG, reader.chapterNotice?.action)
        assertTrue("the row is Switch to Read-Along now", reader.offersReadAlong)
    }

    @Test
    fun `a read-along that turns up without a download seen arriving is not announced`() = watching { reader ->
        reader.stagedReadAlongOffer = ReadAlongOffer.Available(20)
        reader.stagedReadAlongOffer = ReadAlongOffer.Ready
        assertNull(reader.chapterNotice)
    }

    @Test
    fun `a download that fails is said with its reason, and the row is the download again`() = watching { reader ->
        reader.stagedReadAlongOffer = arriving
        reader.stagedReadAlongOffer = ReadAlongOffer.Failed("The server returned 500.", 20)

        assertEquals("Couldn't download the read-along. The server returned 500.", reader.chapterNotice?.message)
        assertNull(reader.chapterNotice?.action)
        assertEquals("Download Read-Along", reader.readAlongOffer.menuTitle)
        assertTrue(reader.offersReadAlong)
    }

    /** A failure from last week is still the manager's state for the job. */
    @Test
    fun `a failure already there when the book opens is not news`() = watching { reader ->
        reader.stagedReadAlongOffer = ReadAlongOffer.Failed("The server returned 500.", 20)
        assertNull(reader.chapterNotice)
        assertTrue(reader.offersReadAlong)
    }

    @Test
    fun `nothing is said to a reader who has closed the book`() = watching { reader ->
        reader.stagedReadAlongOffer = arriving
        reader.setReaderVisible(false)
        reader.stagedReadAlongOffer = ReadAlongOffer.Ready
        assertNull(reader.chapterNotice)
    }

    @Test
    fun `a download's own progress says nothing and keeps the offer`() = watching { reader ->
        reader.stagedReadAlongOffer = arriving
        reader.stagedReadAlongOffer = ReadAlongOffer.Downloading(0.8, 16, 20)
        assertNull(reader.chapterNotice)
        assertTrue(reader.offersReadAlong)
        reader.stagedReadAlongOffer = ReadAlongOffer.None
        assertFalse(reader.offersReadAlong)
    }

    // The notice

    @Test
    fun `a notice with something to do stays long enough to reach it, and is spoken with its button`() {
        val listen = ReaderModel.ChapterNotice(
            ReadAlongOffer.READY_NOTICE, action = ReaderModel.ChapterNotice.Action.LISTEN_TO_READ_ALONG,
        )
        assertEquals(8_000L, ChapterNotices.lifetimeMillis(listen))
        assertEquals("Listen", ChapterNotices.title(ReaderModel.ChapterNotice.Action.LISTEN_TO_READ_ALONG))
        assertEquals("Read-along ready. Listen", ChapterNotices.spoken(listen))
        val plain = ReaderModel.ChapterNotice("Couldn't open a chapter of this book.")
        assertEquals(5_000L, ChapterNotices.lifetimeMillis(plain))
        assertEquals(plain.message, ChapterNotices.spoken(plain))
    }

    companion object {
        /**
         * Small, so each chapter runs to several pages and "the same place"
         * is a claim about more than the front of a chapter.
         */
        val pageSize = PageSize(280.0, 200.0)

        /** Sentences of an invented book, a chapter's worth each. */
        private val sentences: List<List<String>> = listOf(
            (1..14).map { "The lamp in window $it of the east wing was lit at dusk and trimmed at dawn." },
            (1..14).map { "On day $it of the crossing the harbour bell was heard before the shore was seen." },
        )

        private val arriving = ReadAlongOffer.Downloading(0.4, 8, 20)

        /**
         * The book as the server's ebook edition has it, or as its aligner
         * leaves it: the same chapters under the same names and the same
         * words in them, every sentence in a span the overlay narrates. The
         * aligner wraps a book's sentences and changes none of its text,
         * which is what lets a place in one edition be found in the other.
         */
        private fun edition(narrated: Boolean): ByteArray {
            val chapters = sentences.mapIndexed { index, lines ->
                val ids = lines.indices.map { "c${index + 1}-s$it" }
                val paragraphs = ids.zip(lines).joinToString("\n") { (id, line) ->
                    if (narrated) "<p><span id=\"$id\">$line</span></p>" else "<p>$line</p>"
                }
                TestEpub.Chapter(
                    id = "c${index + 1}", title = "Chapter ${index + 1}",
                    body = "<h1>Chapter ${index + 1}</h1>\n$paragraphs",
                    narrated = if (narrated) ids else emptyList(),
                )
            }
            return TestEpub.data(title = "The East Wing", chapters = chapters, audio = if (narrated) SilentAudio.wav(60) else null)
        }

        /** The book with a stored place of [type]: `audio/…` as listening writes it, the chapter's own as reading does. */
        private fun placed(book: Book, type: String): Book = book.copy(
            position = StoredPosition(
                locator = ReadiumLocator(
                    href = if (type.startsWith("audio/")) "audio/00001.wav" else "OEBPS/c2.xhtml",
                    type = type,
                    locations = ReadiumLocator.Locations(progression = 0.4, totalProgression = 0.6),
                ),
                timestamp = 1_790_000_000_000.0,
            ),
        )

        /**
         * An edition's file with its chapters' documents renamed out of the
         * way: it opens, and none of its chapters will. The test editions are
         * stored rather than compressed ([com.benjaminissa.issareader.app.StoredZip]),
         * so an entry's name is the same bytes in its header and the directory.
         */
        private fun withoutChapters(epub: ByteArray): ByteArray {
            val bytes = String(epub, Charsets.ISO_8859_1)
            val renamed = Regex("OEBPS/c(\\d+)\\.xhtml").replace(bytes) { "OEBPS/x${it.groupValues[1]}.xhtml" }
            check(renamed != bytes) { "the edition has no chapter to take out" }
            return renamed.toByteArray(Charsets.ISO_8859_1)
        }

        private fun book(uuid: String, ebookBytes: Long, readaloudBytes: Long?): Book {
            val json = mutableMapOf<String, Any?>(
                "uuid" to uuid, "title" to "The East Wing",
                "authors" to emptyList<Any>(), "narrators" to emptyList<Any>(), "creators" to emptyList<Any>(),
                "collections" to emptyList<Any>(), "identifiers" to emptyList<Any>(), "tags" to emptyList<Any>(),
                "series" to emptyList<Any>(),
                "ebook" to mapOf(
                    "uuid" to "e-$uuid", "identifiers" to emptyList<Any>(), "filepath" to "/books/$uuid.epub",
                    "fileSize" to ebookBytes,
                ),
            )
            if (readaloudBytes != null) {
                json["readaloud"] = mapOf(
                    "uuid" to "r-$uuid", "identifiers" to emptyList<Any>(), "filepath" to "/books/$uuid-ra.epub",
                    "fileSize" to readaloudBytes, "status" to "ALIGNED",
                )
            }
            return SharedFixtures.decodeBook(json)
        }
    }
}
