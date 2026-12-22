package com.benjaminissa.issareader.app.ui.reader

import android.content.Intent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.AppSuite
import com.benjaminissa.issareader.app.close
import com.benjaminissa.issareader.app.mainTest
import com.benjaminissa.issareader.app.reader.OpenNote
import com.benjaminissa.issareader.app.reader.PageSize
import com.benjaminissa.issareader.app.reader.ReaderLinks
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.app.reader.isVisiting
import com.benjaminissa.issareader.app.settle
import com.benjaminissa.issareader.app.testScope
import com.benjaminissa.issareader.app.waitUntil
import com.benjaminissa.issareader.core.model.ReadiumLocator
import com.benjaminissa.issareader.epub.BookLink
import com.benjaminissa.issareader.render.ChapterLink
import com.benjaminissa.issareader.render.TextRange
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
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
 * What a tap on one of the book's own links does, from the finger to where it
 * ends up. The Android twin of `PageLinksTests.swift`. Where the reader's place
 * is meanwhile is `ReaderVisitTest`.
 */
class PageLinksTest : AppSuite() {
    /** A carrier that takes no taps, and says how many it was offered. */
    private class Carrier(private val strips: Boolean = false) : PageCarrier {
        var taps = 0
        var settled = 0

        override fun settle() {
            settled += 1
        }

        override fun dragged(startX: Float, translationX: Float, startY: Float, translationY: Float): Boolean = false
        override fun released(startX: Float, translationX: Float, translationY: Float, velocityX: Float) = Unit
        override fun letGo() = Unit

        override fun tapped(at: Offset): Boolean {
            taps += 1
            return true
        }

        override fun turnsPage(at: Offset): Boolean = strips
    }

    /** The page on screen, whichever laying out of it this is. */
    private val ReaderModel.at: Pair<Int, Int> get() = chapterIndex to pageIndex

    private class Page(val model: ReaderModel, val scope: CoroutineScope) {
        val placement = PagePlacement(Density(1f), pageWidth = WIDTH.dp, margin = MARGIN.dp)
        val opened = ArrayList<BookLink>()
        val written = ArrayList<ReadiumLocator>()

        /** The links on the page, in order. */
        val links: List<ChapterLink> get() = model.links.onPage().map { it.second }

        fun words(link: ChapterLink): String = checkNotNull(model.layout).text.substring(link.range.location, link.range.end)

        fun link(words: String): ChapterLink = links.first { words(it) == words }

        /** The last of a link's words on the page, in the page area. */
        fun rect(link: ChapterLink) = placement.viewRects(link.range, checkNotNull(model.layout), model.shownPages).last()

        fun tap(at: Offset, carrier: Carrier = Carrier()): Carrier {
            PageTouches(model, placement, carrier, TouchState(), scope).tapped(at)
            return carrier
        }

        fun tap(link: ChapterLink): Carrier = tap(rect(link).center)

        /** Holds a finger on the first line of the page. */
        fun press() {
            val layout = checkNotNull(model.layout)
            val shown = checkNotNull(model.currentPage)
            val rect = layout.rects(TextRange(shown.characterRange.location, 12), shown).first()
            model.beginSelection(rect.x + rect.width / 2, rect.y + rect.height / 2)
        }

        /** The note a tap opened. */
        suspend fun note(): OpenNote {
            assertTrue("no note opened", waitUntil { model.links.note != null })
            return checkNotNull(model.links.note)
        }

        /** Long enough for whatever a tap should not have done to have been done. */
        suspend fun nothingMore() {
            settle()
            delay(250.milliseconds)
            settle()
        }

        suspend fun save(): ReadiumLocator? {
            model.cancelPendingSave()
            written.clear()
            model.saveProgress()
            return written.lastOrNull()
        }
    }

    private fun onPage(chapter: Int = LinkedBook.ONE, page: Int = 1, narrated: Boolean = false, body: suspend (Page) -> Unit) = mainTest {
        val scope = testScope()
        val opening = ReaderOpening(LinkedBook.data(), narrated = narrated)
        try {
            val model = opening.model(scope, Dispatchers.Default)
            model.open(PageSize(WIDTH.toDouble(), 420.0))
            assertEquals(ReaderModel.Phase.Ready, model.phase)
            model.go(toChapter = chapter)
            model.pageIndex = page
            val shown = Page(model, scope)
            model.links.openOutside = { shown.opened += it }
            model.enqueuePosition = { locator, _, _ -> shown.written.add(locator) }
            shown.save()
            body(shown)
            model.readalong?.player?.pause()
        } finally {
            opening.tearDown()
            scope.close()
        }
    }

    // Which link

    @Test
    fun `a note's number opens that note, and the page stays where it is`() = onPage { page ->
        val model = page.model
        val here = model.at
        val chrome = model.chromeVisible
        assertTrue("several to choose from", page.links.size >= 3)
        for (link in listOf(page.links.first(), page.links[page.links.size / 2], page.links.last())) {
            val number = page.words(link).toInt()

            val carrier = page.tap(link)

            val open = page.note()
            assertTrue("$number: ${open.chapter.text}", LinkedBook.note(number) in open.chapter.text)
            assertEquals(number.toString(), open.note.marker)
            assertEquals("the page was brought to rest first", 1, carrier.settled)
            assertEquals("and the tap was the link's alone", 0, carrier.taps)
            assertEquals(chrome, model.chromeVisible)
            assertEquals(here, model.at)
            assertNull("reading a note was saved as a move", page.save())

            // The first tap on the page puts it away, though it is on a link
            // and in a page-turn strip, and does nothing more.
            assertEquals(0, page.tap(page.rect(link).center, Carrier(strips = true)).taps)
            assertNull(model.links.note)
            page.nothingMore()
            assertNull(model.links.note)
            assertEquals(here, model.at)
        }
    }

    /** Every number here ends its line. The blank after it is the page's, however far it is from the next word. */
    @Test
    fun `the blank after a number at the end of a line is not the number`() = onPage { page ->
        for (link in listOf(page.links[page.links.size / 2], page.links.last())) {
            val rect = page.rect(link)
            val blank = Offset(rect.right + 40f, rect.center.y)
            assertTrue("the fixture's lines leave no blank to press", blank.x < WIDTH + MARGIN)
            assertEquals(1, page.tap(blank).taps)
            page.nothingMore()
            assertNull(page.model.links.note)
        }
    }

    @Test
    fun `a finger beside a number means it, and has to be nearer where a tap turns the page`() = onPage { page ->
        val link = page.links[page.links.size / 2]
        val rect = page.rect(link)
        fun beside(dp: Float) = Offset(rect.right + dp, rect.center.y)

        page.tap(beside(18f))
        page.note()
        page.model.links.closeNote()

        assertEquals("a strip's tap is for the page", 1, page.tap(beside(18f), Carrier(strips = true)).taps)
        page.nothingMore()
        assertNull(page.model.links.note)

        assertEquals(0, page.tap(beside(6f), Carrier(strips = true)).taps)
        page.note()
    }

    @Test
    fun `the turner's strips are where a link has to be pressed on its words`() = onPage { page ->
        val turning = TurningPage(page.model, PageTurner(page.model, page.scope), page.placement)
        assertTrue(turning.turnsPage(Offset(6f, 200f)))
        assertFalse(turning.turnsPage(Offset(MARGIN + WIDTH / 2f, 200f)))
        assertTrue(turning.turnsPage(Offset(MARGIN * 2 + WIDTH - 6f, 200f)))
    }

    // What comes before a link

    @Test
    fun `a selection is put away before a link is followed`() = onPage { page ->
        val model = page.model
        val link = page.links[1]
        page.press()
        assertNotNull(model.selection)
        page.tap(link)
        page.nothingMore()
        assertNull(model.selection)
        assertNull(model.links.note)
    }

    @Test
    fun `nothing is followed under a sheet, or by a tap that moved the page`() = onPage { page ->
        val model = page.model
        val at = page.rect(page.links[1]).center
        model.links.isCovered = true
        assertEquals(1, page.tap(at).taps)
        model.links.isCovered = false

        PageTouches(model, page.placement, Carrier(), TouchState().also { it.movedPage = true }, page.scope).tapped(at)
        page.nothingMore()
        assertNull(model.links.note)
    }

    @Test
    fun `a note found after the page was turned is not opened over another page`() = onPage { page ->
        val model = page.model
        page.tap(page.links[1])
        model.nextPage()
        page.nothingMore()
        assertNull(model.links.note)
        assertFalse(model.isVisiting)
    }

    // Leaving the book

    @Test
    fun `a web page and an email address are handed on, and nothing else moves`() = onPage(LinkedBook.TWO, page = 0) { page ->
        val here = page.model.at
        page.tap(page.link("the keeper"))
        page.tap(page.link("a page of the web"))
        page.nothingMore()

        assertEquals(listOf(BookLink.Mail("keeper@example.org"), BookLink.Web("https://example.org/harbour?lamp=1")), page.opened)
        assertEquals(here, page.model.at)
        assertFalse(page.model.isVisiting)
        assertNull(page.model.links.note)
    }

    @Test
    fun `a link that is refused is not one`() = onPage(LinkedBook.TWO, page = 0) { page ->
        val text = checkNotNull(page.model.layout).text
        assertTrue("a script" in text && "the app's own address" in text)
        assertEquals(listOf("the third chapter", "a page of the web", "the keeper", "*"), page.links.map(page::words))
        // Where its words are, the tap is the page's.
        val at = page.placement.viewRects(TextRange(text.indexOf("a script"), 8), checkNotNull(page.model.layout), page.model.shownPages).first().center
        assertEquals(1, page.tap(at).taps)
        assertTrue(page.opened.isEmpty())
    }

    @Test
    fun `the browser is asked for a web page, and the mail app for an address`() {
        val web = checkNotNull(outsideIntent(BookLink.Web("https://example.org/a?b=c")))
        assertEquals(Intent.ACTION_VIEW, web.action)
        assertEquals("https://example.org/a?b=c", web.dataString)
        assertTrue(Intent.CATEGORY_BROWSABLE in web.categories)
        assertNull("no app is named: it is the reader's own that opens", web.`package`)

        val mail = checkNotNull(outsideIntent(BookLink.Mail("keeper@example.org")))
        assertEquals(Intent.ACTION_SENDTO, mail.action)
        assertEquals("mailto", mail.data?.scheme)
        assertEquals("keeper@example.org", mail.data?.schemeSpecificPart)

        assertNull(outsideIntent(BookLink.Place(2, "t20")))
        assertNull(outsideIntent(BookLink.OffSpine("OEBPS/apart.xhtml", "x1")))
    }

    /** What a phone with no browser does: the system throws, and the reader hears nothing of it. */
    @Test
    fun `a phone with nothing to open a link with does nothing`() {
        val nothing = object : android.content.ContextWrapper(org.robolectric.RuntimeEnvironment.getApplication()) {
            override fun startActivity(intent: Intent?): Unit = throw android.content.ActivityNotFoundException("none")
        }
        nothing.openOutside(BookLink.Web("https://example.org/"))
        nothing.openOutside(BookLink.Mail("keeper@example.org"))
    }

    // A place in the book

    @Test
    fun `a link to a place goes there, holds the reader's own, and comes back`() = onPage(LinkedBook.TWO, page = 0) { page ->
        val model = page.model
        val here = model.at
        page.tap(page.link("the third chapter"))
        assertTrue(waitUntil { model.chapterIndex == LinkedBook.THREE })
        settle()

        assertEquals(model.layout?.pageContainingFragment("t20")?.index, model.pageIndex)
        assertTrue(model.isVisiting)
        assertNull(page.save())
        assertTrue("the way back is on show, controls or not", model.links.hasJustLanded)
        model.toggleChrome()
        assertFalse("and then goes with them", model.links.hasJustLanded)

        model.links.goBack()
        assertTrue(waitUntil { !model.isVisiting })
        assertEquals(here, model.at)
    }

    @Test
    fun `turning a page puts the way back among the controls`() = onPage(LinkedBook.TWO, page = 0) { page ->
        val model = page.model
        page.tap(page.link("the third chapter"))
        assertTrue(waitUntil { model.links.hasJustLanded })
        model.nextPage()
        assertFalse(model.links.hasJustLanded)
        assertNotNull(model.wayBack)
    }

    // A note

    @Test
    fun `a note with no page of its own can be read, and not gone to`() = onPage(LinkedBook.TWO, page = 0) { page ->
        val model = page.model
        val here = model.at
        page.tap(page.links.last())
        val open = page.note()
        assertTrue("A note with no page of its own." in open.chapter.text)
        assertNull(open.place)
        model.links.goToNote()
        page.nothingMore()
        assertEquals(here, model.at)
        assertEquals(open, model.links.note)
    }

    @Test
    fun `a link in a note to another replaces it, and neither moves the page`() = onPage { page ->
        val model = page.model
        val here = model.at
        openNote(page, LinkedBook.TO_ANOTHER_NOTE)
        val first = checkNotNull(model.links.note)

        model.links.followFromNote(first.chapter.links.last())

        assertTrue(waitUntil { model.links.note !== first })
        assertTrue(LinkedBook.note(8) in checkNotNull(model.links.note).chapter.text)
        assertEquals(here, model.at)
        assertFalse(model.isVisiting)
    }

    @Test
    fun `a link in a note to a place goes there, and back is to the page the note was on`() = onPage { page ->
        val model = page.model
        openNote(page, LinkedBook.TO_A_CHAPTER)
        val here = model.at

        model.links.followFromNote(checkNotNull(model.links.note).chapter.links.last())

        assertTrue(waitUntil { model.chapterIndex == LinkedBook.THREE && model.links.note == null })
        assertTrue(model.isVisiting)
        assertNull(page.save())
        // It is a chapter, and can be read on from.
        assertFalse(checkNotNull(model.visit).isNote)
        model.links.goBack()
        assertTrue(waitUntil { model.at == here })
    }

    @Test
    fun `Go to note goes to its page, which never becomes the reader's place`() = onPage { page ->
        val model = page.model
        openNote(page, LinkedBook.TO_A_CHAPTER)
        val here = model.at
        model.links.goToNote()

        assertTrue(waitUntil { model.chapterIndex == LinkedBook.NOTES && model.links.note == null })
        assertEquals(model.layout?.pageContainingFragment("n${LinkedBook.TO_A_CHAPTER}")?.index, model.pageIndex)
        assertTrue(checkNotNull(model.visit).isNote)
        model.nextPage()
        model.nextPage()
        assertTrue(model.isVisiting)
        assertNull(page.save())
        model.links.goBack()
        assertTrue(waitUntil { model.at == here })
    }

    /** Opens a note of chapter one by its number, from whichever page it is on. */
    private suspend fun openNote(page: Page, number: Int) {
        val model = page.model
        model.pageIndex = checkNotNull(model.layout?.pageContainingFragment("r$number")).index
        page.save()
        page.tap(page.link(number.toString()))
        page.note()
    }

    @Test
    fun `turning the page puts a note away`() = onPage { page ->
        val model = page.model
        openNote(page, 5)
        model.nextPage()
        assertNull(model.links.note)
        assertFalse(model.followSuspended)
    }

    // Over a voice

    @Test
    fun `a voice reads on under an open note without moving the page, which goes to it after`() = onPage(narrated = true) { page ->
        val model = page.model
        openNote(page, 5)
        model.links.closeNote()
        suspend fun voice(sentence: String) {
            val entry = checkNotNull(model.timeline?.exactEntryForFragment(sentence, "OEBPS/one.xhtml"))
            assertTrue(checkNotNull(model.readalong).play(entry))
            settle()
        }
        voice("s5")
        openNote(page, 5)
        val here = model.at

        voice("s22")
        page.nothingMore()
        assertEquals("the voice turned the page under the note", here, model.at)
        assertNotNull(model.links.note)
        assertTrue(model.isPlaying)
        val saved = checkNotNull(page.save()?.locations?.fragments?.firstOrNull())
        assertEquals("the place is still the voice's", model.layout?.pageContainingFragment("s22")?.index, model.layout?.pageContainingFragment(saved)?.index)
        assertNotEquals(here.second, model.layout?.pageContainingFragment("s22")?.index)

        model.links.closeNote()
        assertTrue(waitUntil { model.pageIndex == model.layout?.pageContainingFragment("s22")?.index })
        assertFalse(model.followSuspended)
    }

    @Test
    fun `a double tap behind a note reads from the sentence, with the note put away`() = onPage(narrated = true) { page ->
        val model = page.model
        openNote(page, 5)
        val at = page.placement.viewRects(checkNotNull(model.layout?.fragmentRange("s5")), checkNotNull(model.layout), model.shownPages).first().center
        PageTouches(model, page.placement, Carrier(), TouchState(), page.scope).doubleTapped(at)
        assertTrue(waitUntil { model.readalong?.activeEntry?.fragmentId == "s5" })
        assertNull(model.links.note)
    }

    // The switch

    @Test
    fun `switched off, links are words like any others, and the page does not move`() = onPage { page ->
        val model = page.model
        val here = model.at
        val words = checkNotNull(model.layout).text
        val at = page.rect(page.links[1]).center
        val revision = model.layoutRevision

        model.followsLinks = false
        assertTrue("nothing can be followed from the moment it is off", page.links.isEmpty())
        assertEquals(1, page.tap(at).taps)
        assertTrue(waitUntil { model.layoutRevision != revision })
        settle()

        assertTrue(checkNotNull(model.layout).links.isEmpty())
        assertEquals(words, model.layout?.text)
        assertEquals(here, model.at)
        assertEquals(1, page.tap(at).taps)
        assertNull("a setting moved the reader's place", page.save())

        // The chapter after it as well, which may have been laid out ahead.
        model.go(toChapter = LinkedBook.TWO)
        assertTrue(checkNotNull(model.layout).links.isEmpty())
        model.go(toChapter = LinkedBook.ONE)
        model.pageIndex = here.second

        model.followsLinks = true
        assertTrue(waitUntil { page.links.isNotEmpty() })
        assertEquals(here, model.at)
        page.tap(page.links[1])
        page.note()
    }

    @Test
    fun `a change of page colour keeps the links in an ink of their own`() = onPage { page ->
        val model = page.model
        val links = checkNotNull(model.layout).links
        model.style = model.style.copy(theme = com.benjaminissa.issareader.render.ReaderTheme.NIGHT)
        settle()
        assertEquals("no text is set again for a colour", links, model.layout?.links)
        assertEquals(LinkedBook.ONE to 1, model.at)
        assertEquals(com.benjaminissa.issareader.render.ReaderTheme.NIGHT.text.argb, model.layout?.ink)
    }

    // What TalkBack calls them

    @Test
    fun `a link is called by what it is and what it says`() {
        fun link(marked: Boolean) = ChapterLink(TextRange(0, 1), "#n", 0, isMarkedNote = marked)
        assertEquals("Note 3", ReaderLinks.spokenName(link(true), "3"))
        assertEquals("Note 3", ReaderLinks.spokenName(link(false), "[3]"))
        assertEquals("Note *", ReaderLinks.spokenName(link(false), "*"))
        assertEquals("Note", ReaderLinks.spokenName(link(true), "\uFFFC"))
        assertEquals("Link: the third chapter", ReaderLinks.spokenName(link(false), "the\nthird  chapter"))
        assertEquals("Link: image", ReaderLinks.spokenName(link(false), "\uFFFC"))
        assertEquals("Link: a map of the harbour", ReaderLinks.spokenName(link(false), "\uFFFC", alt = "a map of the harbour"))
        assertEquals("Note a", ReaderLinks.spokenName(link(false), "a", isRaised = true))
        assertEquals("Link: 1984", ReaderLinks.spokenName(link(false), "1984"))
        assertEquals("Link: 1984 and after", ReaderLinks.spokenName(link(false), "1984 and after"))
        assertTrue(ReaderLinks.spokenName(link(false), "a".repeat(400)).length < 80)
    }

    @Test
    fun `the page offers its links by name, in order`() = onPage { page ->
        val named = page.model.links.onPage()
        assertTrue(named.size >= 3)
        assertEquals(named.map { "Note ${page.words(it.second)}" }, named.map { it.first })
        // The last of them, as TalkBack would ask for it.
        page.model.links.follow(named.last().second)
        assertEquals(page.words(named.last().second), page.note().note.marker)
    }

    private companion object {
        const val WIDTH = 340
        const val MARGIN = 24
    }
}
