package com.benjaminissa.issareader.app.reader

import com.benjaminissa.issareader.app.AppSuite
import com.benjaminissa.issareader.app.ReaderOpening
import com.benjaminissa.issareader.app.TestEpub
import com.benjaminissa.issareader.app.close
import com.benjaminissa.issareader.app.mainTest
import com.benjaminissa.issareader.app.testScope
import com.benjaminissa.issareader.app.ui.reader.GoToPageCopy
import com.benjaminissa.issareader.app.waitUntil
import com.benjaminissa.issareader.core.model.ReadiumLocator
import com.benjaminissa.issareader.core.sync.PositionOrigin
import com.benjaminissa.issareader.epub.BookPages
import com.benjaminissa.issareader.render.ReaderStyle
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Book pages in the reader: the footer's readout, its toggle and Go to page.
 *
 * The first test is Swift's `SpreadPagingTests.progressToggleDoesNotRelayout`
 * (PR #28). Android has no spread, so the rest of that suite's spread cases do
 * not apply; the others here are Android's own, one per confirmed finding of
 * the PR's review that the reader avoids, each failing on what the Swift does.
 */
class BookPagesReaderTest : AppSuite() {
    private val openings = ArrayList<ReaderOpening>()

    @After
    fun tearDown() = openings.forEach { it.tearDown() }

    private fun run(body: suspend (CoroutineScope) -> Unit) = mainTest {
        val scope = testScope()
        try {
            body(scope)
        } finally {
            scope.close()
        }
    }

    private fun paragraphs(prefix: String, count: Int = 40): String = (0 until count).joinToString("") { index ->
        "<p>Sentence $index of the $prefix chapter, long enough to take a line or two of the page.</p>"
    }

    /** Three chapters and no page list: estimated pages. */
    private fun estimatedBook(count: Int = 40): ByteArray = TestEpub.data(
        chapters = listOf(
            TestEpub.Chapter("one", "One", paragraphs("a", count)),
            TestEpub.Chapter("two", "Two", paragraphs("b", count)),
            TestEpub.Chapter("three", "Three", paragraphs("c", count)),
        ),
    )

    /**
     * Printed pages 1 to 6 over two chapters, laid out the way books do it:
     * page 1 on the first heading, page 2 on a `<br>` (which the parser keeps
     * no place for), page 3 on a paragraph, page 4 on the page break that
     * ends the file — past the end of the text, so the parser drops it too —
     * then 5 and 6 in the second chapter. A cover with no page comes first.
     */
    private fun printedBook(): ByteArray {
        val list = listOf("one" to 1, "one" to 2, "one" to 3, "one" to 4, "two" to 5, "two" to 6)
            .joinToString("") { (file, n) -> "<li><a href=\"$file.xhtml#p$n\">$n</a></li>" }
        return TestEpub.data(
            chapters = listOf(
                // Long enough to be opened on (`firstReadableChapter` skips
                // anything of forty characters or fewer).
                TestEpub.Chapter("cover", "Cover", "<p>A cover with a line of words on it, and no printed page number.</p>"),
                TestEpub.Chapter(
                    "one", "One",
                    "<h1 id=\"p1\">One</h1>" + paragraphs("a", 15) + "<br id=\"p2\"/>" + paragraphs("b", 15) +
                        "<p id=\"p3\">Page three begins here.</p>" + paragraphs("c", 15) + "<span id=\"p4\"/>",
                ),
                TestEpub.Chapter(
                    "two", "Two",
                    "<h1 id=\"p5\">Two</h1>" + paragraphs("d", 15) + "<p id=\"p6\">Page six begins here.</p>" + paragraphs("e", 15),
                ),
            ),
            navExtra = "<nav epub:type=\"page-list\"><ol>$list</ol></nav>",
        )
    }

    private suspend fun opened(
        scope: CoroutineScope,
        data: ByteArray,
        pageSize: PageSize = PageSize(340.0, 560.0),
        style: ReaderStyle = ReaderStyle(),
        written: MutableList<ReadiumLocator>? = null,
        waitsForPages: Boolean = true,
    ): ReaderModel {
        val opening = ReaderOpening(data).also { openings += it }
        val model = opening.model(scope, style = style)
        model.enqueuePosition = { locator, _, _ ->
            written?.add(locator)
            true
        }
        model.open(pageSize)
        assertEquals(ReaderModel.Phase.Ready, model.phase)
        if (waitsForPages) assertTrue("the book's pages are built", waitUntil { model.bookPages != null })
        return model
    }

    /** Swift's `progressToggleDoesNotRelayout`. */
    @Test
    fun `toggling progressDisplay between percentage and book page does not relayout`() = run { scope ->
        val model = opened(scope, estimatedBook())
        val pages = checkNotNull(model.bookPages)
        val beforeRevision = model.layoutRevision
        val beforeKey = model.neighbourKey

        model.style = model.style.copy(progressDisplay = ReaderStyle.ProgressDisplay.BOOK_PAGE)
        delay(100)
        assertEquals(beforeRevision, model.layoutRevision)
        assertEquals("the chapters beside it are still good", beforeKey, model.neighbourKey)
        assertTrue(model.progressText, model.progressText.contains(" / ${pages.totalPages}"))
        assertFalse(model.progressText.contains("–"))

        val requested = minOf(5, pages.totalPages)
        assertEquals(ReaderModel.PageJump.LANDED, model.go(toPage = "$requested"))
        assertEquals("$requested / ${pages.totalPages}", model.progressText)
    }

    /**
     * Finding 1: after Go to page N the footer reads N. A big page in small
     * type holds several book pages a screen, so the screen holding page 2's
     * start holds page 1's too, and the footer's rule — the first page to
     * start on the screen — reads 1 there, which is what Swift showed. The
     * page asked for is held until the next turn.
     */
    @Test
    fun `after Go to page N the footer reads N, though the screen holds an earlier page's start`() = run { scope ->
        val model = opened(
            scope, estimatedBook(count = 60),
            pageSize = PageSize(900.0, 1400.0),
            style = ReaderStyle(fontSize = 10.0, progressDisplay = ReaderStyle.ProgressDisplay.BOOK_PAGE),
        )
        val total = checkNotNull(model.bookPages).totalPages
        assertEquals("the first screen opens on page 1", "1 / $total", model.progressText)

        assertEquals(ReaderModel.PageJump.LANDED, model.go(toPage = "2"))
        assertEquals("page 2's start is on the first screen too", 0, model.pageIndex)
        assertEquals(0, model.chapterIndex)
        assertEquals("2 / $total", model.progressText)
        assertEquals("Page 2 of $total", model.spokenProgressToggle)

        model.nextPage()
        model.previousPage()
        assertEquals("a turn lets the asked-for page go", "1 / $total", model.progressText)
    }

    /**
     * Finding 2: a page whose anchor the laid-out chapter has no place for
     * lands inside that page. Swift landed page 4 — the page break ending the
     * chapter's file — on the chapter's first page, saved it as chosen and
     * called it a success; here it lands on the last page, where the break is,
     * and that is the place saved. Page 2, on a `<br>`, lands on the screen
     * holding the end of page 2, just before page 3 begins.
     */
    @Test
    fun `a page break the parser dropped lands inside its page, not at the top of the chapter`() = run { scope ->
        val written = ArrayList<ReadiumLocator>()
        val model = opened(scope, printedBook(), written = written)
        val pages = checkNotNull(model.bookPages)
        assertEquals(BookPages.Source.REAL, pages.source)
        assertEquals(6, pages.totalPages)

        // From the other chapter, so the jump opens the chapter as well.
        assertEquals(ReaderModel.PageJump.LANDED, model.go(toPage = "6"))
        assertEquals(2, model.chapterIndex)
        model.saveProgress()
        written.clear()

        assertEquals(ReaderModel.PageJump.LANDED, model.go(toPage = "4"))
        assertEquals(1, model.chapterIndex)
        val layout = checkNotNull(model.layout)
        assertTrue("the chapter runs to several pages", layout.pages.size >= 3)
        assertNull("the parser kept no place for the break", layout.fragmentRange("p4"))
        assertEquals("the chapter's last page", layout.pages.size - 1, model.pageIndex)
        assertEquals(PositionOrigin.CHOSEN, model.positionOrigin)
        model.saveProgress()
        val saved = checkNotNull(written.lastOrNull())
        assertEquals("OEBPS/one.xhtml", saved.href)
        assertTrue("saved at the end of the chapter, not its top", (saved.locations?.progression ?: 0.0) > 0.5)

        assertEquals(ReaderModel.PageJump.LANDED, model.go(toPage = "2"))
        assertNull(layout.fragmentRange("p2"))
        val pageThree = checkNotNull(layout.fragmentRange("p3"))
        val expected = checkNotNull(layout.pageContainingOffset(pageThree.location - 1)).index
        assertTrue("page 3 begins past the first screen", expected > 0)
        assertEquals(expected, model.pageIndex)
    }

    /**
     * Finding 4: in Book page mode each turn is announced differently. A book
     * page spans several screens here, and Swift said only the book page, so
     * a turn between two of them sounded as if it had failed.
     */
    @Test
    fun `consecutive turns inside one book page are announced differently`() = run { scope ->
        val model = opened(scope, estimatedBook(), style = ReaderStyle(progressDisplay = ReaderStyle.ProgressDisplay.BOOK_PAGE))
        var found = false
        for (turn in 0 until 12) {
            val page = model.currentBookPage
            val said = model.spokenPagePosition
            val chapter = model.chapterIndex
            model.nextPage()
            if (model.chapterIndex != chapter || model.currentBookPage != page) continue
            found = true
            assertNotNull(page)
            assertTrue(said, said.startsWith("Book page ${page!!.label} of "))
            assertNotEquals("the same book page, turned: \"$said\"", said, model.spokenPagePosition)
            break
        }
        assertTrue("two screens of one book page were reached", found)
    }

    /**
     * Finding 5: the readout offers a tap only where the other mode would read
     * differently. On the cover, which has no page, and in a book with no
     * pages at all, Swift's tap flipped the global setting and changed
     * nothing on screen.
     */
    @Test
    fun `the readout offers a tap only where it would change something`() = run { scope ->
        val model = opened(scope, printedBook())
        assertEquals("the book opens on its cover", 0, model.chapterIndex)
        assertNull(model.currentBookPage)
        assertNull("percentage, and no page to switch to", model.progressToggle)
        model.style = model.style.copy(progressDisplay = ReaderStyle.ProgressDisplay.BOOK_PAGE)
        assertNull("the book-page mode shows the percentage here too", model.progressToggle)
        model.style = model.style.copy(progressDisplay = ReaderStyle.ProgressDisplay.CHAPTER_PAGE)
        assertEquals(ReaderStyle.ProgressDisplay.BOOK, model.progressToggle)

        model.style = model.style.copy(progressDisplay = ReaderStyle.ProgressDisplay.BOOK)
        model.nextPage()
        assertNotNull("a numbered page", model.currentBookPage)
        assertEquals(ReaderStyle.ProgressDisplay.BOOK_PAGE, model.progressToggle)
        model.style = model.style.copy(progressDisplay = ReaderStyle.ProgressDisplay.BOOK_PAGE)
        assertEquals(ReaderStyle.ProgressDisplay.BOOK, model.progressToggle)

        val pageless = opened(
            scope,
            TestEpub.data(chapters = listOf(TestEpub.Chapter("one", "One", "<p>Too short to page.</p>"))),
            waitsForPages = false,
        )
        delay(300)
        assertNull("too little text for estimated pages", pageless.bookPages)
        assertNull(pageless.progressToggle)
    }

    /**
     * Finding 7: a page that exists in a chapter that will not open is not
     * "no matching page". Swift's Contents said the page did not exist.
     */
    @Test
    fun `a page in a chapter that will not open is told apart from a page that does not exist`() = run { scope ->
        val model = opened(
            scope,
            TestEpub.data(
                chapters = listOf(
                    TestEpub.Chapter("one", "One", paragraphs("a", 40)),
                    TestEpub.Chapter("two", "Two", "<p>" + "Words that will never be shown. ".repeat(130) + "<b>broken</p>"),
                    TestEpub.Chapter("three", "Three", paragraphs("c", 40)),
                ),
            ),
        )
        assertEquals(BookPages.Source.SIMULATED, model.bookPages?.source)
        assertEquals(ReaderModel.PageJump.CHAPTER_UNREADABLE, model.go(toPage = "3"))
        assertEquals("the reader stays where it was", 0, model.chapterIndex)
        assertEquals(ReaderModel.PageJump.NO_SUCH_PAGE, model.go(toPage = "999"))
        assertNotEquals(GoToPageCopy.failure(ReaderModel.PageJump.NO_SUCH_PAGE), GoToPageCopy.failure(ReaderModel.PageJump.CHAPTER_UNREADABLE))
    }

    /** Within the chapter on screen a jump opens nothing again. */
    @Test
    fun `a page in the chapter on screen is reached without opening it again`() = run { scope ->
        val model = opened(scope, printedBook())
        model.go(toPage = "1")
        val revision = model.layoutRevision
        assertEquals(ReaderModel.PageJump.LANDED, model.go(toPage = "3"))
        assertEquals(revision, model.layoutRevision)
        assertEquals("3 / 6", model.currentBookPage?.footerText)
    }
}
