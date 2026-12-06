package com.benjaminissa.issareader.app.ask

import com.benjaminissa.issareader.app.Answer
import com.benjaminissa.issareader.app.AppSuite
import com.benjaminissa.issareader.app.HeldTransfer
import com.benjaminissa.issareader.app.HeldTransfers
import com.benjaminissa.issareader.app.SharedFixtures
import com.benjaminissa.issareader.app.StubServer
import com.benjaminissa.issareader.app.TestMain
import com.benjaminissa.issareader.app.TestTokens
import com.benjaminissa.issareader.app.ask.AskHarness.Companion.boundary
import com.benjaminissa.issareader.app.ask.AskHarness.Companion.source
import com.benjaminissa.issareader.app.close
import com.benjaminissa.issareader.app.mainTest
import com.benjaminissa.issareader.app.model.AppModel
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.app.model.SignOutCentre
import com.benjaminissa.issareader.app.reader.PageSize
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.app.temporaryDirectory
import com.benjaminissa.issareader.app.testApp
import com.benjaminissa.issareader.app.testScope
import com.benjaminissa.issareader.app.testServices
import com.benjaminissa.issareader.app.ui.ask.AskSourcePlace
import com.benjaminissa.issareader.app.waitUntil
import com.benjaminissa.issareader.ask.AskAnswer
import com.benjaminissa.issareader.ask.AskAnswerer
import com.benjaminissa.issareader.ask.AskScope
import com.benjaminissa.issareader.ask.AskSource
import com.benjaminissa.issareader.ask.BookSource
import com.benjaminissa.issareader.ask.Passage
import com.benjaminissa.issareader.ask.ProviderKind
import com.benjaminissa.issareader.ask.ProviderModel
import com.benjaminissa.issareader.ask.ReadingBoundary
import com.benjaminissa.issareader.ask.ScriptedAnswerModel
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import com.benjaminissa.issareader.core.download.BookContentService
import com.benjaminissa.issareader.core.download.DownloadManager
import com.benjaminissa.issareader.core.download.ReadAlongOffer
import com.benjaminissa.issareader.core.model.Book
import com.benjaminissa.issareader.core.model.LocalBookMetadata
import com.benjaminissa.issareader.core.model.LocalCopy
import com.benjaminissa.issareader.core.model.local
import com.benjaminissa.issareader.core.networking.StorytellerError
import com.benjaminissa.issareader.core.sync.SeriesGroup
import com.benjaminissa.issareader.testing.Fixtures
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.time.Instant
import java.util.UUID
import kotlin.time.Duration.Companion.seconds

/**
 * Series Ask as the app holds it — which earlier books a question takes with
 * it, what the buttons and the card say, and the downloads behind them:
 * Swift's `AskSeriesShelfTests`, every test, and Android's own on the offline
 * fallback, the card's place in the sheet and where an excerpt may be opened.
 */
class AskSeriesShelfTest : AppSuite() {
    private fun stubBook(uuid: String): Book = SharedFixtures.decodeBook(
        mapOf(
            "uuid" to uuid, "title" to "Book",
            "authors" to emptyList<Any>(), "narrators" to emptyList<Any>(), "creators" to emptyList<Any>(),
            "collections" to emptyList<Any>(), "identifiers" to emptyList<Any>(), "tags" to emptyList<Any>(),
            "series" to emptyList<Any>(),
        ),
    )

    private fun entry(uuid: String, number: Int, file: File = File("/tmp/dummy.epub")) =
        SeriesGroup.EarlierBooks.Entry(stubBook(uuid), number, file)

    /** A book of an invented series, as the server sends one: its editions with their sizes, and its place. */
    private fun seriesBook(
        uuid: String,
        seriesUuid: String = "s1",
        seriesName: String = "Iron Crown",
        position: Double,
        ebookSize: Long? = null,
        readaloudSize: Long? = null,
        readaloudAligned: Boolean = true,
    ): Book {
        val json = mutableMapOf<String, Any?>(
            "uuid" to uuid,
            "title" to "Book ${position.toInt()}",
            "authors" to listOf(mapOf("uuid" to "author-1", "name" to "Author")),
            "narrators" to emptyList<Any>(), "creators" to emptyList<Any>(), "collections" to emptyList<Any>(),
            "identifiers" to emptyList<Any>(), "tags" to emptyList<Any>(),
            "series" to listOf(mapOf("uuid" to seriesUuid, "name" to seriesName, "position" to position, "featured" to true)),
        )
        if (ebookSize != null) {
            json["ebook"] = mapOf("uuid" to "eb-$uuid", "identifiers" to emptyList<Any>(), "filepath" to "/books/$uuid.epub", "fileSize" to ebookSize)
        }
        if (readaloudSize != null) {
            json["readaloud"] = mapOf(
                "uuid" to "ra-$uuid", "identifiers" to emptyList<Any>(), "filepath" to "/books/$uuid-ra.epub",
                "fileSize" to readaloudSize, "status" to if (readaloudAligned) "ALIGNED" else "QUEUED",
            )
        }
        return SharedFixtures.decodeBook(json)
    }

    private fun item(book: Book, number: Int, size: Long? = book.ebook?.fileSize) =
        AskSeriesResolution.DownloadItem(book, number, BookContentService.Format.EBOOK, size)

    // Swift's suite

    /** The button names the range only when every earlier book is there, and falls back to "Ask series" on a gap or an unreadable volume. */
    @Test
    fun buttonTitleAndCaption() {
        val contiguous = AskSeriesResolution(
            currentNumber = 4,
            usable = listOf(entry("1", 1), entry("2", 2), entry("3", 3)),
            missingNumbers = emptyList(),
        )
        assertEquals("Ask Books 1–4", contiguous.buttonTitle)
        assertEquals(
            "Series searches Books 1–3 and sends excerpts from them alongside this book up to here.",
            contiguous.scopeCaption(omittingMissing = false),
        )

        val gapped = AskSeriesResolution(
            currentNumber = 4,
            usable = listOf(entry("1", 1), entry("3", 3)),
            missingNumbers = listOf(2),
        )
        assertEquals("Ask series", gapped.buttonTitle)
        assertEquals(
            "Series searches Books 1, 3 and sends excerpts from them alongside this book up to here. Book 2 isn’t downloaded.",
            gapped.scopeCaption(omittingMissing = false),
        )

        val singleEarlier = AskSeriesResolution(currentNumber = 2, usable = listOf(entry("1", 1)), missingNumbers = emptyList())
        assertEquals("Ask Books 1–2", singleEarlier.buttonTitle)
        assertEquals(
            "Series searches Book 1 and sends excerpts from it alongside this book up to here.",
            singleEarlier.scopeCaption(omittingMissing = false),
        )

        // The middle book of the three, which would not open: named, by number, as the one left out.
        val afterDrop = contiguous.dropping(listOf(2))
        assertEquals("Ask series", afterDrop.buttonTitle)
        assertEquals(listOf(1, 3), afterDrop.usable.map { it.number })
        assertEquals(listOf("1", "3"), afterDrop.usable.map { it.book.uuid })
        assertEquals(listOf(2), afterDrop.allMissingNumbers)
        assertTrue(afterDrop.scopeCaption(omittingMissing = false).contains("Book 2 couldn’t be opened."))
    }

    /** A book whose read-along is aligned on the server and whose ebook alone is on the phone is found by its ebook. */
    @Test
    fun downloadedTextUrlFindsEbookForReadalongBook() {
        val ebookUrl = File("/tmp/book-ebook.epub")
        val readaloudUrl = File("/tmp/book-readaloud.epub")
        val chosen = AskSeriesResolution.downloadedTextUrl(
            isDownloaded = { it == BookContentService.Format.EBOOK },
            localUrl = { if (it == BookContentService.Format.READALOUD) readaloudUrl else ebookUrl },
            fileExists = { it == ebookUrl },
        )
        assertEquals(ebookUrl, chosen)

        val preferredReadaloud = AskSeriesResolution.downloadedTextUrl(
            isDownloaded = { it == BookContentService.Format.READALOUD || it == BookContentService.Format.EBOOK },
            localUrl = { if (it == BookContentService.Format.READALOUD) readaloudUrl else ebookUrl },
            fileExists = { true },
        )
        assertEquals(readaloudUrl, preferredReadaloud)
    }

    private fun earlierSource(uuid: String = "earlier-1") = BookSource(uuid, Fixtures.epub("readalong.epub"))

    /** A job's footer follows the series scope it carries, across a follow-up, a cancelled one restored, and a scope narrowed. */
    @Test
    fun askJobFooterFollowsItsSeriesScope() {
        val boundary = ReadingBoundary(spineIndex = 1, charOffset = 40)
        val scope = AskScope(
            current = AskScope.Volume(source(), boundary, bookNumber = 2),
            earlier = listOf(AskScope.Volume.earlier(earlierSource(), bookNumber = 1)),
        )
        val job = AskJob(bookUuid = "b2", question = "Q1", boundary = boundary, answerer = AskAnswerer.OPENAI, seriesScope = scope)
        assertEquals(scope.footer, job.scopeFooter)
        assertTrue(job.scopeFooter.contains("Searched Book 1 and this book up to this point."))
        job.state = AskJob.State.Answered(AskAnswer(text = "A1", citations = emptyList(), notYetRevealed = false))

        val follow = AskJob(following = job, question = "Q2")
        assertEquals(scope.footer, follow.scopeFooter)
        val restored = follow.restoringLastExchange()
        assertEquals(scope.footer, restored?.scopeFooter)

        // What the engine actually searched replaces what was asked for: an
        // earlier book it had to drop is still named, as not searched.
        job.seriesScope = AskScope(current = scope.current, missingNumbers = listOf(1))
        assertEquals(false, job.seriesScope?.isSeries)
        assertTrue(job.scopeFooter.contains("Book 1 wasn't searched."))

        // And a question the phone's own model answered has only its boundary's.
        job.seriesScope = null
        assertEquals(boundary.footer, job.scopeFooter)
    }

    private val gpt = ProviderModel(id = "gpt-6.2-sol", displayName = "GPT-6.2 Sol", contextSize = 1_050_000, supportsEffort = true)

    /**
     * The coordinator leaves the earlier books out for the phone's own model
     * and takes them for a reader's provider. Swift's test goes on to Apple's
     * servers falling back to the device, which Android has neither of.
     */
    @Test
    fun coordinatorRespectsOnDeviceExclusion() {
        val device = ScriptedAnswerModel(listOf(ScriptedAnswerModel.Turn.answer("Alice followed a white rabbit.\nSources: 1")))
        val scripted = ScriptedAnswerModel(
            listOf(ScriptedAnswerModel.Turn.answer("Alice followed a white rabbit.\nSources: 1")),
            contextSize = 200_000,
            runsItsOwnToolLoop = true,
        )
        AskHarness(
            model = device,
            platform = CountingPlatform(model = device),
            keyStore = TestTokens(),
            providers = mapOf(ProviderKind.OPENAI to scripted, ProviderKind.ANTHROPIC to ScriptedAnswerModel()),
        ).use { harness ->
            harness.run {
                val source = source()
                val boundary = boundary()
                val scope = AskScope(
                    current = AskScope.Volume(source, boundary, bookNumber = 2),
                    earlier = listOf(AskScope.Volume.earlier(earlierSource(), bookNumber = 1)),
                )

                val deviceJob = coordinator.ask("What did Alice follow?", source, boundary, AskAnswerer.DEVICE, seriesScope = scope)!!
                deviceJob.task?.join()
                assertNull(deviceJob.seriesScope)
                assertEquals(boundary.footer, deviceJob.scopeFooter)

                // With a provider the series is asked, and the footer says which books were searched.
                assertTrue(coordinator.registerKey(ProviderKind.OPENAI, "sk-test-1", gpt))
                val providerJob = coordinator.ask("What did Alice follow?", source, boundary, AskAnswerer.OPENAI, seriesScope = scope)!!
                providerJob.task?.join()
                assertNotNull("${providerJob.state}", providerJob.seriesScope)
                assertTrue(providerJob.scopeFooter, providerJob.scopeFooter.contains("Book 1"))

                // A scope with no earlier volume in it is one book's question, whoever answers.
                coordinator.discard(source.bookUuid)
                val alone = coordinator.ask(
                    "What did Alice follow?", source, boundary, AskAnswerer.OPENAI,
                    seriesScope = AskScope(AskScope.Volume(source, boundary, bookNumber = 2)),
                )!!
                assertNull(alone.seriesScope)
                alone.task?.cancel()
            }
        }
    }

    /** The ebook is what is fetched wherever the server has one, the read-along only where it has not; a local book never; and the sizes are summed. */
    @Test
    fun seriesDownloadPlanSelectionAndTotals() {
        val b1 = seriesBook("b1", position = 1.0, ebookSize = 1_000_000, readaloudSize = 600_000_000)
        val b2 = seriesBook("b2", position = 2.0, ebookSize = null, readaloudSize = 500_000_000)
        val b3 = seriesBook("b3", position = 3.0, ebookSize = 2_500_000, readaloudSize = 700_000_000)
        val b4 = seriesBook("b4", position = 4.0, ebookSize = 3_000_000, readaloudSize = 800_000_000)

        val earlier = SeriesGroup.earlierBooks(b4, listOf(b1, b2, b3, b4)) { null }
        assertTrue(earlier.usable.isEmpty())
        assertEquals(listOf(1, 2, 3), earlier.missing)
        assertEquals(listOf("b1", "b2", "b3"), earlier.missingBooks.map { it.book.uuid })

        val items = earlier.missingBooks.mapNotNull(AskSeriesResolution::downloadItem)
        assertEquals(listOf("b1", "b2", "b3"), items.map { it.book.uuid })
        assertEquals(
            listOf(BookContentService.Format.EBOOK, BookContentService.Format.READALOUD, BookContentService.Format.EBOOK),
            items.map { it.format },
        )
        // Each job is its own book's, in its own edition: the second, the one with no ebook, most of all.
        assertEquals(DownloadManager.Job("b2", BookContentService.Format.READALOUD), items[1].job)
        assertEquals(DownloadManager.Job("b3", BookContentService.Format.EBOOK), items[2].job)

        val resolution = AskSeriesResolution(
            currentNumber = earlier.currentNumber,
            usable = emptyList(),
            missingNumbers = earlier.missing,
            downloadableMissing = items,
        )
        assertTrue(resolution.isEmpty)
        assertFalse(resolution.downloadableMissing.isEmpty())
        assertEquals(1_000_000L + 500_000_000L + 2_500_000L, resolution.downloadableTotalBytes)
        assertNotNull(resolution.downloadableSizeText)

        // The caption leaves the missing book to the card when the card is saying it.
        val partialCaption = AskSeriesResolution(currentNumber = 3, usable = listOf(SeriesGroup.EarlierBooks.Entry(b1, 1, File("/tmp/b1.epub"))), missingNumbers = listOf(2))
        assertTrue(partialCaption.scopeCaption(omittingMissing = false).contains("Book 2 isn’t downloaded."))
        assertFalse(partialCaption.scopeCaption(omittingMissing = true).contains("isn’t downloaded"))

        // One book that does not say its size and there is no total, so the figure shown is never too small.
        val unknownSize = AskSeriesResolution.DownloadItem(b3, 3, BookContentService.Format.EBOOK, fileSize = null)
        val partialUnknown = AskSeriesResolution(
            currentNumber = 4, usable = emptyList(), missingNumbers = listOf(1, 3),
            downloadableMissing = listOf(items[0], unknownSize),
        )
        assertNull(partialUnknown.downloadableTotalBytes)

        // A book of the reader's own is never offered as a download.
        val localBook = Book.local(
            uuid = "loc1",
            metadata = LocalBookMetadata(title = "Local Book 1", language = "en"),
            narrationDuration = null,
            copy = LocalCopy(fileName = "book.epub", fingerprint = "ab".repeat(32), byteCount = 1_000_000, importedAt = Instant.now(), hasCover = false),
        )
        assertNull(AskSeriesResolution.downloadItem(SeriesGroup.EarlierBooks.MissingEntry(localBook, 1)))
    }

    /** The missing books are sorted into pending, in flight, failed and refused, and the card is worded from that. */
    @Test
    fun seriesDownloadStatusAndCardPhase() {
        val books = listOf(
            seriesBook("b1", position = 1.0, ebookSize = 1_000_000),
            seriesBook("b2", position = 2.0, ebookSize = 3_000_000),
            seriesBook("b3", position = 3.0, ebookSize = 2_000_000),
        )
        val items = books.mapIndexed { index, book -> item(book, index + 1) }
        val resolution = AskSeriesResolution(currentNumber = 4, usable = emptyList(), missingNumbers = listOf(1, 2, 3), downloadableMissing = items)
        var states = mapOf<DownloadManager.Job, DownloadManager.State>()
        var refusals = mapOf<DownloadManager.Job, String>()
        fun status() = resolution.downloadStatus(state = { states[it] }, refusal = { refusals[it] })

        // Nothing started: every missing book is on offer, and nothing is under way.
        val idle = status()
        assertEquals(items, idle.pending)
        assertTrue(idle.active.isEmpty() && idle.failed.isEmpty() && idle.refusal == null)
        assertFalse(idle.isUnderWay)
        assertTrue(idle.coversAllMissing)
        assertNull(idle.fraction)
        val size = checkNotNull(resolution.downloadableSizeText)
        assertEquals(
            AskSeriesDownloadPhase.Offer(
                title = AskAICopy.SERIES_DOWNLOAD_ALL_TITLE,
                detail = "Books 1–3 · $size",
                a11yLabel = "${AskAICopy.seriesDownloadAll("Books 1–3")}, $size",
            ),
            resolution.downloadCardPhase(idle, allMissing = true),
        )
        assertEquals(
            AskSeriesDownloadPhase.Offer(
                title = AskAICopy.seriesDownloadPartialTitle("Books 1–3"),
                detail = "${AskAICopy.SERIES_DOWNLOAD_NOT_DOWNLOADED} · $size",
                a11yLabel = "${AskAICopy.seriesDownloadPartial("Books 1–3", count = 3)}, $size",
            ),
            resolution.downloadCardPhase(idle, allMissing = false),
        )

        // One landed, one transferring, one waiting its turn: the finished book
        // is no longer offered, and the fraction is bytes over bytes.
        states = mapOf(
            items[0].job to DownloadManager.State.Finished,
            items[1].job to DownloadManager.State.Downloading(fractionCompleted = 0.5, bytesWritten = 1_500_000, totalBytes = 3_000_000),
            items[2].job to DownloadManager.State.Queued,
        )
        val flying = status()
        assertEquals(listOf(2, 3), flying.pending.map { it.number })
        assertEquals(listOf(2, 3), flying.active.map { it.number })
        assertTrue(flying.isUnderWay)
        assertFalse(flying.coversAllMissing)
        assertEquals(0.3, flying.fraction!!, 1e-9)
        assertEquals(
            AskSeriesDownloadPhase.Downloading(
                title = AskAICopy.seriesDownloading("Books 2–3"),
                detail = AskAICopy.SERIES_DOWNLOADING_DETAIL,
                fraction = flying.fraction,
            ),
            resolution.downloadCardPhase(flying, allMissing = true),
        )

        // A failure and a refusal: neither is in flight, both keep the card up,
        // and a refused book is not also counted as failed.
        states = mapOf(items[0].job to DownloadManager.State.Failed("No space left."), items[1].job to DownloadManager.State.Failed("Stale"))
        refusals = mapOf(items[1].job to "Downloads wait for Wi-Fi.")
        val stuck = status()
        assertEquals(items, stuck.pending)
        assertTrue(stuck.active.isEmpty())
        assertEquals(listOf(AskSeriesResolution.DownloadStatus.Failure(items[0], "No space left.")), stuck.failed)
        assertEquals("Downloads wait for Wi-Fi.", stuck.refusal)
        assertTrue(stuck.isUnderWay)
        assertNull(stuck.fraction)
        assertEquals(
            AskSeriesDownloadPhase.Failed(title = AskAICopy.seriesDownloadFailed("Book 1"), reason = "No space left."),
            resolution.downloadCardPhase(stuck, allMissing = true),
        )

        // A book of unknown size waiting its turn: no honest fraction to show.
        val unsized = AskSeriesResolution.DownloadItem(books[2], 3, BookContentService.Format.EBOOK, fileSize = null)
        val partlySized = AskSeriesResolution(
            currentNumber = 4, usable = emptyList(), missingNumbers = listOf(1, 2, 3),
            downloadableMissing = listOf(items[1], unsized),
        )
        states = mapOf(
            items[1].job to DownloadManager.State.Downloading(fractionCompleted = 0.5, bytesWritten = 1_500_000, totalBytes = 3_000_000),
            unsized.job to DownloadManager.State.Queued,
        )
        refusals = emptyMap()
        val unknown = partlySized.downloadStatus(state = { states[it] }, refusal = { refusals[it] })
        assertEquals(2, unknown.active.size)
        assertNull(unknown.fraction)
        assertFalse(unknown.coversAllMissing)
    }

    /** The offer closed for one book stays closed for it, and for no other. */
    @Test
    fun seriesDownloadDismissalPersistsPerBook() {
        val defaults = InMemoryKeyValueStore()
        val settings = PlaybackSettings(defaults, SignOutCentre())
        assertFalse(settings.isSeriesDownloadDismissed("book-3"))
        assertFalse(settings.isSeriesDownloadDismissed("book-4"))

        settings.dismissSeriesDownload("book-3")
        assertTrue(settings.isSeriesDownloadDismissed("book-3"))
        assertFalse(settings.isSeriesDownloadDismissed("book-4"))

        val reloaded = PlaybackSettings(defaults, SignOutCentre())
        assertTrue(reloaded.isSeriesDownloadDismissed("book-3"))
        assertFalse(reloaded.isSeriesDownloadDismissed("book-4"))
        assertEquals("issa.ask.seriesDownloadDismissed", PlaybackSettings.ASK_SERIES_DOWNLOAD_DISMISSED_KEY)
        settings.close()
        reloaded.close()
    }

    // The downloads themselves

    private val ebookBytes: ByteArray by lazy { Fixtures.ask("alice.epub").readBytes() }
    private val readalongBytes: ByteArray by lazy { Fixtures.epub("readalong.epub").readBytes() }

    /** An app signed in to a server that answers nothing, with a download manager whose transfers the test finishes. */
    private class Library(
        val app: AppModel,
        val manager: DownloadManager,
        val server: StubServer,
        val session: com.benjaminissa.issareader.core.Session,
        val backends: MutableList<HeldTransfers>,
        val scratch: File,
        val scope: CoroutineScope,
    ) {
        /** Every address a transfer was started for, in order. */
        val requested = ArrayList<String>()
        private val answered = HashSet<HeldTransfer>()

        /**
         * Answers every transfer that is waiting, as the server would: the
         * edition its address asks for, or nothing when [answering] is false.
         */
        fun serve(ebook: ByteArray, readalong: ByteArray, answering: Boolean = true) {
            for (transfer in backends.flatMap { it.started }) {
                if (transfer.state != HeldTransfer.State.RUNNING || !answered.add(transfer)) continue
                val address = transfer.request?.url?.toString().orEmpty()
                requested += address
                if (!answering) continue
                val bytes = when {
                    "format=ebook" in address -> ebook
                    "format=readaloud" in address -> readalong
                    else -> continue
                }
                transfer.finish(File(scratch, UUID.randomUUID().toString()).apply { writeBytes(bytes) })
            }
        }

        /** Ends every transfer that is waiting as a phone with no connection ends one. */
        fun failOffline() {
            for (transfer in backends.flatMap { it.started }) {
                if (transfer.state != HeldTransfer.State.RUNNING || !answered.add(transfer)) continue
                requested += transfer.request?.url?.toString().orEmpty()
                transfer.fail("The Internet connection appears to be offline.")
            }
        }

        fun tearDown() {
            manager.stop()
            server.close()
            scratch.deleteRecursively()
            scope.close()
        }
    }

    private fun library(scope: CoroutineScope): Library {
        val server = StubServer { Answer(404, "{}") }
        val tokens = TestTokens()
        val app = testApp(scope, keychain = tokens)
        val session = server.session(storing = "e2e-token", keychain = tokens)
        app.session = session
        app.serverAddress = server.url.toString()
        app.meteredNetworkOverride = false
        val scratch = temporaryDirectory("issa-series-e2e")
        val backends = ArrayList<HeldTransfers>()
        val directory = BookContentService.defaultDirectory()
        val manager = DownloadManager(
            baseUrl = server.url,
            tokens = session.tokenProvider,
            preferences = SharedFixtures.scratchDefaults(),
            fenceStore = null,
            dispatcher = TestMain.dispatcher,
            destinationFor = { job -> BookContentService.localUrl(directory, job.bookUuid, job.format) },
            makeBackend = { events -> HeldTransfers(events, scope).also(backends::add) },
        )
        manager.wifiOnly = false
        manager.onFinished = { app.refreshDownloadedSet() }
        app.useDownloads(manager)
        return Library(app, manager, server, session, backends, scratch, scope)
    }

    private fun threeBooks(): Triple<Book, Book, Book> {
        val suffix = UUID.randomUUID().toString().lowercase()
        fun book(number: Int) = seriesBook(
            "e2e-b$number-$suffix", seriesUuid = "e2e-s-$suffix", position = number.toDouble(),
            ebookSize = ebookBytes.size.toLong(), readaloudSize = readalongBytes.size.toLong(),
        )
        return Triple(book(1), book(2), book(3))
    }

    /**
     * End to end: the small ebooks of the earlier books are downloaded for
     * Series Ask, and then one of them opened to read opens as that ebook,
     * with its read-along one download away in the reader.
     */
    @Test
    fun endToEndSeriesEbookDownloadThenReadalongFromTheReader() = mainTest {
        val library = library(testScope())
        try {
            val app = library.app
            val (b1, b2, b3) = threeBooks()
            val directory = BookContentService.defaultDirectory()
            directory.mkdirs()
            BookContentService.localUrl(directory, b3.uuid, BookContentService.Format.READALOUD).writeBytes(readalongBytes)
            app.books = listOf(b1, b2, b3)
            app.rebuildDerived()
            app.refreshDownloadedSet()

            // 1. Only Book 3 is on the phone: nothing to search yet, and the small ebooks of Books 1 and 2 on offer.
            val before = AskSeriesResolution.resolve(b3, app, local = null)
            assertTrue(before.isEmpty)
            assertEquals(listOf(b1.uuid, b2.uuid), before.downloadableMissing.map { it.book.uuid })
            assertEquals(listOf(BookContentService.Format.EBOOK, BookContentService.Format.EBOOK), before.downloadableMissing.map { it.format })
            assertEquals(ebookBytes.size * 2L, before.downloadableTotalBytes)

            // 2. Books 1 and 2 downloaded as the sheet's button downloads them: the ebook and nothing else.
            for (item in before.downloadableMissing) assertTrue(app.download(item.book, item.format))
            val ebooksLanded = waitUntil(15.seconds) {
                library.serve(ebookBytes, readalongBytes)
                app.isDownloaded(b1, BookContentService.Format.EBOOK) && app.isDownloaded(b2, BookContentService.Format.EBOOK)
            }
            assertTrue("both ebooks should finish downloading: ${library.manager.states.value} ${app.downloadRefusals}", ebooksLanded)
            assertFalse("Ask's download must not pull the read-along", app.isDownloaded(b1, BookContentService.Format.READALOUD))
            assertFalse("Ask's download must not pull the read-along", app.isDownloaded(b2, BookContentService.Format.READALOUD))
            assertEquals(2, library.requested.size)
            assertTrue("only ebooks should be asked for: ${library.requested}", library.requested.all { "format=ebook" in it })
            // Each for its own book: the second as much as the first.
            assertTrue(library.requested.any { b1.uuid in it } && library.requested.any { b2.uuid in it })

            // 3. Series Ask sees Books 1 and 2 at once, and offers "Ask Books 1–3".
            val afterEbooks = AskSeriesResolution.resolve(b3, app, local = null)
            assertFalse(afterEbooks.isEmpty)
            assertTrue(afterEbooks.downloadableMissing.isEmpty())
            assertEquals("Ask Books 1–3", afterEbooks.buttonTitle)
            val b1Ebook = BookContentService.localUrl(directory, b1.uuid, BookContentService.Format.EBOOK)
            val b2Ebook = BookContentService.localUrl(directory, b2.uuid, BookContentService.Format.EBOOK)
            val b1Readalong = BookContentService.localUrl(directory, b1.uuid, BookContentService.Format.READALOUD)
            assertEquals(listOf(b1Ebook, b2Ebook), afterEbooks.usable.map { it.fileUrl })
            val openedEbooks = afterEbooks.openVolumes()
            assertTrue(openedEbooks.failedNumbers.isEmpty())
            assertEquals(listOf(b1.uuid, b2.uuid), openedEbooks.volumes.map { it.bookUuid })

            // 4. Book 1 opened to read: the ebook that is on the phone is what opens, and nothing is
            //    fetched (1.11.0 build 79: what is on the device comes first). Until then this open
            //    went by the server's word and downloaded the whole read-along.
            assertEquals(BookContentService.Format.EBOOK, app.readingFormat(b1))
            val reader = ReaderModel(b1, library.session, testServices(library.scope))
            reader.downloadHost = app
            val opening = library.scope.launch { reader.open(PageSize(390.0, 700.0)) }
            assertTrue(
                "Book 1 should open: ${reader.phase}",
                waitUntil(30.seconds) {
                    library.serve(ebookBytes, readalongBytes)
                    opening.isCompleted
                },
            )
            assertEquals(ReaderModel.Phase.Ready, reader.phase)
            assertEquals("opening Book 1 should open the ebook on the phone", b1Ebook, reader.fileUrl)
            assertEquals(BookContentService.Format.EBOOK, reader.openedFormat)
            assertNull("an ebook has no narration", reader.timeline)
            assertTrue(
                "opening a downloaded ebook must not fetch the read-along: ${library.requested}",
                library.requested.none { "format=readaloud" in it },
            )
            assertEquals("opening a downloaded ebook asked the server for something: ${library.requested}", 2, library.requested.size)
            assertEquals(
                "the reader should offer the read-along it did not fetch",
                ReadAlongOffer.Available(readalongBytes.size.toLong()), reader.readAlongOffer,
            )

            // 5. The reader's own row downloads it, and the book then opens as its read-along.
            reader.downloadReadAlong()
            assertTrue(
                "the read-along asked for in the reader should arrive: ${library.manager.states.value} ${app.downloadRefusals}",
                waitUntil(15.seconds) {
                    library.serve(ebookBytes, readalongBytes)
                    app.isDownloaded(b1, BookContentService.Format.READALOUD)
                },
            )
            assertTrue("the small ebook stays beside the read-along until it is removed", app.isDownloaded(b1, BookContentService.Format.EBOOK))
            // Book 1's, and nobody else's: the row acts on the book it is in.
            val readalongsAsked = library.requested.filter { "format=readaloud" in it }
            assertEquals("the reader's download must ask the server for one read-along: ${library.requested}", 1, readalongsAsked.size)
            assertTrue("and for Book 1's: $readalongsAsked", b1.uuid in readalongsAsked.single())
            assertFalse(app.isDownloaded(b2, BookContentService.Format.READALOUD))

            assertEquals(BookContentService.Format.READALOUD, app.readingFormat(b1))
            val reopened = ReaderModel(b1, library.session, testServices(library.scope))
            reopened.downloadHost = app
            val reopening = library.scope.launch { reopened.open(PageSize(390.0, 700.0)) }
            assertTrue(
                "Book 1 should open again: ${reopened.phase}",
                waitUntil(30.seconds) {
                    library.serve(ebookBytes, readalongBytes)
                    reopening.isCompleted
                },
            )
            assertEquals(ReaderModel.Phase.Ready, reopened.phase)
            assertEquals("with the read-along on the phone, it is what opens", b1Readalong, reopened.fileUrl)
            assertEquals(BookContentService.Format.READALOUD, reopened.openedFormat)
            assertNotNull("the read-along's narration came with it", reopened.timeline)
            reopened.readalong?.player?.pause()

            // 6. Series Ask on Book 3 now reads Book 1 from the read-along that has arrived.
            val afterUpgrade = AskSeriesResolution.resolve(b3, app, local = null)
            assertEquals("Ask Books 1–3", afterUpgrade.buttonTitle)
            assertEquals(b1Readalong, afterUpgrade.usable.first().fileUrl)
            assertEquals(b2Ebook, afterUpgrade.usable[1].fileUrl)
            assertTrue(afterUpgrade.openVolumes().failedNumbers.isEmpty())
        } finally {
            library.tearDown()
        }
    }

    // Android's own

    /**
     * The other side of that open, with no connection. An ebook that is on
     * the phone is opened without the server being asked for anything (since
     * build 79, what is on the device comes first), so what is left for the
     * fallback is the open that had already set out for the read-along when
     * the ebook arrived: Series Ask's download of an earlier book landing
     * while its read-along is still on its way. That read-along cannot be
     * fetched, and the ebook is opened in its place — for a failure, and
     * never for the reader's own cancel.
     */
    @Test
    fun `a read-along that cannot be fetched opens the ebook that reached the phone meanwhile, and a cancelled one opens nothing`() = mainTest {
        val library = library(testScope())
        try {
            val app = library.app
            val (b1, b2, b3) = threeBooks()
            val directory = BookContentService.defaultDirectory()
            directory.mkdirs()
            app.books = listOf(b1, b2, b3)
            app.rebuildDerived()
            app.refreshDownloadedSet()

            /** A book's ebook reaching the phone, as Series Ask's download of it does. */
            fun ebookArrives(book: Book): File {
                val file = BookContentService.localUrl(directory, book.uuid, BookContentService.Format.EBOOK).apply { writeBytes(ebookBytes) }
                app.refreshDownloadedSet()
                return file
            }

            /** Whether this book's read-along is being fetched: its own, by its address. */
            fun fetchingReadalong(book: Book): Boolean = library.backends.flatMap { it.started }.any {
                val address = it.request?.url?.toString().orEmpty()
                it.state == HeldTransfer.State.RUNNING && book.uuid in address && "format=readaloud" in address
            }

            // Nothing of the second book is on the phone: its read-along is what Read sets out for.
            assertEquals(BookContentService.Format.READALOUD, app.readingFormat(b2))
            val reader = ReaderModel(b2, library.session, testServices(library.scope))
            reader.downloadHost = app
            val opening = library.scope.launch { reader.open(PageSize(390.0, 700.0)) }
            val job = DownloadManager.Job(b2.uuid, BookContentService.Format.READALOUD)
            assertTrue("the open never asked for the read-along: ${reader.phase}", waitUntil(15.seconds) { fetchingReadalong(b2) })
            // The second book of the three: the one whose ebook arrives while it waits.
            val ebook = ebookArrives(b2)

            // The download fails as one does offline.
            assertTrue(
                waitUntil(15.seconds) {
                    library.failOffline()
                    opening.isCompleted
                },
            )
            assertEquals("the ebook should open in the read-along's place: ${reader.phase}", ReaderModel.Phase.Ready, reader.phase)
            assertEquals(ebook, reader.fileUrl)
            assertEquals("the edition open is the one that opened, not the one asked for", BookContentService.Format.EBOOK, reader.openedFormat)
            assertNull("an ebook has no narration", reader.timeline)
            assertTrue(library.manager.state(job) is DownloadManager.State.Failed)
            // And from inside that ebook the read-along that would not come can be asked for again.
            assertTrue("${reader.readAlongOffer}", reader.readAlongOffer is ReadAlongOffer.Failed)
            assertEquals(ReadAlongOffer.Intent.DOWNLOAD, reader.readAlongOffer.intent)

            // With its ebook on the phone, the same book now opens without the server being asked at all.
            assertEquals(BookContentService.Format.EBOOK, app.readingFormat(b2))
            val asked = library.backends.sumOf { it.started.size }
            val again = ReaderModel(b2, library.session, testServices(library.scope))
            again.downloadHost = app
            val openingAgain = library.scope.launch { again.open(PageSize(390.0, 700.0)) }
            assertTrue(
                waitUntil(15.seconds) {
                    library.failOffline()
                    openingAgain.isCompleted
                },
            )
            assertEquals(ReaderModel.Phase.Ready, again.phase)
            assertEquals(ebook, again.fileUrl)
            assertEquals("an ebook on the phone was opened by asking the server first", asked, library.backends.sumOf { it.started.size })

            // The first book has no ebook here: the same failure is a failure.
            val bare = ReaderModel(b1, library.session, testServices(library.scope))
            bare.downloadHost = app
            val bareOpening = library.scope.launch { bare.open(PageSize(390.0, 700.0)) }
            assertTrue(
                waitUntil(15.seconds) {
                    library.failOffline()
                    bareOpening.isCompleted
                },
            )
            assertTrue("${bare.phase}", bare.phase is ReaderModel.Phase.Failed)

            // And the reader's own cancel of the read-along opens nothing, ebook or no: the
            // third book's, whose ebook arrives while its read-along is still being fetched.
            val cancelled = ReaderModel(b3, library.session, testServices(library.scope))
            cancelled.downloadHost = app
            val cancelledOpening = library.scope.launch { cancelled.open(PageSize(390.0, 700.0)) }
            assertTrue(waitUntil(15.seconds) { fetchingReadalong(b3) })
            ebookArrives(b3)
            cancelled.cancelDownload()
            assertTrue(waitUntil(15.seconds) { cancelledOpening.isCompleted })
            assertTrue("a cancelled download opened ${cancelled.fileUrl}: ${cancelled.phase}", cancelled.phase is ReaderModel.Phase.Failed)
            assertNull(cancelled.fileUrl)
        } finally {
            library.tearDown()
        }
    }

    /** What decides the failure above is the sentence the wait fails with, and nothing else of it. */
    @Test
    fun `the reader's cancel is told from a failure by its own sentence`() {
        assertEquals("Download cancelled.", AppModel.DOWNLOAD_CANCELLED)
        assertEquals(AppModel.DOWNLOAD_CANCELLED, StorytellerError.Download(AppModel.DOWNLOAD_CANCELLED).reason)
    }

    @Test
    fun `the card has a place only for a reader who may download, asking a provider, with something left to fetch`() {
        val books = listOf(seriesBook("b1", position = 1.0, ebookSize = 1_000_000), seriesBook("b2", position = 2.0, ebookSize = 3_000_000))
        val items = books.mapIndexed { index, book -> item(book, index + 1) }
        val resolution = AskSeriesResolution(currentNumber = 3, usable = emptyList(), missingNumbers = listOf(1, 2), downloadableMissing = items)
        var states = mapOf<DownloadManager.Job, DownloadManager.State>()
        var refusals = mapOf<DownloadManager.Job, String>()
        fun offered(
            askEnabled: Boolean = true, deviceChosen: Boolean = false, mayDownload: Boolean = true, isOnline: Boolean = true, dismissed: Boolean = false,
        ) = resolution.offeredDownloads(askEnabled, deviceChosen, mayDownload, isOnline, dismissed, { states[it] }, { refusals[it] })

        assertEquals(items, offered()?.pending)
        assertNull("Ask is off", offered(askEnabled = false))
        assertNull("the phone's own model answers about one book", offered(deviceChosen = true))
        assertNull("signed out, or not allowed to download", offered(mayDownload = false))
        assertNull("nothing can be fetched offline", offered(isOnline = false))
        assertNull("the reader closed the offer", offered(dismissed = true))

        // Something under way is shown whatever was dismissed, and offline: the second book's, here.
        states = mapOf(items[1].job to DownloadManager.State.Queued)
        assertEquals(listOf(2), offered(dismissed = true, isOnline = false)?.active?.map { it.number })
        states = mapOf(items[1].job to DownloadManager.State.Failed("No space left."))
        assertEquals(listOf(items[1]), offered(dismissed = true)?.failed?.map { it.item })
        states = emptyMap()
        refusals = mapOf(items[1].job to "Waiting for Wi-Fi to download this.")
        assertEquals("Waiting for Wi-Fi to download this.", offered(dismissed = true)?.refusal)

        // Everything landed: nothing left to offer.
        refusals = emptyMap()
        states = items.associate { it.job to DownloadManager.State.Finished }
        assertNull(offered())
    }

    private fun excerpt(bookUuid: String, spine: Int = 2) = AskSource(
        ordinal = 1,
        passage = Passage(spineIndex = spine, ordinal = 1, start = 0, end = 10, words = 2, text = "An excerpt.", bookUuid = bookUuid),
    )

    @Test
    fun `an excerpt's heading names its book in a series, and only the open book's can be opened`() {
        val current = source("open-book")
        val earlier = earlierSource("earlier-book")
        val boundary = boundary()
        val series = AskScope(
            current = AskScope.Volume(current, boundary, bookNumber = 2),
            earlier = listOf(AskScope.Volume.earlier(earlier, bookNumber = 1)),
        )
        val chapter: (AskSource) -> String? = { "Chapter I" }

        // One book: the chapter's name as it always was, and every excerpt opens.
        assertEquals("Chapter I", AskSeriesResolution.sourceHeading(excerpt("open-book"), null, chapter))
        assertEquals("Chapter I", AskSeriesResolution.sourceHeading(excerpt(""), AskScope(AskScope.Volume(current, boundary)), chapter))
        assertTrue(AskSourcePlace.canOpen(excerpt(""), null, "open-book"))
        assertTrue(AskSourcePlace.canOpen(excerpt("open-book"), null, "open-book"))
        assertFalse(AskSourcePlace.canOpen(excerpt("another-book"), null, "open-book"))

        // A series: each excerpt says which book it is from.
        assertEquals("This book · Chapter I", AskSeriesResolution.sourceHeading(excerpt("open-book"), series, chapter))
        assertEquals("This book", AskSeriesResolution.sourceHeading(excerpt("open-book"), series) { " " })
        val earlierHeading = AskSeriesResolution.sourceHeading(excerpt("earlier-book", spine = 0), series, chapter)
        val earlierChapter = AskSeriesResolution.chapterTitle(earlier.epubPackage, 0)
        assertEquals(if (earlierChapter.isNullOrBlank()) "Book 1 · Section 1" else "Book 1 · $earlierChapter", earlierHeading)
        assertEquals("Book 1 · Section 9000", AskSeriesResolution.sourceHeading(excerpt("earlier-book", spine = 8_999), series, chapter))
        assertEquals("Earlier book · Section 3", AskSeriesResolution.sourceHeading(excerpt("a-book-not-in-the-scope"), series, chapter))

        // And a tap never leaves the open book for an earlier one.
        assertTrue(AskSourcePlace.canOpen(excerpt("open-book"), series, "open-book"))
        assertFalse(AskSourcePlace.canOpen(excerpt("earlier-book"), series, "open-book"))
        assertFalse("an excerpt that names no book is not known to be this one's", AskSourcePlace.canOpen(excerpt(""), series, "open-book"))
    }

    @Test
    fun `an account leaving takes its books' dismissals and leaves the device's own`() {
        val defaults = InMemoryKeyValueStore()
        val centre = SignOutCentre()
        val settings = PlaybackSettings(defaults, centre)
        for (uuid in listOf("server-book-1", "local-book", "server-book-2")) settings.dismissSeriesDownload(uuid)
        centre.post(setOf("local-book"))
        assertEquals(listOf("local-book"), settings.askSeriesDownloadDismissed)
        assertEquals(listOf("local-book"), PlaybackSettings(defaults, SignOutCentre()).askSeriesDownloadDismissed)
        settings.close()
    }
}
