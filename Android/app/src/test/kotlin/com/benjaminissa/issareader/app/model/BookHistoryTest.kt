package com.benjaminissa.issareader.app.model

import com.benjaminissa.issareader.app.AppSuite
import com.benjaminissa.issareader.app.LocalFixtures
import com.benjaminissa.issareader.app.PlaybackSettingsForTests
import com.benjaminissa.issareader.app.ScriptedBackend
import com.benjaminissa.issareader.app.ScriptedServer
import com.benjaminissa.issareader.app.SharedFixtures
import com.benjaminissa.issareader.app.close
import com.benjaminissa.issareader.app.local.LocalBooksWiring
import com.benjaminissa.issareader.app.mainTest
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.app.reader.ThreeNarratedChapters
import com.benjaminissa.issareader.app.temporaryDirectory
import com.benjaminissa.issareader.app.testApp
import com.benjaminissa.issareader.app.testScope
import com.benjaminissa.issareader.app.waitUntil
import com.benjaminissa.issareader.core.download.BookContentService
import com.benjaminissa.issareader.core.model.AudiobookManifest
import com.benjaminissa.issareader.core.model.Book
import com.benjaminissa.issareader.core.model.ReadiumLocator
import com.benjaminissa.issareader.core.model.StoredPosition
import com.benjaminissa.issareader.core.networking.Endpoint
import com.benjaminissa.issareader.core.store.LibraryStore
import com.benjaminissa.issareader.core.sync.HistoryEvent
import com.benjaminissa.issareader.core.sync.HistoryEvent.Kind
import com.benjaminissa.issareader.core.sync.HistoryKeeping
import com.benjaminissa.issareader.core.sync.HistoryMode
import com.benjaminissa.issareader.core.sync.HistoryPlace
import com.benjaminissa.issareader.core.sync.HistorySource
import com.benjaminissa.issareader.core.sync.PositionOrigin
import com.benjaminissa.issareader.core.sync.ProgressService
import com.benjaminissa.issareader.playback.AudioPlayer
import com.benjaminissa.issareader.playback.AudiobookCoordinator
import com.benjaminissa.issareader.playback.ControlSurface
import com.benjaminissa.issareader.playback.SleepTimer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * What the app writes in a book's sync history, and the way back out of it:
 * through the real reader, the real engines and the real refresh.
 */
class BookHistoryTest : AppSuite() {
    private fun BookHistory.at(offset: Double) {
        val time = ProgressService.now() + offset
        now = { time }
    }

    private suspend fun AppModel.lines(uuid: String): List<HistoryEvent> {
        history.recorder.settle()
        return history.events(uuid)
    }

    private fun List<HistoryEvent>.kinds() = map { it.kind }

    // The audiobook

    /** Three tracks of a thousand seconds, attached as Listen attaches it. */
    private class Listening(val scope: kotlinx.coroutines.CoroutineScope = testScope()) {
        val directory: File = temporaryDirectory("history")
        val store = LibraryStore("history", directory)
        val app: AppModel = testApp(scope)
        val book: Book = SharedFixtures.book("A Book", uuid = "55555555-5555-4555-8555-555555555556", audiobook = true)
        val nowPlaying = NowPlayingController(scope)
        val coordinator = audiobook(directory, scope)

        init {
            app.useStore(store)
            app.books = listOf(book)
            app.rebuildDerived()
            app.nowPlayingController = nowPlaying
            nowPlaying.history = app.history
            nowPlaying.configure(PlaybackSettingsForTests.make())
            app.installListening(coordinator, book, BookContentService.Format.AUDIOBOOK)
            app.watchListeningProgress(book, coordinator, intervalMillis = 3_600_000)
            nowPlaying.attach(coordinator, book)
        }

        fun tearDown() {
            app.stopListening(nowPlaying)
            scope.close()
            directory.deleteRecursively()
        }

        companion object {
            fun audiobook(directory: File, scope: kotlinx.coroutines.CoroutineScope) = AudiobookCoordinator(
                manifest = AudiobookManifest(
                    metadata = AudiobookManifest.Metadata(title = mapOf("und" to "A Book")),
                    readingOrder = (0 until 3).map {
                        AudiobookManifest.Track(href = "t$it.mp3", type = "audio/mpeg", duration = 1_000.0, title = "Chapter ${it + 1}")
                    },
                ),
                source = AudiobookCoordinator.Source.Local(File(directory, "book.mp3").also { it.writeBytes(ByteArray(8)) }),
                player = AudioPlayer(ScriptedBackend()),
                scope = scope,
            )
        }
    }

    @Test
    fun listeningLeavesItsTrail() = mainTest {
        val it = Listening()
        try {
            it.app.history.at(-3_600_000.0)
            it.coordinator.seekToBookProgress(1_250.0 / 3_000)
            it.coordinator.player.play()
            it.app.history.at(-3_500_000.0)
            it.coordinator.skip(30.0)
            it.app.history.at(-3_400_000.0)
            checkNotNull(it.nowPlaying.sleepTimer).choose(SleepTimer.Mode.Duration(1_800.0))
            it.app.history.at(-3_000_000.0)
            it.app.stopListening(it.nowPlaying)

            val lines = it.app.lines(it.book.uuid)
            assertEquals(
                "the place before the first seek, the start, the skip, the timer and the stop",
                listOf(Kind.BEFORE_MOVE, Kind.STARTED, Kind.BEFORE_SKIP, Kind.SLEEP_SET, Kind.PAUSED), lines.kinds(),
            )
            val skip = lines[2]
            assertEquals("t1.mp3", skip.place.audioHref)
            assertEquals("the place before the skip, and not where it went", 250.0, skip.place.audioOffset ?: 0.0, 1.0)
            assertEquals(30.0, skip.seconds ?: 0.0, 0.0)
            assertEquals("Chapter 2", skip.place.chapter)
            assertEquals("and as the player counts it, into the chapter", 250.0, skip.place.clock ?: 0.0, 1.0)
            assertTrue(lines.all { line -> line.mode == HistoryMode.LISTENING && line.source == HistorySource.DEVICE })
        } finally {
            it.tearDown()
        }
    }

    /** The timer's end is one line, and not a pause as well. */
    @Test
    fun theSleepTimerRunningOutIsOneLine() = mainTest {
        val it = Listening()
        try {
            it.coordinator.player.play()
            val timer = checkNotNull(it.nowPlaying.sleepTimer)
            timer.choose(SleepTimer.Mode.EndOfChapter)
            timer.chapterDidEnd()
            assertTrue("the timer has to have stopped the book", waitUntil { !it.coordinator.player.isPlaying })

            assertEquals(listOf(Kind.STARTED, Kind.SLEEP_SET, Kind.SLEEP_ENDED), it.app.lines(it.book.uuid).kinds())
        } finally {
            it.tearDown()
        }
    }

    @Test
    fun whatIsPlayedFromTheCarSaysSo() = mainTest {
        val it = Listening()
        try {
            it.nowPlaying.setSurface(ControlSurface.CAR)
            it.coordinator.player.play()
            assertEquals(HistorySource.CAR, it.app.lines(it.book.uuid).single().source)
        } finally {
            it.tearDown()
        }
    }

    /** Back to a line in the middle and to the last one, with the book playing on, and Undo. */
    @Test
    fun goingBackMovesTheAudiobookAndUndoPutsItWhereItWas() = mainTest {
        val it = Listening()
        try {
            it.app.history.at(-700_000.0)
            it.coordinator.player.play()
            for ((index, time) in listOf(400.0, 1_400.0, 2_400.0).withIndex()) {
                it.app.history.at(index * 60_000.0 - 600_000)
                it.coordinator.seekToBookProgress(time / 3_000)
            }
            val places = it.app.lines(it.book.uuid).filter { line -> line.kind == Kind.BEFORE_MOVE }
            assertEquals(3, places.size)

            for ((index, expected) in listOf(1 to 400.0, 2 to 1_400.0)) {
                val before = it.coordinator.bookTime
                assertTrue(it.app.history.goBack(it.book.uuid, places[index].place))
                assertEquals("the place of the line that was tapped", expected, it.coordinator.bookTime, 1.0)
                assertTrue("it was playing, and still is", it.coordinator.player.isPlaying)
                assertTrue("the place is saved, as the listener's own choice", waitUntil {
                    it.app.bookByUuid[it.book.uuid]?.progress?.let { p -> kotlin.math.abs(p * 3_000 - expected) < 2 } == true
                })
                val lines = it.app.lines(it.book.uuid)
                assertEquals("one line for going back, one for the voice there, and none for the move", listOf(Kind.WENT_BACK, Kind.STARTED), lines.takeLast(2).kinds())
                assertEquals(expected % 1_000, lines.last().place.clock ?: -1.0, 1.0)
                assertEquals(1, lines.count { line -> line.kind == Kind.WENT_BACK })

                it.app.history.undo()
                assertEquals(before, it.coordinator.bookTime, 1.0)
                assertNull(it.app.history.returned)
                val after = it.app.lines(it.book.uuid)
                assertEquals("it never was", listOf(Kind.BEFORE_MOVE, Kind.BEFORE_MOVE, Kind.BEFORE_MOVE), after.takeLast(3).kinds())
            }
        } finally {
            it.tearDown()
        }
    }

    /**
     * The words went with their screen, and would be there again when the book
     * is next opened: Undo then took the reader back to a place long left, and
     * saved it as their choice.
     */
    @Test
    fun undoIsNotOfferedForLong() = mainTest {
        val it = Listening()
        try {
            it.app.history.at(-700_000.0)
            it.coordinator.player.play()
            it.coordinator.seekToBookProgress(1_400.0 / 3_000)
            it.coordinator.seekToBookProgress(2_400.0 / 3_000)
            val place = it.app.lines(it.book.uuid).last { line -> line.kind == Kind.BEFORE_MOVE }.place
            assertTrue(it.app.history.goBack(it.book.uuid, place))
            val there = it.coordinator.bookTime

            it.app.history.at(-600_000.0)
            it.app.history.undo()
            assertEquals("a place long left is not gone back to", there, it.coordinator.bookTime, 1.0)
            assertNull(it.app.history.returned)
        } finally {
            it.tearDown()
        }
    }

    /**
     * Listening, a place that was read is found through the overlay the audio
     * was begun with: the book itself is not open. With none, the words say
     * where to look, and not that the place is gone.
     */
    @Test
    fun aPlaceThatWasReadIsFoundInTheAudio() = mainTest {
        val (stage, directory) = stage()
        try {
            val timeline = checkNotNull(stage.opened(ThreeNarratedChapters.epub()).timeline)
            val entry = checkNotNull(timeline.exactEntryForFragment("c2s5", ThreeNarratedChapters.href(2)))
            val book = SharedFixtures.book("Another Book", uuid = "55555555-5555-4555-8555-555555555557")
            val audio = AudiobookCoordinator(
                manifest = AudiobookManifest(
                    metadata = AudiobookManifest.Metadata(title = mapOf("und" to "Another Book")),
                    readingOrder = listOf(AudiobookManifest.Track(href = entry.audioHref, type = "audio/wav", duration = 90.0, title = "One")),
                ),
                source = AudiobookCoordinator.Source.Local(File(directory, "book.wav").also { it.writeBytes(ByteArray(8)) }),
                player = AudioPlayer(ScriptedBackend()), scope = stage.scope,
            )
            stage.app.books = stage.app.books + book
            stage.app.rebuildDerived()
            val read = HistoryPlace(ThreeNarratedChapters.place(2, "c2s5", 1.0).locator)

            stage.app.installListening(audio, book)
            assertTrue("nowhere to be found without the overlay", !stage.app.history.goBack(book.uuid, read))
            assertTrue(stage.app.history.mayBeInThePages(book.uuid))

            stage.app.installListening(audio, book, timeline = timeline)
            assertTrue(stage.app.history.goBack(book.uuid, read))
            assertEquals(entry.start, audio.bookTime, 0.1)
        } finally {
            stage.tearDown()
            directory.deleteRecursively()
        }
    }

    @Test
    fun nothingIsKeptWhenTheReaderTurnedItOff() = mainTest {
        val it = Listening()
        try {
            it.app.history.keeping = { HistoryKeeping(keeps = false) }
            it.coordinator.player.play()
            it.coordinator.skip(30.0)
            it.coordinator.player.pause()
            assertTrue(it.app.lines(it.book.uuid).isEmpty())
        } finally {
            it.tearDown()
        }
    }

    // The page

    private fun stage(): Pair<LatestPlaceStage, File> {
        val stage = LatestPlaceStage()
        val directory = temporaryDirectory("history")
        stage.app.useStore(LibraryStore("history", directory))
        stage.app.nowPlayingController = NowPlayingController(stage.scope).also { it.history = stage.app.history }
        return stage to directory
    }

    @Test
    fun readingLeavesItsTrailAndTheWayBack() = mainTest {
        val (stage, directory) = stage()
        try {
            val model = stage.reader(ThreeNarratedChapters.epub())
            model.setReaderVisible(true)
            model.open(ThreeNarratedChapters.pageSize)
            assertEquals(ReaderModel.Phase.Ready, model.phase)
            model.nextPage()
            model.nextPage()
            val read = model.pageIndex
            assertTrue("the stage has to have turned a page", read > 0)
            model.go(toChapter = 1)
            model.go(toChapter = 2)
            val last = model.pageIndex

            val lines = stage.app.lines(model.book.uuid)
            assertEquals("opened, and one jump: the second was on the heels of the first", listOf(Kind.OPENED, Kind.BEFORE_MOVE), lines.kinds())
            assertEquals("Chapter 3", lines.last().name)
            assertEquals("Chapter 1", lines.last().place.chapter)
            assertEquals(HistoryMode.READING, lines.last().mode)

            assertTrue(stage.app.history.goBack(model.book.uuid, lines.last().place))
            assertEquals(0 to read, model.chapterIndex to model.pageIndex)
            stage.app.history.undo()
            assertEquals(2 to last, model.chapterIndex to model.pageIndex)

            // Saved as chosen, or a move back this far is refused.
            assertTrue(stage.app.history.goBack(model.book.uuid, lines.last().place))
            model.saveProgress()
            val saved = stage.app.bookByUuid[model.book.uuid]?.position?.locator
            assertEquals(ThreeNarratedChapters.href(1), saved?.href)

            model.setReaderVisible(false)
            assertEquals(Kind.CLOSED, stage.app.lines(model.book.uuid).last().kind)
        } finally {
            stage.tearDown()
            directory.deleteRecursively()
        }
    }

    @Test
    fun narrationIsReadingAlongAndGoingBackTakesTheVoice() = mainTest {
        val (stage, directory) = stage()
        try {
            val model = stage.reader(ThreeNarratedChapters.epub())
            stage.app.history.at(-700_000.0)
            model.setReaderVisible(true)
            model.open(ThreeNarratedChapters.pageSize)
            val readalong = checkNotNull(model.readalong)
            stage.app.history.at(-600_000.0)
            model.cueNarration(5.0 / 90)
            assertEquals("c1s5", readalong.activeFragmentId)
            model.togglePlayback()
            assertTrue(readalong.player.isPlaying)
            stage.app.history.at(-500_000.0)
            readalong.seekToBookProgress(65.0 / 90)
            assertEquals("c3s5", readalong.activeFragmentId)

            val lines = stage.app.lines(model.book.uuid)
            val started = lines.first { it.kind == Kind.STARTED }
            assertEquals("a start is said once, by the attach or by the play", 1, lines.count { it.kind == Kind.STARTED })
            assertEquals(HistoryMode.READING_ALONG, started.mode)
            assertNotNull("heard, so to the second", started.place.audioHref)
            assertEquals("Chapter 1", started.place.chapter)

            assertTrue(stage.app.history.goBack(model.book.uuid, started.place))
            assertEquals("the voice", "c1s5", readalong.activeFragmentId)
            assertEquals("and the page", 0, model.chapterIndex)
            assertTrue("reading on aloud from there", readalong.player.isPlaying)
            stage.app.history.undo()
            assertEquals("c3s5", readalong.activeFragmentId)
            assertEquals(2, model.chapterIndex)

            // The phone goes into a pocket: the same voice, listened to.
            stage.app.setForeground(false)
            readalong.player.pause()
            assertEquals(HistoryMode.LISTENING, stage.app.lines(model.book.uuid).last().mode)
        } finally {
            stage.tearDown()
            directory.deleteRecursively()
        }
    }

    /** A place that was read, gone back to while the voice is on: the voice goes on from there. */
    /** A reader who turned Follow narration off named the place all the same. */
    @Test
    fun goingBackTurnsThePageThoughItDoesNotFollowTheVoice() = mainTest {
        val (stage, directory) = stage()
        try {
            val model = stage.reader(ThreeNarratedChapters.epub())
            stage.app.history.at(-700_000.0)
            model.setReaderVisible(true)
            model.open(ThreeNarratedChapters.pageSize)
            model.style = model.style.copy(followNarration = false)
            val readalong = checkNotNull(model.readalong)
            model.cueNarration(5.0 / 90)
            model.togglePlayback()
            readalong.player.pause()
            val heard = stage.app.lines(model.book.uuid).last { it.kind == Kind.STARTED }.place
            repeat(3) { model.nextPage() }
            val last = model.pageIndex
            val page = model.layout?.pageContainingFragment("c1s5")?.index
            assertTrue("the stage has to be on another page of the chapter", page != null && page < last && model.chapterIndex == 0)

            assertTrue(stage.app.history.goBack(model.book.uuid, heard))
            assertEquals("the voice", "c1s5", readalong.activeFragmentId)
            assertEquals("and the page", 0 to page, model.chapterIndex to model.pageIndex)
        } finally {
            stage.tearDown()
            directory.deleteRecursively()
        }
    }

    /**
     * A book with an audiobook of its own: that one stays in the player,
     * paused, while its reader turns pages. Undo takes them back to the page
     * they left, and not to where the audio was.
     */
    @Test
    fun goingBackOnThePageLeavesThePage() = mainTest {
        val (stage, directory) = stage()
        try {
            val model = stage.reader(ThreeNarratedChapters.epub())
            model.setReaderVisible(true)
            model.open(ThreeNarratedChapters.pageSize)
            val audio = Listening.audiobook(directory, stage.scope)
            audio.seekToBookProgress(0.9)
            stage.app.installListening(audio, model.book, BookContentService.Format.AUDIOBOOK)
            val heard = audio.bookTime
            model.nextPage()
            val page = model.pageIndex
            model.go(toChapter = 2)
            val last = model.pageIndex
            val read = stage.app.lines(model.book.uuid).last { it.kind == Kind.BEFORE_MOVE }.place

            assertTrue(stage.app.history.goBack(model.book.uuid, read))
            assertEquals(0 to page, model.chapterIndex to model.pageIndex)
            val line = stage.app.lines(model.book.uuid).last()
            assertEquals(Kind.WENT_BACK, line.kind)
            assertEquals("the page they left, and not the audio's place", "Chapter 3" to null, line.place.chapter to line.place.audioHref)
            assertEquals(HistoryMode.READING, line.mode)

            stage.app.history.undo()
            assertEquals(2 to last, model.chapterIndex to model.pageIndex)
            assertEquals("the audio stays where it was", heard, audio.bookTime, 1.0)
        } finally {
            stage.tearDown()
            directory.deleteRecursively()
        }
    }

    /** The system's theme or type size changed: the screen is built again, and its reader closed no book. */
    @Test
    fun aScreenBuiltAgainIsNoBookClosed() = mainTest {
        val (stage, directory) = stage()
        try {
            val model = stage.opened(ThreeNarratedChapters.epub())
            model.setReaderVisible(true)
            assertEquals(listOf(Kind.OPENED), stage.app.lines(model.book.uuid).kinds())
            model.setReaderVisible(false, isRebuilding = true)
            model.setReaderVisible(true)
            assertEquals(listOf(Kind.OPENED), stage.app.lines(model.book.uuid).kinds())
            model.setReaderVisible(false)
            assertEquals(listOf(Kind.OPENED, Kind.CLOSED), stage.app.lines(model.book.uuid).kinds())
        } finally {
            stage.tearDown()
            directory.deleteRecursively()
        }
    }

    @Test
    fun goingBackToAPageThatWasReadTakesTheVoiceThere() = mainTest {
        val (stage, directory) = stage()
        try {
            val model = stage.reader(ThreeNarratedChapters.epub())
            model.setReaderVisible(true)
            model.open(ThreeNarratedChapters.pageSize)
            model.nextPage()
            val page = model.pageIndex
            model.go(toChapter = 2)
            val read = stage.app.lines(model.book.uuid).last { it.kind == Kind.BEFORE_MOVE }.place
            assertNull(read.audioHref)
            model.togglePlayback()
            assertEquals("c3s0", model.readalong?.activeFragmentId)

            assertTrue(stage.app.history.goBack(model.book.uuid, read))
            assertEquals(0 to page, model.chapterIndex to model.pageIndex)
            assertTrue(model.isPlaying)
            assertTrue("${model.readalong?.activeFragmentId}", model.readalong?.activeFragmentId?.startsWith("c1") == true)
        } finally {
            stage.tearDown()
            directory.deleteRecursively()
        }
    }

    // The server

    private fun place(progress: Double) = ReadiumLocator(
        href = "OEBPS/ch2.xhtml", type = "application/xhtml+xml", title = "Chapter 2",
        locations = ReadiumLocator.Locations(progression = progress, totalProgression = progress),
    )

    @Test
    fun anotherDevicesPlaceIsToldWithTheOneItReplaced() = mainTest {
        val (stage, directory) = stage()
        try {
            val uuids = (1..3).map { "00000000-0000-4000-8000-00000000000$it" }
            stage.app.books = uuids.map {
                SharedFixtures.book("Book $it", uuid = it).copy(position = StoredPosition(locator = place(0.2), timestamp = 1_000.0))
            }
            stage.app.rebuildDerived()
            suspend fun answer(uuid: String, progress: Double, stamp: Double) {
                stage.server.answer(Endpoint.book(uuid), json = ScriptedServer.book(uuid, "Book", place(progress), stamp))
                stage.app.refresh(stage.app.books.single { it.uuid == uuid })
            }
            // The device's own places, come back: no news.
            for (uuid in uuids) answer(uuid, 0.2, 1_000.0)
            for (uuid in uuids) assertTrue(stage.app.lines(uuid).isEmpty())

            answer(uuids[1], 0.6, 2_000.0)
            answer(uuids[2], 0.7, 2_000.0)
            // And told once, however often the server says it.
            answer(uuids[2], 0.7, 2_000.0)
            assertTrue(waitUntil { stage.app.lines(uuids[2]).size == 2 })
            assertTrue("the first book is as it was", stage.app.lines(uuids[0]).isEmpty())
            for ((uuid, progress) in listOf(uuids[1] to 0.6, uuids[2] to 0.7)) {
                val lines = stage.app.lines(uuid)
                assertEquals(listOf(Kind.PLACE_BEFORE, Kind.SERVER_PLACE), lines.kinds())
                assertEquals(listOf(0.2, progress), lines.map { it.place.progress })
                assertTrue(lines.all { it.source == HistorySource.OTHER })
            }

            // An older place than the one here, from a device that was behind.
            assertTrue(stage.app.writePosition(place(0.8), 9_000.0, uuids[1], PositionOrigin.CHOSEN))
            answer(uuids[1], 0.3, 5_000.0)
            assertTrue(waitUntil { stage.app.lines(uuids[1]).size == 4 })
            assertEquals(listOf(Kind.SERVER_OLDER, Kind.KEPT_PLACE), stage.app.lines(uuids[1]).takeLast(2).kinds())
            assertEquals("the place here stands", 0.8, stage.app.bookByUuid[uuids[1]]?.progress ?: 0.0, 1e-9)
        } finally {
            stage.tearDown()
            directory.deleteRecursively()
        }
    }

    /**
     * A page turned with no signal is newer than the place the server turns
     * out to hold, and gives way to it where that is further on: the history
     * says what happened, not what the clocks say.
     */
    @Test
    fun aPlaceTheServerWasNeverAskedAboutGivesWay() = mainTest {
        val (stage, directory) = stage()
        try {
            val model = stage.reader(ThreeNarratedChapters.epub())
            val uuid = model.book.uuid
            stage.app.books = stage.app.books.map {
                if (it.uuid == uuid) it.copy(position = StoredPosition(locator = place(0.01), timestamp = 9_000.0, unchecked = true)) else it
            }
            stage.app.rebuildDerived()
            checkNotNull(model.onServerPlace).invoke(StoredPosition(locator = place(0.6), timestamp = 5_000.0))
            assertEquals("the server's place was taken", 0.6, stage.app.bookByUuid[uuid]?.progress ?: 0.0, 1e-9)

            assertTrue(waitUntil { stage.app.lines(uuid).size == 2 })
            val lines = stage.app.lines(uuid)
            assertEquals(listOf(Kind.PLACE_BEFORE, Kind.SERVER_PLACE), lines.kinds())
            assertEquals(listOf(0.01, 0.6), lines.map { it.place.progress })
        } finally {
            stage.tearDown()
            directory.deleteRecursively()
        }
    }

    /** The libraries of other servers stay on the device when it moves to another, and "all" is all of them. */
    @Test
    fun clearingReachesTheLibrariesOfOtherServers() = mainTest {
        val (stage, directory) = stage()
        try {
            val uuid = "00000000-0000-4000-8000-000000000001"
            val now = ProgressService.now()
            fun line() = HistoryEvent(uuid, now, Kind.TICK, HistoryPlace(place(0.2)), HistoryMode.READING, HistorySource.DEVICE)
            val others = listOf("https://one.example", "https://two.example").map { LibraryStore(it, directory) }
            for (store in others + checkNotNull(stage.app.historyStore)) store.addHistory(line())

            stage.app.history.clear()

            assertTrue(stage.app.lines(uuid).isEmpty())
            for (store in others) assertEquals(store.url.name, 0, store.history(uuid).size)
        } finally {
            stage.tearDown()
            directory.deleteRecursively()
        }
    }

    /** A place delivered by this device comes back with the next refresh, and is nobody else's. */
    @Test
    fun aPlaceSentFromHereIsNoNewsWhenItComesBack() = mainTest {
        val (stage, directory) = stage()
        try {
            val model = stage.opened(ThreeNarratedChapters.epub())
            val uuid = model.book.uuid
            model.setReaderVisible(true)
            model.go(toChapter = 1)
            model.saveProgress()
            assertTrue("the place has to have been kept", waitUntil { stage.app.bookByUuid[uuid]?.position != null })
            val sent = checkNotNull(stage.app.bookByUuid[uuid]?.position)
            assertTrue(
                "the place has to have been sent",
                waitUntil { stage.app.history.standing(uuid) == BookHistory.Standing.UpToDate(sent.timestamp) },
            )

            // Before the jump, which saves in its own time.
            stage.server.refuseWrites()
            model.go(toChapter = 2)
            model.saveProgress()
            assertTrue(waitUntil { stage.app.history.standing(uuid) == BookHistory.Standing.Waiting(sent.timestamp) })
            stage.serve(model, sent.locator, sent.timestamp)
            stage.app.refresh(model.book)

            val kinds = stage.app.lines(uuid).kinds()
            assertTrue("$kinds", kinds.none { it == Kind.SERVER_PLACE || it == Kind.SERVER_OLDER })
        } finally {
            stage.tearDown()
            directory.deleteRecursively()
        }
    }

    // The reader's own books

    @Test
    fun aBookOfTheReadersOwnKeepsItsHistoryHereAndTakesItAlong() = mainTest {
        val scope = testScope()
        val fixtures = LocalFixtures(scope)
        fixtures.importAndWait(fixtures.pick("readalong"))
        val server = temporaryDirectory("history-server")
        try {
            val app = testApp(scope)
            app.useStore(LibraryStore("server", server))
            val settings = PlaybackSettingsForTests.make()
            LocalBooksWiring.connect(app, fixtures.library, settings, ask = null)
            app.localBooksLoaded()
            val book = fixtures.library.books.single()
            app.history.recorder.moving(
                book.uuid, "Chapter 2", HistoryMode.READING, HistorySource.DEVICE, HistoryPlace(place(0.2), chapter = "Chapter 1", progress = 0.2),
            )
            assertEquals(1, app.lines(book.uuid).size)
            assertEquals(BookHistory.Standing.NoServer, app.history.standing(book.uuid))
            assertTrue("in the device's file, not the server's", LibraryStore("server", server).history(book.uuid).isEmpty())

            fixtures.library.remove(listOf(book.uuid))
            assertEquals("Undo brings it back", 1, checkNotNull(fixtures.library.store).history(book.uuid).size)
            fixtures.library.commitPendingRemoval()
            assertTrue(waitUntil { checkNotNull(fixtures.library.store).history(book.uuid).isEmpty() })
        } finally {
            scope.close()
            fixtures.base.deleteRecursively()
            server.deleteRecursively()
        }
    }
}
