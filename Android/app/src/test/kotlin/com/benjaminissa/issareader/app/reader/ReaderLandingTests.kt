package com.benjaminissa.issareader.app.reader

import com.benjaminissa.issareader.app.Answer
import com.benjaminissa.issareader.app.AppSuite
import com.benjaminissa.issareader.app.ReaderOpening
import com.benjaminissa.issareader.app.SharedFixtures
import com.benjaminissa.issareader.app.StubServer
import com.benjaminissa.issareader.app.close
import com.benjaminissa.issareader.app.mainTest
import com.benjaminissa.issareader.app.testScope
import com.benjaminissa.issareader.app.testServices
import com.benjaminissa.issareader.core.model.AudioAnchor
import com.benjaminissa.issareader.core.model.ReadiumLocator
import com.benjaminissa.issareader.core.model.StoredPosition
import com.benjaminissa.issareader.epub.EpubPackage
import com.benjaminissa.issareader.epub.SmilParser
import com.benjaminissa.issareader.testing.Fixtures
import kotlinx.coroutines.CoroutineScope
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Which chapter opening a book lands on. Ported from `ReaderLandingTests.swift`.
 */
class ReaderLandingTest : AppSuite() {
    private fun epubPackage(): EpubPackage = EpubPackage.open(Fixtures.epub("readalong.epub"))

    private fun audioLocator(href: String, progress: Double?) = ReadiumLocator(
        href = href, type = "audio/mpeg", locations = ReadiumLocator.Locations(totalProgression = progress),
    )

    /**
     * When the place was written, as a server stamps it: epoch milliseconds,
     * a realistic one. Anchors are stamped in epoch seconds, a second after or a
     * minute before it, so a slip between the two units turns every answer round.
     */
    private val placeWrittenAt = 1_766_000_000_000.0

    /** The instant the open hands the landing, made the way the open makes it. */
    private val storedAt = StoredPosition(locator = audioLocator("x", 0.0), timestamp = placeWrittenAt).writtenAt

    /** An anchor written a second after the place: the car went on playing after the place was saved. */
    private fun newerAnchor(href: String, offset: Double = 1.0) = AudioAnchor(audioHref = href, offset = offset, writtenAt = placeWrittenAt / 1000 + 1)

    /** An anchor written a minute before it: the voice stopped, and the reader read on. */
    private fun olderAnchor(href: String, offset: Double = 1.0) = AudioAnchor(audioHref = href, offset = offset, writtenAt = placeWrittenAt / 1000 - 60)

    /** An anchor written with the place by the audiobook engine, its clock reading a millisecond earlier. */
    private fun sameMomentAnchor(href: String, offset: Double = 1.0) = AudioAnchor(audioHref = href, offset = offset, writtenAt = placeWrittenAt / 1000 - 0.001)

    /** An audio position written by the car lands on the sentence its anchor names. */
    @Test
    fun anAudioPositionWrittenByTheCarLandsOnTheSentenceItsAnchorNames() {
        val epubPackage = epubPackage()
        val landing = ReaderModel.resolveLanding(
            stored = audioLocator("OEBPS/Audio/track2.mp3", 0.9),
            storedAt = storedAt,
            anchor = newerAnchor("OEBPS/Audio/track2.mp3"),
            epubPackage = epubPackage, timeline = SmilParser.timeline(epubPackage),
        )

        assertEquals(ReaderModel.Landing.How.AUDIO_ANCHOR, landing.how)
        assertEquals("track two narrates the second chapter", 1, landing.index)
        assertEquals(listOf("ch02-s0"), landing.restoring?.locations?.fragments)
    }

    /** An anchor naming the original upload falls back to progression. */
    @Test
    fun anAnchorNamingTheOriginalUploadFallsBackToProgression() {
        val epubPackage = epubPackage()
        val stored = audioLocator("The Outsider.mp3", 0.5181)
        val landing = ReaderModel.resolveLanding(
            stored = stored,
            storedAt = storedAt,
            anchor = newerAnchor("The Outsider.mp3", offset = 16.0),
            epubPackage = epubPackage, timeline = SmilParser.timeline(epubPackage),
        )

        assertEquals(ReaderModel.Landing.How.PROGRESSION, landing.how)
        val expected = checkNotNull(ReaderModel.spinePosition(0.5181, epubPackage))
        assertEquals(expected.first, landing.index)
    }

    /** A text position is untouched by the anchor. */
    @Test
    fun aTextPositionIsUntouchedByTheAnchor() {
        val epubPackage = epubPackage()
        val stored = ReadiumLocator(
            href = "OEBPS/ch02.xhtml", type = "application/xhtml+xml",
            locations = ReadiumLocator.Locations(fragments = listOf("ch02-s1"), totalProgression = 0.8),
        )
        val landing = ReaderModel.resolveLanding(
            stored = stored,
            storedAt = storedAt,
            anchor = newerAnchor("OEBPS/Audio/track1.mp3", offset = 0.0),
            epubPackage = epubPackage, timeline = SmilParser.timeline(epubPackage),
        )

        assertEquals(ReaderModel.Landing.How.STORED_HREF, landing.how)
        assertEquals(1, landing.index)
        assertEquals("the reader's own locator, not a synthesised one", stored, landing.restoring)
    }

    /** Where the fixture's first tenth is: the first chapter, not the one track two narrates. */
    private fun earlyLanding(epubPackage: EpubPackage): Int {
        val expected = checkNotNull(ReaderModel.spinePosition(0.1, epubPackage)).first
        assertNotEquals("the fraction has to land somewhere the anchor does not", 1, expected)
        return expected
    }

    /**
     * An anchor older than the place lands by the place's fraction: narrate a
     * while, read on in silence, and the anchor names where the voice stopped,
     * which the reader has since left (F009).
     */
    @Test
    fun anOlderAnchorLandsByProgression() {
        val epubPackage = epubPackage()
        val landing = ReaderModel.resolveLanding(
            stored = audioLocator("OEBPS/Audio/track2.mp3", 0.1),
            storedAt = storedAt,
            anchor = olderAnchor("OEBPS/Audio/track2.mp3"),
            epubPackage = epubPackage, timeline = SmilParser.timeline(epubPackage),
        )

        assertEquals(ReaderModel.Landing.How.PROGRESSION, landing.how)
        assertEquals(earlyLanding(epubPackage), landing.index)
    }

    /** An anchor newer than the place lands on the sentence it names, a second's difference across the two units. */
    @Test
    fun aNewerAnchorLandsOnTheAudioAnchor() {
        val epubPackage = epubPackage()
        earlyLanding(epubPackage)
        val landing = ReaderModel.resolveLanding(
            stored = audioLocator("OEBPS/Audio/track2.mp3", 0.1),
            storedAt = storedAt,
            anchor = newerAnchor("OEBPS/Audio/track2.mp3"),
            epubPackage = epubPackage, timeline = SmilParser.timeline(epubPackage),
        )

        assertEquals(ReaderModel.Landing.How.AUDIO_ANCHOR, landing.how)
        assertEquals(1, landing.index)
        assertEquals(listOf("ch02-s0"), landing.restoring?.locations?.fragments)
    }

    /**
     * This device's own listening: the engine wrote the place and its anchor
     * together, the anchor's clock a millisecond earlier. They are one record,
     * and the anchor's sentence is the exact place.
     */
    @Test
    fun anAnchorWrittenWithThePlaceLandsOnItsSentence() {
        val epubPackage = epubPackage()
        earlyLanding(epubPackage)
        val landing = ReaderModel.resolveLanding(
            stored = audioLocator("OEBPS/Audio/track2.mp3", 0.1),
            storedAt = storedAt,
            anchor = sameMomentAnchor("OEBPS/Audio/track2.mp3"),
            epubPackage = epubPackage, timeline = SmilParser.timeline(epubPackage),
        )

        assertEquals(ReaderModel.Landing.How.AUDIO_ANCHOR, landing.how)
        assertEquals(1, landing.index)
    }

    /** An older anchor is still better than the front of the book, for a place with no fraction to go by. */
    @Test
    fun anOlderAnchorIsTheLastResortWithoutProgression() {
        val epubPackage = epubPackage()
        val landing = ReaderModel.resolveLanding(
            stored = audioLocator("OEBPS/Audio/track2.mp3", null),
            storedAt = storedAt,
            anchor = olderAnchor("OEBPS/Audio/track2.mp3"),
            epubPackage = epubPackage, timeline = SmilParser.timeline(epubPackage),
        )

        assertEquals(ReaderModel.Landing.How.OLDER_AUDIO_ANCHOR, landing.how)
        assertEquals(1, landing.index)
        assertEquals(listOf("ch02-s0"), landing.restoring?.locations?.fragments)
    }

    /** Opening the book on an audio place with an older anchor lands by its fraction, and closing it writes nothing. */
    @Test
    fun anOpenWithAnOlderAnchorLandsByProgressionAndWritesNothing() = mainTest {
        val chapter = opened(olderAnchor("OEBPS/Audio/track2.mp3")) { model, written ->
            model.saveProgress()
            assertEquals("restored and unmoved: nothing to write", 0, written.size)
        }
        assertEquals(earlyLanding(epubPackage()), chapter)
    }

    /** And on one with a newer anchor, on the sentence the anchor names, writing nothing either. */
    @Test
    fun anOpenWithANewerAnchorLandsOnItAndWritesNothing() = mainTest {
        val chapter = opened(newerAnchor("OEBPS/Audio/track2.mp3")) { model, written ->
            val layout = checkNotNull(model.layout)
            assertEquals(layout.pageContainingFragment("ch02-s0")?.index, model.pageIndex)
            model.saveProgress()
            assertEquals("restored and unmoved: nothing to write", 0, written.size)
        }
        assertEquals(1, chapter)
    }

    /**
     * The read-along fixture opened by `open` itself on an audio place written
     * at [placeWrittenAt], with [anchor] the one the device holds; [body] runs
     * on the opened model. Returns the chapter it landed on.
     */
    private suspend fun opened(anchor: AudioAnchor, body: suspend (ReaderModel, List<ReadiumLocator>) -> Unit): Int {
        val scope = testScope()
        val stored = StoredPosition(locator = audioLocator("OEBPS/Audio/track2.mp3", 0.1), timestamp = placeWrittenAt)
        val opening = ReaderOpening(ReaderOpening.readalongFixture(), position = stored)
        try {
            val model = opening.model(scope)
            val written = ArrayList<ReadiumLocator>()
            model.enqueuePosition = { locator, _, _ ->
                written.add(locator)
                true
            }
            model.loadAudioAnchor = { anchor }
            model.open(PageSize(340.0, 560.0))
            assertEquals(ReaderModel.Phase.Ready, model.phase)
            model.cancelPendingSave()
            body(model, written)
            return model.chapterIndex
        } finally {
            opening.tearDown()
            scope.close()
        }
    }
}

/**
 * The line past which the model is never shown anything. Ported from
 * `ReadingBoundaryTests.swift`, less the index's half (see PORTING.md).
 */
class ReadingBoundaryTest : AppSuite() {
    /** Chapter I of the fixture: two wrappers in front are why this is 2. */
    private val chapterI = 2

    /** A reader with a chapter laid out, without a server or a download. */
    private suspend fun opened(scope: CoroutineScope, server: StubServer, spine: Int): ReaderModel {
        val model = ReaderModel(SharedFixtures.book("Alice", uuid = "alice-uuid"), server.session(), testServices(scope))
        model.epubPackage = EpubPackage.open(Fixtures.epub("alice.epub"))
        model.resize(PageSize(340.0, 560.0))
        model.go(toChapter = spine)
        return model
    }

    /** The boundary is the end of what the page paints. */
    @Test
    fun boundaryIsThePaintedEnd() = mainTest {
        val scope = testScope()
        val server = StubServer { Answer(404) }
        try {
            val model = opened(scope, server, chapterI)
            val layout = checkNotNull(model.layout)
            val page = checkNotNull(model.currentPage)

            val boundary = checkNotNull(model.readingBoundary())
            assertEquals(chapterI, boundary.spineIndex)
            assertEquals(layout.paintedCharacterRange(page).end, boundary.charOffset)
            assertEquals(1, boundary.pageNumber)
            assertEquals(ReadingBoundary.Kind.PAGE_END, boundary.kind)
        } finally {
            server.close()
            scope.close()
        }
    }

    /** Turning the page moves the boundary with it. */
    @Test
    fun boundaryFollowsThePage() = mainTest {
        val scope = testScope()
        val server = StubServer { Answer(404) }
        try {
            val model = opened(scope, server, chapterI)
            assertTrue("the chapter has to run to more than two pages", model.pageCount > 2)
            val first = checkNotNull(model.readingBoundary())

            model.nextPage()
            val second = checkNotNull(model.readingBoundary())
            assertTrue(second.charOffset > first.charOffset)
            assertEquals(2, second.pageNumber)

            val layout = checkNotNull(model.layout)
            val page = checkNotNull(model.currentPage)
            assertEquals(layout.paintedCharacterRange(page).end, second.charOffset)
        } finally {
            server.close()
            scope.close()
        }
    }
}
