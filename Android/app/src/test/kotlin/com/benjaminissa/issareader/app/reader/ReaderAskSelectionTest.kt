package com.benjaminissa.issareader.app.reader

import com.benjaminissa.issareader.app.Answer
import com.benjaminissa.issareader.app.AppSuite
import com.benjaminissa.issareader.app.SharedFixtures
import com.benjaminissa.issareader.app.StubServer
import com.benjaminissa.issareader.app.ask.askBoundary
import com.benjaminissa.issareader.app.ask.askHighlight
import com.benjaminissa.issareader.app.close
import com.benjaminissa.issareader.app.mainTest
import com.benjaminissa.issareader.app.testScope
import com.benjaminissa.issareader.app.testServices
import com.benjaminissa.issareader.ask.AskHighlight
import com.benjaminissa.issareader.epub.EpubPackage
import com.benjaminissa.issareader.render.BookSearch
import com.benjaminissa.issareader.render.TextRange
import com.benjaminissa.issareader.testing.Fixtures
import kotlinx.coroutines.CoroutineScope
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The reader's half of Highlight-to-Ask (PR #27): the selection as Ask
 * takes it, clamped to the page on screen, the anchor a jump leaves behind
 * (the latent bug Swift fixed in the same PR), and how far a highlight may
 * lift the boundary.
 */
class ReaderAskSelectionTest : AppSuite() {
    /** Chapter I of the fixture: two wrappers in front are why this is 2. */
    private val chapterI = 2

    private suspend fun opened(scope: CoroutineScope, server: StubServer): ReaderModel {
        val model = ReaderModel(SharedFixtures.book("Alice", uuid = "alice-uuid"), server.session(), testServices(scope))
        model.epubPackage = EpubPackage.open(Fixtures.epub("alice.epub"))
        model.resize(PageSize(340.0, 560.0))
        model.go(toChapter = chapterI)
        return model
    }

    private fun reading(block: suspend (ReaderModel) -> Unit) = mainTest {
        val scope = testScope()
        val server = StubServer { Answer(404) }
        try {
            block(opened(scope, server))
        } finally {
            server.close()
            scope.close()
        }
    }

    /** A press on the page's text, a little way into what it paints. */
    private fun press(model: ReaderModel) {
        val layout = checkNotNull(model.layout)
        val page = checkNotNull(model.currentPage)
        val painted = layout.paintedCharacterRange(page)
        val rect = layout.rects(TextRange(painted.location + painted.length / 2, 4), page).first()
        model.beginSelection(rect.x + rect.width / 2, rect.y + rect.height / 2)
    }

    @Test
    fun `the selection Ask takes is clamped to what the page paints`() = reading { model ->
        val layout = checkNotNull(model.layout)
        val pageEnd = layout.paintedCharacterRange(checkNotNull(model.currentPage)).end
        // A cited passage that starts near the foot of the page and runs on.
        model.go(toChapter = chapterI, charOffset = pageEnd - 40, marking = 600)
        val selected = checkNotNull(model.askSelection())
        assertEquals(pageEnd, selected.end)
        assertEquals(chapterI, selected.chapterIndex)
        assertEquals(layout.text.substring(pageEnd - 40, pageEnd).trim(), selected.text)
        assertEquals(AskHighlight(selected.text, chapterI, pageEnd), model.askHighlight())
        assertNull("a jump's selection is not the reader's own", model.askSelection(userInitiatedOnly = true))
    }

    @Test
    fun `a press is the reader's own selection, and a jump after it drops the press's anchor`() = reading { model ->
        press(model)
        assertTrue(model.hasUserSelection)
        assertNotNull(model.askHighlight(userInitiatedOnly = true))

        val page = checkNotNull(model.currentPage)
        model.go(toChapter = chapterI, charOffset = page.characterRange.location + 10, marking = 5)
        assertNotNull(model.selection)
        assertFalse("the jump's selection is not the reader's", model.hasUserSelection)

        press(model)
        assertTrue(model.hasUserSelection)
        val text = checkNotNull(model.layout).text
        val at = text.indexOf("Alice")
        model.go(BookSearch.Hit(chapterI, "Chapter I", at, "Alice", TextRange(0, 5)), "Alice")
        assertFalse("nor a Find-in-Book hit's", model.hasUserSelection)
        assertNull(model.askHighlight(userInitiatedOnly = true))
    }

    @Test
    fun `a highlight lifts the boundary no further than the page on screen`() = reading { model ->
        val base = checkNotNull(model.askBoundary())
        val pageEnd = checkNotNull(model.visiblePageEnd())
        assertEquals(pageEnd, base.charOffset)

        // One on this page leaves the page's own boundary where it is.
        val onPage = AskHighlight("words", chapterI, pageEnd - 10)
        assertEquals(base, model.askBoundary(reaching = onPage))
        // One carried over from three pages on does not lift it past this page.
        val later = AskHighlight("later words", chapterI, pageEnd + 3_000)
        assertEquals(pageEnd, model.askBoundary(reaching = later)?.charOffset)
        // Nor one from another chapter.
        val elsewhere = AskHighlight("elsewhere", chapterI + 3, 400)
        assertEquals(base, model.askBoundary(reaching = elsewhere))
    }
}
