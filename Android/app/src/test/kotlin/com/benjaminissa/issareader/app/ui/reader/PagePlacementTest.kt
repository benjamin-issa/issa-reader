package com.benjaminissa.issareader.app.ui.reader

import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.AppSuite
import com.benjaminissa.issareader.app.SilentAudio
import com.benjaminissa.issareader.app.TestEpub
import com.benjaminissa.issareader.app.close
import com.benjaminissa.issareader.app.mainTest
import com.benjaminissa.issareader.app.reader.PageSize
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.app.testScope
import com.benjaminissa.issareader.render.PageRect
import com.benjaminissa.issareader.render.ReaderLayout
import com.benjaminissa.issareader.render.ReaderTapZone
import com.benjaminissa.issareader.render.TextRange
import kotlinx.coroutines.Dispatchers
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The one map between the area a finger touches and the pages the words are
 * drawn on, both ways: a finger on a word reaches it, and a word can be
 * pointed at, with one page and with two either side of a fold.
 */
class PagePlacementTest : AppSuite() {
    /** A phone at three pixels to the dp, at the Standard margin. */
    private val single = PagePlacement(Density(3f), pageWidth = 340.dp, margin = 24.dp)

    /** A Galaxy Z Fold's inner display, as `ReaderSpreadViewTest` has it. */
    private val fold = ReaderLayout.Spread(leftX = 24.5, rightX = 377.5, pageWidth = 305.0, divider = 353.5)
    private val spread = PagePlacement(Density(3f), pageWidth = 305.dp, margin = 24.dp, spread = fold, windowWidth = 707.dp)

    private fun assertPoint(x: Double, y: Double, facing: Boolean, actual: PagePoint) {
        assertEquals(x, actual.x, 0.01)
        assertEquals(y, actual.y, 0.01)
        assertEquals(facing, actual.facing)
    }

    @Test
    fun `a finger on a single page is measured from its text, past the margin`() {
        assertPoint(0.0, 0.0, false, single.pagePoint(Offset(24f, 0f)))
        assertPoint(300.0, 150.0, false, single.pagePoint(Offset(124f, 50f)))
        assertPoint(-72.0, 30.0, false, single.pagePoint(Offset(0f, 10f)))
    }

    @Test
    fun `a finger on a spread is measured from the page it is beside`() {
        assertPoint(0.0, 0.0, false, spread.pagePoint(Offset(24.5f, 0f)))
        assertPoint(300.0, 150.0, false, spread.pagePoint(Offset(124.5f, 50f)))
        assertPoint(300.0, 150.0, true, spread.pagePoint(Offset(477.5f, 50f)))
        // Either side of the hinge, in the gutter where neither page has text.
        assertPoint(984.0, 30.0, false, spread.pagePoint(Offset(352.5f, 10f)))
        assertPoint(-72.0, 30.0, true, spread.pagePoint(Offset(353.5f, 10f)))
    }

    @Test
    fun `a place on a page goes back to where the finger was`() {
        for (placement in listOf(single, spread)) {
            for (at in listOf(Offset(30f, 4f), Offset(200f, 300f), Offset(400f, 12f), Offset(660f, 555f))) {
                val point = placement.pagePoint(at)
                val back = placement.viewRect(PageRect(point.x, point.y, 30.0, 60.0), point.facing)
                assertEquals(at.x, back.left, 0.01f)
                assertEquals(at.y, back.top, 0.01f)
                assertEquals(10f, back.width, 0.01f)
                assertEquals(20f, back.height, 0.01f)
            }
        }
    }

    @Test
    fun `the edges that turn the page are the page's, or the whole spread's`() {
        // One margin and a finger's width either side.
        assertEquals(ReaderTapZone.BACK, single.tapZone(Offset(67f, 300f)))
        assertEquals(ReaderTapZone.MIDDLE, single.tapZone(Offset(69f, 300f)))
        assertEquals(ReaderTapZone.MIDDLE, single.tapZone(Offset(319f, 300f)))
        assertEquals(ReaderTapZone.FORWARD, single.tapZone(Offset(321f, 300f)))

        assertEquals(ReaderTapZone.BACK, spread.tapZone(Offset(67f, 300f)))
        assertEquals("the left page's own right edge", ReaderTapZone.MIDDLE, spread.tapZone(Offset(320f, 300f)))
        assertEquals("the right page's own left edge", ReaderTapZone.MIDDLE, spread.tapZone(Offset(380f, 300f)))
        assertEquals(ReaderTapZone.MIDDLE, spread.tapZone(Offset(638f, 300f)))
        assertEquals(ReaderTapZone.FORWARD, spread.tapZone(Offset(640f, 300f)))
    }

    /** Forty sentences, one to a paragraph, on pages of 305 by 700 dp. */
    private fun withBook(pagesShown: Int, body: suspend (ReaderModel) -> Unit) = mainTest {
        val scope = testScope()
        val ids = (0 until 40).map { "s$it" }
        val opening = ReaderOpening(
            TestEpub.data(
                chapters = listOf(
                    TestEpub.Chapter(
                        "one", "One",
                        ids.joinToString("") { "<p><span id=\"$it\">Sentence ${it.drop(1)} of the chapter, long enough to take a line or two of the page.</span></p>" },
                        narrated = ids,
                    ),
                ),
                audio = SilentAudio.wav(60),
            ),
            narrated = true,
        )
        try {
            val model = opening.model(scope, Dispatchers.Default, scale = 3.0)
            model.pagesShown = pagesShown
            // In pixels, as the view lays a page out.
            model.open(PageSize(305.0 * 3, 700.0 * 3))
            assertEquals(ReaderModel.Phase.Ready, model.phase)
            body(model)
        } finally {
            opening.tearDown()
            scope.close()
        }
    }

    /** The sentences that stand whole on a page shown, by page. */
    private fun sentencesShown(model: ReaderModel): List<List<String>> {
        val layout = checkNotNull(model.layout)
        return model.shownPages.map { page ->
            (0 until 40).map { "s$it" }.filter { id ->
                val range = checkNotNull(layout.fragmentRange(id))
                range.location >= page.characterRange.location && range.end <= page.characterRange.end
            }
        }
    }

    @Test
    fun `where a sentence is drawn is where a finger finds it, on either page`() {
        for ((pagesShown, placement) in listOf(1 to PagePlacement(Density(3f), 305.dp, 24.dp), 2 to spread)) {
            withBook(pagesShown) { model ->
                val layout = checkNotNull(model.layout)
                val shown = sentencesShown(model)
                assertEquals(pagesShown, shown.size)
                for ((index, sentences) in shown.withIndex()) {
                    assertTrue("a page of several sentences, not ${sentences.size}", sentences.size >= 3)
                    for (id in listOf(sentences.first(), sentences[sentences.size / 2], sentences.last())) {
                        val rects = placement.viewRects(checkNotNull(layout.fragmentRange(id)), layout, model.shownPages)
                        assertTrue("$id is on screen", rects.isNotEmpty())
                        for (rect in rects) {
                            val point = placement.pagePoint(rect.center)
                            assertEquals("$id, page $index", index == 1, point.facing)
                            assertEquals(id, layout.fragmentId(point.x, point.y, model.shownPages[index]))
                        }
                    }
                }
            }
        }
    }

    @Test
    fun `words running over the hinge are drawn on both pages, the left one's first`() = withBook(pagesShown = 2) { model ->
        val layout = checkNotNull(model.layout)
        val (left, right) = model.shownPages
        val over = TextRange(left.characterRange.end - 20, 40)

        val rects = spread.viewRects(over, layout, model.shownPages)

        val onLeft = rects.takeWhile { it.right <= fold.divider }
        assertTrue(onLeft.isNotEmpty())
        assertTrue(onLeft.size < rects.size)
        assertTrue(rects.drop(onLeft.size).all { it.left >= fold.rightX - 0.01 })
        assertTrue(right.characterRange.location < over.end)
    }

    @Test
    fun `words on no page being shown are nowhere`() = withBook(pagesShown = 2) { model ->
        val layout = checkNotNull(model.layout)
        val last = checkNotNull(layout.fragmentRange("s39"))
        assertTrue(spread.viewRects(last, layout, model.shownPages).isEmpty())
    }
}
