package com.benjaminissa.issareader.app.ask

import com.benjaminissa.issareader.app.TestEpub
import com.benjaminissa.issareader.app.TestTokens
import com.benjaminissa.issareader.app.ask.AskHarness.Companion.boundary
import com.benjaminissa.issareader.app.ask.AskHarness.Companion.source
import com.benjaminissa.issareader.ask.AskAnswer
import com.benjaminissa.issareader.ask.AskAnswerer
import com.benjaminissa.issareader.ask.AskAvailability
import com.benjaminissa.issareader.ask.AskEngine
import com.benjaminissa.issareader.ask.AskFailure
import com.benjaminissa.issareader.ask.AskIndexStore
import com.benjaminissa.issareader.ask.AskPhase
import com.benjaminissa.issareader.ask.BookSource
import com.benjaminissa.issareader.ask.EmbeddingMode
import com.benjaminissa.issareader.ask.EmbeddingModel
import com.benjaminissa.issareader.ask.ParatextPolicy
import com.benjaminissa.issareader.ask.ProviderKind
import com.benjaminissa.issareader.ask.ProviderModel
import com.benjaminissa.issareader.ask.ScriptedAnswerModel
import com.benjaminissa.issareader.ask.android.EmbeddingModelError
import com.benjaminissa.issareader.ask.android.EmbeddingModelState
import com.benjaminissa.issareader.testing.Fixtures
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.Executors
import kotlin.coroutines.EmptyCoroutineContext

/**
 * The optional search model, as the coordinator wires it: Swift's
 * `AskEmbeddingCoordinatorTests`, with what is Android's own — a download
 * that is work outside the coordinator, Data Saver, and a phone whose own
 * model may not be there at all.
 */
class AskEmbeddingCoordinatorTest {
    private val gpt = ProviderModel(id = "gpt-test", displayName = "GPT Test", contextSize = 1_000_000, supportsEffort = true)
    private val claude = ProviderModel(id = "claude-test", displayName = "Claude Test", contextSize = 200_000, supportsEffort = true)

    private fun harness(
        installed: Boolean = true,
        supported: Boolean = true,
        askEnabled: Boolean = true,
        availability: AskAvailability = AskAvailability.AVAILABLE,
        hasSystemService: Boolean = true,
        turns: List<ScriptedAnswerModel.Turn> = listOf(ScriptedAnswerModel.Turn.answer("Alice followed a white rabbit.\nSources: 1")),
        networkCost: NetworkCost = NetworkCost(),
        downloadActive: Boolean = false,
        embedder: EmbeddingModel = CountingEmbedder(),
    ): AskHarness {
        val device = ScriptedAnswerModel(turns)
        val model = FakeSearchModel(installed = installed, isSupported = supported, embedder = embedder)
        return AskHarness(
            askEnabled = askEnabled,
            model = device,
            platform = CountingPlatform(availability = availability, model = device).also { it.hasSystemService = hasSystemService },
            keyStore = TestTokens(),
            searchModel = model,
            downloads = FakeDownloads(model, active = downloadActive),
            networkCost = networkCost,
        )
    }

    private val AskHarness.embedder: CountingEmbedder get() = searchModel!!.embedder as CountingEmbedder

    /** Reads this phone's availability, as the app does coming forward: what makes Gemini Nano "ready". */
    private suspend fun AskHarness.checked() {
        coordinator.checkAvailability()?.join()
    }

    private suspend fun AskHarness.ask(answerer: AskAnswerer = AskAnswerer.DEVICE, uuid: String = "alice-uuid"): AskJob {
        val job = coordinator.ask("What did Alice follow?", source(uuid), boundary(), answerer)!!
        job.task?.join()
        return job
    }

    private suspend fun AskHarness.waitUntil(what: String, condition: suspend () -> Boolean) {
        val deadline = System.nanoTime() + 20_000_000_000
        while (!condition()) {
            check(System.nanoTime() < deadline) { "timed out waiting for $what" }
            delay(10)
        }
    }

    private suspend fun AskHarness.settled() {
        coordinator.searchModelStarting()?.join()
        coordinator.searchModelSettling()?.join()
        // The model's own word arrives through a collector, a turn later.
        delay(20)
    }

    // The two pure rules

    @Test
    fun `a book is indexed only with Ask switched on and something to answer with`() {
        assertTrue(AskCoordinator.indexesInBackground(askEnabled = true, deviceReady = true, hasProvider = false))
        assertTrue(AskCoordinator.indexesInBackground(askEnabled = true, deviceReady = false, hasProvider = true))
        assertFalse(AskCoordinator.indexesInBackground(askEnabled = false, deviceReady = true, hasProvider = true))
        assertFalse(AskCoordinator.indexesInBackground(askEnabled = true, deviceReady = false, hasProvider = false))
    }

    @Test
    fun `the row is offered where Ask can answer, and always while there is a model to remove`() {
        fun offered(askEnabled: Boolean, deviceReady: Boolean, hasProvider: Boolean, state: EmbeddingModelState, supported: Boolean = true) =
            AskCoordinator.offersSearchModelRow(supported, askEnabled, deviceReady, hasProvider, state)
        val absent = EmbeddingModelState.NotInstalled
        val failed = EmbeddingModelState.Failed("no")

        // Ask on and the phone ready, or a key registered where it is not.
        assertTrue(offered(askEnabled = true, deviceReady = true, hasProvider = false, state = absent))
        assertTrue(offered(askEnabled = true, deviceReady = false, hasProvider = true, state = absent))
        assertTrue(offered(askEnabled = true, deviceReady = true, hasProvider = false, state = failed))
        // Ask off, or on with nothing that could answer: not offered.
        assertFalse(offered(askEnabled = false, deviceReady = true, hasProvider = true, state = absent))
        assertFalse(offered(askEnabled = true, deviceReady = false, hasProvider = false, state = absent))
        assertFalse(offered(askEnabled = false, deviceReady = false, hasProvider = false, state = failed))
        // Installed or downloading stays, so turning Ask off never strands it.
        assertTrue(offered(askEnabled = false, deviceReady = false, hasProvider = false, state = EmbeddingModelState.Ready))
        assertTrue(offered(askEnabled = false, deviceReady = false, hasProvider = false, state = EmbeddingModelState.Downloading(0.4)))
        // Where the runtime cannot run there is nothing to download, with a key or without.
        for (state in listOf(absent, failed)) {
            assertFalse("$state", offered(askEnabled = true, deviceReady = true, hasProvider = true, state = state, supported = false))
            assertFalse("$state", offered(askEnabled = true, deviceReady = false, hasProvider = true, state = state, supported = false))
        }
        // But a model that is on such a device all the same keeps its row, so it can be removed.
        for (state in listOf(EmbeddingModelState.Ready, EmbeddingModelState.Downloading(0.4))) {
            assertTrue("$state", offered(askEnabled = true, deviceReady = false, hasProvider = true, state = state, supported = false))
            assertTrue("$state", offered(askEnabled = false, deviceReady = false, hasProvider = false, state = state, supported = false))
        }
    }

    /** Everything the row can say under "Try again": a sentence for a reader, with no file, path or runtime in it. */
    @Test
    fun `what the row says of a failure is plain prose`() {
        val sentences = listOf(
            EmbeddingModelError.ModelNotInstalled(), EmbeddingModelError.InsufficientStorage(), EmbeddingModelError.CorruptAsset(),
            EmbeddingModelError.ChecksumMismatch(), EmbeddingModelError.DownloadFailed(statusCode = 503), EmbeddingModelError.Offline(),
            EmbeddingModelError.InferenceFailed(),
        ).map { it.userFacingMessage } + SearchModelCopy.OFFLINE + SearchModelCopy.DATA_SAVER
        for (sentence in sentences) {
            assertTrue(sentence, sentence.endsWith("."))
            for (internal in listOf("/", ".litertlm", ".part", "LiteRT", "503", "sha", "SHA", "Exception")) {
                assertFalse("\"$internal\" in: $sentence", internal in sentence)
            }
        }
        assertEquals("the one sentence for no route, whichever side says it", EmbeddingModelError.Offline().userFacingMessage, SearchModelCopy.OFFLINE)
    }

    // Asking

    @Test
    fun `without a search model nothing about Ask changes`() = AskHarness().use { harness ->
        harness.run {
            checked()
            assertNull(coordinator.activeEmbedder)
            assertNull(coordinator.searchModelRow)
            assertFalse(coordinator.offersSearchModel)
            assertNull("no size to offer", coordinator.searchModelSize)
            val job = ask()
            assertTrue(job.state.isAnswered)
            // Nothing to download, cancel or remove, and none of it throws.
            coordinator.downloadSearchModel()
            coordinator.cancelSearchModelDownload()
            coordinator.removeSearchModel()
            coordinator.handleMemoryPressure()
        }
    }

    @Test
    fun `a model that is not installed is never asked for a vector`() = harness(installed = false).use { harness ->
        harness.run {
            checked()
            coordinator.registerKey(ProviderKind.OPENAI, "sk-test-1", gpt)
            assertNull(coordinator.activeEmbedder)
            assertTrue(ask(AskAnswerer.DEVICE).state.isAnswered)
            assertTrue(ask(AskAnswerer.OPENAI, uuid = "other-uuid").state.isAnswered)
            coordinator.readerShowing(source(), chapterIndex = 3)
            delay(200)

            assertEquals(0, embedder.queries.get())
            assertEquals(0, embedder.documents.get())
            assertFalse(searchModel!!.isResident)
        }
    }

    @Test
    fun `with the model ready a question to the phone's own model is found scenes by meaning`() = harness().use { harness ->
        harness.run {
            checked()
            assertSame(searchModel!!.embedder, coordinator.activeEmbedder)
            val job = ask()
            assertTrue(job.state.isAnswered)
            assertEquals("the question itself is embedded, once", 1, embedder.queries.get())
            assertTrue("what the reader has read was embedded for it", embedder.documents.get() > 0)
            assertEquals(1, model.received.size)
        }
    }

    /** OpenAI, the second provider: the one asked is the one that answers, and with the scenes. */
    @Test
    fun `with the model ready a question to the reader's provider is found scenes by meaning too`() = harness().use { harness ->
        harness.run {
            checked()
            coordinator.registerKey(ProviderKind.ANTHROPIC, "sk-ant-test-1", claude)
            coordinator.registerKey(ProviderKind.OPENAI, "sk-test-1", gpt)

            val job = ask(AskAnswerer.OPENAI)
            assertTrue(job.state.isAnswered)
            assertEquals(1, embedder.queries.get())
            assertTrue(embedder.documents.get() > 0)
            assertEquals(1, providers.getValue(ProviderKind.OPENAI).received.size)
            assertTrue("the question went to the provider that was not asked", providers.getValue(ProviderKind.ANTHROPIC).received.isEmpty())
            assertTrue("nor to the phone's model", model.received.isEmpty())
        }
    }

    @Test
    fun `the same question is asked the old way before the model is there, and with it after`() = harness(
        installed = false,
        turns = listOf(
            ScriptedAnswerModel.Turn.answer("Alice followed a white rabbit.\nSources: 1"),
            ScriptedAnswerModel.Turn.answer("Alice followed a white rabbit.\nSources: 1"),
        ),
    ).use { harness ->
        harness.run {
            checked()
            ask()
            assertEquals(0, embedder.queries.get())

            coordinator.downloadSearchModel()
            settled()
            downloads!!.succeed()
            settled()
            assertEquals(EmbeddingModelState.Ready, coordinator.searchModelState)
            assertNotNull(coordinator.activeEmbedder)

            ask()
            assertEquals(1, embedder.queries.get())
            assertEquals(2, model.received.size)
        }
    }

    @Test
    fun `a model installed where the runtime cannot run is never used, and is offered only to be removed`() = harness(supported = false).use { harness ->
        harness.run {
            checked()
            assertNull(coordinator.activeEmbedder)
            // The row is there, saying the model is not used, so its megabytes can be given back.
            assertEquals(SearchModelRow(EmbeddingModelState.Ready, "164.6 MB", usable = false), coordinator.searchModelRow)
            ask()
            assertEquals(0, embedder.queries.get())
            coordinator.downloadSearchModel()
            settled()
            assertEquals(0, downloads!!.starts.get())

            coordinator.removeSearchModel()
            settled()
            assertEquals(1, searchModel!!.removals.get())
            assertNull("and once it is gone there is nothing to offer", coordinator.searchModelRow)
        }
    }

    // Signing out

    @Test
    fun `signing out of the server takes the account's indexes and leaves the model`() = harness().use { harness ->
        harness.run {
            checked()
            val account = source("account-book")
            val own = source("device-book")
            coordinator.readerShowing(account, chapterIndex = 2)
            assertTrue(coordinator.isIndexingInBackground("account-book"))

            centre.post(setOf("another-device-book", "device-book"))
            delay(50)

            assertEquals("the model is one download for every server", 0, searchModel!!.removals.get())
            assertTrue(searchModel.installed)
            assertEquals(EmbeddingModelState.Ready, coordinator.searchModelState)
            assertNotNull(coordinator.activeEmbedder)
            assertFalse("the account's book is no longer indexed", coordinator.isIndexingInBackground("account-book"))

            // A book of the device's own, kept, is indexed as before.
            coordinator.readerShowing(own, chapterIndex = 2)
            centre.post(setOf("another-device-book", "device-book"))
            assertTrue(coordinator.isIndexingInBackground("device-book"))
        }
    }

    // Indexing the open book

    /**
     * A book with a cast list and a scholarly introduction (spines 1 and 2)
     * before five chapters, which "Skip intros and previews" leaves out.
     */
    private fun bookWithFrontMatter(): BookSource {
        val padding = "The long voyage across the quiet outer rim went on through the cold dark stars. ".repeat(12)
        val chapters = listOf(
            TestEpub.Chapter("s0", "Cover", "<p>Starfall</p>"),
            TestEpub.Chapter("s1", "List of Characters", "<p>Zephryx is the secret traitor revealed in the final chapter. Mira is the pilot.</p>"),
            TestEpub.Chapter("s2", "Introduction by Marcus Hale", "<p>When this novel was first published, readers were shocked that Zephryx destroys the station.</p>"),
        ) + (1..5).map { TestEpub.Chapter("c$it", "Chapter $it", "<p>Mira checked the docking clamps on deck $it at dawn. $padding</p>") }
        val file = java.io.File.createTempFile("frontmatter", ".epub").apply { deleteOnExit() }
        file.writeBytes(TestEpub.data(title = "Starfall", chapters = chapters, metadata = "<dc:creator>Elena Vance</dc:creator>"))
        return BookSource("frontmatter-book", file)
    }

    @Test
    fun `turning Skip intros and previews off embeds the spines it had left out`() = harness().use { harness ->
        harness.run {
            checked()
            coordinator.setSkipParatext(true)
            val book = bookWithFrontMatter()
            coordinator.readerShowing(book, chapterIndex = 7)
            // Everything the filter leaves in, embedded; the loop then has nothing left to do.
            waitUntil("the book, less its front matter, to be embedded") {
                val whole = coordinator.store.embeddingProgress(book.bookUuid, embedder.modelId)
                whole.total > 0 && whole.embedded == whole.total
            }
            coordinator.store.setParatextFilteringEnabled(false)
            val skipped = coordinator.store.embeddingProgress(book.bookUuid, embedder.modelId)
            coordinator.store.setParatextFilteringEnabled(true)
            assertTrue("the cast list and introduction were left out: $skipped", skipped.embedded < skipped.total)

            // Off: the formerly hidden spines are scheduled, and embedded.
            coordinator.setSkipParatext(false)
            waitUntil("the cast list and introduction to be embedded") {
                val whole = coordinator.store.embeddingProgress(book.bookUuid, embedder.modelId)
                whole.embedded == whole.total
            }
        }
    }

    /**
     * The look-ahead pass skips every front-matter spine, and a reader who
     * then stands in one — reading the introduction — is caught up on it by
     * the next catch-up pass: it is never skipped for good.
     */
    @Test
    fun `a front-matter spine the reader comes to is embedded when they stand in it`() = harness().use { harness ->
        harness.run {
            checked()
            coordinator.setSkipParatext(true)
            val book = bookWithFrontMatter()
            coordinator.readerShowing(book, chapterIndex = 0)
            waitUntil("look-ahead to finish, skipping the front matter") {
                val whole = coordinator.store.embeddingProgress(book.bookUuid, embedder.modelId)
                whole.total > 0 && whole.embedded == whole.total
            }
            assertTrue(
                "the introduction is not embedded yet",
                coordinator.store.embeddingProgress(book.bookUuid, embedder.modelId, upToSpine = 2).let { it.embedded < it.total },
            )
            // Into the introduction: it is the reader's chapter now, and is caught up.
            coordinator.readerShowing(book, chapterIndex = 2)
            waitUntil("the introduction the reader is in to be embedded") {
                val read = coordinator.store.embeddingProgress(book.bookUuid, embedder.modelId, upToSpine = 2)
                read.total > 0 && read.embedded == read.total
            }
        }
    }

    @Test
    fun `the book open in the reader is indexed up to the reader's chapter and then beyond`() = harness().use { harness ->
        harness.run {
            checked()
            val book = source()
            coordinator.readerShowing(book, chapterIndex = 2)
            assertTrue(coordinator.isIndexingInBackground(book.bookUuid))

            var readSpans = 0
            waitUntil("the chapters read to be embedded") {
                val read = coordinator.store.embeddingProgress(book.bookUuid, embedder.modelId, upToSpine = 2)
                readSpans = read.total
                read.total > 0 && read.embedded == read.total
            }
            // And the unread chapters after them, without being asked.
            waitUntil("the unread chapters to be begun") {
                coordinator.store.embeddingProgress(book.bookUuid, embedder.modelId).embedded > readSpans
            }
            assertEquals("indexing is not a question", 0, embedder.queries.get())
            assertEquals("and never a call to the phone's model", 0, platform.modelCalls)
        }
    }

    @Test
    fun `a book is not indexed with Ask off or nothing to answer, and is with both`() {
        // Ask switched off, the model installed.
        harness(askEnabled = false).use { harness ->
            harness.run {
                coordinator.readerShowing(source(), chapterIndex = 3)
                assertFalse(coordinator.isIndexingInBackground("alice-uuid"))
                delay(200)
                assertEquals(0, embedder.documents.get())
            }
        }
        // Ask on, and nothing that could answer: no Gemini Nano, no key.
        harness(availability = AskAvailability.MODEL_DOWNLOADING).use { harness ->
            harness.run {
                checked()
                coordinator.readerShowing(source(), chapterIndex = 3)
                assertFalse(coordinator.isIndexingInBackground("alice-uuid"))
                delay(200)
                assertEquals(0, embedder.documents.get())
            }
        }
        // Ask on and Gemini Nano ready.
        harness().use { harness ->
            harness.run {
                checked()
                coordinator.readerShowing(source(), chapterIndex = 3)
                assertTrue(coordinator.isIndexingInBackground("alice-uuid"))
                waitUntil("the first spans") { embedder.documents.get() > 0 }
            }
        }
        // A phone with no Gemini Nano at all, and a key: the key answers, so the book is indexed.
        harness(hasSystemService = false, askEnabled = false).use { harness ->
            harness.run {
                coordinator.registerKey(ProviderKind.OPENAI, "sk-test-1", gpt)
                coordinator.setEnabled(true)
                coordinator.readerShowing(source(), chapterIndex = 3)
                assertTrue(coordinator.isIndexingInBackground("alice-uuid"))
                waitUntil("the first spans") { embedder.documents.get() > 0 }
                assertEquals("indexing asked ML Kit for something", 0, platform.calls)
            }
        }
    }

    @Test
    fun `a book already open starts being indexed when the phone turns out to be ready`() = harness().use { harness ->
        harness.run {
            // Opened before the check has come back: not known to be ready yet.
            coordinator.readerShowing(source(), chapterIndex = 3)
            assertFalse(coordinator.isIndexingInBackground("alice-uuid"))
            checked()
            assertTrue(coordinator.isIndexingInBackground("alice-uuid"))
        }
    }

    @Test
    fun `switching Ask off stops the book being indexed, and on starts it again`() = harness().use { harness ->
        harness.run {
            checked()
            coordinator.readerShowing(source(), chapterIndex = 3)
            assertTrue(coordinator.isIndexingInBackground("alice-uuid"))

            coordinator.setEnabled(false)
            assertFalse(coordinator.isIndexingInBackground("alice-uuid"))

            coordinator.setEnabled(true)
            checked()
            assertTrue(coordinator.isIndexingInBackground("alice-uuid"))
        }
    }

    @Test
    fun `the last key going stops a book only a key could answer about, and the first one starts it`() =
        harness(hasSystemService = false, askEnabled = false).use { harness ->
            harness.run {
                coordinator.registerKey(ProviderKind.ANTHROPIC, "sk-ant-test-1", claude)
                coordinator.registerKey(ProviderKind.OPENAI, "sk-test-1", gpt)
                coordinator.setEnabled(true)
                coordinator.readerShowing(source(), chapterIndex = 3)
                assertTrue(coordinator.isIndexingInBackground("alice-uuid"))

                // One of two: something can still answer.
                coordinator.removeKey(ProviderKind.ANTHROPIC)
                assertTrue(coordinator.isIndexingInBackground("alice-uuid"))
                coordinator.removeKey(ProviderKind.OPENAI)
                assertFalse(coordinator.isIndexingInBackground("alice-uuid"))
            }
        }

    @Test
    fun `leaving a book stops that book, and no other`() = harness().use { harness ->
        harness.run {
            checked()
            coordinator.readerShowing(source("third-book"), chapterIndex = 3)

            coordinator.readerClosed("first-book")
            coordinator.readerClosed("second-book")
            assertTrue(coordinator.isIndexingInBackground("third-book"))

            coordinator.readerClosed("third-book")
            assertFalse(coordinator.isIndexingInBackground("third-book"))
            // And it does not come back when the phone is next asked about.
            checked()
            coordinator.appDidBecomeActive()
            assertFalse(coordinator.isIndexingInBackground("third-book"))
        }
    }

    @Test
    fun `a download deleted stops its book being indexed`() = harness().use { harness ->
        harness.run {
            checked()
            coordinator.readerShowing(source("second-book"), chapterIndex = 3)
            coordinator.remove("first-book")
            assertTrue(coordinator.isIndexingInBackground("second-book"))
            coordinator.remove("second-book")
            assertFalse(coordinator.isIndexingInBackground("second-book"))
        }
    }

    /**
     * Against the real index, with a model that waits where it would be
     * working: the stop has to reach a batch that is inside the store.
     */
    @Test
    fun `the reader's mark shows for the book being caught up, and leaving it stops the batch in flight`() {
        val held = HeldEmbedder()
        harness(embedder = held).use { harness ->
            harness.run {
                checked()
                coordinator.readerShowing(source("third-book"), chapterIndex = 2)
                waitUntil("catch-up to be inside the model") { held.begun.get() > 0 }
                waitUntil("the mark") { coordinator.isIndexing("third-book") }
                assertFalse("the mark is this book's", coordinator.isIndexing("first-book"))
                assertFalse(coordinator.isIndexing("second-book"))

                // Closing some other book changes nothing.
                coordinator.readerClosed("second-book")
                assertTrue(coordinator.isIndexing("third-book"))

                coordinator.readerClosed("third-book")
                assertFalse(coordinator.isIndexing("third-book"))
                waitUntil("the batch to be stopped") { held.cancelled.get() >= 1 }
                // And a batch that was stopped asks the model for nothing more.
                val begun = held.begun.get()
                held.releaseAll()
                delay(200)
                assertEquals(begun, held.begun.get())
            }
        }
    }

    @Test
    fun `the mark never shows while the phone's own model is working out an answer`() {
        val held = HeldEmbedder()
        harness(
            embedder = held,
            turns = listOf(ScriptedAnswerModel.Turn(partials = listOf("Alice"), holdsAfterPartials = 1)),
        ).use { harness ->
            harness.run {
                checked()
                // A question about another book, which the search model has no part in yet.
                searchModel!!.installed = false
                searchModel.refreshState()
                delay(20)
                coordinator.ask("What did Alice follow?", source("asked-book"), boundary())
                model.waitUntilHolding()
                searchModel.installed = true
                searchModel.refreshState()
                delay(20)

                coordinator.readerShowing(source("third-book"), chapterIndex = 2)
                delay(900)
                assertFalse(coordinator.isIndexing("third-book"))
                assertEquals("nothing is indexed under an answer", 0, held.begun.get())

                // The answer done, the book is caught up, and marked.
                coordinator.cancel("asked-book")
                waitUntil("the mark") { coordinator.isIndexing("third-book") }
                model.release()
            }
        }
    }

    @Test
    fun `opening the Ask sheet loads the model while the reader types`() = harness().use { harness ->
        harness.run {
            checked()
            coordinator.prepare(source())
            waitUntil("the model to be loaded") { searchModel!!.prewarms.get() == 1 }
            assertTrue(searchModel!!.isResident)

            // Ask off: the sheet says so, and nothing is loaded for it.
            coordinator.setEnabled(false)
            searchModel.unload()
            coordinator.prepare(source("other-uuid"))
            delay(100)
            assertEquals(1, searchModel.prewarms.get())
        }
    }

    @Test
    fun `coming back to the app with the sheet still open loads the model again`() = harness().use { harness ->
        harness.run {
            checked()
            coordinator.prepare(source())
            waitUntil("the model to be loaded") { searchModel!!.prewarms.get() == 1 }
            coordinator.appDidEnterBackground()
            assertEquals(1, searchModel!!.unloads.get())
            coordinator.appDidBecomeActive()
            waitUntil("the model to be loaded again") { searchModel.prewarms.get() == 2 }
            assertTrue(searchModel.isResident)

            // The sheet closed while the reader was away: nothing to load it for.
            coordinator.sheetDismissed(source().bookUuid)
            coordinator.appDidEnterBackground()
            coordinator.appDidBecomeActive()
            delay(100)
            assertEquals(2, searchModel.prewarms.get())
        }
    }

    // The earlier books of a series (1.11.0)

    /** A question holds indexing back while it is at work on this phone, and no longer. */
    @Test
    fun `a provider's question is at work on this phone only while it reads the index`() {
        val provider = AskAnswerer.OPENAI
        fun working(phase: AskPhase) = AskJob.State.Working(phase)
        // Swift's change: these two used to leave indexing running beside the question's own search.
        assertTrue(AskCoordinator.isAtWorkOnThisPhone(provider, working(AskPhase.PreparingIndex(done = 1, total = 9))))
        assertTrue(AskCoordinator.isAtWorkOnThisPhone(provider, working(AskPhase.Retrieving)))
        assertFalse("the provider has it: the phone is free", AskCoordinator.isAtWorkOnThisPhone(provider, working(AskPhase.Thinking)))
        assertFalse(AskCoordinator.isAtWorkOnThisPhone(provider, working(AskPhase.Answering)))
        // The phone's own model has the processor for the whole of its answer.
        for (phase in listOf(AskPhase.PreparingIndex(0, 1), AskPhase.Retrieving, AskPhase.Thinking, AskPhase.Answering)) {
            assertTrue("$phase", AskCoordinator.isAtWorkOnThisPhone(AskAnswerer.DEVICE, working(phase)))
        }
        // And a question that is over is nobody's work.
        val answered = AskJob.State.Answered(AskAnswer(text = "A", citations = emptyList(), notYetRevealed = false))
        for (answerer in listOf(AskAnswerer.DEVICE, provider)) {
            assertFalse(AskCoordinator.isAtWorkOnThisPhone(answerer, answered))
            assertFalse(AskCoordinator.isAtWorkOnThisPhone(answerer, AskJob.State.Failed(AskFailure.Unavailable)))
        }
    }

    private fun seriesVolume(uuid: String) = BookSource(uuid, Fixtures.epub("readalong.epub"))

    @Test
    fun `the sheet's earlier volumes are indexed and handed to the scheduler newest first, and closing the sheet lets go of them`() =
        harness().use { harness ->
            harness.run {
                checked()
                val open = source()
                val book1 = seriesVolume("series-b1")
                val book2 = seriesVolume("series-b2")
                val book3 = seriesVolume("series-b3")
                coordinator.readerShowing(open, chapterIndex = 2)

                // Oldest first, as the series is read; newest first, as it is worked through.
                coordinator.prepareEarlierVolumes(listOf(book1, book2, book3), open.bookUuid)
                assertEquals(listOf("series-b3", "series-b2", "series-b1"), coordinator.earlierVolumesBeingEmbedded(open.bookUuid))
                val warmUp = checkNotNull(coordinator.earlierWarmUpTask()) { "nothing was warmed" }
                // The same books again are the same warm-up, not another.
                coordinator.prepareEarlierVolumes(listOf(book1, book2, book3), open.bookUuid)
                assertSame(warmUp, coordinator.earlierWarmUpTask())
                warmUp.join()
                assertNull("a warm-up that finished clears itself", coordinator.earlierWarmUpTask())
                for (volume in listOf(book1, book2, book3)) {
                    assertTrue("${volume.bookUuid} has no index", coordinator.store.isParatextClassified(volume.bookUuid))
                }
                assertEquals("getting ready is never a call to the phone's model", 0, platform.modelCalls)

                // A download deleted is dropped from the list by name: the middle one, here.
                coordinator.remove("series-b2")
                assertEquals(listOf("series-b3", "series-b1"), coordinator.earlierVolumesBeingEmbedded(open.bookUuid))

                // The reader chose the phone's own model, or left the series: none.
                coordinator.prepareEarlierVolumes(emptyList(), open.bookUuid)
                assertTrue(coordinator.earlierVolumesBeingEmbedded(open.bookUuid).isEmpty())
                assertNull(coordinator.earlierWarmUpTask())
            }
        }

    /**
     * Swift's `schedulerEmbedsEarlierVolumesNewestFirst`, against the real
     * index: with the open book done, Book 3 is embedded to its end before
     * Book 2 is begun, each with its front and back matter left out.
     */
    @Test
    fun `the scheduler finishes earlier series books newest first, each to its end, with their extras left out`() {
        class OrderCheckingEmbedder(private val store: AskIndexStore, private val book3: String, private val book2: String) : EmbeddingModel {
            override val modelId = "fast-series-mock"

            @Volatile var sawBook3DoneBeforeBook2Started = false

            @Volatile var sawBook2BeforeBook3Done = false

            override suspend fun embed(texts: List<String>, mode: EmbeddingMode): List<FloatArray> {
                val p3 = runCatching { store.embeddingProgress(book3, modelId, null, ensureSpans = false, paratext = ParatextPolicy.FORCED) }.getOrNull()
                val p2 = runCatching { store.embeddingProgress(book2, modelId, null, ensureSpans = false, paratext = ParatextPolicy.FORCED) }.getOrNull()
                if (p3 != null && p3.total > 0 && p3.embedded == p3.total && (p2?.embedded ?: 0) == 0) sawBook3DoneBeforeBook2Started = true
                if (p2 != null && p2.embedded > 0 && p3 != null && p3.embedded < p3.total) sawBook2BeforeBook3Done = true
                return texts.map { floatArrayOf(1f, 0f, 0f, 0f) }
            }
        }

        val directory = AskHarness.temporaryDirectory()
        val dispatcher = Executors.newSingleThreadExecutor().asCoroutineDispatcher()
        val scope = CoroutineScope(SupervisorJob() + dispatcher)
        try {
            val store = AskIndexStore(directory)
            val book4 = seriesVolume("series-b4")
            val book3 = seriesVolume("series-b3")
            val book2 = seriesVolume("series-b2")
            val book1 = seriesVolume("series-b1")
            val embedder = OrderCheckingEmbedder(store, book3.bookUuid, book2.bookUuid)
            val preparer = AskEngine(model = ScriptedAnswerModel(), store = store)
            val scheduler = EmbeddingScheduler(
                scope = scope,
                work = StoreEmbeddingWork(store) { preparer.prepareIndex(it) },
                model = null,
                activeEmbedder = { embedder },
                // Cool and on the charger, as Swift's test says its phone is.
                environment = FakeEnvironment(),
                batchContext = { EmptyCoroutineContext },
            )
            runBlocking(dispatcher) {
                withTimeout(120_000) {
                    // Newest first, Book 3 then Book 2, before Book 4 is opened.
                    scheduler.setEarlierVolumes(listOf(book3, book2), book4.bookUuid)
                    scheduler.activateBook(book4, chapterIndex = 0)

                    suspend fun finished(uuid: String): Boolean {
                        val progress = runCatching { store.embeddingProgress(uuid, embedder.modelId, null, ensureSpans = false, paratext = ParatextPolicy.FORCED) }.getOrNull()
                        return progress != null && progress.total > 0 && progress.embedded == progress.total
                    }
                    while (!(finished(book3.bookUuid) && finished(book2.bookUuid))) delay(20)
                    assertTrue("Book 3 should be finished before Book 2 is begun", embedder.sawBook3DoneBeforeBook2Started)
                    assertFalse("Book 2 must never be embedded before Book 3 is finished", embedder.sawBook2BeforeBook3Done)

                    // Taking the earlier volumes away keeps Book 1 from ever being embedded.
                    scheduler.setEarlierVolumes(listOf(book1), book4.bookUuid)
                    scheduler.setEarlierVolumes(emptyList(), book4.bookUuid)
                    scheduler.removeBook(book2.bookUuid)
                    scheduler.deactivateBook(book4.bookUuid)
                    delay(100)
                    assertFalse(scheduler.isDriverRunning)
                    val book1Progress = runCatching {
                        store.embeddingProgress(book1.bookUuid, embedder.modelId, null, ensureSpans = false, paratext = ParatextPolicy.FORCED)
                    }.getOrNull()
                    assertEquals("Book 1 was embedded after the series was taken away", 0, book1Progress?.embedded ?: 0)
                }
            }
            scheduler.close()
        } finally {
            scope.cancel()
            dispatcher.close()
            directory.deleteRecursively()
        }
    }

    // Memory

    @Test
    fun `going to the background unloads the model unless a question is using it`() = harness(
        turns = listOf(ScriptedAnswerModel.Turn(partials = listOf("Alice"), holdsAfterPartials = 1)),
    ).use { harness ->
        harness.run {
            checked()
            searchModel!!.isResident = true
            coordinator.ask("What did Alice follow?", source(), boundary())
            model.waitUntilHolding()
            coordinator.appDidEnterBackground()
            assertEquals("unloaded under a question", 0, searchModel.unloads.get())

            coordinator.appDidBecomeActive()
            coordinator.cancel("alice-uuid")
            coordinator.appDidEnterBackground()
            assertEquals(1, searchModel.unloads.get())
            model.release()
        }
    }

    @Test
    fun `memory pressure unloads the model, and spares one a question is using`() = harness(
        turns = listOf(ScriptedAnswerModel.Turn(partials = listOf("Alice"), holdsAfterPartials = 1)),
    ).use { harness ->
        harness.run {
            checked()
            searchModel!!.isResident = true
            coordinator.handleMemoryPressure()
            assertEquals(1, searchModel.unloads.get())

            searchModel.isResident = true
            searchModel.idle = false
            coordinator.ask("What did Alice follow?", source(), boundary())
            model.waitUntilHolding()
            coordinator.handleMemoryPressure()
            assertEquals("pulled out from under a question", 1, searchModel.unloads.get())
            assertTrue(searchModel.isResident)
            model.release()
        }
    }

    // The row, and the download behind it

    @Test
    fun `Download queues the work once and the row follows it to Ready`() = harness(installed = false).use { harness ->
        harness.run {
            checked()
            assertEquals(SearchModelRow(EmbeddingModelState.NotInstalled, "164.6 MB"), coordinator.searchModelRow)

            coordinator.downloadSearchModel()
            assertEquals("downloading from the tap", EmbeddingModelState.Downloading(0.0), coordinator.searchModelState)
            // A second tap is the same download.
            coordinator.downloadSearchModel()
            settled()
            coordinator.downloadSearchModel()
            settled()
            assertEquals(1, downloads!!.starts.get())
            assertTrue(coordinator.searchModelState is EmbeddingModelState.Downloading)

            downloads.succeed()
            settled()
            assertEquals(EmbeddingModelState.Ready, coordinator.searchModelState)
            assertEquals(1, searchModel!!.peakDownloads.get())
        }
    }

    @Test
    fun `the row shows how far the download has got, and keeps it between two attempts`() = harness(installed = false).use { harness ->
        harness.run {
            checked()
            val held = CompletableDeferred<Unit>()
            searchModel!!.onDownload = { report ->
                report(0.42)
                held.await()
                throw EmbeddingModelError.DownloadFailed()
            }
            coordinator.downloadSearchModel()
            settled()
            val attempt = scope.launch { runCatching { searchModel.download(null) } }
            waitUntil("the percent") { coordinator.searchModelState == EmbeddingModelState.Downloading(0.42) }

            // The attempt fails and the work will try again: still downloading, at the same percent.
            held.complete(Unit)
            attempt.join()
            delay(20)
            assertEquals(EmbeddingModelState.Downloading(0.42), coordinator.searchModelState)
        }
    }

    @Test
    fun `a download that gives up says why, keeps what arrived, and Try again goes on`() = harness(installed = false).use { harness ->
        harness.run {
            checked()
            coordinator.downloadSearchModel()
            settled()
            downloads!!.fail(EmbeddingModelError.DownloadFailed(), partial = 80_000_000)
            settled()

            assertEquals(EmbeddingModelState.Failed(EmbeddingModelError.DownloadFailed().userFacingMessage), coordinator.searchModelState)
            assertEquals("a failure keeps the partial file for the next attempt", 80_000_000, searchModel!!.partialBytes)
            assertEquals(0, searchModel.removals.get())
            assertNull(coordinator.activeEmbedder)

            // Try again is the same button's work.
            coordinator.downloadSearchModel()
            settled()
            assertEquals(2, downloads.starts.get())
            assertTrue(coordinator.searchModelState is EmbeddingModelState.Downloading)
            assertEquals(80_000_000, searchModel.partialBytes)
        }
    }

    @Test
    fun `Cancel stops the download, frees what had arrived, and the row goes back at once`() = harness(installed = false).use { harness ->
        harness.run {
            checked()
            coordinator.downloadSearchModel()
            settled()
            searchModel!!.partialBytes = 60_000_000

            coordinator.cancelSearchModelDownload()
            assertEquals("not installed from the tap", EmbeddingModelState.NotInstalled, coordinator.searchModelState)
            settled()

            assertEquals(1, downloads!!.cancels.get())
            assertEquals("Cancel left 60 MB behind with no way to remove it", 0, searchModel.partialBytes)
            assertEquals(1, searchModel.removals.get())
            assertEquals(EmbeddingModelState.NotInstalled, coordinator.searchModelState)
            assertFalse(downloads.isActive.value)
        }
    }

    @Test
    fun `a download started as another is cancelled waits for it to unwind`() = harness(installed = false).use { harness ->
        harness.run {
            checked()
            coordinator.downloadSearchModel()
            settled()

            // The attempt that was running takes its time going.
            val unwinding = CompletableDeferred<Unit>()
            downloads!!.cancelGate = unwinding
            coordinator.cancelSearchModelDownload()
            coordinator.downloadSearchModel()
            delay(100)
            assertEquals("a new attempt began under the old one's clean-up", listOf("start"), downloads.events.toList())
            assertEquals("downloading again, as far as the reader can see", EmbeddingModelState.Downloading(0.0), coordinator.searchModelState)

            unwinding.complete(Unit)
            settled()
            assertEquals(listOf("start", "cancelled", "start"), downloads.events.toList())
            assertTrue(coordinator.searchModelState is EmbeddingModelState.Downloading)
            assertTrue(downloads.isActive.value)
        }
    }

    @Test
    fun `a cancel that lands as the download finishes keeps the model`() = harness(installed = false).use { harness ->
        harness.run {
            checked()
            coordinator.downloadSearchModel()
            settled()
            val unwinding = CompletableDeferred<Unit>()
            downloads!!.cancelGate = unwinding
            coordinator.cancelSearchModelDownload()
            // Installed in the moment between the tap and the work stopping.
            searchModel!!.download(null)
            unwinding.complete(Unit)
            settled()

            assertEquals(0, searchModel.removals.get())
            assertEquals(EmbeddingModelState.Ready, coordinator.searchModelState)
            assertNotNull(coordinator.activeEmbedder)
        }
    }

    @Test
    fun `a download an earlier process left waiting shows as downloading`() = harness(installed = false, downloadActive = true).use { harness ->
        harness.run {
            assertTrue(coordinator.searchModelState is EmbeddingModelState.Downloading)
            // Shown though Ask is off: there is something to cancel.
            coordinator.setEnabled(false)
            assertNotNull(coordinator.searchModelRow)
            // And not started a second time.
            coordinator.downloadSearchModel()
            settled()
            assertEquals(0, downloads!!.starts.get())
        }
    }

    @Test
    fun `with no network nothing is queued and the row says so`() = harness(installed = false, networkCost = NetworkCost(isOnline = false)).use { harness ->
        harness.run {
            checked()
            assertFalse("there is nothing to agree to", coordinator.searchModelNeedsMobileDataConsent())
            coordinator.downloadSearchModel()
            settled()

            assertEquals(0, downloads!!.starts.get())
            assertEquals(EmbeddingModelState.Failed("No internet connection. Try again when you're back online."), coordinator.searchModelState)

            // Back online, Try again starts it and the sentence goes.
            networkCost = NetworkCost()
            coordinator.downloadSearchModel()
            settled()
            assertEquals(1, downloads.starts.get())
            assertTrue(coordinator.searchModelState is EmbeddingModelState.Downloading)
        }
    }

    @Test
    fun `with Data Saver holding background data back nothing is queued and the row names it`() = harness(
        installed = false,
        networkCost = NetworkCost(isMetered = true, restrictsBackgroundData = true),
    ).use { harness ->
        harness.run {
            checked()
            assertFalse("told why, not asked to spend the data Data Saver is saving", coordinator.searchModelNeedsMobileDataConsent())
            coordinator.downloadSearchModel()
            settled()

            assertEquals(0, downloads!!.starts.get())
            val failed = coordinator.searchModelState as EmbeddingModelState.Failed
            assertEquals("Data Saver is on. Turn it off or join Wi‑Fi to download the search model.", failed.message)
        }
    }

    @Test
    fun `on a metered network the reader is asked first, and on Wi-Fi not`() {
        harness(installed = false, networkCost = NetworkCost(isMetered = true)).use { assertTrue(it.coordinator.searchModelNeedsMobileDataConsent()) }
        harness(installed = false, networkCost = NetworkCost()).use { assertFalse(it.coordinator.searchModelNeedsMobileDataConsent()) }
    }

    /** A download begun on Wi-Fi was never asked about mobile data, and is not to move there by itself. */
    @Test
    fun `the work may use a metered network only when the reader was asked and agreed`() {
        harness(installed = false, networkCost = NetworkCost()).use { harness ->
            harness.run {
                checked()
                coordinator.downloadSearchModel()
                settled()
                assertEquals(listOf(false), downloads!!.startedOverMetered.toList())
            }
        }
        // On mobile data the row asks first; this is what "Download" in that question calls.
        harness(installed = false, networkCost = NetworkCost(isMetered = true)).use { harness ->
            harness.run {
                checked()
                assertTrue(coordinator.searchModelNeedsMobileDataConsent())
                coordinator.downloadSearchModel()
                settled()
                assertEquals(listOf(true), downloads!!.startedOverMetered.toList())
            }
        }
    }

    @Test
    fun `Remove takes the model away at once, and it can be downloaded again`() = harness().use { harness ->
        harness.run {
            checked()
            coordinator.readerShowing(source(), chapterIndex = 3)
            waitUntil("indexing to begin") { embedder.documents.get() > 0 }

            coordinator.removeSearchModel()
            assertEquals("not installed from the tap", EmbeddingModelState.NotInstalled, coordinator.searchModelState)
            assertNull("nothing asks with it from here", coordinator.activeEmbedder)
            settled()

            assertEquals(1, searchModel!!.removals.get())
            assertFalse(searchModel.installed)
            assertTrue(searchModel.unloads.get() >= 1)
            assertEquals(EmbeddingModelState.NotInstalled, coordinator.searchModelState)
            // Nothing more is embedded with a model that has gone.
            delay(100)
            val embedded = embedder.documents.get()
            delay(200)
            assertEquals(embedded, embedder.documents.get())
            ask()
            assertEquals(0, embedder.queries.get())

            coordinator.downloadSearchModel()
            settled()
            downloads!!.succeed()
            settled()
            assertEquals(EmbeddingModelState.Ready, coordinator.searchModelState)
            assertNotNull(coordinator.activeEmbedder)
        }
    }

    @Test
    fun `Remove while a download is running stops the download too`() = harness(installed = false).use { harness ->
        harness.run {
            checked()
            coordinator.downloadSearchModel()
            settled()
            searchModel!!.partialBytes = 10_000_000

            coordinator.removeSearchModel()
            settled()
            assertEquals(1, downloads!!.cancels.get())
            assertEquals(0, searchModel.partialBytes)
            assertFalse(downloads.isActive.value)
            assertEquals(EmbeddingModelState.NotInstalled, coordinator.searchModelState)
        }
    }

    @Test
    fun `a model found damaged is no longer asked, and the row says to download it again`() = harness().use { harness ->
        harness.run {
            checked()
            searchModel!!.reportDamaged()
            delay(50)
            assertNull(coordinator.activeEmbedder)
            assertEquals(
                EmbeddingModelState.Failed("The search model files look damaged. Try downloading them again."),
                coordinator.searchModelState,
            )
        }
    }

    // Where it comes from

    /**
     * Swift's footer test. The footer is gone (Ask AI's page has none); where
     * the download comes from is said on the model's own page, under its
     * size, wherever its card is offered.
     */
    @Test
    fun `where the download comes from is said with its size, wherever the card is offered`() {
        assertEquals("From Google Play, or from Issa Reader’s GitHub releases.", SearchModelCopy.SOURCE)
        assertEquals("164.6 MB · one-time download", SearchModelCopy.subtitle("164.6 MB"))
        harness(installed = false).use { harness ->
            harness.run {
                checked()
                assertEquals("164.6 MB", coordinator.searchModelSize)
                assertTrue(coordinator.offersSearchModel)
            }
        }
        harness(installed = false, askEnabled = false).use { harness ->
            assertFalse("no card, so nothing said of it", harness.coordinator.offersSearchModel)
        }
        // A key alone is enough for the card.
        harness(installed = false).use { harness ->
            harness.run {
                checked()
                coordinator.registerKey(ProviderKind.OPENAI, "sk-test-1", gpt)
                assertTrue(coordinator.offersSearchModel)
            }
        }
    }
}
