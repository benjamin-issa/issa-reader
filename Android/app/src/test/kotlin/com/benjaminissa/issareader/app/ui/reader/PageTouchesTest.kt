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
import com.benjaminissa.issareader.app.waitUntil
import com.benjaminissa.issareader.render.PageTurnStyle
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * What a finger on the page's text means, apart from how the page moves: the
 * half of the reader's touches that anything carrying the same text keeps. In
 * front of a carrier that only writes down what it was asked, and then in
 * front of the page turner.
 */
class PageTouchesTest : AppSuite() {
    /** Something holding the page, that says what it was asked and does what it is told. */
    private class Recorder(var drags: Boolean = false, var takesTaps: Boolean = false) : PageCarrier {
        val asked = ArrayList<String>()

        override fun settle() {
            asked += "settle"
        }

        override fun dragged(startX: Float, translationX: Float, startY: Float, translationY: Float): Boolean {
            asked += "dragged $translationX"
            return drags
        }

        override fun released(startX: Float, translationX: Float, translationY: Float, velocityX: Float) {
            asked += "released $startX $translationX $translationY $velocityX"
        }

        override fun letGo() {
            asked += "letGo"
        }

        override fun tapped(at: Offset): Boolean {
            asked += "tapped"
            return takesTaps
        }
    }

    private class Page(val model: ReaderModel, val scope: CoroutineScope) {
        val placement = PagePlacement(Density(1f), pageWidth = WIDTH.dp, margin = MARGIN.dp)
        val touch = TouchState()

        fun gestures(carrier: PageCarrier) = PageTouches(model, placement, carrier, touch, scope)

        /** The middle of a sentence's first line, in the page area. */
        fun on(sentence: String): Offset {
            val layout = checkNotNull(model.layout)
            return placement.viewRects(checkNotNull(layout.fragmentRange(sentence)), layout, model.shownPages).first().center
        }

        /** The sentences on the page, the ones a finger can be put on. */
        val sentences: List<String>
            get() {
                val layout = checkNotNull(model.layout)
                val page = checkNotNull(model.currentPage).characterRange
                return (0 until 40).map { "s$it" }.filter {
                    val range = checkNotNull(layout.fragmentRange(it))
                    range.location >= page.location && range.end <= page.end
                }
            }
    }

    private fun onPage(body: suspend (Page) -> Unit) = mainTest {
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
            val model = opening.model(scope, Dispatchers.Default)
            model.open(PageSize(WIDTH.toDouble(), 560.0))
            assertEquals(ReaderModel.Phase.Ready, model.phase)
            assertTrue(model.hasNarration)
            model.pageIndex = 1
            val page = Page(model, scope)
            assertTrue(page.sentences.size >= 3)
            body(page)
            model.readalong?.player?.pause()
        } finally {
            opening.tearDown()
            scope.close()
        }
    }

    @Test
    fun `holding a sentence brings the page to rest, selects it, and takes the touch from the page`() = onPage { page ->
        val model = page.model
        for (sentence in listOf(page.sentences[page.sentences.size / 2], page.sentences.last())) {
            val carrier = Recorder()
            assertTrue(page.gestures(carrier).longPressed(page.on(sentence)))
            assertEquals(model.layout?.fragmentRange(sentence), model.selection)
            assertEquals(listOf("settle", "letGo"), carrier.asked)
        }
    }

    @Test
    fun `dragging on from a held sentence reaches as far as the finger`() = onPage { page ->
        val model = page.model
        val gestures = page.gestures(Recorder())
        val (first, last) = page.sentences.first() to page.sentences.last()
        assertTrue(gestures.longPressed(page.on(first)))

        gestures.selectionMoved(page.on(last))

        val selected = checkNotNull(model.selection)
        assertTrue(selected.end > checkNotNull(model.layout?.fragmentRange(last)).location)
    }

    @Test
    fun `a finger lifting ends a selection, or gives the page its throw`() = onPage { page ->
        val carrier = Recorder()
        val gestures = page.gestures(carrier)

        gestures.lifted(10f, 20f, 30f, 40f, 50f, selecting = true)
        gestures.lifted(10f, 20f, 30f, 40f, 50f, selecting = false)
        gestures.cancelled()

        assertEquals(listOf("letGo", "released 10.0 20.0 40.0 50.0", "letGo"), carrier.asked)
    }

    @Test
    fun `moving the page lets go of a selection, and its lift is not a tap as well`() = onPage { page ->
        val model = page.model
        val carrier = Recorder(drags = false)
        val gestures = page.gestures(carrier)
        gestures.touchBegan()
        gestures.longPressed(page.on(page.sentences[1]))

        assertFalse(gestures.moved(100f, 4f, 100f, 0f))
        assertNotNull("a finger that has moved nothing keeps the selection", model.selection)

        carrier.drags = true
        assertTrue(gestures.moved(100f, 30f, 100f, 0f))
        assertNull(model.selection)

        val chrome = model.chromeVisible
        carrier.asked.clear()
        // A handler made afresh over the same touch, as a recomposition makes one.
        page.gestures(carrier).tapped(Offset(200f, 200f))
        assertEquals(chrome, model.chromeVisible)
        assertTrue(carrier.asked.isEmpty())

        gestures.touchBegan()
        gestures.tapped(Offset(200f, 200f))
        assertEquals("the next touch is a tap again", !chrome, model.chromeVisible)
    }

    @Test
    fun `a tap puts a selection away and does nothing more`() = onPage { page ->
        val model = page.model
        val carrier = Recorder(takesTaps = true)
        val gestures = page.gestures(carrier)
        gestures.longPressed(page.on(page.sentences[1]))
        carrier.asked.clear()
        val chrome = model.chromeVisible

        gestures.tapped(Offset(200f, 200f))

        assertNull(model.selection)
        assertEquals(chrome, model.chromeVisible)
        assertTrue("the tap reached the page too", carrier.asked.isEmpty())
    }

    @Test
    fun `a tap the page does not take shows or hides the controls`() = onPage { page ->
        val model = page.model
        val chrome = model.chromeVisible

        page.gestures(Recorder(takesTaps = true)).tapped(Offset(200f, 200f))
        assertEquals(chrome, model.chromeVisible)

        page.gestures(Recorder(takesTaps = false)).tapped(Offset(200f, 200f))
        assertEquals(!chrome, model.chromeVisible)
    }

    @Test
    fun `a double tap plays the sentence under it, on a page at rest`() = onPage { page ->
        val model = page.model
        for (sentence in listOf(page.sentences[page.sentences.size / 2], page.sentences.last())) {
            val carrier = Recorder()
            val gestures = page.gestures(carrier)
            assertTrue(gestures.doubleTapEnabled)
            gestures.longPressed(page.on(page.sentences.first()))
            carrier.asked.clear()

            gestures.doubleTapped(page.on(sentence))

            assertEquals(listOf("settle"), carrier.asked)
            assertNull(model.selection)
            assertTrue(sentence, waitUntil { model.readalong?.activeEntry?.fragmentId == sentence })
        }
        model.style = model.style.copy(tapToPlay = false)
        assertFalse(page.gestures(Recorder()).doubleTapEnabled)
    }

    // Pages that turn.

    private fun turning(page: Page, style: PageTurnStyle): Pair<PageTurner, PageTouches> {
        val turner = PageTurner(page.model, page.scope)
        turner.width = (WIDTH + MARGIN * 2).toDouble()
        turner.height = 600.0
        turner.adopt(style)
        return turner to page.gestures(TurningPage(page.model, turner, page.placement))
    }

    @Test
    fun `a tap in either edge turns the page, and one between them is the controls'`() = onPage { page ->
        val model = page.model
        val (_, gestures) = turning(page, PageTurnStyle.INSTANT)
        val chrome = model.chromeVisible

        gestures.tapped(Offset(WIDTH + MARGIN * 2 - 5f, 200f))
        assertTrue(waitUntil { model.pageIndex == 2 })
        gestures.tapped(Offset(5f, 200f))
        assertTrue(waitUntil { model.pageIndex == 1 })
        assertEquals(chrome, model.chromeVisible)

        gestures.tapped(Offset(MARGIN + WIDTH / 2f, 200f))
        assertEquals(!chrome, model.chromeVisible)
        assertEquals(1, model.pageIndex)
    }

    @Test
    fun `a swipe where pages change at once clears a selection and turns one page`() = onPage { page ->
        val model = page.model
        val (_, gestures) = turning(page, PageTurnStyle.INSTANT)
        gestures.longPressed(page.on(page.sentences[1]))
        assertNotNull(model.selection)

        gestures.lifted(250f, -120f, 200f, 0f, -900f, selecting = false)

        assertTrue(waitUntil { model.pageIndex == 2 })
        assertNull(model.selection)
    }

    private companion object {
        const val WIDTH = 340
        const val MARGIN = 24
    }
}
