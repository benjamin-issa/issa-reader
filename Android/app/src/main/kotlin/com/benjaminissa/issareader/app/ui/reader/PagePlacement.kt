package com.benjaminissa.issareader.app.ui.reader

import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.render.PageRect
import com.benjaminissa.issareader.render.ReaderLayout
import com.benjaminissa.issareader.render.ReaderTapZone
import com.benjaminissa.issareader.render.RenderedPage
import com.benjaminissa.issareader.render.TextRange
import com.benjaminissa.issareader.render.android.ChapterLayout

/** A point on a page, in its canvas's pixels, and whether it is on the right page of a spread. */
internal data class PagePoint(val x: Double, val y: Double, val facing: Boolean)

/**
 * Where the pages stand in the reader's page area, one page or a spread
 * either side of a fold: the one map between the area a finger touches and
 * the canvas the words are drawn on, both ways.
 *
 * The page area is the padded page, margins included, in dp from its top left
 * corner: what [PageGestures] reports in. A canvas is one page's text, in the
 * pixels [ChapterLayout] measures in, from the text's own top left corner.
 *
 * @param pageWidth one page's text width, inside its margins.
 * @param margin what stands either side of a single page; a spread has its
 *   own places for its pages.
 * @param windowWidth the whole area's width, which a spread fills.
 */
internal class PagePlacement(
    private val density: Density,
    private val pageWidth: Dp,
    private val margin: Dp,
    private val spread: ReaderLayout.Spread? = null,
    private val windowWidth: Dp = pageWidth + margin * 2,
) {
    /**
     * A point in the page area, in the canvas's own pixels, and which page of
     * a spread it is on: in a spread, the canvas is whichever page the point
     * is beside, the right one past the hinge.
     */
    fun pagePoint(at: Offset): PagePoint = with(density) {
        val y = at.y.dp.toPx().toDouble()
        if (spread == null) {
            PagePoint((at.x.dp - margin).toPx().toDouble(), y, facing = false)
        } else {
            val facing = at.x >= spread.divider
            val origin = if (facing) spread.rightX else spread.leftX
            PagePoint((at.x - origin).toFloat().dp.toPx().toDouble(), y, facing)
        }
    }

    /** A length in the page area, in the canvas's own pixels. */
    fun pixels(length: Dp): Double = with(density) { length.toPx().toDouble() }

    /** The way back: a rectangle on a page's canvas, in the page area, in dp. */
    fun viewRect(rect: PageRect, facing: Boolean): Rect = with(density) {
        val origin = when {
            spread == null -> margin.value
            facing -> spread.rightX.toFloat()
            else -> spread.leftX.toFloat()
        }
        fun dp(pixels: Double) = pixels.toFloat().toDp().value
        Rect(origin + dp(rect.x), dp(rect.y), origin + dp(rect.x + rect.width), dp(rect.y + rect.height))
    }

    /**
     * Where a stretch of the chapter's text stands in the page area, in dp and
     * in reading order: a rectangle for each run of each line that is on
     * screen, the left page's and then the right's.
     *
     * For something hung beside words rather than drawn on the page: a
     * definition at the word pressed, a note at its mark. The first is where
     * the words begin, as far as they can be seen. Empty when none of them
     * can. Nothing in the app asks yet; Look Up and the note's popover are
     * what it is for.
     *
     * @param pages what is shown, left to right: `ReaderModel.shownPages`.
     */
    fun viewRects(range: TextRange, layout: ChapterLayout, pages: List<RenderedPage>): List<Rect> =
        pages.flatMapIndexed { index, page ->
            layout.rects(range, page)
                // A line that ends exactly where the page begins is counted
                // among the page's own, which the page's clip hides when it is
                // painted. Hung beside, it would be beside nothing.
                .filter { it.maxY > 1 }
                .map { viewRect(it, facing = index > 0) }
        }

    /**
     * What part of the page area a tap is in. A spread's edges are the whole
     * width's: back on the far left, forward on the far right, the chrome
     * between.
     */
    fun tapZone(at: Offset): ReaderTapZone {
        val width = if (spread != null) windowWidth - margin * 2 else pageWidth
        return ReaderTapZone.of(at.x.toDouble(), width.value.toDouble(), margin.value.toDouble())
    }
}
