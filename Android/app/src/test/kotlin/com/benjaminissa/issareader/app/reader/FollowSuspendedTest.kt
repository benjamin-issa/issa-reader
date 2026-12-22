package com.benjaminissa.issareader.app.reader

import com.benjaminissa.issareader.app.AppSuite
import com.benjaminissa.issareader.app.reader.ThreeNarratedChapters.STORED_AT
import com.benjaminissa.issareader.app.reader.ThreeNarratedChapters.href
import com.benjaminissa.issareader.app.settle
import com.benjaminissa.issareader.app.waitUntil
import com.benjaminissa.issareader.core.model.StoredPosition
import kotlinx.coroutines.delay
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.time.Duration.Companion.milliseconds

/**
 * The voice reads on while the page stays where the reader has put it. The
 * Android twin of `FollowSuspendedTests` in `PageMoveTests.swift`, with the
 * place that is saved meanwhile.
 *
 * An open note and a visit to a linked place ask for it, and the scrolling page
 * will. All need the same things held: a sentence that moves the page within the
 * chapter, a chapter's end that loads the next one over it, and the reader's
 * place, which goes on with the voice.
 */
class FollowSuspendedTest : AppSuite() {
    @Test
    fun `a book opens with the page following the voice`() = ThreeNarratedChapters.run { open ->
        assertFalse(open(null).model.followSuspended)
    }

    @Test
    fun `a sentence on another page does not turn to it, and is still the one lit`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        val model = reading.model
        reading.putVoice(on = "c1s12", chapter = 1)
        val here = model.pageKey

        model.followSuspended = true
        reading.putVoice(on = "c1s28", chapter = 1)

        assertEquals("the voice turned the page", here, model.pageKey)
        assertEquals("the voice's own sentence is no longer the one lit", "c1s28", model.activeFragmentId)

        // And the voice moves the page again once it may.
        model.followSuspended = false
        reading.putVoice(on = "c1s29", chapter = 1)
        assertNotEquals(here, model.pageKey)
        assertEquals(reading.pageOf("c1s29"), model.pageIndex)
    }

    /** Long enough for the chapter a crossing loads: the test of a crossing with nothing in its way is in `PageMoveTest`. */
    private suspend fun givenTimeToCross() {
        settle()
        delay(300.milliseconds)
        settle()
    }

    @Test
    fun `the end of the voice's chapter does not load the next one over the page`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        val model = reading.model
        reading.putVoice(on = "c1s12", chapter = 1)
        val here = model.pageKey

        model.followSuspended = true
        reading.putVoice(on = "c2s0", chapter = 2)
        givenTimeToCross()

        assertEquals("the voice loaded its own chapter over the page", here, model.pageKey)
        assertNull("a sentence of another chapter is lit in this one", model.activeFragmentId)
        assertEquals("the voice itself went on", "c2s0", model.readalong?.activeEntry?.fragmentId)
    }

    /** The hook hands the chapter over to a task, and the reader can look away between the two. */
    @Test
    fun `looking away as the voice crosses is in time to stop it`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        val model = reading.model
        reading.putVoice(on = "c1s12", chapter = 1)
        val here = model.pageKey

        model.readalong?.onChapterChange?.invoke(href(2))
        model.followSuspended = true
        givenTimeToCross()

        assertEquals(here, model.pageKey)
    }

    @Test
    fun `what the reader asks of the voice by name still goes to it`() = ThreeNarratedChapters.run { open ->
        // The car handing the book back.
        val handed = open(null)
        handed.model.followSuspended = true
        val entry = checkNotNull(handed.model.timeline?.exactEntryForFragment("c2s20", href(2)))
        assertTrue(handed.model.resumeNarration(entry, playing = false))
        assertEquals(1, handed.model.chapterIndex)
        assertEquals(PageMove.RETURN_TO_VOICE, handed.model.landing?.reason)
        assertEquals(handed.pageOf("c2s20"), handed.model.pageIndex)

        // A place chosen on the player sheet, with the voice in no chapter yet.
        val cued = open(null)
        cued.model.followSuspended = true
        cued.model.cueNarration(0.95)
        assertEquals(2, cued.model.chapterIndex)
        assertEquals(cued.pageOf(checkNotNull(cued.model.readalong?.activeEntry).fragmentId), cued.model.pageIndex)
    }

    /**
     * A change of theme in the system's settings builds the reader's screen
     * again, which asks for the voice's page as opening the book does. Swift
     * has no such moment, and its `syncToNarration` does not ask.
     */
    @Test
    fun `the reader's screen being built again does not take the page to the voice`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        val model = reading.model
        // Playing: a paused voice leaves the page alone in any case. And
        // playing already when the page is moved away, since Play brings it back.
        suspend fun voiceOn(sentence: String, chapter: Int) {
            val entry = checkNotNull(model.timeline?.exactEntryForFragment(sentence, href(chapter)))
            assertTrue(checkNotNull(model.readalong).play(entry))
            givenTimeToCross()
        }
        voiceOn("c1s0", chapter = 1)
        model.followSuspended = true
        voiceOn("c2s20", chapter = 2)
        val here = model.pageKey
        assertEquals(0, model.chapterIndex)

        model.setReaderVisible(false)
        model.setReaderVisible(true)
        model.syncToNarration()

        assertEquals(here, model.pageKey)

        model.followSuspended = false
        model.syncToNarration()
        assertEquals("and does once it follows again", 1, model.chapterIndex)
    }

    // What is saved meanwhile.

    @Test
    fun `the place saved is the one following the voice would have saved`() = ThreeNarratedChapters.run { open ->
        val following = open(null)
        following.putVoice(on = "c1s28", chapter = 1)
        val expected = checkNotNull(following.save()).locator

        val reading = open(null)
        val here = reading.model.pageKey
        // The page is the voice's to move as the reader looks away, and it is
        // speaking: one that is paused leaves the place to the pages they turn.
        suspend fun voiceOn(sentence: String) {
            val entry = checkNotNull(reading.model.timeline?.exactEntryForFragment(sentence, href(1)))
            assertTrue(checkNotNull(reading.model.readalong).play(entry))
        }
        voiceOn("c1s12")
        reading.model.followSuspended = true
        voiceOn("c1s28")
        // The reader looks about, on the page and off it.
        reading.model.previousPage()

        assertEquals(expected, checkNotNull(reading.save()).locator)
        assertNotEquals(here, reading.model.pageKey)
        assertNotEquals(reading.pageOf("c1s28"), reading.model.pageIndex)
    }

    @Test
    fun `a voice in another chapter is where the book is next opened`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        reading.putVoice(on = "c1s12", chapter = 1)
        reading.model.followSuspended = true
        reading.putVoice(on = "c2s20", chapter = 2)

        val written = checkNotNull(reading.save()).locator

        assertEquals(href(2), written.href)
        assertEquals("Chapter 2", written.title)
        assertEquals(listOf("c2s20"), written.locations?.fragments)
        val total = checkNotNull(written.locations?.totalProgression)
        assertTrue("$total is not in the second chapter of three", total > 0.4 && total < 0.75)

        val again = open(StoredPosition(locator = written, timestamp = STORED_AT + 1))
        assertEquals(1, again.model.chapterIndex)
        assertEquals(again.pageOf("c2s20"), again.model.pageIndex)
    }

    /** It was moving no page of theirs when they looked away, so there is none for it to take along. */
    @Test
    fun `a voice that was not on the page has no claim on the place`() {
        // In no chapter yet, and in another than the one on screen.
        for (elsewhere in listOf(false, true)) {
            ThreeNarratedChapters.run { open ->
                val reading = open(null)
                val model = reading.model
                if (elsewhere) {
                    reading.putVoice(on = "c2s3", chapter = 2)
                    givenTimeToCross()
                    model.go(toChapter = 0, fragment = "c1s12")
                }
                model.followSuspended = true
                reading.putVoice(on = "c2s20", chapter = 2)
                assertEquals("elsewhere $elsewhere", href(1), checkNotNull(model.placeToSave()).locator.href)
            }
        }
    }

    /** One sentence after another, in a chapter with no page here to tell them apart by. */
    @Test
    fun `each sentence of another chapter is a place of its own`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        reading.putVoice(on = "c1s12", chapter = 1)
        reading.model.followSuspended = true
        for (sentence in listOf("c2s0", "c2s15", "c2s29")) {
            reading.putVoice(on = sentence, chapter = 2)
            assertEquals(listOf(sentence), reading.save()?.locator?.locations?.fragments)
        }
        assertNull("the same sentence is not written again", reading.save())
    }

    @Test
    fun `a voice playing as the reader looks away has the place at once`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        val model = reading.model
        val entry = checkNotNull(model.timeline?.exactEntryForFragment("c1s28", href(1)))
        assertTrue(checkNotNull(model.readalong).play(entry))
        assertTrue(model.isPlaying)

        model.followSuspended = true
        model.go(toChapter = 2, fragment = "c3s29", because = PageMove.LINK)

        val written = checkNotNull(reading.save()).locator
        assertEquals(href(1), written.href)
        assertEquals(listOf("c1s28"), written.locations?.fragments)
        assertEquals("the reader is still where they went", 2, model.chapterIndex)
    }

    @Test
    fun `a voice already paused as the reader looks away has no claim on the place`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        val model = reading.model
        reading.putVoice(on = "c1s12", chapter = 1)
        // The reader reads on in silence, and looks away from there.
        model.nextPage()
        model.nextPage()

        model.followSuspended = true

        val written = checkNotNull(reading.save()).locator
        assertEquals(checkNotNull(model.currentPage?.let { model.layout?.firstFragment(it) }), written.locations?.fragments?.single())
    }

    @Test
    fun `following again, the page is the place`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        val model = reading.model
        reading.putVoice(on = "c1s12", chapter = 1)
        model.followSuspended = true
        reading.putVoice(on = "c2s20", chapter = 2)
        checkNotNull(reading.save())

        model.followSuspended = false

        assertEquals(href(1), checkNotNull(reading.save()).locator.href)
    }

    @Test
    fun `with the page following, turning away from a playing voice saves the page, as it always has`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        val model = reading.model
        val entry = checkNotNull(model.timeline?.exactEntryForFragment("c1s28", href(1)))
        assertTrue(checkNotNull(model.readalong).play(entry))
        model.previousPage()

        val written = checkNotNull(reading.save()).locator

        assertEquals(checkNotNull(model.currentPage?.let { model.layout?.firstFragment(it) }), written.locations?.fragments?.single())
        assertTrue(waitUntil { model.isPlaying })
    }
}
