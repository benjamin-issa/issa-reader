package com.benjaminissa.issareader.app.model

import com.benjaminissa.issareader.app.AppSuite
import com.benjaminissa.issareader.app.ScriptedServer
import com.benjaminissa.issareader.app.mainTest
import com.benjaminissa.issareader.app.reader.PageSize
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.app.ReaderOpening
import com.benjaminissa.issareader.app.reader.ThreeNarratedChapters
import com.benjaminissa.issareader.app.temporaryDirectory
import com.benjaminissa.issareader.app.waitUntil
import com.benjaminissa.issareader.core.model.AudioAnchor
import com.benjaminissa.issareader.core.model.ReadiumLocator
import com.benjaminissa.issareader.core.networking.Endpoint
import com.benjaminissa.issareader.core.store.LibraryStore
import com.benjaminissa.issareader.core.sync.MutationQueue
import com.benjaminissa.issareader.core.sync.PositionOrigin
import kotlinx.coroutines.delay
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.time.Duration.Companion.milliseconds

/**
 * IR-11: a book with no place on this device, opened while its server cannot
 * be reached. "No place here" is not "no place": it may have been read on
 * another device. Its front page used to be saved as the newest place, and
 * replaced the real one on every device once the server was back.
 *
 * And the ordinary book that looks the same from here, downloaded new and
 * read on a plane, has to keep its place and reach the server later.
 */
class PlaceNotAskedTest : AppSuite() {
    /** An app signed in, with a store and a queue, and one downloaded book no place is known for. */
    private class Offline(val stage: LatestPlaceStage, val store: LibraryStore) {
        val app get() = stage.app
        val server get() = stage.server
        lateinit var model: ReaderModel
        val uuid get() = model.book.uuid
        val place get() = app.books.first { it.uuid == uuid }.position

        fun goOffline() {
            server.lose(Endpoint.positions(uuid))
            server.lose(Endpoint.book(uuid))
            server.lose(Endpoint.books)
            server.refuseWrites()
        }

        /** The server is back, holding [place] from another device, or nothing. */
        suspend fun comeBack(place: ReadiumLocator?, timestamp: Double = LatestPlaceStage.NEWER_STAMP) {
            val book = if (place == null) {
                ScriptedServer.book(uuid, model.book.title)
            } else {
                ScriptedServer.book(uuid, model.book.title, place, timestamp)
            }
            if (place == null) server.answer(Endpoint.positions(uuid), status = 404, json = emptyMap<String, Any>()) else server.answer(Endpoint.positions(uuid), json = book["position"])
            server.answer(Endpoint.book(uuid), json = book)
            server.answer(Endpoint.books, json = listOf(book))
            server.acceptWrites()
        }

        fun sent(): List<String> = server.requests()
            .filter { it.method == "POST" && it.path == Endpoint.positions(uuid) }.map { it.body }

        suspend fun waiting() = MutationQueue(store).use { it.pending() }.count { it.kind == MutationQueue.Kind.POSITION }
    }

    private fun offline(epub: ByteArray = ReaderOpening.aliceFixture(), body: suspend (Offline) -> Unit) = mainTest {
        val stage = LatestPlaceStage()
        val directory = temporaryDirectory("place-not-asked")
        try {
            val store = LibraryStore(stage.server.url.toString(), directory)
            stage.app.useStore(store)
            stage.app.latestPlaceWait = 2_000.milliseconds
            val setting = Offline(stage, store)
            setting.model = stage.reader(epub)
            setting.goOffline()
            body(setting)
        } finally {
            stage.tearDown()
            directory.deleteRecursively()
        }
    }

    private suspend fun Offline.open() {
        model.open(PageSize(340.0, 560.0))
        assertEquals(ReaderModel.Phase.Ready, model.phase)
        assertTrue(model.pageCount > 3 || (model.epubPackage?.spine?.size ?: 0) > 3)
    }

    private suspend fun Offline.turnPages(count: Int) {
        repeat(count) { model.nextPage() }
        model.saveProgress()
    }

    @Test
    fun `opened and closed without a server, the front page is saved nowhere`() = offline { it.apply {
        open()
        model.saveProgress()
        assertNull("the front page became the reader's place", place)
        assertEquals(0, waiting())

        comeBack(LatestPlaceStage.laterChapter(model))
        app.cameBackOnline()
        app.refreshLibrary()
        delay(200)
        assertEquals("the front page went over the place read to elsewhere", emptyList<String>(), sent())
        assertEquals(0.6, place?.locator?.totalProgression ?: 0.0, 0.0001)
    } }

    @Test
    fun `pages read without a server are kept here, and sent when it turns out to have none`() = offline { it.apply {
        open()
        turnPages(3)
        val kept = checkNotNull(place) { "a chapter read offline was not kept" }
        assertEquals("and not queued over a place nobody has asked about", 0, waiting())
        val stored = store.allBooks().first { it.uuid == uuid }.position
        assertEquals("the place outlives the app", kept.timestamp, stored?.timestamp)
        assertEquals("and so does its not having been asked about", true, stored?.unchecked)

        comeBack(null)
        app.cameBackOnline()
        assertEquals(1, sent().size)
        assertTrue(sent().single().contains(kept.locator.href))
        assertEquals(kept.timestamp, place?.timestamp)

        // And from here on it is an ordinary book.
        turnPages(1)
        assertEquals(2, sent().size)
    } }

    @Test
    fun `a library refresh sends a kept place too`() = offline { it.apply {
        open()
        turnPages(3)
        comeBack(null)
        app.refreshLibrary()
        assertTrue("the refresh left it unsent", waitUntil { sent().size == 1 })
    } }

    @Test
    fun `a further place on the server stands, and the open book asks its reader`() = offline { it.apply {
        open()
        turnPages(3)
        val here = model.placeToSave()?.locator
        comeBack(LatestPlaceStage.laterChapter(model))
        app.cameBackOnline()

        assertEquals("the pages turned offline went over the real place", emptyList<String>(), sent())
        assertEquals(0.6, place?.locator?.totalProgression ?: 0.0, 0.0001)
        assertTrue("the reader was never asked", waitUntil { model.latestPlaceOffer != null })

        // Nothing is written behind the question.
        model.saveProgress()
        assertEquals(emptyList<String>(), sent())

        // Stay Here: the next page is theirs, and goes.
        model.answerLatestPlace(checkNotNull(model.latestPlaceOffer), goThere = false)
        assertEquals(here?.href, model.placeToSave()?.locator?.href)
        turnPages(1)
        assertTrue(waitUntil { sent().isNotEmpty() })
    } }

    /**
     * The voice was already reading when the server came back: nothing it
     * passes goes over the real place, and the reader is asked when it stops.
     * Whichever clock the real place is on, and however often they press Play
     * before they answer.
     */
    @Test
    fun `a voice going on from the front does not carry over the real place`() {
        val text = ThreeNarratedChapters.place(3, "c3s5", LatestPlaceStage.NEWER_STAMP).locator
        val audio = ReadiumLocator(
            href = "OEBPS/audio.wav", type = "audio/wav",
            locations = ReadiumLocator.Locations(progression = 0.75, totalProgression = 0.75),
        )
        for (elsewhere in listOf(text, audio)) offline(ThreeNarratedChapters.epub()) { it.apply {
            model.setReaderVisible(true)
            model.open(ThreeNarratedChapters.pageSize)
            val readalong = checkNotNull(model.readalong)
            model.cueNarration(5.0 / 90)
            model.togglePlayback()
            assertTrue(readalong.player.isPlaying)
            model.saveProgress()

            comeBack(elsewhere)
            app.cameBackOnline()
            app.refreshLibrary()
            readalong.seekToBookProgress(12.0 / 90)
            model.saveProgress()
            delay(200)
            assertEquals("the voice went over the real place", emptyList<String>(), sent())
            assertEquals(elsewhere.locations?.totalProgression, place?.locator?.totalProgression)
            assertTrue("and it goes on reading", readalong.player.isPlaying)

            readalong.player.pause()
            assertTrue("the reader was never asked", waitUntil { model.latestPlaceOffer != null })
            readalong.player.play()
            readalong.seekToBookProgress(20.0 / 90)
            model.saveProgress()
            delay(200)
            assertEquals("Play is not an answer", emptyList<String>(), sent())
            readalong.player.pause()
            assertTrue("the reader was not asked again", waitUntil { model.latestPlaceOffer != null })

            model.answerLatestPlace(checkNotNull(model.latestPlaceOffer), goThere = false)
            assertTrue("their answer was that they are here", waitUntil { sent().isNotEmpty() })
        } }
    }

    @Test
    fun `Go There takes the reader to it and writes nothing`() = offline { it.apply {
        open()
        turnPages(3)
        comeBack(LatestPlaceStage.laterChapter(model))
        app.cameBackOnline()
        assertTrue(waitUntil { model.latestPlaceOffer != null })
        model.answerLatestPlace(checkNotNull(model.latestPlaceOffer), goThere = true)
        assertTrue(waitUntil { model.chapterIndex == 3 })
        model.saveProgress()
        assertEquals(emptyList<String>(), sent())
    } }

    @Test
    fun `the first page turned once the server is back asks before it is sent`() = offline { it.apply {
        open()
        comeBack(LatestPlaceStage.laterChapter(model))
        turnPages(1)
        assertEquals(emptyList<String>(), sent())
        assertTrue(waitUntil { model.latestPlaceOffer != null })
    } }

    @Test
    fun `a place further on here is kept over an earlier one on the server`() = offline { it.apply {
        open()
        app.writePosition(LatestPlaceStage.laterChapter(model), System.currentTimeMillis().toDouble(), uuid, PositionOrigin.CHOSEN)
        assertNotNull(place)
        val early = LatestPlaceStage.laterChapter(model).copy(locations = ReadiumLocator.Locations(progression = 0.1, totalProgression = 0.05))
        comeBack(early)
        app.cameBackOnline()
        assertEquals(1, sent().size)
        assertEquals(0.6, place?.locator?.totalProgression ?: 0.0, 0.0001)
    } }

    @Test
    fun `listening without a server is kept, and never goes over a reading place`() = offline { it.apply {
        fun audio(at: Double) = ReadiumLocator(
            href = "Audio/01.mp3", type = "audio/mpeg",
            locations = ReadiumLocator.Locations(progression = at, totalProgression = at),
        )
        val now = System.currentTimeMillis().toDouble()
        assertTrue(app.writePosition(audio(0.001), now, uuid, PositionOrigin.DERIVED))
        assertTrue(app.writePosition(audio(0.2), now + 15_000, uuid, PositionOrigin.DERIVED))
        assertEquals("listened to on a plane, and kept", 0.2, place?.locator?.totalProgression ?: 0.0, 0.0001)
        assertEquals(0, waiting())
        store.setAudioAnchor(AudioAnchor("Audio/01.mp3", offset = 42.0, writtenAt = now / 1000 + 15), uuid)

        comeBack(LatestPlaceStage.laterChapter(model.also { m -> m.open(PageSize(340.0, 560.0)) }))
        app.cameBackOnline()
        assertEquals(emptyList<String>(), sent())
        assertEquals(0.6, place?.locator?.totalProgression ?: 0.0, 0.0001)
        assertFalse(place?.locator?.isAudioScaled ?: true)
        assertTrue("the next listen would start from the place that gave way", waitUntil { store.audioAnchor(uuid) == null })
    } }

    @Test
    fun `turning back from the server's place is the reader's choice, and is sent`() = offline { it.apply {
        // Named from another copy of the same book: this one is not open yet.
        comeBack(LatestPlaceStage.laterChapter(stage.opened()))
        open()
        assertEquals("opened where the server says", 3, model.chapterIndex)
        model.turnChapter(forward = false)
        model.turnChapter(forward = false)
        model.saveProgress()
        assertTrue("the page back was not sent", waitUntil { sent().isNotEmpty() })
        assertTrue("the page went back and the place did not", (place?.locator?.totalProgression ?: 1.0) < 0.6)
    } }

    @Test
    fun `a new book opened with the server there is saved where it opens`() = offline { it.apply {
        comeBack(null)
        open()
        model.saveProgress()
        assertTrue("a new book's place never reached the server", waitUntil { sent().isNotEmpty() })
        assertEquals("and it went once", 1, sent().size)
        assertNotNull(place)
    } }
}
