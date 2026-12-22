package com.benjaminissa.issareader.app.reader

import com.benjaminissa.issareader.app.AppSuite
import com.benjaminissa.issareader.app.ReaderOpening
import com.benjaminissa.issareader.app.ScriptedBackend
import com.benjaminissa.issareader.app.SilentAudio
import com.benjaminissa.issareader.app.TestEpub
import com.benjaminissa.issareader.app.close
import com.benjaminissa.issareader.app.mainTest
import com.benjaminissa.issareader.app.reader.ThreeNarratedChapters.Reading
import com.benjaminissa.issareader.app.reader.ThreeNarratedChapters.STORED_AT
import com.benjaminissa.issareader.app.reader.ThreeNarratedChapters.href
import com.benjaminissa.issareader.app.settle
import com.benjaminissa.issareader.app.testScope
import com.benjaminissa.issareader.app.ui.reader.LinkedBook
import com.benjaminissa.issareader.app.waitUntil
import com.benjaminissa.issareader.core.sync.PositionOrigin
import com.benjaminissa.issareader.playback.AudioLocation
import com.benjaminissa.issareader.playback.MediaBackend
import com.benjaminissa.issareader.render.ReaderStyle
import com.benjaminissa.issareader.render.ReaderTheme
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.time.Duration.Companion.milliseconds

/**
 * Whose the reader's place is, the voice's or a page's, when the two are not
 * together: one rule (`ReaderModel.voiceHasThePlace`), asked by what is saved,
 * by the way back, by closing the book, by the end of a note and by Ask.
 *
 * The voice takes the place only from a page it was moving. One playing in a
 * chapter the reader has walked away from takes nothing.
 */
class WhoseThePlaceIsTest : AppSuite() {
    private suspend fun Reading.follow(chapter: Int, fragment: String?, isNote: Boolean = false): Boolean =
        model.visit(toChapter = chapter - 1, fragment = fragment, isNote = isNote)

    /** The voice, playing, on a sentence: as if it had read on to it, when it was playing already. */
    private suspend fun Reading.voicePlays(fragment: String, chapter: Int) {
        val entry = checkNotNull(model.timeline?.exactEntryForFragment(fragment, href(chapter)))
        assertTrue(checkNotNull(model.readalong).play(entry))
        settle()
    }

    private fun Reading.sentenceOnPage(): String = checkNotNull(model.currentPage?.let { model.layout?.firstFragment(it) })

    private suspend fun givenTimeToMove() {
        settle()
        delay(200.milliseconds)
        settle()
    }

    /** What a save would say, whether or not it is news: its chapter, and the sentence there. */
    private val Reading.savedAs: Pair<String, String?>
        get() = checkNotNull(model.placeToSave()).locator.let { it.href to it.locations?.fragments?.firstOrNull() }

    /** Whether the page on screen is the one a sentence is on. */
    private fun Reading.isAt(chapter: Int, sentence: String) = model.chapterIndex == chapter - 1 && model.pageIndex == pageOf(sentence)

    // The voice had the page.

    @Test
    fun `once the voice is paused, a linked place read on from becomes the reader's`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        val model = reading.model
        reading.voicePlays("c1s12", chapter = 1)
        reading.follow(3, "c3s3")
        reading.voicePlays("c2s15", chapter = 2)
        repeat(3) { model.nextPage() }
        assertTrue("the voice is reading on for them", model.isVisiting)
        assertEquals(href(2), reading.savedAs.first)

        checkNotNull(model.readalong).player.pause()
        assertTrue("a pause ended it by itself", model.isVisiting)
        model.nextPage()

        assertFalse(model.isVisiting)
        assertFalse(model.followSuspended)
        val here = model.pageIndex
        val written = checkNotNull(reading.save())
        assertEquals(href(3), written.locator.href)
        assertEquals(PositionOrigin.CHOSEN, written.origin)
        // And stays theirs as the book is closed.
        model.readerLeft()
        assertEquals(2 to here, model.chapterIndex to model.pageIndex)
        assertNull(reading.save())
    }

    @Test
    fun `the note's own link back is not the way back to a voice that has read on`() {
        for ((sentence, chapter) in listOf("c1s28" to 1, "c2s15" to 2)) {
            for (playing in listOf(true, false)) {
                ThreeNarratedChapters.run { open ->
                    val case = "$sentence, playing $playing"
                    val reading = open(null)
                    val model = reading.model
                    reading.voicePlays("c1s12", chapter = 1)
                    val left = reading.sentenceOnPage()
                    reading.follow(3, "c3s15", isNote = true)
                    reading.voicePlays(sentence, chapter)
                    if (!playing) checkNotNull(model.readalong).player.pause()

                    reading.follow(1, left)
                    givenTimeToMove()

                    assertTrue("$case: the page they left", reading.isAt(1, left))
                    assertTrue("$case: what was heard is thrown away", model.isVisiting)
                    assertEquals(case, href(chapter), reading.savedAs.first)
                    assertEquals(case, "Back to your place", model.wayBackTitle)
                    assertNull("$case: TalkBack would take the voice along", model.narrationTargetOnVisiblePage())
                    assertTrue(model.goBackFromLink())
                    assertTrue("$case: back is to the voice", reading.isAt(chapter, sentence))
                    assertFalse(case, model.isVisiting)
                }
            }
        }
    }

    @Test
    fun `nor is turning back to the page by hand`() {
        for (playing in listOf(true, false)) {
            ThreeNarratedChapters.run { open ->
                val reading = open(null)
                val model = reading.model
                reading.voicePlays("c1s12", chapter = 1)
                val here = model.pageIndex
                val next = checkNotNull(model.layout?.pages?.get(here + 1)?.let { model.layout?.firstFragment(it) })
                reading.follow(1, next)
                reading.voicePlays("c2s15", chapter = 2)
                if (!playing) checkNotNull(model.readalong).player.pause()

                model.previousPage()

                assertEquals(here, model.pageIndex)
                assertTrue("playing $playing", model.isVisiting)
                assertNull("the voice would be taken back to this page", model.narrationTargetOnVisiblePage())
                assertEquals("playing $playing", href(2), reading.savedAs.first)
            }
        }
    }

    @Test
    fun `coming on the page the voice has got to ends the visit there`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        val model = reading.model
        reading.voicePlays("c1s12", chapter = 1)
        reading.follow(3, "c3s15", isNote = true)
        reading.voicePlays("c1s28", chapter = 1)

        reading.follow(1, "c1s28")

        assertFalse(model.isVisiting)
        assertFalse(model.followSuspended)
        assertEquals(PositionOrigin.DERIVED, model.positionOrigin)
        assertTrue(reading.isAt(1, "c1s28"))
    }

    @Test
    fun `stopping narration with the page away from it leaves the place where the voice had got to`() {
        for ((sentence, chapter) in listOf("c1s28" to 1, "c2s15" to 2)) {
            ThreeNarratedChapters.run { open ->
                val reading = open(null)
                val model = reading.model
                reading.voicePlays("c1s12", chapter = 1)
                model.followSuspended = true
                reading.voicePlays(sentence, chapter)

                model.clearNarration()

                assertTrue(sentence, reading.isAt(chapter, sentence))
                assertEquals(sentence, href(chapter), checkNotNull(reading.save()).locator.href)
                assertFalse(sentence, model.followSuspended)
            }
        }
    }

    @Test
    fun `closing the book with the page moved away from the voice is at the voice`() {
        for ((sentence, chapter) in listOf("c1s28" to 1, "c2s15" to 2)) {
            for (playing in listOf(true, false)) {
                ThreeNarratedChapters.run { open ->
                    val case = "$sentence, playing $playing"
                    val reading = open(null)
                    val model = reading.model
                    reading.voicePlays("c1s12", chapter = 1)
                    model.followSuspended = true
                    model.previousPage()
                    reading.voicePlays(sentence, chapter)
                    if (!playing) checkNotNull(model.readalong).player.pause()

                    // As the screen does, one straight after the other.
                    model.readerLeft()
                    val written = reading.save()

                    assertTrue("$case: at ${model.chapterIndex}, ${model.pageIndex}", reading.isAt(chapter, sentence))
                    assertEquals(case, href(chapter), checkNotNull(written).locator.href)
                    assertFalse(case, model.followSuspended)
                }
            }
        }
    }

    // It did not.

    /** The voice reads one chapter, and the reader has opened another from the contents list. */
    private suspend fun Reading.walkedAwayFrom(chapter: Int, sentence: String) {
        voicePlays(sentence, chapter)
        model.go(toChapter = 1, because = PageMove.CONTENTS)
        repeat(2) { model.nextPage() }
        assertEquals(1, model.chapterIndex)
        assertTrue(model.isPlaying)
    }

    @Test
    fun `a voice playing somewhere else has no claim on a reader who follows a link`() {
        // Behind them, and ahead of them.
        for ((chapter, first, then) in listOf(Triple(1, "c1s3", "c1s28"), Triple(3, "c3s3", "c3s28"))) {
            for (closing in listOf(true, false)) {
                ThreeNarratedChapters.run { open ->
                    val case = "voice in $chapter, closing $closing"
                    val reading = open(null)
                    val model = reading.model
                    reading.walkedAwayFrom(chapter, first)
                    val here = model.pageIndex
                    val left = reading.savedAs
                    val boundary = checkNotNull(model.readingBoundary())
                    val linked = if (chapter == 3) 1 to "c1s20" else 3 to "c3s20"

                    assertTrue(reading.follow(linked.first, linked.second))
                    assertEquals(case, left, reading.savedAs)
                    reading.voicePlays(then, chapter)
                    givenTimeToMove()

                    assertEquals("$case: a link gave the place to the voice", left, reading.savedAs)
                    assertEquals("$case: and Ask's line", boundary, model.readingBoundary())
                    assertNotEquals("Back to your place", model.wayBackTitle?.takeIf { model.style.progressDisplay == ReaderStyle.ProgressDisplay.CHAPTER_PAGE })
                    if (closing) model.readerLeft() else assertTrue(model.goBackFromLink())
                    assertEquals("$case: back is to the page they left", 1 to here, model.chapterIndex to model.pageIndex)
                    assertEquals(case, left, reading.savedAs)
                }
            }
        }
    }

    @Test
    fun `a voice playing somewhere else does not keep a linked place from becoming the reader's`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        val model = reading.model
        reading.walkedAwayFrom(1, "c1s3")
        reading.follow(3, "c3s3")
        reading.voicePlays("c1s28", chapter = 1)
        repeat(2) { model.nextPage() }
        assertFalse(model.isVisiting)
        assertEquals(href(3), checkNotNull(reading.save()).locator.href)
    }

    /** What the voice had got to by itself was not chosen, however the page it left had been. */
    @Test
    fun `a place the voice has read on to is where it got to, unless the reader sent it there`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        val model = reading.model
        reading.voicePlays("c1s12", chapter = 1)
        model.nextPage()
        assertEquals(PositionOrigin.CHOSEN, model.positionOrigin)
        reading.follow(3, "c3s15")
        reading.voicePlays("c1s28", chapter = 1)
        assertEquals(PositionOrigin.DERIVED, checkNotNull(reading.save()).origin)
        model.goBackFromLink()

        // Skipped to, and looked away from before it was saved.
        checkNotNull(model.readalong).seekToFragment("c1s2", href(1))
        settle()
        model.followSuspended = true
        assertEquals(PositionOrigin.CHOSEN, checkNotNull(reading.save()).origin)
        reading.voicePlays("c1s3", chapter = 1)
        assertEquals(PositionOrigin.DERIVED, checkNotNull(reading.save()).origin)
    }

    // A Play that comes to nothing.

    private fun failing(body: suspend (Reading) -> Unit, backend: () -> MediaBackend) = mainTest {
        val scope: CoroutineScope = testScope()
        val opening = ReaderOpening(ThreeNarratedChapters.epub(), position = ThreeNarratedChapters.place(1, "c1s12", STORED_AT))
        try {
            val model = opening.model(scope, backend = backend)
            val reading = Reading(model, opening)
            model.enqueuePosition = { locator, _, origin -> reading.written.add(ThreeNarratedChapters.Written(locator, origin)) }
            model.open(ThreeNarratedChapters.pageSize)
            assertTrue(model.hasNarration)
            model.cancelPendingSave()
            body(reading)
        } finally {
            opening.tearDown()
            scope.close()
        }
    }

    @Test
    fun `Play on a linked page that is never heard leaves the reader's place, and the way back to it`() {
        val refusing = {
            object : MediaBackend by ScriptedBackend() {
                // A call has the speaker.
                override val holdsSession get() = false
            }
        }
        for (backend in listOf<() -> MediaBackend>({ ScriptedBackend(durationOf = { _: AudioLocation -> null }) }, refusing)) {
            failing({ reading ->
                val model = reading.model
                val left = reading.savedAs
                val here = model.pageIndex
                reading.follow(3, "c3s15")
                model.togglePlayback()
                givenTimeToMove()
                assertFalse(model.isPlaying)

                assertTrue(model.isVisiting)
                assertEquals(left, reading.savedAs)
                assertNull("the next Play would go to the linked page", model.readalong?.activeEntry)
                assertTrue(model.goBackFromLink())
                assertEquals(0 to here, model.chapterIndex to model.pageIndex)
            }, backend)
        }
    }

    // What is on the page.

    @Test
    fun `back is in the ink of the page colour now, though it was changed on the way and changed back`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        val model = reading.model
        val day = model.style.theme
        model.style = model.style.copy(theme = ReaderTheme.NIGHT)
        reading.follow(2, "c2s15")
        model.style = model.style.copy(theme = day)

        assertTrue(model.goBackFromLink())

        assertEquals(day.text.argb, model.layout?.ink)
    }

    @Test
    fun `the way back does not name a page by a count that has changed since`() = ThreeNarratedChapters.run { open ->
        val reading = open(null)
        val model = reading.model
        model.style = model.style.copy(progressDisplay = ReaderStyle.ProgressDisplay.CHAPTER_PAGE)
        model.nextPage()
        val page = model.pageIndex + 1
        reading.follow(3, "c3s15")
        assertEquals("Back to page $page", model.wayBackTitle)
        model.style = model.style.copy(theme = ReaderTheme.NIGHT)
        settle()
        assertEquals("a colour counts nothing again", "Back to page $page", model.wayBackTitle)

        model.style = model.style.copy(fontSize = model.style.fontSize + 6)
        assertTrue(waitUntil { model.wayBackTitle == "Back to your place" })
    }

    // Notes, and a chapter that will not open.

    private suspend fun Reading.openNote(index: Int) {
        model.links.follow(model.links.onPage()[index].second)
        assertTrue(waitUntil { model.links.note != null })
    }

    private fun linked(broken: Boolean = false, scrolling: Boolean = false, body: suspend (Reading) -> Unit) = mainTest {
        val scope: CoroutineScope = testScope()
        val opening = ReaderOpening(if (broken) BrokenChapter.data() else LinkedBook.data())
        try {
            val model = opening.model(scope)
            val reading = Reading(model, opening)
            model.enqueuePosition = { locator, _, origin -> reading.written.add(ThreeNarratedChapters.Written(locator, origin)) }
            model.showAs(scrolling, tail = 96.0)
            model.open(ThreeNarratedChapters.pageSize)
            assertEquals(ReaderModel.Phase.Ready, model.phase)
            model.cancelPendingSave()
            body(reading)
        } finally {
            opening.model(testScope()).release()
            opening.tearDown()
            scope.close()
        }
    }

    private suspend fun Reading.play(fragment: String, spine: Int) {
        val entry = checkNotNull(model.timeline?.exactEntryForFragment(fragment, checkNotNull(model.epubPackage).spine[spine].href))
        assertTrue(checkNotNull(model.readalong).play(entry))
        settle()
    }

    @Test
    fun `stopping narration with a note open leaves the place where the voice had got to`() {
        for (scrolling in listOf(false, true)) {
            linked(scrolling = scrolling) { reading ->
                val model = reading.model
                reading.play("s2", LinkedBook.ONE)
                reading.openNote(1)
                reading.play("s18", LinkedBook.ONE)
                val heard = checkNotNull(model.placeToSave()).range.location

                model.clearNarration()

                assertNull("scrolling $scrolling", model.links.note)
                val start = reading.start("s18")
                assertTrue("scrolling $scrolling", if (scrolling) model.isInView(start) else model.shownPages.any { start in it.characterRange })
                // For a page that scrolls the place is its first line, with the voice a third of the way down.
                if (!scrolling) assertEquals(heard, checkNotNull(model.placeToSave()).range.location)
            }
        }
    }

    private fun Reading.isOnScreen(sentence: String): Boolean {
        val start = start(sentence)
        return if (model.scrolls) model.isInView(start) else model.shownPages.any { start in it.characterRange }
    }

    /** From headphones, the lock screen or the footer. With following off the page is the reader's all through the chapter, as with no note open. */
    @Test
    fun `what a voice first asked for under a note reads there is the place, and the end of the note goes to it`() {
        for (scrolling in listOf(false, true)) {
            for (following in listOf(true, false)) {
                for (closing in listOf(false, true)) {
                    linked(scrolling = scrolling) { reading ->
                        val case = "scrolling $scrolling, following $following, closing the book $closing"
                        val model = reading.model
                        model.style = model.style.copy(followNarration = following)
                        settle()
                        reading.openNote(1)
                        assertNull(model.readalong?.activeEntry)
                        model.togglePlayback()
                        assertTrue(case, waitUntil { model.isPlaying })
                        assertNotNull("$case: Play closed the note", model.links.note)

                        reading.play("s18", LinkedBook.ONE)
                        givenTimeToMove()
                        assertFalse("$case: the page moved under the note", reading.isOnScreen("s18"))
                        assertEquals(case, following, reading.start("s18") in checkNotNull(model.placeToSave()).range)

                        if (closing) model.readerLeft() else model.links.closeNote()
                        givenTimeToMove()

                        assertNull(case, model.links.note)
                        assertEquals(case, following, reading.isOnScreen("s18"))
                    }
                }
            }
        }
    }

    @Test
    fun `a voice paused in another chapter and asked for under a note has the place at once`() {
        for (following in listOf(true, false)) {
            for (closing in listOf(false, true)) {
                linked { reading ->
                    val case = "following $following, closing the book $closing"
                    val model = reading.model
                    model.style = model.style.copy(followNarration = following)
                    settle()
                    reading.play("s18", LinkedBook.ONE)
                    checkNotNull(model.readalong).player.pause()
                    model.go(toChapter = LinkedBook.TWO, because = PageMove.CONTENTS)
                    repeat(3) { if (model.links.onPage().none { it.first == "Note *" }) model.nextPage() }
                    assertEquals(LinkedBook.TWO, model.chapterIndex)
                    reading.openNote(model.links.onPage().indexOfFirst { it.first == "Note *" })
                    assertEquals("$case: it is silent", LinkedBook.TWO, checkNotNull(model.placeToSave()).chapter)

                    model.togglePlayback()
                    assertTrue(case, model.isPlaying)
                    givenTimeToMove()
                    assertNotNull("$case: Play closed the note", model.links.note)
                    assertEquals("$case: the page under the note is saved", LinkedBook.ONE, checkNotNull(model.placeToSave()).chapter)

                    if (closing) model.readerLeft() else model.links.closeNote()
                    givenTimeToMove()

                    assertEquals("$case: the page stays behind", LinkedBook.ONE, model.chapterIndex)
                    assertTrue(case, reading.isOnScreen("s18"))
                    assertFalse(case, model.followSuspended)
                }
            }
        }
    }

    @Test
    fun `closing a note leaves the page to a reader the voice was not with`() {
        for (following in listOf(true, false)) {
            linked { reading ->
                val model = reading.model
                model.style = model.style.copy(followNarration = following)
                reading.play("s2", LinkedBook.ONE)
                model.go(toChapter = LinkedBook.NOTES, because = PageMove.CONTENTS)
                // The note that mentions another.
                while (model.links.onPage().none { it.first == "Note 8" && it.second.range.location > reading.start("n${LinkedBook.TO_ANOTHER_NOTE}") }) model.nextPage()
                val here = model.chapterIndex to model.pageIndex
                val link = model.links.onPage().first { it.first == "Note 8" && it.second.range.location > reading.start("n${LinkedBook.TO_ANOTHER_NOTE}") }
                val left = reading.savedAs
                val boundary = model.readingBoundary()
                model.links.follow(link.second)
                assertTrue(waitUntil { model.links.note != null || model.isVisiting })
                assertNotNull("this has to be a note", model.links.note)
                reading.play("s18", LinkedBook.ONE)
                assertEquals("following $following", left, reading.savedAs)
                assertEquals("following $following", boundary, model.readingBoundary())

                model.links.closeNote()
                givenTimeToMove()

                assertEquals("following $following", here, model.chapterIndex to model.pageIndex)
                assertEquals("following $following", left, reading.savedAs)
            }
        }
    }

    @Test
    fun `closing a note on the page a sentence runs on to leaves the reader on it`() = linked { reading ->
        val model = reading.model
        fun crossing(): Int? {
            val layout = checkNotNull(model.layout)
            return (2..LinkedBook.PARAGRAPHS - 6).firstOrNull {
                val range = checkNotNull(layout.fragmentRange("s$it"))
                layout.pageContainingOffset(range.location)?.index != layout.pageContainingOffset(range.end - 1)?.index
            }
        }
        val size = ThreeNarratedChapters.pageSize
        for (less in 0..60 step 4) {
            if (crossing() != null) break
            model.resize(PageSize(size.width, size.height - less))
        }
        val crossing = checkNotNull(crossing()) { "no sentence runs on to another page" }
        reading.play("s$crossing", LinkedBook.ONE)
        model.nextPage()
        val here = model.pageIndex
        assertNotEquals(reading.pageOf("s$crossing"), here)
        reading.openNote(1)
        model.links.closeNote()
        givenTimeToMove()
        assertEquals(here, model.pageIndex)
    }

    @Test
    fun `a note found once something has been opened over the page does not open under it`() = linked { reading ->
        val model = reading.model
        for (index in listOf(1, model.links.onPage().lastIndex)) {
            model.links.isCovered = false
            model.links.follow(model.links.onPage()[index].second)
            model.links.isCovered = true
            givenTimeToMove()
            assertNull(model.links.note)
            assertFalse(model.isVisiting)
        }
    }

    /** A narrated chapter that will not open, between one that does and the notes. */
    private object BrokenChapter {
        private fun narrated(n: Int) = (0 until 30).map { "b${n}s$it" }

        fun data(): ByteArray = TestEpub.data(
            chapters = listOf(1, 2, 3).map { n ->
                TestEpub.Chapter(
                    "b$n", "Part $n",
                    // The second's markup is broken, so it is in the book's list and will not open.
                    (if (n == 2) "<p><b>Broken </p>" else "") +
                        narrated(n).joinToString("") { "<p><span id=\"$it\">Sentence $it of the invented part, long enough to run to a line or two of the page.</span></p>" },
                    narrated = if (n < 3) narrated(n) else emptyList(),
                )
            },
            audio = SilentAudio.wav(60),
        )
    }

    @Test
    fun `when the voice's chapter will not open, back and closing are to the page that was left`() {
        for (closing in listOf(true, false)) {
            linked(broken = true) { reading ->
                val model = reading.model
                assertTrue(model.hasNarration)
                reading.play("b1s2", 0)
                val here = model.chapterIndex to model.pageIndex
                assertTrue(model.visit(toChapter = 2, fragment = "b3s28"))
                reading.play("b2s4", 1)
                assertEquals(checkNotNull(model.epubPackage).spine[1].href, reading.savedAs.first)

                if (closing) model.readerLeft() else model.goBackFromLink()

                assertEquals("closing $closing", here, model.chapterIndex to model.pageIndex)
                assertFalse("closing $closing", model.isVisiting)
                assertEquals("closing $closing: the linked page is saved", checkNotNull(model.epubPackage).spine[0].href, reading.savedAs.first)
            }
        }
    }
}
