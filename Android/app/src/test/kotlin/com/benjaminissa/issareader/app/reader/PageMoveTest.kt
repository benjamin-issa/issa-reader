package com.benjaminissa.issareader.app.reader

import com.benjaminissa.issareader.core.sync.HistoryPlace
import com.benjaminissa.issareader.app.AppSuite
import com.benjaminissa.issareader.app.reader.ThreeNarratedChapters.Reading
import com.benjaminissa.issareader.app.reader.ThreeNarratedChapters.SENTENCES
import com.benjaminissa.issareader.app.reader.ThreeNarratedChapters.STORED_AT
import com.benjaminissa.issareader.app.reader.ThreeNarratedChapters.place
import com.benjaminissa.issareader.app.reader.ThreeNarratedChapters.words
import com.benjaminissa.issareader.app.waitUntil
import com.benjaminissa.issareader.core.model.Annotation
import com.benjaminissa.issareader.core.model.ReadiumLocator
import com.benjaminissa.issareader.core.model.StoredPosition
import com.benjaminissa.issareader.render.BookSearch
import com.benjaminissa.issareader.render.TextRange
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Every move of the page lands through one function, which is told why. The
 * Android twin of `PageMoveTests.swift`.
 *
 * The page was assigned in thirteen places, each knowing something the others
 * did not, so a rule about moving — a jump ends a visit to a note, a scroll
 * goes to the line and not to the top of its page — had thirteen places to be
 * forgotten in. These drive the app's own moves, one for every reason there
 * is, and ask what the landing said.
 */
class PageMoveTest : AppSuite() {
    /**
     * What a move should have come to: the chapter, and the character it was
     * found from, or null when it was to a page and to nothing on it.
     */
    private class Arrival(val chapter: Int, val page: Int?, val offset: Int?, val landings: Int = 1)

    private fun hit(sentence: Int, reading: Reading) =
        BookSearch.Hit(0, "Chapter 1", reading.start("c1s$sentence"), words(sentence, 1), TextRange(0, words(sentence, 1).length))

    /**
     * Makes one move the way the app makes it.
     *
     * A `when` with no `else`, so a new reason cannot be added without saying
     * here how the app comes to move for it.
     */
    private suspend fun make(reason: PageMove, reading: Reading): Arrival {
        val model = reading.model
        return when (reason) {
            PageMove.PAGE_TURN -> {
                val before = model.pageIndex
                model.nextPage()
                Arrival(chapter = 0, page = before + 1, offset = null)
            }

            PageMove.NEXT_CHAPTER -> {
                model.pageIndex = model.pageCount - 1
                model.nextPage()
                Arrival(chapter = 1, page = 0, offset = null)
            }

            PageMove.PREVIOUS_CHAPTER -> {
                model.go(toChapter = 1)
                model.previousPage()
                // The jump there, and then the turn: one landing each, though
                // the turn crossed a chapter and went to its last page.
                Arrival(chapter = 0, page = model.pageCount - 1, offset = null, landings = 2)
            }

            // It has just opened, on the sentence the server had.
            PageMove.OPENED -> Arrival(chapter = 0, page = null, offset = reading.start("c1s12"), landings = 0)

            PageMove.LATEST_PLACE -> {
                model.fetchLatestPosition = { place(2, "c2s20", STORED_AT + 60_000) }
                model.checkLatestPlace()
                model.latestPlaceJob?.join()
                model.answerLatestPlace(checkNotNull(model.latestPlaceOffer), goThere = true)
                model.latestPlaceJob?.join()
                Arrival(chapter = 1, page = null, offset = reading.start("c2s20"))
            }

            PageMove.HISTORY -> {
                model.goBack(HistoryPlace(locator = place(2, "c2s20", STORED_AT).locator))
                Arrival(chapter = 1, page = null, offset = reading.start("c2s20"))
            }

            PageMove.REFLOW -> {
                val words = checkNotNull(model.currentPage).characterRange.location
                model.resize(PageSize(300.0, 420.0))
                Arrival(chapter = 0, page = null, offset = words)
            }

            PageMove.NARRATION -> {
                reading.putVoice(on = "c1s28", chapter = 1)
                Arrival(chapter = 0, page = null, offset = reading.start("c1s28"))
            }

            PageMove.RETURN_TO_VOICE -> {
                // The voice goes on while the page is not following, and then
                // the reader comes back to the book.
                model.followSuspended = true
                reading.putVoice(on = "c1s28", chapter = 1)
                model.followSuspended = false
                model.syncToNarration()
                Arrival(chapter = 0, page = null, offset = reading.start("c1s28"))
            }

            PageMove.CONTENTS -> {
                model.go(toChapter = 1, fragment = "c2s15")
                // The chapter's landing, and then the element's.
                Arrival(chapter = 1, page = null, offset = reading.start("c2s15"), landings = 2)
            }

            PageMove.PAGE_NUMBER -> {
                assertTrue(waitUntil { model.bookPages != null })
                assertEquals(ReaderModel.PageJump.LANDED, model.go(toPage = "1"))
                Arrival(chapter = 0, page = 0, offset = 0)
            }

            PageMove.SEARCH -> {
                model.go(hit(17, reading), matching = words(17, 1))
                Arrival(chapter = 0, page = null, offset = reading.start("c1s17"), landings = 2)
            }

            PageMove.ASK_SOURCE -> {
                val offset = reading.start("c1s25")
                model.go(toChapter = 0, charOffset = offset, marking = 8)
                Arrival(chapter = 0, page = null, offset = offset, landings = 2)
            }

            PageMove.MARK -> {
                model.pageIndex = 3
                model.toggleBookmark()
                val bookmark = model.annotations.first()
                model.pageIndex = 0
                model.go(bookmark)
                Arrival(chapter = 0, page = 3, offset = model.currentPage?.characterRange?.location)
            }

            PageMove.LINK -> {
                assertTrue(model.visit(toChapter = 0, fragment = "c1s28"))
                Arrival(chapter = 0, page = null, offset = reading.start("c1s28"))
            }
        }
    }

    @Test
    fun `a move lands once for its own reason, on its own page`() {
        for (reason in PageMove.entries) {
            ThreeNarratedChapters.run { open ->
                val reading = open(null)
                val model = reading.model
                val before = checkNotNull(model.landing) { "opening a book is a landing" }.serial

                val arrival = make(reason, reading)

                val landing = checkNotNull(model.landing)
                assertEquals("$reason", reason, landing.reason)
                assertEquals("$reason: the landing names another page than the one on screen", model.pageKey, landing.key)
                assertEquals("$reason", arrival.chapter, model.chapterIndex)
                assertEquals("$reason", arrival.offset, landing.offset)
                assertEquals("$reason: landings made", arrival.landings, landing.serial - before)
                arrival.page?.let { assertEquals("$reason", it, model.pageIndex) }
                arrival.offset?.let {
                    assertEquals("$reason: the character it was found from is not on the page", model.pageIndex, model.layout?.pageContainingOffset(it)?.index)
                }
            }
        }
    }

    private fun assertOn(reading: Reading, fragment: String, reason: PageMove) {
        val landing = checkNotNull(reading.model.landing)
        assertEquals(fragment, reason, landing.reason)
        assertEquals(fragment, reading.start(fragment), landing.offset)
        assertEquals(fragment, reading.pageOf(fragment), reading.model.pageIndex)
    }

    /**
     * The jumps from a list, to a row in the middle and to the last one: a
     * jump that always reached the first would pass a test of the first.
     */
    @Test
    fun `a jump reaches the sentence it was for`() {
        for (sentence in listOf(15, SENTENCES - 1)) {
            ThreeNarratedChapters.run { open ->
                val reading = open(null)
                val model = reading.model

                model.go(toChapter = 1, fragment = "c2s$sentence")
                assertOn(reading, "c2s$sentence", PageMove.CONTENTS)

                model.go(toChapter = 1, fragment = "c2s$sentence", because = PageMove.LINK)
                assertOn(reading, "c2s$sentence", PageMove.LINK)

                model.go(toChapter = 0)
                model.go(hit(sentence, reading), matching = words(sentence, 1))
                assertOn(reading, "c1s$sentence", PageMove.SEARCH)

                // From the marks list: three highlights, and the one asked for.
                for (marked in listOf(0, 15, SENTENCES - 1)) {
                    val range = checkNotNull(model.layout?.fragmentRange("c1s$marked"))
                    model.go(toChapter = 0, charOffset = range.location, marking = range.length)
                    checkNotNull(model.annotate(Annotation.Kind.HIGHLIGHT))
                }
                model.pageIndex = 0
                val mark = model.annotations.first { it.excerpt.orEmpty().startsWith(words(sentence, 1)) }
                model.go(mark)
                assertOn(reading, "c1s$sentence", PageMove.MARK)
            }
        }
    }

    @Test
    fun `a change of type is a reflow, not a jump`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        val model = reading.model
        val sentence = checkNotNull(model.currentPage?.let { model.layout?.firstFragment(it) })
        val revision = model.layoutRevision

        model.style = model.style.copy(fontSize = model.style.fontSize + 4)

        assertTrue(waitUntil { model.layoutRevision != revision && model.landing?.offset == reading.start(sentence) })
        assertOn(reading, sentence, PageMove.REFLOW)
    }

    @Test
    fun `the voice crossing into the next chapter lands as the voice`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        reading.putVoice(on = "c1s12", chapter = 1)

        reading.putVoice(on = "c2s20", chapter = 2)

        assertTrue(waitUntil { reading.model.chapterIndex == 1 })
        assertOn(reading, "c2s20", PageMove.NARRATION)
    }

    /**
     * Two jumps to one place are two landings: whatever scrolls to a landing
     * has to be told again when the reader has scrolled off it since.
     */
    @Test
    fun `landing twice on the same page is two landings`() = ThreeNarratedChapters.run { open ->
        val model = open(null).model
        assertTrue(model.landOnFragment("c1s28", PageMove.MARK))
        val first = checkNotNull(model.landing)

        assertTrue(model.landOnFragment("c1s28", PageMove.MARK))

        val second = checkNotNull(model.landing)
        assertEquals(first.key, second.key)
        assertNotEquals(first, second)
        assertEquals(first.serial + 1, second.serial)
    }

    @Test
    fun `an element that is not in the chapter moves nothing`() = ThreeNarratedChapters.run { open ->
        val model = open(null).model
        val before = model.landing
        val page = model.pageKey

        assertFalse(model.landOnFragment("c3s1", PageMove.LINK))

        assertEquals(before, model.landing)
        assertEquals(page, model.pageKey)
    }

    @Test
    fun `a book put down nowhere opens at its front, with no character it was for`() = ThreeNarratedChapters.run { open ->
        val gone = StoredPosition(locator = ReadiumLocator(href = "OEBPS/gone.xhtml", type = "application/xhtml+xml"), timestamp = STORED_AT)

        val model = open(gone).model

        assertEquals(PageMove.OPENED, model.landing?.reason)
        assertEquals(0, model.pageIndex)
        assertNull(model.landing?.offset)
    }
}
