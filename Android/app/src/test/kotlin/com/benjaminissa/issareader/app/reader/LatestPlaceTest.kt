package com.benjaminissa.issareader.app.reader

import com.benjaminissa.issareader.app.AppSuite
import com.benjaminissa.issareader.app.ReaderOpening
import com.benjaminissa.issareader.app.TestEpub
import com.benjaminissa.issareader.app.close
import com.benjaminissa.issareader.app.mainTest
import com.benjaminissa.issareader.app.settle
import com.benjaminissa.issareader.app.testScope
import com.benjaminissa.issareader.app.waitUntil
import com.benjaminissa.issareader.core.model.ReadiumLocator
import com.benjaminissa.issareader.core.model.StoredPosition
import com.benjaminissa.issareader.core.sync.PositionOrigin
import com.benjaminissa.issareader.render.LocatorAnchoring
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.IOException

/**
 * Asking before this reader's place is written over a newer one read on
 * another device (F001, F008): the check, the hold it puts on saves, the
 * offer, and both answers. Every way the hold can end is followed by a move
 * and exactly one write, since a hold that never lifted would leave a reader
 * silently saving nothing. The Android twin of `LatestPlaceTests.swift`.
 */
class LatestPlaceTest : AppSuite() {
    private val pageSize = PageSize(340.0, 560.0)
    private val openings = ArrayList<ReaderOpening>()

    @After
    fun tearDown() = openings.forEach { it.tearDown() }

    /** When this reader's place was written, in epoch milliseconds, as a server stamps it. */
    private val storedAt = 1_766_000_000_000.0

    /** And when another device wrote a newer one, a minute later. */
    private val newerAt = storedAt + 60_000

    private fun paragraphs(prefix: String): String =
        (0 until 60).joinToString("") { "<p>Sentence $it of the $prefix chapter, long enough to take a line or two of the page. </p>" }

    private val chapters = listOf(
        TestEpub.Chapter("one", "One", paragraphs("first")),
        TestEpub.Chapter("two", "Two", paragraphs("second")),
        TestEpub.Chapter("three", "Three", paragraphs("third")),
    )

    private fun place(href: String, progression: Double, total: Double, title: String? = null, at: Double) = StoredPosition(
        locator = ReadiumLocator(
            href = href,
            type = "application/xhtml+xml",
            title = title,
            locations = ReadiumLocator.Locations(progression = progression, totalProgression = total),
        ),
        timestamp = at,
    )

    /** Where this reader opens: the middle of the first chapter. */
    private val stored = place("OEBPS/one.xhtml", 0.5, 0.17, "One", storedAt)

    /** Where another device has read to since: the middle of the third, under a name of its own for the chapter. */
    private val newer = place("OEBPS/three.xhtml", 0.5, 0.83, "The Third Chapter", newerAt)

    private class Reading(val model: ReaderModel, val written: MutableList<Pair<ReadiumLocator, PositionOrigin>>) {
        /** The answers the check is given, one per check. */
        var fetched = 0
    }

    private fun run(body: suspend (CoroutineScope) -> Unit) = mainTest {
        val scope = testScope()
        try {
            body(scope)
        } finally {
            scope.close()
        }
    }

    /** A server book opened on [at], writing into [Reading.written], with nothing written yet. */
    private suspend fun reading(
        scope: CoroutineScope,
        epub: ByteArray = TestEpub.data(chapters = chapters),
        at: StoredPosition = stored,
    ): Reading {
        val opening = ReaderOpening(epub, position = at).also { openings += it }
        val model = opening.model(scope)
        val written = ArrayList<Pair<ReadiumLocator, PositionOrigin>>()
        model.enqueuePosition = { locator, _, origin ->
            written.add(locator to origin)
            true
        }
        model.open(pageSize)
        assertEquals(ReaderModel.Phase.Ready, model.phase)
        model.cancelPendingSave()
        return Reading(model, written)
    }

    /** The check's answer is [answer], every time it is asked. */
    private fun Reading.answering(answer: suspend () -> StoredPosition?) {
        model.fetchLatestPosition = {
            fetched += 1
            answer()
        }
    }

    /** Runs a check to its end. */
    private suspend fun Reading.check() {
        model.checkLatestPlace()
        model.latestPlaceJob?.join()
    }

    /** Turns a page, and makes the save the debounce would have made — while a check is out, a held one. */
    private suspend fun Reading.turnAndSave() {
        model.nextPage()
        model.cancelPendingSave()
        model.saveProgress()
    }

    /** Waits for the one write a released hold makes, then lets anything else that was going to run, run. */
    private suspend fun Reading.awaitWrites(count: Int) {
        waitUntil { written.size >= count }
        settle()
    }

    // The check, and the hold

    @Test
    fun `a page turned during the check is held, then written once when the server has nothing newer`() = run { scope ->
        val reading = reading(scope)
        val answer = CompletableDeferred<StoredPosition?>()
        reading.answering { answer.await() }

        reading.model.checkLatestPlace()
        reading.model.nextPage()
        val turnedTo = reading.model.pageIndex
        reading.model.cancelPendingSave()
        reading.model.saveProgress()
        reading.model.saveProgress()
        assertEquals("nothing is written while the server is being asked", 0, reading.written.size)

        answer.complete(stored)
        reading.model.latestPlaceJob?.join()
        reading.awaitWrites(1)

        assertEquals("the held turn is written, once", 1, reading.written.size)
        assertEquals(PositionOrigin.CHOSEN, reading.written[0].second)
        assertEquals("OEBPS/one.xhtml", reading.written[0].first.href)
        assertEquals("the page the reader turned to", turnedTo, reading.model.pageIndex)
        assertNull(reading.model.latestPlaceOffer)
        reading.model.saveProgress()
        assertEquals("and not again until the reader moves", 1, reading.written.size)
    }

    @Test
    fun `no answer from the server lets go of the hold, and the held turn is written`() = run { scope ->
        val reading = reading(scope)
        val answer = CompletableDeferred<StoredPosition?>()
        reading.answering { answer.await() }
        reading.model.checkLatestPlace()
        reading.turnAndSave()
        assertEquals(0, reading.written.size)

        // What the app's hook gives when the server did not answer in time.
        answer.complete(null)
        reading.model.latestPlaceJob?.join()
        reading.awaitWrites(1)

        assertEquals(1, reading.written.size)
        assertNull(reading.model.latestPlaceOffer)
    }

    @Test
    fun `a check that fails lets go of the hold, and the held turn is written`() = run { scope ->
        val reading = reading(scope)
        val answer = CompletableDeferred<Unit>()
        reading.answering {
            answer.await()
            throw IOException("the server could not be reached")
        }
        reading.model.checkLatestPlace()
        reading.turnAndSave()
        assertEquals(0, reading.written.size)

        answer.complete(Unit)
        reading.model.latestPlaceJob?.join()
        reading.awaitWrites(1)

        assertEquals(1, reading.written.size)
        assertNull(reading.model.latestPlaceOffer)
    }

    @Test
    fun `a newer place on the page showing is taken without asking, and leaving the page writes nothing`() = run { scope ->
        val reading = reading(scope)
        // The same place, read again on another device and saved later.
        reading.answering { stored.copy(timestamp = newerAt) }

        reading.check()

        assertNull("the reader is already looking at it", reading.model.latestPlaceOffer)
        assertEquals(newerAt, reading.model.knownPlaceStamp)
        reading.model.saveProgress()
        assertEquals("the server holds this page already, under the newer time", 0, reading.written.size)

        reading.turnAndSave()
        assertEquals("the hold is gone: a turn is written", 1, reading.written.size)
    }

    @Test
    fun `a second check within the gap asks nothing`() = run { scope ->
        val reading = reading(scope)
        reading.answering { stored }

        reading.check()
        reading.check()

        assertEquals("one request for two triggers inside thirty seconds", 1, reading.fetched)
        reading.turnAndSave()
        assertEquals(1, reading.written.size)
    }

    // The offer

    @Test
    fun `a newer place in another chapter is offered, and nothing is written while it is up`() = run { scope ->
        val reading = reading(scope)
        reading.answering { newer }

        reading.check()

        val offer = checkNotNull(reading.model.latestPlaceOffer)
        assertEquals(newer, offer.position)
        assertEquals(
            "You read this book on another device more recently, up to The Third Chapter (83%).",
            offer.message,
        )
        assertEquals("not adopted until the reader answers", storedAt, reading.model.knownPlaceStamp)
        assertEquals("the reader is where they were", 0, reading.model.chapterIndex)
        reading.model.saveProgress()
        reading.model.saveProgress()
        assertEquals(0, reading.written.size)
    }

    @Test
    fun `a text place the other device named only by its file is called by the contents' name`() = run { scope ->
        val reading = reading(scope)
        reading.answering { place("OEBPS/three.xhtml", 0.5, 0.83, "OEBPS/three.xhtml", newerAt) }

        reading.check()

        assertEquals(
            "You read this book on another device more recently, up to Three (83%).",
            reading.model.latestPlaceOffer?.message,
        )
    }

    @Test
    fun `an audio place is called by the contents' name for where it lands`() = run { scope ->
        val reading = reading(scope)
        // Written by an audiobook player: the title is its track's, and the
        // fraction is through the audio.
        val audio = StoredPosition(
            locator = ReadiumLocator(
                href = "Audio/track09.mp3",
                type = "audio/mpeg",
                title = "Track 9",
                locations = ReadiumLocator.Locations(totalProgression = 0.83),
            ),
            timestamp = newerAt,
        )
        reading.answering { audio }

        reading.check()

        assertEquals(
            "You read this book on another device more recently, up to Three (83%).",
            reading.model.latestPlaceOffer?.message,
        )
    }

    @Test
    fun `the message says what it knows, and no more`() {
        val lead = "You read this book on another device more recently"
        assertEquals("$lead, up to Chapter 12 (63%).", ReaderModel.latestPlaceMessage("Chapter 12", 0.63))
        assertEquals("$lead, up to Chapter 12.", ReaderModel.latestPlaceMessage("Chapter 12", null))
        assertEquals("$lead, up to 63%.", ReaderModel.latestPlaceMessage(null, 0.63))
        assertEquals("$lead.", ReaderModel.latestPlaceMessage(null, null))
        assertEquals("$lead, up to Chapter 12.", ReaderModel.latestPlaceMessage(" Chapter 12 ", Double.NaN))
        assertEquals("$lead.", ReaderModel.latestPlaceMessage("  ", Double.POSITIVE_INFINITY))
    }

    // Go There

    @Test
    fun `Go There lands on the server's chapter and offset, and writes nothing`() = run { scope ->
        val reading = reading(scope)
        reading.answering { newer }
        reading.check()
        val offer = checkNotNull(reading.model.latestPlaceOffer)

        reading.model.answerLatestPlace(offer, goThere = true)
        assertNull("taken down before anything else", reading.model.latestPlaceOffer)
        reading.model.latestPlaceJob?.join()

        assertEquals("the third chapter", 2, reading.model.chapterIndex)
        val layout = checkNotNull(reading.model.layout)
        val offset = checkNotNull(LocatorAnchoring.characterOffset(newer.locator, layout.text, layout.fragmentRanges))
        assertTrue("the fixture's place has to be past the first page", reading.model.pageIndex > 0)
        assertEquals("the page holding the server's place", layout.pageContainingOffset(offset)?.index, reading.model.pageIndex)
        assertEquals(newerAt, reading.model.knownPlaceStamp)
        reading.model.saveProgress()
        reading.model.saveProgress()
        assertEquals("the server holds this place already", 0, reading.written.size)

        reading.turnAndSave()
        assertEquals("the hold is gone: a turn is written", 1, reading.written.size)
        assertEquals("OEBPS/three.xhtml", reading.written[0].first.href)
    }

    @Test
    fun `Go There abandons a page turned while the server was being asked`() = run { scope ->
        val reading = reading(scope)
        val answer = CompletableDeferred<StoredPosition?>()
        reading.answering { answer.await() }
        reading.model.checkLatestPlace()
        reading.turnAndSave()
        answer.complete(newer)
        reading.model.latestPlaceJob?.join()

        reading.model.answerLatestPlace(checkNotNull(reading.model.latestPlaceOffer), goThere = true)
        reading.model.latestPlaceJob?.join()
        settle()

        assertEquals(2, reading.model.chapterIndex)
        assertEquals("the turn was never written over the newer place", 0, reading.written.size)
    }

    @Test
    fun `Go There to a chapter that will not open keeps the page, says so, and lets go of the hold`() = run { scope ->
        val broken = chapters.take(2) + TestEpub.Chapter("three", "Three", "<p>A <b>broken chapter</p>")
        val reading = reading(scope, epub = TestEpub.data(chapters = broken))
        reading.answering { newer }
        reading.check()
        val before = reading.model.chapterIndex to reading.model.pageIndex

        reading.model.answerLatestPlace(checkNotNull(reading.model.latestPlaceOffer), goThere = true)
        reading.model.latestPlaceJob?.join()

        assertEquals("the page stays where it was", before, reading.model.chapterIndex to reading.model.pageIndex)
        assertTrue(checkNotNull(reading.model.chapterNotice).message.contains("Three"))
        assertEquals("not asked about again", newerAt, reading.model.knownPlaceStamp)
        reading.model.saveProgress()
        assertEquals(0, reading.written.size)

        reading.turnAndSave()
        assertEquals("the hold is gone: a turn is written", 1, reading.written.size)
    }

    // Stay Here

    @Test
    fun `Stay Here writes nothing by itself, and the next turn is written as chosen`() = run { scope ->
        val reading = reading(scope)
        reading.answering { newer }
        reading.check()
        val offer = checkNotNull(reading.model.latestPlaceOffer)

        reading.model.answerLatestPlace(offer, goThere = false)

        assertNull(reading.model.latestPlaceOffer)
        assertEquals(newerAt, reading.model.knownPlaceStamp)
        assertNull("nothing to wait for", reading.model.latestPlaceJob?.takeIf { it.isActive })
        assertEquals("the reader stays where they are", 0, reading.model.chapterIndex)
        reading.model.saveProgress()
        assertEquals("an unmoved page writes nothing", 0, reading.written.size)

        reading.turnAndSave()
        assertEquals(1, reading.written.size)
        assertEquals(PositionOrigin.CHOSEN, reading.written[0].second)
        assertEquals("OEBPS/one.xhtml", reading.written[0].first.href)
    }

    @Test
    fun `Stay Here writes a page turned while the server was being asked`() = run { scope ->
        val reading = reading(scope)
        val answer = CompletableDeferred<StoredPosition?>()
        reading.answering { answer.await() }
        reading.model.checkLatestPlace()
        reading.turnAndSave()
        val turnedTo = reading.model.pageIndex
        answer.complete(newer)
        reading.model.latestPlaceJob?.join()
        assertEquals(0, reading.written.size)

        reading.model.answerLatestPlace(checkNotNull(reading.model.latestPlaceOffer), goThere = false)
        reading.awaitWrites(1)

        assertEquals("the held turn, once", 1, reading.written.size)
        assertEquals(turnedTo, reading.model.pageIndex)
    }

    @Test
    fun `the same place is not asked about twice`() = run { scope ->
        val reading = reading(scope)
        // So the gap between checks is not what stops the second question.
        reading.model.latestPlaceRecheckMillis = 0
        reading.answering { newer }
        reading.check()
        reading.model.answerLatestPlace(checkNotNull(reading.model.latestPlaceOffer), goThere = false)

        reading.check()

        assertEquals("the server was asked again", 2, reading.fetched)
        assertNull("and the answer was not news", reading.model.latestPlaceOffer)
        reading.model.saveProgress()
        assertEquals(0, reading.written.size)
    }

    @Test
    fun `an answer to an offer that has gone does nothing`() = run { scope ->
        val reading = reading(scope)
        reading.answering { newer }
        reading.check()
        val offer = checkNotNull(reading.model.latestPlaceOffer)
        reading.model.withdrawLatestPlaceCheck(releasingHold = true)

        reading.model.answerLatestPlace(offer, goThere = true)
        reading.model.latestPlaceJob?.join()

        assertEquals("the late Go There moved nothing", 0, reading.model.chapterIndex)
        assertEquals(storedAt, reading.model.knownPlaceStamp)
    }

    // Withdrawing

    @Test
    fun `the hold survives the screen closing, and the next appearance asks again`() = run { scope ->
        val reading = reading(scope)
        reading.model.setReaderVisible(true)
        // A check a moment ago, so only the held save lets the next one through.
        reading.answering { stored }
        reading.check()
        reading.model.latestPlaceRecheckMillis = 0
        val answer = CompletableDeferred<StoredPosition?>()
        reading.answering { answer.await() }
        reading.model.checkLatestPlace()
        // Under way, and waiting on the server.
        settle()
        reading.model.latestPlaceRecheckMillis = 30_000
        reading.model.nextPage()
        reading.model.cancelPendingSave()

        reading.model.setReaderVisible(false)
        // The save the screen makes as it closes.
        reading.model.saveProgress()
        answer.complete(newer)
        settle()
        assertNull("a question nobody is looking at is withdrawn", reading.model.latestPlaceOffer)
        assertEquals("and the hold kept", 0, reading.written.size)

        // What `AppModel.setReaderVisible` does for a reader on screen: asks,
        // synchronously, before the reader looks at its hold.
        reading.answering { stored }
        reading.model.onVisibilityChanged = { visible -> if (visible) reading.model.checkLatestPlace() }
        reading.model.setReaderVisible(true)
        reading.model.latestPlaceJob?.join()
        reading.awaitWrites(1)

        assertEquals("asked again inside the gap, because a save was held", 3, reading.fetched)
        assertEquals("the held turn, once the answer is in", 1, reading.written.size)
    }

    /**
     * Offline, say, the app does not ask when the reader comes back; a hold
     * left over from closing must not keep the reader's turns unsaved for the
     * rest of the session.
     */
    @Test
    fun `a hold left by closing lifts when the reader comes back and nothing asks`() = run { scope ->
        val reading = reading(scope)
        val answer = CompletableDeferred<StoredPosition?>()
        reading.answering { answer.await() }
        reading.model.setReaderVisible(true)
        reading.model.checkLatestPlace()
        settle()
        reading.turnAndSave()
        reading.model.setReaderVisible(false)
        reading.model.saveProgress()
        assertEquals("held while the check was out", 0, reading.written.size)

        reading.model.setReaderVisible(true)
        reading.awaitWrites(1)

        assertEquals("the hold outlived the check it was for", 1, reading.written.size)
        assertEquals("nothing asked again", 1, reading.fetched)
        answer.complete(null)
    }

    /**
     * A dialog lets nothing be turned under it. A page that moved after the
     * offer was put up moved because the dialog never came up, and holding
     * saves for it would lose the session.
     */
    @Test
    fun `a page turned under a question that never came up is saved, and the question is dropped`() = run { scope ->
        val reading = reading(scope)
        reading.model.latestPlaceUnseenMillis = 0
        reading.answering { newer }
        reading.check()
        assertNotNull(reading.model.latestPlaceOffer)

        // The flush on going to the background, the page where it was when the question went up.
        reading.model.saveProgress()
        settle()
        assertEquals("an unmoved page under the question was taken for an unseen one", 0, reading.written.size)
        assertNotNull(reading.model.latestPlaceOffer)

        reading.turnAndSave()

        assertEquals("the reader's page was held behind a question nobody could see", 1, reading.written.size)
        assertNull(reading.model.latestPlaceOffer)
    }

    /** A page turned while the server was being asked comes before the question, and is no sign it went unseen. */
    @Test
    fun `a page turned before the question went up does not count as one turned under it`() = run { scope ->
        val reading = reading(scope)
        reading.model.latestPlaceUnseenMillis = 0
        val answer = CompletableDeferred<StoredPosition?>()
        reading.answering { answer.await() }
        reading.model.checkLatestPlace()
        settle()
        reading.turnAndSave()
        answer.complete(newer)
        reading.model.latestPlaceJob?.join()
        settle()
        assertNotNull(reading.model.latestPlaceOffer)

        reading.model.saveProgress()
        settle()

        assertEquals("the old page was written over the newer place", 0, reading.written.size)
        assertNotNull(reading.model.latestPlaceOffer)
    }

    @Test
    fun `narration starting here withdraws the check and writes the held turn`() = run { scope ->
        val reading = reading(scope)
        val answer = CompletableDeferred<StoredPosition?>()
        reading.answering { answer.await() }
        reading.model.checkLatestPlace()
        reading.turnAndSave()
        assertEquals(0, reading.written.size)

        // What the app does when this reader's voice starts playing.
        reading.model.withdrawLatestPlaceCheck(releasingHold = true)
        reading.awaitWrites(1)
        answer.complete(newer)
        settle()

        assertEquals(1, reading.written.size)
        assertNull("the withdrawn check's late answer asks nothing", reading.model.latestPlaceOffer)
    }

    // A read-along

    @Test
    fun `Go There on a paused read-along forgets the paused sentence, and closing writes nothing`() = run { scope ->
        val atChapterOne = StoredPosition(
            locator = ReadiumLocator(
                href = "OEBPS/ch01.xhtml",
                type = "application/xhtml+xml",
                locations = ReadiumLocator.Locations(progression = 0.0, totalProgression = 0.0),
            ),
            timestamp = storedAt,
        )
        val reading = reading(scope, epub = ReaderOpening.readalongFixture(), at = atChapterOne)
        val readalong = checkNotNull(reading.model.readalong) { "the read-along has to have narration" }
        val timeline = checkNotNull(reading.model.timeline)
        val sentence = checkNotNull(timeline.entryForFragment("ch02-s1", "OEBPS/ch02.xhtml"))
        // Listened to the second chapter, paused, then turned back in silence.
        assertTrue(reading.model.resumeNarration(sentence, playing = false))
        // The voice's own turn to its chapter runs first, so it cannot undo the turn back.
        settle()
        reading.model.go(toChapter = 0)
        reading.model.cancelPendingSave()
        settle()
        assertFalse(reading.model.isPlaying)
        assertEquals(0, reading.model.chapterIndex)
        // Another device has since read on to the paused sentence.
        val there = StoredPosition(
            locator = ReadiumLocator(
                href = "OEBPS/ch02.xhtml",
                type = "application/xhtml+xml",
                locations = ReadiumLocator.Locations(fragments = listOf("ch02-s1"), totalProgression = 0.9),
            ),
            timestamp = newerAt,
        )
        reading.answering { there }
        reading.check()
        val offer = checkNotNull(reading.model.latestPlaceOffer)
        assertEquals("You read this book on another device more recently, up to Chapter Two (90%).", offer.message)

        reading.model.answerLatestPlace(offer, goThere = true)
        reading.model.latestPlaceJob?.join()

        assertEquals(1, reading.model.chapterIndex)
        val layout = checkNotNull(reading.model.layout)
        assertEquals(
            "the arrangement the rule is for: the paused sentence on the page landed on",
            layout.pageContainingFragment("ch02-s1")?.index, reading.model.pageIndex,
        )
        assertNull("the paused sentence is forgotten", readalong.activeEntry)
        assertFalse(reading.model.hasNarrationMarker)
        // The save the screen makes as it closes.
        reading.model.saveProgress()
        assertEquals(0, reading.written.size)
    }

    @Test
    fun `nothing is asked while narration plays here`() = run { scope ->
        val reading = reading(scope, epub = ReaderOpening.readalongFixture(), at = place("OEBPS/ch01.xhtml", 0.0, 0.0, at = storedAt))
        val timeline = checkNotNull(reading.model.timeline)
        val sentence = checkNotNull(timeline.firstEntryInDocument("OEBPS/ch01.xhtml"))
        try {
            assertTrue(reading.model.resumeNarration(sentence, playing = true))
            assertTrue(reading.model.isPlaying)
            reading.answering { newer }

            reading.model.checkLatestPlace()
            settle()

            assertEquals("the voice is the live place", 0, reading.fetched)
            assertNull(reading.model.latestPlaceJob)
        } finally {
            reading.model.readalong?.player?.pause()
        }
    }

    @Test
    fun `a book from the reader's own files is never checked`() = run { scope ->
        val opening = com.benjaminissa.issareader.app.ui.reader.ReaderOpening(TestEpub.data(chapters = chapters))
        try {
            val model = opening.model(scope, kotlinx.coroutines.Dispatchers.IO)
            model.open(pageSize)
            assertEquals(ReaderModel.Phase.Ready, model.phase)
            var fetched = 0
            model.fetchLatestPosition = {
                fetched += 1
                newer
            }

            model.checkLatestPlace()
            settle()

            assertEquals("its place is kept on this device, which no other reads", 0, fetched)
            assertNull(model.latestPlaceJob)
        } finally {
            opening.tearDown()
        }
    }
}
