package com.benjaminissa.issareader.app.reader

import com.benjaminissa.issareader.app.AppSuite
import com.benjaminissa.issareader.app.ReaderOpening
import com.benjaminissa.issareader.app.SilentAudio
import com.benjaminissa.issareader.app.TestEpub
import com.benjaminissa.issareader.app.ask.askBoundary
import com.benjaminissa.issareader.app.close
import com.benjaminissa.issareader.app.mainTest
import com.benjaminissa.issareader.app.settle
import com.benjaminissa.issareader.app.testScope
import com.benjaminissa.issareader.app.ui.reader.LinkedBook
import com.benjaminissa.issareader.app.waitUntil
import com.benjaminissa.issareader.ask.AskHighlight
import com.benjaminissa.issareader.core.model.ReadiumLocator
import com.benjaminissa.issareader.core.model.StoredPosition
import com.benjaminissa.issareader.core.sync.PositionOrigin
import com.benjaminissa.issareader.playback.AudioPlayer
import com.benjaminissa.issareader.render.TextRange
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs
import kotlin.time.Duration.Companion.milliseconds

/**
 * The reader's place in a chapter that scrolls: the first whole line in view,
 * kept by its character through everything that moves the lines, and written
 * only when the reader has moved it.
 */
class ScrollPlaceTest : AppSuite() {
    private val pageSize = PageSize(340.0, 420.0)
    private val tail = 96.0

    private class Reading(val model: ReaderModel, val opening: ReaderOpening) {
        val written = ArrayList<ThreeNarratedChapters.Written>()

        /** Makes the save the debounce would have made, and gives back what it wrote, or null when it wrote nothing. */
        suspend fun save(): ThreeNarratedChapters.Written? {
            model.cancelPendingSave()
            written.clear()
            model.saveProgress()
            return written.lastOrNull()
        }

        /** What a save would write now, whether or not it is news. */
        val place: ReadiumLocator get() = checkNotNull(model.placeToSave()).locator

        val text: String get() = checkNotNull(model.layout).text

        /** The first whole line in view, as words. */
        val firstLine: String
            get() {
                val layout = checkNotNull(model.layout)
                val start = checkNotNull(model.currentPage).characterRange.location
                val line = layout.lines.first { it.end > start }
                return text.substring(line.start, line.end)
            }

        /** Stands the reader where their finger has left the chapter. */
        fun scrollTo(top: Double) {
            model.scrollBy(top - model.scroll.top)
            model.scrollSettled()
        }

        fun lineOf(offset: Int): Double = checkNotNull(model.layout).offsetOfCharacter(offset)

        suspend fun putVoice(on: String, chapter: Int) {
            val entry = checkNotNull(model.timeline?.exactEntryForFragment(on, ThreeNarratedChapters.href(chapter)))
            assertTrue(checkNotNull(model.readalong).prepare(entry))
        }

        suspend fun play(on: String, chapter: Int) {
            val entry = checkNotNull(model.timeline?.exactEntryForFragment(on, ThreeNarratedChapters.href(chapter)))
            assertTrue(checkNotNull(model.readalong).play(entry))
        }
    }

    private fun prose(name: String) = "<h1>$name</h1>" + (0 until 40).joinToString("") {
        "<p>Paragraph $it of $name, set down at some length so that it takes a few lines, and so that no two places in it read alike.</p>"
    }

    private val plain = TestEpub.data(
        chapters = (1..3).map { TestEpub.Chapter("ch$it", "Chapter $it", prose("chapter $it")) },
    )

    private fun stored(locator: ReadiumLocator) = StoredPosition(locator = locator, timestamp = ThreeNarratedChapters.STORED_AT)

    private fun run(body: suspend (open: suspend (ByteArray, StoredPosition?, Boolean) -> Reading) -> Unit) = mainTest {
        val scope: CoroutineScope = testScope()
        val readings = ArrayList<Reading>()
        try {
            body { epub, position, scrolling ->
                val opening = ReaderOpening(epub, position = position)
                val model = opening.model(scope)
                val reading = Reading(model, opening).also { readings += it }
                model.enqueuePosition = { locator, _, origin ->
                    reading.written.add(ThreeNarratedChapters.Written(locator, origin))
                    true
                }
                model.setReaderVisible(true)
                model.keepsNeighbours = scrolling
                model.showAs(scrolling, tail)
                model.open(pageSize)
                assertEquals(ReaderModel.Phase.Ready, model.phase)
                model.cancelPendingSave()
                reading
            }
        } finally {
            readings.forEach {
                it.model.readalong?.player?.pause()
                it.opening.tearDown()
            }
            scope.close()
        }
    }

    /**
     * The test the feature stands on: read somewhere, put the book down, and
     * open it again ten times. Each opening is given what the one before it
     * would have written, which is what walks a reader up or down a book when
     * a place does not come back as itself.
     */
    @Test
    fun `ten reopenings land on the same line, and write nothing`() = run { open ->
        for ((name, epub) in listOf("plain" to plain, "narrated" to ThreeNarratedChapters.epub())) {
            val first = open(epub, null, true)
            val furthest = first.model.scroll.extent.furthest
            assertTrue(furthest > pageSize.height * 3)
            // The middle of the chapter, a height that cuts a line in half, its very
            // end, and its start.
            for (top in listOf(furthest / 2, furthest / 2 + 7.3, furthest / 3 + 11.9, furthest, 0.0)) {
                first.scrollTo(top)
                var place = first.place
                val line = first.firstLine
                val anchor = first.model.scroll.anchor
                val stands = first.lineOf(anchor).coerceAtMost(furthest).let { if (anchor == 0) 0.0 else it }
                repeat(10) { time ->
                    val again = open(epub, stored(place), true)
                    val where = "$name from $top, opening ${time + 1}"
                    assertEquals(where, anchor, again.model.scroll.anchor)
                    assertEquals(where, line, again.firstLine)
                    assertEquals(where, stands, again.model.scroll.top, 0.5)
                    assertNull("$where wrote a place", again.save())
                    place = again.place
                }
            }
        }
    }

    @Test
    fun `a place saved from pages opens on the page's first line, and one saved scrolling on the page that has it`() = run { open ->
        for (epub in listOf(plain, ThreeNarratedChapters.epub())) {
            val pages = open(epub, null, false)
            repeat(3) { pages.model.nextPage() }
            val page = checkNotNull(pages.model.currentPage)
            val scrolling = open(epub, stored(pages.place), true)
            assertEquals(page.characterRange.location, scrolling.model.scroll.anchor)
            assertEquals(scrolling.lineOf(page.characterRange.location), scrolling.model.scroll.top, 0.5)
            assertNull(scrolling.save())

            scrolling.scrollTo(scrolling.model.scroll.top + pageSize.height * 0.6)
            val place = checkNotNull(scrolling.save()).locator
            val back = open(epub, stored(place), false)
            val shown = checkNotNull(back.model.currentPage).characterRange
            assertTrue("$shown has not ${scrolling.model.scroll.anchor}", scrolling.model.scroll.anchor in shown)
            assertNull(back.save())
        }
    }

    /** What pages go by first is the element a place names, and the first one to begin can be most of a screen further down. */
    @Test
    fun `a place saved scrolling in the middle of a long paragraph opens there by pages, and not at the next one`() = run { open ->
        val long = (1..60).joinToString(" ") { "Sentence $it of a very long paragraph about the harbour." }
        val epub = TestEpub.data(chapters = listOf(TestEpub.Chapter("ch1", "Chapter 1", "<p id=\"first\">$long</p><p id=\"last\">$long</p>")))
        val scrolling = open(epub, null, true)
        val next = scrolling.offsetOf("last")
        // With the second paragraph beginning low on the screen.
        scrolling.scrollTo(scrolling.lineOf(next) - pageSize.height * 0.9)
        val anchor = scrolling.model.scroll.anchor
        val place = checkNotNull(scrolling.save()).locator
        assertEquals("first", place.sentenceId)
        val back = open(epub, stored(place), false)
        assertTrue(anchor in checkNotNull(back.model.currentPage).characterRange)
        assertNull(back.save())
    }

    @Test
    fun `changing the layout keeps the place, both ways and any number of times, and writes nothing`() = run { open ->
        val reading = open(plain, null, true)
        reading.scrollTo(reading.model.scroll.extent.furthest * 0.4 + 5)
        assertNotNull(reading.save())
        val anchor = reading.model.scroll.anchor
        repeat(5) {
            reading.model.showAs(scrolling = false)
            assertTrue(anchor in checkNotNull(reading.model.currentPage).characterRange)
            assertNull(reading.save())
            reading.model.showAs(scrolling = true, tail = tail)
            assertEquals(anchor, reading.model.scroll.anchor)
            assertEquals(reading.lineOf(anchor), reading.model.scroll.top, 0.5)
            assertNull(reading.save())
        }
    }

    @Test
    fun `a rotation, a fold and another size of type keep the line, and put back it is where it was`() = run { open ->
        val reading = open(plain, null, true)
        reading.scrollTo(reading.model.scroll.extent.furthest * 0.55 + 3)
        assertNotNull(reading.save())
        val anchor = reading.model.scroll.anchor
        val top = reading.lineOf(anchor)
        for (size in listOf(PageSize(640.0, 300.0), PageSize(250.0, 310.0), PageSize(300.0, 700.0), PageSize(660.0, 280.0), pageSize)) {
            reading.model.resize(size)
            assertEquals(anchor, reading.model.scroll.anchor)
            assertEquals(size.height, reading.model.scroll.extent.viewport, 0.0)
            val line = checkNotNull(reading.model.currentPage).characterRange
            assertTrue("$anchor is not on the first line at $size", anchor in reading.firstLineRange())
            assertTrue(anchor in line)
        }
        assertEquals(top, reading.model.scroll.top, 0.5)
        for (fontSize in listOf(27.0, 14.0, 19.0)) {
            val revision = reading.model.layoutRevision
            reading.model.style = reading.model.style.copy(fontSize = fontSize)
            assertTrue(waitUntil { reading.model.layoutRevision != revision })
            settle()
            assertEquals(anchor, reading.model.scroll.anchor)
            assertTrue(anchor in reading.firstLineRange())
        }
        assertNull("nothing the reader did", reading.save())
    }

    private fun Reading.firstLineRange(): TextRange {
        val start = checkNotNull(model.currentPage).characterRange.location
        val line = checkNotNull(model.layout).lines.first { it.end > start }
        return TextRange(line.start, line.end - line.start)
    }

    @Test
    fun `half a screen up is saved, and a scroll that comes to rest on the same line is not`() = run { open ->
        val reading = open(plain, null, true)
        reading.scrollTo(900.0)
        assertNotNull(reading.save())
        val anchor = reading.model.scroll.anchor
        // Most of what was in view still is.
        reading.scrollTo(900.0 - pageSize.height / 2)
        val written = checkNotNull(reading.save())
        assertEquals(PositionOrigin.CHOSEN, written.origin)
        assertEquals(reading.model.scroll.anchor, written.locator.locations?.charOffset)
        assertTrue(reading.model.scroll.anchor < anchor)

        val line = reading.lineOf(reading.model.scroll.anchor)
        reading.scrollTo(line - 0.4)
        reading.scrollTo(line)
        assertNull(reading.save())
    }

    @Test
    fun `a scroll goes no further than either end, and says how far it went`() = run { open ->
        val model = open(plain, null, true).model
        assertEquals(0.0, model.scrollBy(-50.0), 0.0)
        assertEquals(120.0, model.scrollBy(120.0), 0.0)
        assertEquals(-120.0, model.scrollBy(-500.0), 0.0)
        val furthest = model.scroll.extent.furthest
        assertEquals(furthest, model.scrollBy(1_000_000.0), 0.001)
        assertEquals(0.0, model.scrollBy(10.0), 0.0)
        assertEquals("a chapter at its end is on its last page", model.pageCount - 1, model.pageIndex)
        assertEquals("nothing but a chapter's own end changes the chapter", 0, model.chapterIndex)
    }

    /** The words Ask may read stop with the last line the reader can see all of. */
    @Test
    fun `Ask reads up to the last whole line in view`() = run { open ->
        val reading = open(plain, null, true)
        val layout = checkNotNull(reading.model.layout)
        val furthest = reading.model.scroll.extent.furthest
        for (top in listOf(0.0, 613.0, 613.0 + 9, furthest)) {
            reading.scrollTo(top)
            val bottom = reading.model.scroll.top + pageSize.height
            val last = layout.lines.last { it.bottom <= bottom + 0.5 }
            val end = checkNotNull(reading.model.readingBoundary()).charOffset
            // What the line paints: not the newline that ends its paragraph.
            assertTrue("$end is not the end of $last", end in (last.end - 1)..last.end)
            assertEquals(end, reading.model.visiblePageEnd())
        }
    }

    @Test
    fun `a chapter turned to is at its top, one gone back to at its end, and what is looked for is in view with what leads up to it`() = run { open ->
        val reading = open(plain, null, true)
        val model = reading.model
        reading.scrollTo(700.0)
        assertTrue(model.turnChapter(forward = true))
        assertEquals(1, model.chapterIndex)
        assertEquals(0.0, model.scroll.top, 0.0)
        assertEquals(0, checkNotNull(reading.save()).locator.locations?.charOffset)

        assertTrue(model.turnChapter(forward = false))
        assertEquals(0, model.chapterIndex)
        assertTrue(model.scroll.extent.isAtEnd(model.scroll.top))

        val middle = checkNotNull(model.layout).text.indexOf("Paragraph 20")
        model.go(toChapter = 0, charOffset = middle, marking = 12)
        val line = reading.lineOf(middle)
        assertTrue(line > model.scroll.top + pageSize.height * 0.1)
        assertTrue(line < model.scroll.top + pageSize.height * 0.4)
        assertTrue("it is marked", model.selection != null)
        model.clearSelectionIfStale()
        assertTrue("and in view, so it stays marked", model.selection != null)
        reading.scrollTo(0.0)
        assertNull("until it is scrolled away", model.selection)
    }

    @Test
    fun `a chapter shorter than the screen stands still, and has a place`() = run { open ->
        val epub = TestEpub.data(
            chapters = listOf(
                TestEpub.Chapter("ch1", "Chapter 1", "<p>A few words and no more.</p>"),
                TestEpub.Chapter("ch2", "Chapter 2", "<p> </p>"),
                TestEpub.Chapter("ch3", "Chapter 3", prose("chapter 3")),
            ),
        )
        val reading = open(epub, null, true)
        val model = reading.model
        model.go(toChapter = 0)
        assertEquals(0.0, model.scroll.extent.furthest, 0.0)
        assertEquals(0.0, model.scrollBy(300.0), 0.0)
        assertTrue(model.scroll.extent.isAtStart(0.0) && model.scroll.extent.isAtEnd(0.0))
        assertNotNull(model.placeToSave())
        assertTrue("the empty chapter is stepped over", model.turnChapter(forward = true))
        assertEquals(2, model.chapterIndex)
    }

    // The voice.

    private suspend fun narrated(open: suspend (ByteArray, StoredPosition?, Boolean) -> Reading, fragment: String = "c1s12"): Reading {
        val reading = open(ThreeNarratedChapters.epub(), ThreeNarratedChapters.place(1, fragment, ThreeNarratedChapters.STORED_AT), true)
        assertTrue(reading.model.hasNarration)
        return reading
    }

    @Test
    fun `the voice moves the chapter only when its sentence is out of view, and stands it a third down`() = run { open ->
        val reading = narrated(open)
        val model = reading.model
        reading.play("c1s12", chapter = 1)
        val top = model.scroll.top
        reading.putVoice("c1s13", chapter = 1)
        assertEquals("the next sentence is in view", top, model.scroll.top, 0.0)
        reading.putVoice("c1s22", chapter = 1)
        val line = reading.lineOf(checkNotNull(model.layout?.fragmentRange("c1s22")).location)
        assertNotEquals(top, model.scroll.top)
        val down = (line - model.scroll.top) / pageSize.height
        assertTrue("$down down", down > 0.2 && down < 0.4)
    }

    @Test
    fun `scrolling the sentence away lets go of the voice, and the place stays with it`() = run { open ->
        val reading = narrated(open)
        val model = reading.model
        reading.play("c1s12", chapter = 1)
        assertTrue(model.isPlaying)
        assertFalse(model.followSuspended)
        // Still in view: together.
        model.scrollBy(-20.0)
        assertFalse(model.followSuspended)

        model.scrollBy(-1_000_000.0)
        model.scrollSettled()
        assertTrue(model.followSuspended)
        val top = model.scroll.top
        reading.putVoice("c1s22", chapter = 1)
        assertEquals("the voice moves nothing", top, model.scroll.top, 0.0)
        val written = checkNotNull(reading.save())
        assertNotEquals("the place is the voice's", model.scroll.anchor, written.locator.locations?.charOffset ?: -1)

        // Into the next chapter, with the reader still up there.
        reading.putVoice("c2s1", chapter = 2)
        givenTimeToCross()
        assertEquals(0, model.chapterIndex)
        assertEquals(top, model.scroll.top, 0.0)
        assertEquals(ThreeNarratedChapters.href(2), checkNotNull(reading.save()).locator.href)
    }

    @Test
    fun `a voice that is followed takes the page into the next chapter with it`() = run { open ->
        val reading = narrated(open)
        val model = reading.model
        reading.play("c1s22", chapter = 1)
        reading.putVoice("c2s1", chapter = 2)
        givenTimeToCross()
        assertEquals(1, model.chapterIndex)
        assertFalse(model.followSuspended)
        assertTrue(model.isVoiceInView)
        assertEquals("a first line cannot stand lower than the top", 0.0, model.scroll.top, 0.0)
    }

    @Test
    fun `a reader who goes on ahead of the voice leaves it reading, and its place saved`() = run { open ->
        val reading = narrated(open)
        val model = reading.model
        reading.play("c1s12", chapter = 1)
        assertTrue(model.turnChapter(forward = true))
        assertTrue(model.followSuspended)
        reading.putVoice("c1s13", chapter = 1)
        givenTimeToCross()
        assertEquals("the voice takes nobody back", 1, model.chapterIndex)
        assertEquals(ThreeNarratedChapters.href(1), checkNotNull(reading.save()).locator.href)
    }

    @Test
    fun `the sentence back in view is followed again, whichever of them moved`() = run { open ->
        val reading = narrated(open)
        val model = reading.model
        reading.play("c1s12", chapter = 1)
        val top = model.scroll.top
        model.scrollBy(-1_000_000.0)
        assertTrue(model.followSuspended)
        model.scrollBy(top - model.scroll.top)
        assertFalse("the reader came back to it", model.followSuspended)

        model.scrollBy(-1_000_000.0)
        assertTrue(model.followSuspended)
        reading.putVoice("c1s1", chapter = 1)
        assertFalse("it came to the reader", model.followSuspended)
    }

    @Test
    fun `a page in the reader's hand is not moved by the voice`() = run { open ->
        val reading = narrated(open)
        val model = reading.model
        reading.play("c1s12", chapter = 1)
        val top = model.scroll.top
        model.scroll.isMoving = true
        reading.putVoice("c1s22", chapter = 1)
        assertEquals(top, model.scroll.top, 0.0)
    }

    /** A sentence half off the screen was brought down into it from under the reader's eyes. */
    @Test
    fun `the voice coming to a sentence cut by the edge moves nothing, and is followed from the next`() = run { open ->
        val reading = narrated(open)
        val model = reading.model
        reading.play("c1s1", chapter = 1)
        val cut = checkNotNull(model.layout?.fragmentRange("c1s15"))
        reading.scrollTo(checkNotNull(model.layout).lines.first { it.end > cut.location }.bottom + 1)
        assertTrue(model.followSuspended)
        val top = model.scroll.top
        assertTrue("some of it has to be in view", model.isInView(cut.end - 2))

        reading.putVoice("c1s15", chapter = 1)
        assertEquals("the page moved", top, model.scroll.top, 0.0)
        assertTrue(model.followSuspended)
        reading.putVoice("c1s16", chapter = 1)
        assertEquals(top, model.scroll.top, 0.0)
        assertFalse("all of this one is there", model.followSuspended)
    }

    @Test
    fun `closing the book scrolled away from the voice leaves the place with it`() {
        for ((sentence, chapter) in listOf("c1s22" to 1, "c2s15" to 2)) {
            for (playing in listOf(true, false)) {
                run { open ->
                    val case = "$sentence, playing $playing"
                    val reading = narrated(open)
                    val model = reading.model
                    reading.play("c1s12", chapter = 1)
                    model.scrollBy(-1_000_000.0)
                    model.scrollSettled()
                    reading.play(sentence, chapter)
                    if (!playing) checkNotNull(model.readalong).player.pause()

                    model.readerLeft()
                    val written = reading.save()

                    assertEquals(case, ThreeNarratedChapters.href(chapter), checkNotNull(written).locator.href)
                    assertEquals(case, chapter - 1, model.chapterIndex)
                    assertTrue("$case: the page is not at the voice", model.isVoiceInView)
                    assertFalse(case, model.followSuspended)
                }
            }
        }
    }

    /** The voice playing in the middle of the first chapter, and the reader scrolled ahead of it: to the chapter's end, or into the next one. */
    private suspend fun aheadOfTheVoice(open: suspend (ByteArray, StoredPosition?, Boolean) -> Reading, nextChapter: Boolean): Reading {
        val reading = narrated(open)
        reading.play("c1s20", chapter = 1)
        if (nextChapter) assertTrue(reading.model.turnChapter(forward = true)) else reading.scrollTo(reading.model.scroll.extent.furthest)
        assertTrue(reading.model.followSuspended)
        assertFalse(reading.model.isVoiceInView)
        return reading
    }

    /** Paused before it reaches another sentence, and after. */
    @Test
    fun `pausing the voice leaves the place with it, until the page is moved again`() {
        for (readOn in listOf(false, true)) {
            for (nextChapter in listOf(false, true)) {
                run { open ->
                    val case = "read on $readOn, next chapter $nextChapter"
                    val reading = aheadOfTheVoice(open, nextChapter)
                    val model = reading.model
                    if (readOn) reading.play("c1s21", chapter = 1)
                    val voices = reading.place
                    val line = checkNotNull(model.readingBoundary())
                    assertEquals(case, ThreeNarratedChapters.href(1), voices.href)

                    checkNotNull(model.readalong).player.pause()

                    assertEquals("$case: the pause gave the place to the page", voices, reading.place)
                    assertEquals("$case: and Ask's line", line, model.readingBoundary())
                    val written = checkNotNull(reading.save())
                    assertEquals(case, voices, written.locator)
                    assertEquals(case, PositionOrigin.DERIVED, written.origin)

                    // Now they are reading in silence, and it is where they are.
                    reading.scrollTo(model.scroll.top + if (nextChapter) 60 else -60)
                    assertFalse(case, model.followSuspended)
                    val theirs = checkNotNull(reading.save())
                    assertEquals(case, ThreeNarratedChapters.href(if (nextChapter) 2 else 1), theirs.locator.href)
                    assertEquals(case, model.scroll.anchor, theirs.locator.locations?.charOffset)
                    assertEquals(case, PositionOrigin.CHOSEN, theirs.origin)
                }
            }
        }
    }

    @Test
    fun `closing the book is at the voice though it was paused in the sentence it was left at`() {
        for (nextChapter in listOf(false, true)) {
            run { open ->
                val case = "next chapter $nextChapter"
                val reading = aheadOfTheVoice(open, nextChapter)
                val model = reading.model
                checkNotNull(model.readalong).player.pause()

                model.readerLeft()
                val written = reading.save()

                assertEquals(case, ThreeNarratedChapters.href(1), checkNotNull(written).locator.href)
                assertEquals(case, 0, model.chapterIndex)
                assertTrue("$case: the page is not at the voice", model.isVoiceInView)
                assertFalse(case, model.followSuspended)
            }
        }
    }

    /** The microphone pauses the voice to listen, which is not the reader taking the place from it. */
    @Test
    fun `Ask by voice stops at the voice as well`() {
        for (nextChapter in listOf(false, true)) {
            run { open ->
                val case = "next chapter $nextChapter"
                val reading = aheadOfTheVoice(open, nextChapter)
                val model = reading.model
                val line = checkNotNull(model.askBoundary())
                val voices = reading.place
                val player = checkNotNull(model.readalong).player

                player.pause(AudioPlayer.StopReason.VOICE_INPUT)

                assertEquals(case, line, model.askBoundary())
                val end = model.visiblePageEnd()
                assertTrue("$case: $end is past the voice", if (nextChapter) end == null else checkNotNull(end) <= line.charOffset)
                val ahead = AskHighlight("ahead", model.chapterIndex, checkNotNull(model.currentPage).characterRange.end)
                assertEquals("$case: words ahead took the line with them", line, model.askBoundary(reaching = ahead))
                assertEquals(case, voices, reading.place)

                player.play(AudioPlayer.StartReason.ASK_ENDED)
                givenTimeToCross()
                assertTrue(case, model.isPlaying)
                assertTrue("$case: nobody asked for the voice", model.followSuspended)
                assertEquals(case, line, model.askBoundary())
            }
        }
    }

    /** Ask reads what they have read, and what they have scrolled to see is not that. */
    @Test
    fun `Ask stops at the voice for a reader who has scrolled away from it`() = run { open ->
        val reading = narrated(open)
        val model = reading.model
        reading.play("c1s12", chapter = 1)
        val sentence = checkNotNull(model.layout?.fragmentRange("c1s12"))
        assertEquals(sentence.end, checkNotNull(model.readingBoundary()).charOffset)
        // On past it in this chapter, and into the next.
        model.scrollBy(1_000_000.0)
        model.scrollSettled()
        assertTrue(model.followSuspended)
        assertEquals(sentence.end, checkNotNull(model.readingBoundary()).charOffset)
        assertTrue(checkNotNull(model.visiblePageEnd()) <= sentence.end)
        model.beginSelection(20.0, 100.0)
        assertNotNull(model.selection)
        assertNull("words past the voice went along with a question", model.askSelection())
        model.clearSelection()
        assertTrue(model.turnChapter(forward = true))
        val boundary = checkNotNull(model.readingBoundary())
        assertTrue("$boundary is past the voice", boundary.spineIndex == 0)
        assertNull(model.visiblePageEnd())
        assertEquals(0, model.placeChapterIndex)

        // Read on to by the voice, and paused there: it is still theirs.
        reading.play("c1s13", chapter = 1)
        checkNotNull(model.readalong).player.pause()
        assertEquals(0, checkNotNull(model.readingBoundary()).spineIndex)
        assertEquals(ThreeNarratedChapters.href(1), checkNotNull(reading.save()).locator.href)
    }

    @Test
    fun `pages chosen after scrolling away from the voice go to it while it speaks, and are the reader's once it does not`() {
        for (playing in listOf(true, false)) {
            run { open ->
                val reading = narrated(open)
                val model = reading.model
                reading.play("c1s22", chapter = 1)
                model.scrollBy(-1_000_000.0)
                model.scrollSettled()
                reading.play("c1s23", chapter = 1)
                if (!playing) checkNotNull(model.readalong).player.pause()

                model.showAs(scrolling = false)
                givenTimeToCross()
                if (playing) {
                    assertFalse("the page is stuck, with nothing to scroll it by", model.followSuspended)
                    assertEquals(model.layout?.pageContainingFragment("c1s23")?.index, model.pageIndex)
                    checkNotNull(model.readalong).player.pause()
                }
                model.nextPage()
                model.nextPage()
                assertFalse("playing $playing", model.followSuspended)
                assertEquals("playing $playing", model.placeOffset, checkNotNull(model.placeToSave()).range.location)
                val page = checkNotNull(model.currentPage)
                assertEquals(model.layout?.firstFragment(page), checkNotNull(reading.save()).locator.sentenceId)
            }
        }
    }

    /** Set out in pages while a link had them elsewhere, which leaves nothing to scroll the voice back into view by. */
    @Test
    fun `pages chosen at a linked place go with the voice again once the reader is back from it`() {
        for (playing in listOf(true, false)) {
            run { open ->
                val reading = narrated(open)
                val model = reading.model
                reading.play("c1s22", chapter = 1)
                reading.scrollTo(0.0)
                assertTrue(model.followSuspended)
                assertTrue(model.visit(toChapter = 2, fragment = "c3s15"))
                model.showAs(scrolling = false)
                assertTrue(model.isVisiting)
                if (!playing) checkNotNull(model.readalong).player.pause()

                assertTrue(model.goBackFromLink())
                givenTimeToCross()

                assertEquals("playing $playing", 0, model.chapterIndex)
                val voices = checkNotNull(model.layout?.pageContainingFragment("c1s22"))
                if (playing) {
                    assertFalse("the page is stuck, with nothing to scroll it by", model.followSuspended)
                    assertEquals(voices.index, model.pageIndex)
                    reading.play("c1s29", chapter = 1)
                    givenTimeToCross()
                    assertEquals("the voice read on without the page", model.layout?.pageContainingFragment("c1s29")?.index, model.pageIndex)
                } else {
                    assertEquals("a paused voice moved the page", 0, model.pageIndex)
                    assertEquals(voices.characterRange, checkNotNull(model.placeToSave()).range)
                    model.nextPage()
                    assertFalse(model.followSuspended)
                    assertEquals(model.placeOffset, checkNotNull(model.placeToSave()).range.location)
                }
            }
        }
    }

    @Test
    fun `pages given their own width after the layout is changed are not a move`() = run { open ->
        for (epub in listOf(plain, ThreeNarratedChapters.epub())) {
            val reading = open(epub, null, true)
            reading.scrollTo(reading.model.scroll.extent.furthest * 0.4 + 5)
            assertNotNull(reading.save())
            reading.model.showAs(scrolling = false)
            // As a wide window does, whose column is narrower than its scroll.
            for (size in listOf(PageSize(300.0, 420.0), PageSize(620.0, 380.0), pageSize)) {
                reading.model.resize(size)
                assertNull("$size", reading.save())
            }
        }
    }

    @Test
    fun `Play goes to the voice wherever the reader has gone on to in silence`() = run { open ->
        val reading = narrated(open)
        val model = reading.model
        reading.play("c1s22", chapter = 1)
        checkNotNull(model.readalong).player.pause()
        assertTrue(model.turnChapter(forward = true))
        reading.scrollTo(pageSize.height * 2)
        assertFalse(model.followSuspended)

        assertTrue(checkNotNull(model.readalong).resume())
        givenTimeToCross()

        assertEquals("it plays in a chapter that is not on screen", 0, model.chapterIndex)
        assertTrue(model.isVoiceInView)
    }

    @Test
    fun `gone back a chapter with the voice playing, the place is still the voice's`() = run { open ->
        val reading = narrated(open)
        val model = reading.model
        reading.play("c1s22", chapter = 1)
        reading.play("c2s1", chapter = 2)
        givenTimeToCross()
        assertEquals(1, model.chapterIndex)
        assertTrue(model.turnChapter(forward = false))
        assertEquals(0, model.chapterIndex)
        assertTrue(model.followSuspended)
        assertEquals(ThreeNarratedChapters.href(2), checkNotNull(model.placeToSave()).locator.href)
    }

    @Test
    fun `a paused voice has no claim on a reader who scrolls on`() = run { open ->
        val reading = narrated(open)
        val model = reading.model
        reading.putVoice("c1s12", chapter = 1)
        reading.scrollTo(model.scroll.extent.furthest)
        assertFalse(model.followSuspended)
        assertEquals(model.scroll.anchor, checkNotNull(reading.save()).locator.locations?.charOffset)
    }

    /** Long enough for the chapter a crossing loads. */
    private suspend fun givenTimeToCross() {
        settle()
        delay(300.milliseconds)
        settle()
    }

    @Test
    fun `asking for the voice brings the page back to it from wherever it was scrolled`() = run { open ->
        val reading = narrated(open)
        val model = reading.model
        reading.play("c1s22", chapter = 1)
        model.scrollBy(-1_000_000.0)
        model.scrollSettled()
        assertTrue(model.followSuspended)
        // Skipped on to another sentence, from the player or the headphones.
        checkNotNull(model.readalong).seekToFragment("c1s20", ThreeNarratedChapters.href(1))
        givenTimeToCross()
        assertFalse(model.followSuspended)
        assertTrue(model.isVoiceInView)

        model.scrollBy(-1_000_000.0)
        model.scrollSettled()
        assertTrue(model.followSuspended)
        // Play, after a pause.
        model.readalong?.player?.pause()
        assertTrue(checkNotNull(model.readalong).resume())
        givenTimeToCross()
        assertFalse(model.followSuspended)
        assertTrue(model.isVoiceInView)
    }

    /** The moves a voice makes for a reader who has turned following off: into another chapter, and back from a link. */
    @Test
    fun `with following off, Play leaves the page alone in the voice's own chapter`() = run { open ->
        val reading = narrated(open)
        val model = reading.model
        val readalong = checkNotNull(model.readalong)
        model.style = model.style.copy(followNarration = false)
        settle()
        reading.play("c1s12", chapter = 1)
        // From headphones, and from the page's own button.
        for (fromThePage in listOf(false, true)) {
            val name = "from the page $fromThePage"
            reading.scrollTo(model.scroll.extent.furthest - 40)
            reading.scrollTo(model.scroll.extent.furthest)
            assertTrue(name, model.followSuspended)
            val top = model.scroll.top
            readalong.player.pause()
            if (fromThePage) model.togglePlayback() else assertTrue(readalong.resume())
            givenTimeToCross()
            assertTrue(name, model.isPlaying)
            assertEquals("$name: the page went to the voice", top, model.scroll.top, 0.0)
            assertEquals(name, model.scroll.anchor, reading.place.locations?.charOffset)
        }

        reading.scrollTo(model.scroll.extent.furthest - 40)
        assertTrue(model.followSuspended)
        reading.play("c2s15", chapter = 2)
        givenTimeToCross()
        assertEquals(0, model.chapterIndex)
        readalong.player.pause()
        assertTrue(readalong.resume())
        givenTimeToCross()
        assertEquals("it plays in a chapter that is not on screen", 1, model.chapterIndex)
        assertTrue(model.isVoiceInView)

        assertTrue(model.visit(toChapter = 1, fragment = "c2s29"))
        assertFalse(model.isVoiceInView)
        readalong.player.pause()
        assertTrue(readalong.resume())
        givenTimeToCross()
        assertFalse(model.isVisiting)
        assertTrue("it plays, with a linked place on screen", model.isVoiceInView)
    }

    /** Its going into another chapter is what counts for them, and every hour of listening after that is the place. */
    @Test
    fun `with following off, back in the voice's chapter the place goes on with it into the next`() {
        for (byBack in listOf(true, false)) {
            run { open ->
                val name = "by Back $byBack"
                val reading = narrated(open)
                val model = reading.model
                model.style = model.style.copy(followNarration = false)
                settle()
                reading.play("c1s12", chapter = 1)
                assertTrue(model.visit(toChapter = 1, fragment = "c2s4"))
                reading.scrollTo(model.scroll.top + pageSize.height * 1.2)
                assertFalse("$name: a whole screen on is reading on", model.isVisiting)
                reading.play("c1s20", chapter = 1)
                assertEquals("$name: it has no claim on them there", ThreeNarratedChapters.href(2), reading.place.href)

                if (byBack) assertTrue(model.goBackFromLink()) else assertTrue(model.turnChapter(forward = false))
                assertEquals(name, 0, model.chapterIndex)
                assertEquals("$name: the page is theirs yet", model.scroll.anchor, reading.place.locations?.charOffset)
                reading.play("c2s15", chapter = 2)
                givenTimeToCross()

                val saved = reading.place
                assertEquals("$name: what was heard is saved nowhere", ThreeNarratedChapters.href(2), saved.href)
                assertEquals(name, "c2s15", saved.locations?.fragments?.firstOrNull())
            }
        }
    }

    // A link followed, in a chapter that scrolls.

    @Test
    fun `a look at a linked place keeps the reader's own until a whole screen from it, and going back is to the line`() = run { open ->
        val reading = open(plain, null, true)
        val model = reading.model
        reading.scrollTo(model.scroll.extent.furthest / 2)
        val place = reading.place
        val (top, anchor) = model.scroll.top to model.scroll.anchor

        assertTrue(model.visit(toChapter = 1, fragment = null))
        assertTrue(model.isVisiting)
        assertEquals(1, model.chapterIndex)
        reading.scrollTo(pageSize.height * 0.4)
        assertTrue("a look further down is still a look", model.isVisiting)
        assertEquals("and the place is the one they left", place, reading.place)
        assertTrue(model.goBackFromLink())
        assertFalse(model.isVisiting)
        assertEquals(0, model.chapterIndex)
        assertEquals(anchor, model.scroll.anchor)
        assertEquals(top, model.scroll.top, model.layout!!.lines.first().let { it.bottom - it.top })
        assertNull("nothing has changed to save", reading.save()?.takeIf { it.locator != place })

        assertTrue(model.visit(toChapter = 1, fragment = null))
        reading.scrollTo(pageSize.height * 1.2)
        assertFalse("a whole screen on is reading on", model.isVisiting)
        assertEquals("ch2.xhtml", reading.place.href.substringAfterLast('/'))
    }

    @Test
    fun `scrolled back by hand to where a link was followed, the visit is over`() = run { open ->
        val reading = open(plain, null, true)
        val model = reading.model
        assertTrue(model.visit(toChapter = 1, fragment = null))
        assertTrue(model.turnChapter(forward = false))
        assertFalse("another chapter is not a look at the linked one", model.isVisiting)
    }

    /** The invented chapters again, with a name on every paragraph for a link to lead to. */
    private val linked = TestEpub.data(
        chapters = (1..3).map { chapter ->
            TestEpub.Chapter(
                "ch$chapter", "Chapter $chapter",
                (0 until 40).joinToString("") {
                    "<p id=\"p$it\">Paragraph $it of chapter $chapter, set down at some length so that it takes a few lines, and so that no two places in it read alike.</p>"
                },
            )
        },
    )

    private fun Reading.offsetOf(paragraph: String): Int = checkNotNull(model.layout?.fragmentRange(paragraph)).location

    /** Reading in the middle of the first chapter, on the first line of a paragraph a little below the top, and saved there. */
    private suspend fun reading(open: suspend (ByteArray, StoredPosition?, Boolean) -> Reading, scrolling: Boolean = true): Reading {
        val reading = open(linked, null, scrolling)
        if (scrolling) reading.scrollTo(reading.lineOf(reading.offsetOf("p20")) - 5) else reading.model.go(toChapter = 0, fragment = "p20")
        reading.save()
        return reading
    }

    @Test
    fun `nothing of a linked place is saved until a screen from where the link led, whatever is done to the page meanwhile`() = run { open ->
        val reading = reading(open)
        val model = reading.model
        val boundary = checkNotNull(model.readingBoundary())
        val anchor = model.scroll.anchor
        for (fragment in listOf("p3", "p20", "p39")) {
            assertTrue(fragment, model.visit(toChapter = 2, fragment = fragment))
            val landed = model.scroll.top
            assertEquals(fragment, reading.offsetOf(fragment), model.scroll.anchor)
            assertNull("$fragment: looked at, and saved", reading.save())
            // Up, for the one at the end of the chapter: there is no further down.
            val way = if (fragment == "p39") -1 else 1
            reading.scrollTo(landed + way * pageSize.height * 0.6)
            assertTrue(fragment, model.isVisiting)
            // The same page set again is not a landing, and the measure is still from the first.
            model.resize(PageSize(300.0, 420.0))
            model.resize(pageSize)
            assertNull("$fragment: over half a screen away, and saved", reading.save())
            assertEquals("$fragment: Ask reads on past the reader", boundary, model.readingBoundary())
            assertNull(model.visiblePageEnd())
            assertTrue(model.goBackFromLink())
            assertEquals("$fragment: not the line they left", anchor, model.scroll.anchor)
            assertNull(fragment, reading.save())

            assertTrue(model.visit(toChapter = 2, fragment = fragment))
            reading.scrollTo(landed + way * pageSize.height * 0.6)
            model.resize(PageSize(300.0, 420.0))
            model.resize(pageSize)
            reading.scrollTo(landed + way * pageSize.height * 1.1)
            assertFalse("$fragment: a screen from it is reading on", model.isVisiting)
            val written = checkNotNull(reading.save())
            assertEquals("ch3.xhtml", written.locator.href.substringAfterLast('/'))
            assertEquals(model.scroll.anchor, written.locator.locations?.charOffset)
            assertEquals(PositionOrigin.CHOSEN, written.origin)
            // There is still a way back from there, to the same line, until they scroll on.
            assertTrue(model.goBackFromLink())
            assertEquals(0, model.chapterIndex)
            assertEquals(anchor, model.scroll.anchor)
            assertNotNull(reading.save())
        }
    }

    @Test
    fun `a note's own page is never the reader's place, however far they scroll or turn from it`() = run { open ->
        val reading = reading(open)
        val model = reading.model
        val boundary = model.readingBoundary()
        val anchor = model.scroll.anchor
        assertTrue(model.visit(toChapter = 1, fragment = "p10", isNote = true))
        reading.scrollTo(model.scroll.top + pageSize.height * 3)
        assertNull(reading.save())
        reading.scrollTo(model.scroll.extent.furthest)
        assertTrue(model.turnChapter(forward = true))
        reading.scrollTo(pageSize.height * 2)
        assertTrue(model.isVisiting)
        assertNull("another chapter read from among the notes was saved", reading.save())
        assertEquals(boundary, model.readingBoundary())
        assertTrue(model.goBackFromLink())
        assertEquals(0, model.chapterIndex)
        assertEquals(anchor, model.scroll.anchor)
    }

    /** What a pull at either end does, which is as far as a screen is. */
    @Test
    fun `the next chapter from a linked place, or the one before it, is reading on`() {
        for (forward in listOf(true, false)) {
            run { open ->
                val reading = reading(open)
                val model = reading.model
                assertTrue(model.visit(toChapter = 1, fragment = "p20"))
                assertNull(reading.save())
                assertTrue(model.turnChapter(forward))
                assertFalse("forward: $forward", model.isVisiting)
                assertEquals(if (forward) 2 else 0, model.chapterIndex)
                assertEquals(model.scroll.anchor, checkNotNull(reading.save()).locator.locations?.charOffset)
            }
        }
    }

    /** The line that was left is still in view under the one the link led to, and that must not be taken for being back at it. */
    @Test
    fun `a place less than a screen above is a visit too, until they scroll back down to their line`() = run { open ->
        val reading = reading(open)
        val model = reading.model
        val anchor = model.scroll.anchor
        assertTrue(model.visit(toChapter = 0, fragment = "p18"))
        assertTrue("the fixture's paragraphs are too long for this", model.isInView(anchor))
        assertTrue(model.isVisiting)
        reading.scrollTo(model.scroll.top + 12)
        assertTrue("the first touch made it theirs", model.isVisiting)
        assertNull(reading.save())
        assertTrue(model.goBackFromLink())
        assertEquals(anchor, model.scroll.anchor)

        assertTrue(model.visit(toChapter = 0, fragment = "p18"))
        reading.scrollTo(reading.lineOf(anchor) + 60)
        assertFalse("read on past their own line", model.isVisiting)
        assertNull(model.wayBack)
        assertEquals(model.scroll.anchor, checkNotNull(reading.save()).locator.locations?.charOffset)
    }

    /**
     * Nobody scrolls back to a line exactly, and a visit that waited for that
     * would never save again: a note's own page is not read on from.
     */
    @Test
    fun `scrolled back by hand to about where they were, the visit is over and reading is saved again`() {
        for (isNote in listOf(false, true)) {
            // Led far up, a little up, and to the end of the chapter; and stopped short of the line, and past it.
            for (fragment in listOf("p0", "p18", "p39")) {
                for (short in listOf(true, false)) {
                    run { open ->
                        val case = "$fragment, note $isNote, short $short"
                        val reading = reading(open)
                        val model = reading.model
                        val own = reading.lineOf(model.scroll.anchor)
                        assertTrue(case, model.visit(toChapter = 0, fragment = fragment, isNote = isNote))
                        assertTrue(case, model.isVisiting)
                        val off = ((model.scroll.top - own) / 5).coerceIn(-120.0, 120.0)
                        assertTrue("$case: $off is not a line", abs(off) > 30)

                        reading.scrollTo(own + if (short) off else -off)

                        assertFalse("$case: the visit goes on", model.isVisiting)
                        assertNull(case, model.wayBack)
                        val written = checkNotNull(reading.save()) { "$case: not saved" }
                        assertEquals(case, model.scroll.anchor, written.locator.locations?.charOffset)
                        assertEquals(case, PositionOrigin.CHOSEN, written.origin)
                        assertNotNull("$case: nothing may be asked about", model.visiblePageEnd())
                        // And what they read from there.
                        reading.scrollTo(model.scroll.top + 200)
                        assertEquals(case, model.scroll.anchor, checkNotNull(reading.save()).locator.locations?.charOffset)
                    }
                }
            }
        }
    }

    @Test
    fun `stopping well short of their line is still a look`() = run { open ->
        val reading = reading(open)
        val model = reading.model
        val own = reading.lineOf(model.scroll.anchor)
        // More than half a screen from it; and near it, though not much nearer than the link had them.
        for (fragment in listOf("p0", "p18")) {
            assertTrue(fragment, model.visit(toChapter = 0, fragment = fragment, isNote = true))
            val led = model.scroll.top - own
            reading.scrollTo(own + if (fragment == "p0") -pageSize.height * 0.6 else led * 0.4)
            assertTrue(fragment, model.isVisiting)
            assertNull(fragment, reading.save())
            assertTrue(model.goBackFromLink())
        }
    }

    /** A note's own way back names the number it was called from, which stood somewhere down the page and not at the top of it. */
    @Test
    fun `a link back to anything that was on screen puts the reader back as they were`() {
        for (to in listOf("p20", "p21")) {
            run { open ->
                val reading = reading(open)
                val model = reading.model
                val (anchor, top) = model.scroll.anchor to reading.lineOf(model.scroll.anchor)
                assertTrue(model.isInView(reading.offsetOf(to)))
                assertTrue(model.visit(toChapter = 1, fragment = "p39", isNote = true))
                assertTrue(model.visit(toChapter = 0, fragment = to))
                assertFalse(to, model.isVisiting)
                assertNull(to, model.wayBack)
                assertEquals(to, anchor, model.scroll.anchor)
                assertEquals(to, top, model.scroll.top, 0.5)
                assertNull(to, reading.save())
            }
        }
    }

    @Test
    fun `a link to a place there is not does nothing in this chapter, and goes to the top of another, in either layout`() {
        for (scrolling in listOf(true, false)) {
            run { open ->
                val reading = reading(open, scrolling)
                val model = reading.model
                val before = model.pageKey
                val top = model.scroll.top
                assertFalse("scrolling: $scrolling", model.visit(toChapter = 0, fragment = "nowhere"))
                assertEquals(before, model.pageKey)
                assertEquals(top, model.scroll.top, 0.0)
                assertFalse(model.isVisiting)
                assertNull(model.wayBack)

                assertTrue("scrolling: $scrolling", model.visit(toChapter = 1, fragment = "nowhere"))
                assertEquals(1 to 0, model.chapterIndex to model.pageIndex)
                assertEquals(0.0, model.scroll.top, 0.0)
                assertTrue(model.isVisiting)
                assertNull(reading.save())
            }
        }
    }

    @Test
    fun `changing the layout at a linked place loses neither the visit nor the reader's own`() {
        for (scrolling in listOf(true, false)) {
            // In the chapter they were in, and in another.
            for (chapter in listOf(0, 2)) {
                run { open ->
                    val reading = reading(open, scrolling)
                    val model = reading.model
                    val where = "scrolling: $scrolling, chapter $chapter"
                    val boundary = model.readingBoundary()
                    val left = checkNotNull(model.placeOffset)
                    val place = reading.place
                    assertTrue(model.visit(toChapter = chapter, fragment = "p35"))
                    val linked = reading.offsetOf("p35")
                    for (now in listOf(!scrolling, scrolling, !scrolling)) {
                        model.showAs(now, tail)
                        assertTrue(where, model.isVisiting)
                        assertTrue("$where: the linked place went out of sight", if (now) model.isInView(linked) else linked in checkNotNull(model.currentPage).characterRange)
                        assertNull("$where: saved", reading.save())
                        assertEquals(where, place, reading.place)
                        assertEquals(where, boundary, model.readingBoundary())
                    }
                    assertTrue(where, model.goBackFromLink())
                    assertEquals(where, 0, model.chapterIndex)
                    if (model.scrolls) assertEquals(where, left, model.scroll.anchor) else assertTrue(where, left in checkNotNull(model.currentPage).characterRange)
                    assertNull("$where: coming back wrote a place", reading.save())
                }
            }
        }
    }

    // A note open over a chapter that scrolls.

    private suspend fun Reading.playHere(fragment: String) {
        val href = checkNotNull(model.epubPackage).spine[model.chapterIndex].href
        val entry = checkNotNull(model.timeline?.exactEntryForFragment(fragment, href))
        assertTrue(checkNotNull(model.readalong).play(entry))
    }

    private suspend fun Reading.openNote(index: Int) {
        val link = model.links.onPage()[index].second
        model.links.follow(link)
        assertTrue(waitUntil { model.links.note != null })
    }

    @Test
    fun `the voice reading on does not move the page under an open note, and closing it goes to the voice`() = run { open ->
        val reading = open(LinkedBook.data(), null, true)
        val model = reading.model
        reading.scrollTo(37.0)
        reading.playHere("s2")
        val top = model.scroll.top
        reading.openNote(1)
        assertEquals("the page moved as the note opened", top, model.scroll.top, 0.0)

        reading.playHere("s18")
        givenTimeToCross()
        assertNotNull(model.links.note)
        assertEquals("the voice moved the page under the note", top, model.scroll.top, 0.0)
        assertFalse(model.isVoiceInView)

        model.links.closeNote()
        assertTrue(waitUntil { model.isVoiceInView })
        assertFalse(model.followSuspended)
    }

    @Test
    fun `scrolling the page puts its note away, and a voice that has read on is let go of`() = run { open ->
        val reading = open(LinkedBook.data(), null, true)
        val model = reading.model
        reading.scrollTo(37.0)
        reading.openNote(1)
        model.scrollBy(3.0)
        assertNull(model.links.note)
        assertFalse("nothing was playing", model.followSuspended)

        reading.playHere("s2")
        reading.openNote(1)
        reading.playHere("s18")
        val top = model.scroll.top
        reading.scrollTo(top + 9)
        assertNull(model.links.note)
        assertTrue("it is the reader's hand that moved the page", model.followSuspended)
        givenTimeToCross()
        assertEquals("and they are left where they went", top + 9, model.scroll.top, 0.5)
    }

    @Test
    fun `a scroll that puts a note away does not lose a voice that crossed into another chapter meanwhile`() = run { open ->
        val epub = TestEpub.data(
            chapters = listOf("one", "two").map { name ->
                TestEpub.Chapter(
                    name, name,
                    (0 until 30).joinToString("") { "<p><span id=\"$name$it\">Sentence $it of chapter $name, long enough to run to a line or two of the page.</span><a href=\"notes.xhtml#n1\">1</a></p>" },
                    narrated = (0 until 30).map { "$name$it" },
                )
            } + TestEpub.Chapter("notes", "Notes", "<p id=\"n1\"><a href=\"one.xhtml#one1\">1</a> What is said of it in the note.</p><p>Another.</p>"),
            audio = SilentAudio.wav(70),
        )
        val reading = open(epub, null, true)
        val model = reading.model
        reading.playHere("one2")
        reading.openNote(1)
        val next = checkNotNull(model.epubPackage).spine[1].href
        assertTrue(checkNotNull(model.readalong).play(checkNotNull(model.timeline?.exactEntryForFragment("two3", next))))
        assertEquals(next, reading.place.href)

        reading.scrollTo(model.scroll.top + 40)

        assertNull(model.links.note)
        assertTrue(model.followSuspended)
        assertEquals("what was heard is thrown away", next, reading.place.href)
        assertEquals(0, model.chapterIndex)
    }

    @Test
    fun `back is to the voice that has read on, and for a reader who had scrolled away from it to where they were looking`() = run { open ->
        val reading = open(LinkedBook.data(), null, true)
        val model = reading.model
        val voices = checkNotNull(model.epubPackage).spine[LinkedBook.ONE].href
        // The voice near the foot of the view, and still there when they come back.
        reading.scrollTo(150.0)
        val near = (1..LinkedBook.PARAGRAPHS).map { "s$it" }
            .last { checkNotNull(model.layout?.fragmentRange(it)).end <= checkNotNull(model.currentPage).characterRange.end }
        reading.playHere(near)
        reading.scrollTo(150.0)
        val line = model.scroll.anchor
        assertFalse(model.followSuspended)
        assertTrue(model.visit(toChapter = LinkedBook.THREE, fragment = "t20"))
        assertTrue(model.goBackFromLink())
        assertEquals("the same lines, and not the sentence stood a third down", line, model.scroll.anchor)
        assertFalse(model.followSuspended)

        // Read on, out of what was there.
        assertTrue(model.visit(toChapter = LinkedBook.THREE, fragment = "t20"))
        val later = checkNotNull(model.timeline?.exactEntryForFragment("s18", voices))
        assertTrue(checkNotNull(model.readalong).play(later))
        assertTrue(model.goBackFromLink())
        assertEquals(LinkedBook.ONE, model.chapterIndex)
        assertTrue(model.isVoiceInView)

        reading.scrollTo(model.scroll.extent.furthest)
        assertTrue(model.followSuspended)
        val anchor = model.scroll.anchor
        assertTrue(model.visit(toChapter = LinkedBook.THREE, fragment = "t20"))
        val entry = checkNotNull(model.timeline?.exactEntryForFragment("s3", voices))
        assertTrue(checkNotNull(model.readalong).play(entry))
        givenTimeToCross()
        assertEquals("the voice took the page", LinkedBook.THREE, model.chapterIndex)
        assertTrue(model.goBackFromLink())
        givenTimeToCross()
        assertEquals(LinkedBook.ONE, model.chapterIndex)
        assertEquals(anchor, model.scroll.anchor)
        assertTrue("it is still read on without", model.followSuspended)
        assertEquals("and the place is still the voice's", voices, reading.place.href)
    }

    @Test
    fun `changing the layout with a note open keeps the note and the place`() = run { open ->
        val reading = open(LinkedBook.data(), null, true)
        val model = reading.model
        reading.scrollTo(model.scroll.extent.furthest / 2)
        assertNotNull(reading.save())
        val anchor = model.scroll.anchor
        reading.openNote(1)
        val note = model.links.note
        for (now in listOf(false, true)) {
            model.showAs(now, tail)
            assertEquals(note, model.links.note)
            assertTrue(anchor in checkNotNull(model.currentPage).characterRange)
            assertNull(reading.save())
        }
        assertEquals(anchor, model.scroll.anchor)
    }
}
