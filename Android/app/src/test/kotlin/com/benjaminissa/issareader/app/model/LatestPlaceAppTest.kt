package com.benjaminissa.issareader.app.model

import com.benjaminissa.issareader.app.AppSuite
import com.benjaminissa.issareader.app.ReaderOpening
import com.benjaminissa.issareader.app.ScriptedBackend
import com.benjaminissa.issareader.app.ScriptedServer
import com.benjaminissa.issareader.app.SharedFixtures
import com.benjaminissa.issareader.app.TestTokens
import com.benjaminissa.issareader.app.close
import com.benjaminissa.issareader.app.mainTest
import com.benjaminissa.issareader.app.testApp
import com.benjaminissa.issareader.app.testScope
import com.benjaminissa.issareader.app.waitUntil
import com.benjaminissa.issareader.app.reader.PageSize
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.core.download.BookContentService
import com.benjaminissa.issareader.core.model.AudiobookManifest
import com.benjaminissa.issareader.core.model.ReadiumLocator
import com.benjaminissa.issareader.core.model.StoredPosition
import com.benjaminissa.issareader.core.networking.Endpoint
import com.benjaminissa.issareader.core.networking.MonitoredReachability
import com.benjaminissa.issareader.playback.AudioExtraction
import com.benjaminissa.issareader.playback.AudioPlayer
import com.benjaminissa.issareader.playback.AudiobookCoordinator
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.util.UUID
import kotlin.time.Duration
import kotlin.time.Duration.Companion.milliseconds

/**
 * An app signed in to a server of its own, with readers made and opened
 * through it as the reader screen makes and opens them, so every hook the app
 * installs is the production one.
 */
internal class LatestPlaceStage(val scope: CoroutineScope = testScope()) {
    val server = ScriptedServer()
    val reachability = MonitoredReachability()
    private val tokens = TestTokens()
    val app: AppModel = testApp(scope, keychain = tokens, reachability = reachability)
    val session = server.session(storing = "token-A", keychain = tokens)
    private val planted = ArrayList<String>()
    private val pageSize = PageSize(340.0, 560.0)

    /** The readers the app asked to check, in order, once [recordChecks] has stood in for the check. */
    val checked = ArrayList<ReaderModel>()

    init {
        app.session = session
        app.serverAddress = server.url.toString()
    }

    /** Stands in for the reader's own check, recording which reader the app asked. */
    fun recordChecks() {
        app.latestPlaceCheck = { checked.add(it) }
    }

    /**
     * A book of the catalogue's with its file downloaded where the app looks
     * for it, and its reader as the app makes it: not yet opened.
     */
    fun reader(epub: ByteArray = ReaderOpening.aliceFixture()): ReaderModel {
        val uuid = UUID.randomUUID().toString()
        val book = SharedFixtures.book("Latest place ${planted.size + 1}", uuid = uuid)
        val directory = BookContentService.defaultDirectory().also { it.mkdirs() }
        BookContentService.localUrl(directory, uuid, BookContentService.Format.EBOOK).writeBytes(epub)
        planted.add(uuid)
        app.books = app.books + book
        app.rebuildDerived()
        return app.reader(book, session)
    }

    /** The same, opened: nothing stored on the server, so at the front of the book. */
    suspend fun opened(epub: ByteArray = ReaderOpening.aliceFixture()): ReaderModel {
        val model = reader(epub)
        model.open(pageSize)
        assertEquals(ReaderModel.Phase.Ready, model.phase)
        return model
    }

    /** What the server answers for [model]'s book from now on: this place, written at [timestamp]. */
    fun serve(model: ReaderModel, locator: ReadiumLocator, timestamp: Double) {
        server.answer(Endpoint.book(model.book.uuid), json = ScriptedServer.book(model.book.uuid, model.book.title, locator, timestamp))
    }

    fun bookRequests(model: ReaderModel): Int =
        server.requests().count { it.method == "GET" && it.path == Endpoint.book(model.book.uuid) }

    /** The app going to the background and coming back. */
    fun cycleForeground() {
        app.setForeground(false)
        app.setForeground(true)
    }

    fun tearDown() {
        for (model in app.openReaders.values) model.readalong?.player?.pause()
        for (uuid in planted) {
            BookContentService.removeDownload(uuid, BookContentService.Format.EBOOK)
            AudioExtraction.removeExtractedAudio(uuid)
        }
        server.close()
        scope.close()
    }

    companion object {
        /** Realistic epoch milliseconds. */
        const val NEWER_STAMP = 1_765_000_060_000.0

        /** A place a few chapters into [model]'s book. */
        fun laterChapter(model: ReaderModel): ReadiumLocator {
            val spine = checkNotNull(model.epubPackage).spine
            return ReadiumLocator(
                href = spine[minOf(3, spine.size - 1)].href, type = "application/xhtml+xml",
                locations = ReadiumLocator.Locations(progression = 0.5, totalProgression = 0.6),
            )
        }
    }
}

/**
 * The app's half of asking about a newer place on another device (F001,
 * F008): which readers it asks to check, and when; and the hook through which
 * the check asks the server. The check itself is the reader's, and stood in
 * for here ([LatestPlaceStage.recordChecks]); [LatestPlaceIntegratedTest] runs
 * the two together.
 */
class LatestPlaceAppTest : AppSuite() {
    /**
     * F001: a read-along kept through its narration comes back with the place
     * it had. Its open does not run again, so coming back on screen is when
     * it is checked.
     */
    @Test
    fun aReadAlongKeptThroughItsNarrationIsCheckedWhenItComesBack() = mainTest {
        val stage = LatestPlaceStage()
        try {
            stage.recordChecks()
            val model = stage.reader(ReaderOpening.readalongFixture())
            model.setReaderVisible(true)
            model.open(PageSize(340.0, 560.0))
            assertTrue("a reader still opening resolves its place itself", stage.checked.isEmpty())

            val readalong = checkNotNull(model.readalong) { "the fixture has to narrate" }
            readalong.player.play()
            assertTrue("the narration was never claimed", waitUntil { stage.app.reader === model })
            readalong.player.pause()
            model.setReaderVisible(false)
            stage.app.readerDidClose(model)
            assertSame("the narrating reader was let go", model, stage.app.reader(model.book, stage.session))

            model.setReaderVisible(true)

            assertEquals(listOf(model), stage.checked)
        } finally {
            stage.tearDown()
        }
    }

    /** F008: coming to the front checks every reader on screen that is ready, and only those. */
    @Test
    fun comingToTheFrontChecksOnlyReadersOnScreenAndReady() = mainTest {
        val stage = LatestPlaceStage()
        try {
            stage.recordChecks()
            val onScreen = stage.opened()
            onScreen.setReaderVisible(true)
            val putAway = stage.opened()
            putAway.setReaderVisible(true)
            putAway.setReaderVisible(false)
            val opening = stage.reader()
            opening.setReaderVisible(true)
            assertEquals("becoming visible checks a ready reader, and no other", listOf(onScreen, putAway), stage.checked)
            stage.checked.clear()

            stage.cycleForeground()

            assertEquals(listOf(onScreen), stage.checked)
        } finally {
            stage.tearDown()
        }
    }

    /** While the audiobook engine has the book, the hand-off owns its place: no check, on screen or at the front. */
    @Test
    fun noCheckWhileTheAudiobookHasTheBook() = mainTest {
        val stage = LatestPlaceStage()
        try {
            stage.recordChecks()
            val model = stage.opened()
            val coordinator = AudiobookCoordinator(
                manifest = AudiobookManifest(
                    AudiobookManifest.Metadata(title = mapOf("und" to "Car")),
                    listOf(AudiobookManifest.Track(href = "one.mp3", type = "audio/mpeg", duration = 10.0)),
                ),
                source = AudiobookCoordinator.Source.Local(File(BookContentService.defaultDirectory(), "absent.mp3")),
                player = AudioPlayer(ScriptedBackend()),
                scope = stage.scope,
            )
            stage.app.installListening(coordinator, model.book, BookContentService.Format.AUDIOBOOK)

            model.setReaderVisible(true)
            stage.cycleForeground()
            assertTrue("checked a book the audiobook engine had", stage.checked.isEmpty())

            stage.app.stopListening(null)
            stage.cycleForeground()
            assertEquals("the book given back was not checked", listOf(model), stage.checked)
        } finally {
            stage.tearDown()
        }
    }

    /** No check with nothing to ask: offline, signed out, or a book the catalogue does not hold. */
    @Test
    fun noCheckWithNoServerToAsk() = mainTest {
        val stage = LatestPlaceStage()
        try {
            stage.recordChecks()
            val model = stage.opened()
            model.setReaderVisible(true)
            stage.checked.clear()

            stage.reachability.update(isOnline = false, isExpensive = false)
            stage.cycleForeground()
            assertTrue("checked offline", stage.checked.isEmpty())
            stage.reachability.update(isOnline = true, isExpensive = false)

            val catalogue = stage.app.books
            stage.app.books = emptyList()
            stage.cycleForeground()
            assertTrue("checked a book the catalogue does not hold", stage.checked.isEmpty())
            stage.app.books = catalogue

            stage.app.session = null
            stage.cycleForeground()
            assertTrue("checked with nobody signed in", stage.checked.isEmpty())
            stage.app.session = stage.session

            stage.cycleForeground()
            assertEquals("the control: with a server to ask, it is checked", listOf(model), stage.checked)
        } finally {
            stage.tearDown()
        }
    }

    /** The hook asks the server through the app's own copy, which comes back up to date. */
    @Test
    fun theHookBringsBackTheServersNewerPlace() = mainTest {
        val stage = LatestPlaceStage()
        try {
            val model = stage.opened()
            val place = LatestPlaceStage.laterChapter(model)
            stage.serve(model, place, LatestPlaceStage.NEWER_STAMP)

            val fetched = checkNotNull(model.fetchLatestPosition) { "the app installed no hook" }.invoke()

            assertEquals(LatestPlaceStage.NEWER_STAMP, fetched?.timestamp)
            assertEquals(place.href, fetched?.locator?.href)
            assertEquals(
                "the app's own copy was left behind",
                LatestPlaceStage.NEWER_STAMP, stage.app.books.single { it.uuid == model.book.uuid }.position?.timestamp,
            )
        } finally {
            stage.tearDown()
        }
    }

    /** A server slower than the wait answers nothing, which the reader takes as nothing newer; the request is left to finish. */
    @Test
    fun theHookGivesUpAfterItsWait() = mainTest {
        val stage = LatestPlaceStage()
        try {
            val model = stage.opened()
            stage.serve(model, LatestPlaceStage.laterChapter(model), LatestPlaceStage.NEWER_STAMP)
            val path = Endpoint.book(model.book.uuid)
            stage.server.hold(path)
            stage.app.latestPlaceWait = 200.milliseconds

            val started = System.nanoTime()
            val fetched = checkNotNull(model.fetchLatestPosition).invoke()
            val waited = (System.nanoTime() - started) / 1_000_000

            assertNull(fetched)
            assertTrue("waited $waited ms, as if for the default three seconds", waited < 2_500)
            assertTrue("the server was never asked", waitUntil { stage.server.held(path) == 1 })
            stage.server.release(path)
            assertTrue(
                "the late answer was dropped",
                waitUntil { stage.app.books.single { it.uuid == model.book.uuid }.position?.timestamp == LatestPlaceStage.NEWER_STAMP },
            )
        } finally {
            stage.tearDown()
        }
    }

    /** A reader an account has left asks nothing: the hook is fenced to the account it was opened under. */
    @Test
    fun theHookAsksNothingForAnAccountThatHasLeft() = mainTest {
        val stage = LatestPlaceStage()
        try {
            val model = stage.opened()
            stage.serve(model, LatestPlaceStage.laterChapter(model), LatestPlaceStage.NEWER_STAMP)
            val hook = checkNotNull(model.fetchLatestPosition)
            stage.app.signOutSendLimit = Duration.ZERO
            stage.app.signOut(keepDownloads = true)
            assertTrue(stage.app.hasLeft(model))

            assertNull(hook())
            assertEquals("the departed account's book was asked for", 0, stage.bookRequests(model))
        } finally {
            stage.tearDown()
        }
    }
}

/**
 * The app and the reader together: what the app asks is answered by the
 * reader's real check, through the app's real hook.
 *
 * NOT RUN in the app agent's worktree, where the reader's check and its
 * answer are still empty: these need `ReaderModel.checkLatestPlace` and its
 * friends, and are for the orchestrator to run once both halves are merged
 * (`--tests '*LatestPlaceIntegratedTest*'`).
 */
class LatestPlaceIntegratedTest : AppSuite() {
    /** F001: a kept read-along coming back on screen asks the server, through the app's hook, once. */
    @Test
    fun aKeptReadAlongAsksTheServerWhenItComesBack() = mainTest {
        val stage = LatestPlaceStage()
        try {
            val model = stage.reader(ReaderOpening.readalongFixture())
            model.setReaderVisible(true)
            model.open(PageSize(340.0, 560.0))
            val production = checkNotNull(model.fetchLatestPosition)
            var asked = 0
            model.fetchLatestPosition = {
                asked += 1
                production()
            }
            val readalong = checkNotNull(model.readalong)
            readalong.player.play()
            assertTrue(waitUntil { stage.app.reader === model })
            readalong.player.pause()
            model.setReaderVisible(false)
            stage.app.readerDidClose(model)
            assertSame(model, stage.app.reader(model.book, stage.session))

            model.setReaderVisible(true)
            model.latestPlaceJob?.join()

            assertEquals("the reader that came back never asked the server", 1, asked)
            assertEquals(1, stage.bookRequests(model))
        } finally {
            stage.tearDown()
        }
    }

    /** F008: back at the front, a newer place in another chapter is put to the reader as a question. */
    @Test
    fun comingToTheFrontAsksAboutANewerPlace() = mainTest {
        val stage = LatestPlaceStage()
        try {
            // On screen while it opens, as the reader screen does it: the open
            // resolves the place itself, and nothing is checked until the front.
            val model = stage.reader()
            model.setReaderVisible(true)
            model.open(PageSize(340.0, 560.0))
            stage.serve(model, LatestPlaceStage.laterChapter(model), LatestPlaceStage.NEWER_STAMP)

            stage.cycleForeground()
            model.latestPlaceJob?.join()

            val offer = model.latestPlaceOffer
            assertNotNull("no question for a newer place in another chapter", offer)
            assertEquals(LatestPlaceStage.NEWER_STAMP, offer?.position?.timestamp)
        } finally {
            stage.tearDown()
        }
    }

    /** A server slower than the wait lets the reader carry on: the page turned meanwhile is written, once. */
    @Test
    fun aSlowServerLetsTheReaderCarryOn() = mainTest {
        val stage = LatestPlaceStage()
        try {
            val model = stage.reader()
            model.setReaderVisible(true)
            model.open(PageSize(340.0, 560.0))
            val writes = ArrayList<ReadiumLocator>()
            model.enqueuePosition = { locator, _, _ ->
                writes.add(locator)
                true
            }
            stage.serve(model, LatestPlaceStage.laterChapter(model), LatestPlaceStage.NEWER_STAMP)
            stage.server.hold(Endpoint.book(model.book.uuid))
            stage.app.latestPlaceWait = 200.milliseconds

            stage.cycleForeground()
            model.nextPage()
            model.saveProgress()
            assertTrue("written while the server was being asked", writes.isEmpty())
            model.latestPlaceJob?.join()

            assertNull("a question with no answer behind it", model.latestPlaceOffer)
            assertTrue("the page turned during the check was never written", waitUntil { writes.size == 1 })
            delay(2_500.milliseconds)
            model.saveProgress()
            assertEquals("written more than once", 1, writes.size)
            stage.server.release(Endpoint.book(model.book.uuid))
        } finally {
            stage.tearDown()
        }
    }

    /** Narration starting here withdraws the check and lets the saves go: the voice is the live place. */
    @Test
    fun narrationStartingWithdrawsTheCheck() = mainTest {
        val stage = LatestPlaceStage()
        try {
            val model = stage.reader(ReaderOpening.readalongFixture())
            model.setReaderVisible(true)
            model.open(PageSize(340.0, 560.0))
            val writes = ArrayList<ReadiumLocator>()
            model.enqueuePosition = { locator, _, _ ->
                writes.add(locator)
                true
            }
            val answer = CompletableDeferred<StoredPosition?>()
            model.fetchLatestPosition = { answer.await() }

            stage.cycleForeground()
            assertTrue("the check has to be under way", model.latestPlaceJob?.isActive == true)
            checkNotNull(model.readalong).player.play()
            answer.complete(StoredPosition(locator = LatestPlaceStage.laterChapter(model), timestamp = LatestPlaceStage.NEWER_STAMP))
            model.latestPlaceJob?.join()

            assertNull("asked about another device's place over the voice playing here", model.latestPlaceOffer)
            checkNotNull(model.readalong).player.pause()
            model.saveProgress()
            assertTrue("the saves stayed held behind a withdrawn check", writes.isNotEmpty())
        } finally {
            stage.tearDown()
        }
    }
}
