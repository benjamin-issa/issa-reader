package com.benjaminissa.issareader.app.reader

import com.benjaminissa.issareader.app.AppSuite
import com.benjaminissa.issareader.app.reader.ThreeNarratedChapters.Reading
import com.benjaminissa.issareader.app.reader.ThreeNarratedChapters.STORED_AT
import com.benjaminissa.issareader.app.reader.ThreeNarratedChapters.href
import com.benjaminissa.issareader.app.reader.ThreeNarratedChapters.place
import com.benjaminissa.issareader.app.reader.ThreeNarratedChapters.words
import com.benjaminissa.issareader.app.settle
import com.benjaminissa.issareader.app.waitUntil
import com.benjaminissa.issareader.core.model.ReadiumLocator
import com.benjaminissa.issareader.core.model.StoredPosition
import com.benjaminissa.issareader.core.sync.PositionOrigin
import com.benjaminissa.issareader.playback.AudioPlayer
import com.benjaminissa.issareader.render.BookSearch
import com.benjaminissa.issareader.render.ReaderStyle
import com.benjaminissa.issareader.render.TextRange
import kotlinx.coroutines.delay
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.time.Duration.Companion.milliseconds

/**
 * Where the reader is while they look at a linked place, which is where they
 * were. The Android twin of `ReaderVisitTests.swift`.
 *
 * A link can lead to the last page of the book. If looking there counted as
 * reading there, the server would file the book as finished, the widget would
 * say so, the reader would lose their page, and Ask would answer from an ending
 * they have not read. So every one of these asks the same three things: what
 * would be saved, where Ask stops, and what is on screen.
 */
class ReaderVisitTest : AppSuite() {
    /** The places a link is tried to: on in this chapter, in the middle of the next, and at the very end of the book. */
    private val targets = listOf(1 to "c1s28", 2 to "c2s15", 3 to "c3s29")

    private suspend fun Reading.follow(chapter: Int, fragment: String?, isNote: Boolean = false): Boolean =
        model.visit(toChapter = chapter - 1, fragment = fragment, isNote = isNote)

    /** The page on screen, whichever laying out of it this is. */
    private val ReaderModel.at: Pair<Int, Int> get() = chapterIndex to pageIndex

    /** The reader reads on a page, and the place is written: what a link is then followed from. */
    private suspend fun Reading.readOnAndSave(): ReadiumLocator {
        model.nextPage()
        return checkNotNull(save()).locator
    }

    /** The voice, playing, on a sentence: as if it had read on to it, when it was playing already. */
    private suspend fun Reading.voicePlays(fragment: String, chapter: Int) {
        val entry = checkNotNull(model.timeline?.exactEntryForFragment(fragment, href(chapter)))
        assertTrue(checkNotNull(model.readalong).play(entry))
        settle()
    }

    private fun Reading.sentenceOnPage(): String? = model.currentPage?.let { model.layout?.firstFragment(it) }

    /** Long enough for a chapter the voice wrongly loaded to have been loaded. */
    private suspend fun givenTimeToMove() {
        settle()
        delay(200.milliseconds)
        settle()
    }

    // Going there

    @Test
    fun `following a link saves nothing, and the place stays where it was`() {
        for ((chapter, fragment) in targets) {
            ThreeNarratedChapters.run { open ->
                val reading = open(null)
                val model = reading.model
                reading.readOnAndSave()
                val boundary = checkNotNull(model.readingBoundary())
                val placeBefore = checkNotNull(model.placeToSave())

                assertTrue(fragment, reading.follow(chapter, fragment))

                assertTrue(fragment, model.isVisiting)
                assertEquals(fragment, chapter - 1, model.chapterIndex)
                assertEquals(fragment, reading.pageOf(fragment), model.pageIndex)
                assertEquals(fragment, PageMove.LINK, model.landing?.reason)
                assertNull("$fragment: looking at a linked place was saved as reading there", reading.save())
                assertEquals("$fragment: Ask may read further than the reader has", boundary, model.readingBoundary())
                // What the widget, the lock screen, the car and Ask's index go by.
                assertEquals(fragment, 0, model.placeChapterIndex)
                assertEquals(fragment, "Chapter 1", model.placeTitle)
                assertEquals(fragment, 0, model.placeInContents.chapter)
                assertEquals(fragment, placeBefore.range.location, model.placeInContents.offset)
                assertEquals(fragment, placeBefore.overall, checkNotNull(model.placeToSave()).overall, 0.0)
            }
        }
    }

    @Test
    fun `a page not saved yet is still saved after a link is followed from it`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        reading.model.nextPage()
        val left = checkNotNull(reading.sentenceOnPage())

        reading.follow(3, "c3s29")

        val written = checkNotNull(reading.save())
        assertEquals(listOf(left), written.locator.locations?.fragments)
        assertEquals(PositionOrigin.CHOSEN, written.origin)
    }

    @Test
    fun `nothing on a linked page can be asked about, or take the voice with it`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        val model = reading.model
        /** Holds a finger on the sentence at the top of the page. */
        fun press() {
            val layout = checkNotNull(model.layout)
            val page = checkNotNull(model.currentPage)
            val rect = layout.rects(checkNotNull(layout.fragmentRange(checkNotNull(reading.sentenceOnPage()))), page).first()
            model.beginSelection(rect.x + rect.width / 2, rect.y + rect.height / 2)
        }
        reading.follow(2, "c2s15")
        press()

        assertNotNull("it can still be copied and highlighted", model.selectedText)
        assertNull(model.askSelection())
        assertNull(model.visiblePageEnd())
        assertNull(model.narrationTargetOnVisiblePage())

        // The same words, once the reader is there for good.
        model.go(toChapter = 1, fragment = "c2s15")
        press()
        assertNotNull(model.askSelection())
        assertNotNull(model.visiblePageEnd())
    }

    @Test
    fun `a link to the page already showing goes nowhere`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        val model = reading.model
        val here = model.at

        assertFalse(reading.follow(1, checkNotNull(reading.sentenceOnPage())))
        assertFalse("a place this chapter does not have", reading.follow(1, "nowhere"))

        assertEquals(here, model.at)
        assertFalse(model.isVisiting)
        assertNull(model.wayBack)
    }

    @Test
    fun `a link to a chapter goes to its top, and so does one to a place it does not have`() {
        for (fragment in listOf(null, "nowhere")) {
            ThreeNarratedChapters.run { open ->
                val reading = open(null)
                assertTrue(reading.follow(3, fragment))
                assertEquals(2 to 0, reading.model.at)
                assertTrue(reading.model.isVisiting)
            }
        }
    }

    // Coming back

    @Test
    fun `back is the very page that was left`() {
        for ((chapter, fragment) in targets) {
            ThreeNarratedChapters.run { open ->
                val reading = open(null)
                val model = reading.model
                reading.readOnAndSave()
                val here = model.at
                val layout = model.layout
                val boundary = model.readingBoundary()

                reading.follow(chapter, fragment)
                assertNotEquals(fragment, here, model.at)
                assertTrue(fragment, model.goBackFromLink())

                assertEquals(fragment, here, model.at)
                assertSame("$fragment: the chapter was read again to come back to it", layout, model.layout)
                assertFalse(fragment, model.isVisiting)
                assertNull(fragment, model.wayBack)
                assertFalse(fragment, model.followSuspended)
                assertNull("$fragment: coming back is not a move", reading.save())
                assertEquals(fragment, boundary, model.readingBoundary())
                assertFalse("$fragment: and there is nowhere further back", model.goBackFromLink())
            }
        }
    }

    @Test
    fun `back finds the same words when the page has been set again meanwhile`() {
        for ((chapter, fragment) in targets) {
            ThreeNarratedChapters.run { open ->
                val reading = open(null)
                val model = reading.model
                reading.readOnAndSave()
                val left = checkNotNull(model.currentPage).characterRange.location

                reading.follow(chapter, fragment)
                // The device turned, or the window was made narrower.
                model.resize(PageSize(260.0, 420.0))
                assertTrue("$fragment: a reflow is not a move", model.isVisiting)
                model.goBackFromLink()

                assertEquals(fragment, 0, model.chapterIndex)
                assertEquals(fragment, model.layout?.pageContainingOffset(left)?.index, model.pageIndex)
                assertNull(fragment, reading.save())
            }
        }
    }

    @Test
    fun `back finds the same words in a chapter resized twice while the reader was away`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        val model = reading.model
        val left = checkNotNull(model.currentPage).characterRange.location
        // The chapter's own layout is set again at the other width, and then
        // left; the width coming back must not make it look untouched.
        reading.follow(1, "c1s28")
        model.resize(PageSize(260.0, 420.0))
        reading.follow(3, "c3s29")
        model.resize(ThreeNarratedChapters.pageSize)

        model.goBackFromLink()

        assertEquals(model.layout?.pageContainingOffset(left)?.index, model.pageIndex)
        assertEquals("the chapter came back at a width it is not shown at", ThreeNarratedChapters.pageSize.width, checkNotNull(model.layout).pageWidth, 0.5)
    }

    @Test
    fun `how the place came about is kept with it`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        val model = reading.model
        // The voice turned to this page, so the guard is armed for it.
        reading.putVoice(on = "c1s20", chapter = 1)
        assertEquals(PositionOrigin.DERIVED, model.positionOrigin)

        reading.follow(2, "c2s15")
        model.nextPage()
        assertEquals("a page turned at the linked place relabelled the reader's own", PositionOrigin.DERIVED, checkNotNull(reading.save()).origin)
        model.goBackFromLink()

        assertEquals(PositionOrigin.DERIVED, model.positionOrigin)
    }

    @Test
    fun `turning back to the page by hand ends it too`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        val model = reading.model
        reading.readOnAndSave()
        val here = model.at
        val next = model.layout?.pages?.get(model.pageIndex + 1)?.let { model.layout?.firstFragment(it) }

        reading.follow(1, next)
        assertTrue(model.isVisiting)
        model.previousPage()

        assertEquals(here, model.at)
        assertFalse(model.isVisiting)
        assertNull(model.wayBack)
        assertNull(reading.save())
    }

    @Test
    fun `the way back names the page when it has a number`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        val model = reading.model
        model.style = model.style.copy(progressDisplay = ReaderStyle.ProgressDisplay.CHAPTER_PAGE)
        val page = model.pageIndex + 1
        reading.follow(2, "c2s15")
        assertEquals("Back to page $page", model.wayBackTitle)
        model.goBackFromLink()

        model.style = model.style.copy(progressDisplay = ReaderStyle.ProgressDisplay.BOOK_PAGE)
        assertTrue(waitUntil { model.bookPages != null })
        val label = checkNotNull(model.currentBookPage)
        reading.follow(2, "c2s15")
        assertEquals(if (label.isNumber) "Back to page ${label.label}" else "Back to your place", model.wayBackTitle)
    }

    // Reading on from there

    @Test
    fun `one page on is still a look, and two is reading there`() {
        for (forward in listOf(true, false)) {
            ThreeNarratedChapters.run { open ->
                val reading = open(null)
                val model = reading.model
                reading.readOnAndSave()
                val here = model.at
                val boundary = model.readingBoundary()
                suspend fun turn() = if (forward) model.nextPage() else model.previousPage()

                reading.follow(2, "c2s15")
                turn()
                assertTrue("forward $forward", model.isVisiting)
                assertNull("forward $forward: one page was saved", reading.save())
                assertEquals("forward $forward", boundary, model.readingBoundary())

                turn()
                assertFalse("forward $forward", model.isVisiting)
                assertFalse("forward $forward", model.followSuspended)
                val written = checkNotNull(reading.save()) { "forward $forward" }
                assertEquals("forward $forward", href(2), written.locator.href)
                assertEquals("forward $forward", PositionOrigin.CHOSEN, written.origin)
                assertEquals("forward $forward", 1, model.readingBoundary()?.spineIndex)

                // Still a way back, for a reader who had not meant to stay;
                // and going there is a move of their own.
                assertTrue("forward $forward", model.goBackFromLink())
                assertEquals("forward $forward", here, model.at)
                val back = checkNotNull(reading.save()) { "forward $forward" }
                assertEquals("forward $forward", href(1), back.locator.href)
                assertEquals("forward $forward", PositionOrigin.CHOSEN, back.origin)
            }
        }
    }

    @Test
    fun `the way back goes once the reader has read on past it`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        val model = reading.model
        reading.follow(2, "c2s0")
        model.nextPage()
        model.nextPage()
        assertFalse(model.isVisiting)
        assertNotNull(model.wayBack)
        model.nextPage()
        assertNull("it would stand over the page for the rest of the book", model.wayBack)
        assertFalse(model.goBackFromLink())
    }

    @Test
    fun `pages on and back again do not add up to reading there`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        val model = reading.model
        reading.follow(2, "c2s15")
        repeat(3) {
            model.nextPage()
            model.previousPage()
        }
        model.previousPage()
        assertTrue(model.isVisiting)
        assertNull(reading.save())
    }

    @Test
    fun `a turn across the end of a chapter counts as a turn`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        val model = reading.model
        reading.follow(2, "c2s29")
        assertEquals(model.pageCount - 1, model.pageIndex)
        model.nextPage()
        assertEquals(2 to 0, model.at)
        assertTrue(model.isVisiting)
        model.nextPage()
        assertFalse(model.isVisiting)
        assertEquals(href(3), checkNotNull(reading.save()).locator.href)
    }

    @Test
    fun `a note's own page never becomes the place`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        val model = reading.model
        reading.readOnAndSave()
        val here = model.at
        val boundary = model.readingBoundary()

        reading.follow(3, "c3s15", isNote = true)
        repeat(3) { model.nextPage() }
        model.stayAtLinkedPlace()

        assertTrue(model.isVisiting)
        assertNull(reading.save())
        assertEquals(boundary, model.readingBoundary())
        model.goBackFromLink()
        assertEquals(here, model.at)
    }

    // One link after another

    @Test
    fun `a link followed from a linked place still goes back to where the first was`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        val model = reading.model
        reading.readOnAndSave()
        val here = model.at

        reading.follow(3, "c3s15", isNote = true)
        model.nextPage()
        reading.follow(2, "c2s15")
        // Counted from the second landing, which is no note.
        model.nextPage()
        assertTrue(model.isVisiting)
        assertNull(reading.save())
        model.goBackFromLink()

        assertEquals(here, model.at)
        assertNull(reading.save())
    }

    @Test
    fun `a note's own link back is the way back`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        val model = reading.model
        reading.readOnAndSave()
        val here = model.at
        val left = checkNotNull(reading.sentenceOnPage())

        reading.follow(3, "c3s15", isNote = true)
        reading.follow(1, left)

        assertEquals(here, model.at)
        assertFalse(model.isVisiting)
        assertNull(model.wayBack)
        assertNull(reading.save())
    }

    // Choosing a place

    @Test
    fun `choosing a place some other way ends it there`() {
        val ways: Map<String, suspend (Reading) -> Unit> = mapOf(
            "contents" to { it.model.go(toChapter = 1, fragment = "c2s20") },
            "page number" to {
                assertTrue(waitUntil { it.model.bookPages != null })
                assertEquals(ReaderModel.PageJump.LANDED, it.model.go(toPage = "1"))
            },
            "find" to {
                val sought = words(28, 1)
                val start = it.opening.let { _ -> it.model.wayBack?.page?.layout?.fragmentRange("c1s28")?.location }
                it.model.go(BookSearch.Hit(0, "Chapter 1", checkNotNull(start), sought, TextRange(0, sought.length)), matching = sought)
            },
            "an answer's source" to { it.model.go(toChapter = 1, charOffset = 400, marking = 8) },
        )
        for ((way, choose) in ways) {
            ThreeNarratedChapters.run { open ->
                val reading = open(null)
                val model = reading.model
                reading.readOnAndSave()
                reading.follow(3, "c3s29")

                choose(reading)

                assertFalse(way, model.isVisiting)
                assertNull("$way: the way back is offered to a reader who has moved on", model.wayBack)
                val written = checkNotNull(reading.save()) { way }
                assertEquals(way, href(model.chapterIndex + 1), written.locator.href)
                assertEquals(way, model.chapterIndex, model.readingBoundary()?.spineIndex)
            }
        }
    }

    @Test
    fun `a bookmark chosen from the list ends it there`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        val model = reading.model
        model.pageIndex = 4
        model.toggleBookmark()
        val bookmark = model.annotations.first()
        model.pageIndex = 0
        reading.follow(3, "c3s29")

        model.go(bookmark)

        assertFalse(model.isVisiting)
        assertEquals(0 to 4, model.at)
    }

    // The voice

    @Test
    fun `while the voice reads on, the place is the voice's and the page is the reader's`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        val model = reading.model
        reading.voicePlays("c1s12", chapter = 1)
        reading.save()
        val boundary = checkNotNull(model.readingBoundary())
        val page = model.pageIndex + 1
        model.style = model.style.copy(progressDisplay = ReaderStyle.ProgressDisplay.CHAPTER_PAGE)
        reading.follow(3, "c3s29")
        val linked = model.at
        assertEquals("the voice is still on the page that was left", "Back to page $page", model.wayBackTitle)

        reading.voicePlays("c1s28", chapter = 1)
        givenTimeToMove()
        assertEquals("back is to the voice, and not to that page", "Back to your place", model.wayBackTitle)
        assertEquals("the voice took the page back", linked, model.at)
        assertEquals(href(1), checkNotNull(reading.save()).locator.href)

        // On into the next chapter, with the page still where it was put.
        reading.voicePlays("c2s15", chapter = 2)
        givenTimeToMove()
        assertEquals("the voice loaded its own chapter over the page", linked, model.at)
        assertEquals(listOf("c2s15"), checkNotNull(reading.save()).locator.locations?.fragments)
        assertEquals("Chapter 2", model.placeTitle)
        assertEquals("Back to your place", model.wayBackTitle)
        assertEquals(1, model.placeInContents.chapter)
        assertTrue(model.isVisiting)
        assertEquals("Ask went on with the voice, while the reader is looking elsewhere", boundary, model.readingBoundary())

        // And two pages on is not reading there, while the voice reads.
        model.previousPage()
        model.previousPage()
        assertTrue(model.isVisiting)
        assertEquals(1, model.placeInContents.chapter)

        // Back is to the voice, which has read on from the page that was left.
        model.goBackFromLink()
        assertEquals(1, model.chapterIndex)
        assertEquals(reading.pageOf("c2s15"), model.pageIndex)
        assertFalse(model.isVisiting)
    }

    @Test
    fun `a pause while the reader is away leaves the place with the voice`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        val model = reading.model
        reading.voicePlays("c1s12", chapter = 1)
        reading.follow(3, "c3s29")
        reading.voicePlays("c2s15", chapter = 2)
        checkNotNull(model.readalong).player.pause()

        assertTrue("a pause ended the visit", model.isVisiting)
        assertEquals(listOf("c2s15"), checkNotNull(reading.save()).locator.locations?.fragments)
    }

    @Test
    fun `a voice silent since before the link has no claim on the place`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        val model = reading.model
        reading.putVoice(on = "c1s2", chapter = 1)
        // The reader reads on in silence.
        model.nextPage()
        model.nextPage()
        val left = checkNotNull(reading.sentenceOnPage())
        reading.follow(3, "c3s29")

        assertEquals(listOf(left), checkNotNull(reading.save()).locator.locations?.fragments)
    }

    /** With following off, the page is the reader's however far off the voice is, until it leaves the chapter: as it is with no link in it. */
    @Test
    fun `with following off, the place is the page that was left until the voice leaves the chapter`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        val model = reading.model
        model.style = model.style.copy(followNarration = false)
        reading.voicePlays("c1s12", chapter = 1)
        val left = checkNotNull(reading.sentenceOnPage())
        val here = model.at
        reading.follow(3, "c3s29")
        reading.voicePlays("c1s28", chapter = 1)

        assertEquals(left, model.placeToSave()?.locator?.locations?.fragments?.single())
        model.goBackFromLink()
        assertEquals("back went to the voice, for a reader who asked for that never to happen", here, model.at)

        reading.follow(3, "c3s29")
        reading.voicePlays("c2s15", chapter = 2)
        assertEquals("c2s15", model.placeToSave()?.locator?.locations?.fragments?.single())
    }

    @Test
    fun `Play on a linked page reads from it with no voice yet, and else goes back to where the voice was paused`() {
        for (paused in listOf(false, true)) {
            ThreeNarratedChapters.run { open ->
                val reading = open(null)
                val model = reading.model
                if (paused) reading.putVoice(on = "c1s12", chapter = 1)
                reading.follow(2, "c2s15")
                val linked = model.at

                // What the button on the page does.
                model.togglePlayback()
                assertTrue(waitUntil { model.isPlaying && !model.isVisiting })
                givenTimeToMove()

                if (paused) {
                    assertEquals(0 to reading.pageOf("c1s12"), model.chapterIndex to model.pageIndex)
                    assertEquals("c1s12", model.readalong?.activeEntry?.fragmentId)
                } else {
                    assertEquals(linked, model.at)
                    assertEquals(href(2), model.readalong?.activeEntry?.textHref)
                    assertEquals(href(2), checkNotNull(reading.save()).locator.href)
                }
                assertNull("paused $paused", model.wayBack)
                assertFalse("paused $paused", model.followSuspended)
            }
        }
    }

    /** Headphones, the lock screen, the car: a Play that knows nothing of the page. */
    @Test
    fun `Play from outside the page goes back to the voice`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        val model = reading.model
        reading.putVoice(on = "c1s12", chapter = 1)
        reading.follow(3, "c3s29")

        assertTrue(checkNotNull(model.readalong).resume())

        assertTrue(waitUntil { model.chapterIndex == 0 })
        assertFalse(model.isVisiting)
        assertFalse(model.followSuspended)
        assertEquals(reading.pageOf("c1s12"), model.pageIndex)
    }

    @Test
    fun `a skip goes back to the voice, on the page or off it`() {
        for (visiting in listOf(true, false)) {
            ThreeNarratedChapters.run { open ->
                val reading = open(null)
                val model = reading.model
                reading.voicePlays("c1s12", chapter = 1)
                if (visiting) reading.follow(3, "c3s29") else model.followSuspended = true

                checkNotNull(model.readalong).seekToFragment("c2s20", href(2))

                assertTrue("visiting $visiting", waitUntil { model.chapterIndex == 1 && model.pageIndex == reading.pageOf("c2s20") })
                assertFalse("visiting $visiting", model.followSuspended)
                assertEquals("visiting $visiting", PositionOrigin.CHOSEN, model.positionOrigin)
            }
        }
    }

    /** Nobody asked for the voice: it was interrupted, and has gone on. */
    @Test
    fun `a voice that starts again by itself leaves the reader where they are looking`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        val model = reading.model
        reading.voicePlays("c1s12", chapter = 1)
        reading.follow(3, "c3s29")
        val player = checkNotNull(model.readalong).player
        val linked = model.at

        player.pause(AudioPlayer.StopReason.VOICE_INPUT)
        player.play(AudioPlayer.StartReason.ASK_ENDED)
        givenTimeToMove()

        assertTrue(model.isPlaying)
        assertTrue(model.isVisiting)
        assertEquals(linked, model.at)
        // Nor is a change of speed a Play.
        player.rate = 1.5f
        givenTimeToMove()
        assertTrue(model.isVisiting)
    }

    @Test
    fun `stopping narration leaves the place where the voice had got to`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        val model = reading.model
        reading.voicePlays("c1s12", chapter = 1)
        reading.follow(3, "c3s29")
        reading.voicePlays("c2s15", chapter = 2)

        model.clearNarration()

        assertTrue(model.isVisiting)
        assertEquals("c2s15", model.placeToSave()?.locator?.locations?.fragments?.single())
        model.goBackFromLink()
        assertEquals(1, model.chapterIndex)
        assertEquals(reading.pageOf("c2s15"), model.pageIndex)
    }

    // Leaving

    @Test
    fun `closing the book is at the reader's own place`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        val model = reading.model
        val saved = reading.readOnAndSave()
        val here = model.at
        reading.follow(3, "c3s29")
        model.nextPage()

        model.readerLeft()
        assertNull(reading.save())
        settle()

        assertEquals(here, model.at)
        assertFalse(model.isVisiting)
        // The next opening, from what the server has.
        val again = open(StoredPosition(locator = saved, timestamp = STORED_AT + 1))
        assertEquals(here, again.model.at)
    }

    @Test
    fun `closing a book that goes on playing leaves its page to the voice`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        val model = reading.model
        reading.voicePlays("c1s12", chapter = 1)
        reading.follow(3, "c3s29")
        reading.voicePlays("c1s28", chapter = 1)

        model.readerLeft()
        assertTrue(waitUntil { model.chapterIndex == 0 && !model.followSuspended })
        assertEquals(reading.pageOf("c1s28"), model.pageIndex)

        reading.voicePlays("c2s15", chapter = 2)
        assertTrue("the voice no longer turns the page", waitUntil { model.chapterIndex == 1 && model.pageIndex == reading.pageOf("c2s15") })
    }

    @Test
    fun `a book opened again begins at its own place, with no way back to another`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        val model = reading.model
        reading.follow(3, "c3s29")
        model.open(ThreeNarratedChapters.pageSize)
        assertFalse(model.isVisiting)
        assertNull(model.wayBack)
        assertEquals(0, model.chapterIndex)
    }

    // Another device

    @Test
    fun `another device's place is weighed against the reader's own, not the linked one`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        val model = reading.model
        model.latestPlaceRecheckMillis = 0
        reading.follow(3, "c3s29")

        // Newer, and where the reader already is: nothing to ask.
        model.fetchLatestPosition = { place(1, "c1s12", STORED_AT + 60_000) }
        model.checkLatestPlace()
        model.latestPlaceJob?.join()
        assertNull(model.latestPlaceOffer)
        assertTrue(model.isVisiting)
        assertNull(reading.save())

        // Newer, and at the very page they are looking at: that is somewhere else.
        model.fetchLatestPosition = { place(3, "c3s29", STORED_AT + 120_000) }
        model.checkLatestPlace()
        model.latestPlaceJob?.join()
        model.answerLatestPlace(checkNotNull(model.latestPlaceOffer), goThere = true)
        model.latestPlaceJob?.join()
        assertFalse(model.isVisiting)
        assertEquals(2, model.placeChapterIndex)
    }
}
