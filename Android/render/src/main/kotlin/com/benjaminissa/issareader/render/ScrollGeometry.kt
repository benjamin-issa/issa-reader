package com.benjaminissa.issareader.render

import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min

/**
 * How tall a chapter that scrolls is, and how far it goes: its lines, what
 * stands after the last of them, and the height it is seen through.
 *
 * All heights are from the top of the chapter, in pixels. The view adds its own
 * bars and margins, and nothing here knows about them. `ScrollExtent` in
 * `ScrollGeometry.swift`.
 *
 * @property content the height of the lines, `ChapterLayout.contentHeight`.
 * @property tail the height of the footer after them.
 * @property viewport the height the reader sees: what a page would be.
 */
data class ScrollExtent(val content: Double, val tail: Double, val viewport: Double) {
    /**
     * The whole of what scrolls. A chapter shorter than the screen is still
     * one screen tall, so it can be pulled at either end like any other.
     */
    val height: Double get() = max(ceil(content + tail), viewport)

    /** The furthest down the top of the view can be. */
    val furthest: Double get() = max(0.0, floor(height - viewport))

    fun clamped(top: Double): Double = min(max(top, 0.0), furthest)

    fun isAtStart(top: Double): Boolean = top <= EDGE_TOLERANCE
    fun isAtEnd(top: Double): Boolean = top >= furthest - EDGE_TOLERANCE

    /**
     * Where to put the top of the view so that a sentence being read aloud can
     * be followed, or null when it can already and nothing should move.
     *
     * About a third down, so that the reader has where the voice came from
     * above it and more of what it is coming to below. A sentence too tall for
     * that is put as low as shows its end, and one taller than the screen with
     * its first line at the top.
     */
    fun topFollowing(sentence: ClosedFloatingPointRange<Double>, top: Double): Double? {
        if (isWhole(sentence, top)) return null
        val third = sentence.start - viewport / 3
        val wanted = clamped(min(max(third, sentence.endInclusive - viewport), sentence.start))
        return wanted.takeIf { abs(it - top) > EDGE_TOLERANCE }
    }

    /** Whether every line of something is in view. */
    fun isWhole(lines: ClosedFloatingPointRange<Double>, top: Double): Boolean =
        lines.start >= top - EDGE_TOLERANCE && lines.endInclusive <= top + viewport + EDGE_TOLERANCE

    /** Whether any of it is. */
    fun isInView(lines: ClosedFloatingPointRange<Double>, top: Double): Boolean =
        lines.start < top + viewport - EDGE_TOLERANCE && lines.endInclusive > top + EDGE_TOLERANCE

    companion object {
        /** How far from an end still counts as being at it. */
        const val EDGE_TOLERANCE = 1.0
    }
}

/**
 * One piece of a chapter that scrolls: a page's lines, at their own height.
 *
 * Pages already tile the column, each ending where the next begins. Drawn as
 * they are, a mark or the sentence being read that ran over the join would be
 * two shapes with rounded corners meeting in the middle of it, and the tail of
 * a letter that hangs below its line would be cut off. So each piece draws a
 * few lines more than it shows, on both sides, and is cut to its own.
 *
 * @property index which of the chapter's pages it is.
 * @property top where it begins in the chapter, on a whole pixel: a join
 *   between two would be a line across any colour that runs over it.
 * @property page what it draws: its own lines and a few either side, also on
 *   whole pixels.
 */
data class ScrollTile(val index: Int, val top: Int, val height: Int, val page: RenderedPage) {
    val bottom: Int get() = top + height

    /** How much of what is drawn is above what is shown. */
    val overlap: Int get() = top - page.yOffset.toInt()
}

/**
 * A laid-out chapter as something to scroll: its pieces, which of them are in
 * view, and where a screen on or back begins. The extension of `ChapterLayout`
 * in `ScrollGeometry.swift`; here over the lines and pages alone, which the
 * Android layout hands out.
 */
class ScrollContent(val lines: List<LineBox>, val pages: List<RenderedPage>, textLength: Int) {
    private val column = ChapterColumn(lines, textLength)

    val contentHeight: Double get() = column.contentHeight

    /** The piece of the scrolling chapter that one of its pages is, or null when there is no such page. */
    fun tile(index: Int): ScrollTile? {
        val page = pages.getOrNull(index) ?: return null
        // Each piece ends on the very pixel the next begins on: both are the
        // same number rounded, and never one height added to another.
        val top = if (index == 0) 0 else floor(page.yOffset).toInt()
        val next = pages.getOrNull(index + 1)
        val bottom = if (next != null) floor(next.yOffset).toInt() else ceil(contentHeight).toInt()
        val height = max(bottom - top, 0)
        if (lines.isEmpty()) return ScrollTile(index, top, height, page.copy(yOffset = top.toDouble()))
        val first = firstLine { it.top >= page.yOffset - JOIN }.coerceAtMost(lines.lastIndex)
        val after = if (page.contentBottom.isFinite()) firstLine { it.top >= page.contentBottom - JOIN } else lines.size
        val above = lines[max(first - OVERLAP_LINES, 0)]
        val below = lines[min(max(after - 1, first) + OVERLAP_LINES, lines.lastIndex)]
        val drawnTop = min(floor(above.top), top.toDouble())
        val drawnBottom = max(ceil(below.bottom), bottom.toDouble())
        return ScrollTile(
            index, top, height,
            RenderedPage(
                index = page.index, yOffset = drawnTop, height = drawnBottom - drawnTop, contentBottom = drawnBottom,
                characterRange = TextRange(above.start, max(below.end - above.start, 0)),
            ),
        )
    }

    /** The pages with anything of them between two heights. */
    fun pageIndices(top: Double, bottom: Double): IntRange {
        if (pages.isEmpty()) return IntRange.EMPTY
        val first = pageIndex(top)
        var last = first
        while (last + 1 < pages.size && pages[last + 1].yOffset < bottom) last += 1
        return first..last
    }

    /** The page a height is on: the first above the chapter, the last below it. */
    fun pageIndex(y: Double): Int {
        var low = 0
        var high = pages.size
        while (low < high) {
            val middle = (low + high) ushr 1
            if (floor(pages[middle].yOffset) > y) high = middle else low = middle + 1
        }
        return max(low - 1, 0)
    }

    /** Where the lines holding a stretch of the text stand. */
    fun heights(range: TextRange): ClosedFloatingPointRange<Double>? {
        if (lines.isEmpty() || range.length <= 0) return null
        val top = column.offsetOfCharacter(range.location)
        val after = firstLine { it.start >= range.end }
        val bottom = lines.getOrNull(after - 1)?.bottom ?: top
        return top..max(top, bottom)
    }

    /**
     * Everything on a stretch of the column, whole or not: what a finger can
     * land on, where [ChapterColumn.page] is what has been read.
     *
     * Its top is the stretch's own, so a point in the view is a point on it.
     */
    fun pageTouching(top: Double, height: Double): RenderedPage {
        val bottom = top + height
        val first = firstLine { it.bottom > top }
        val last = firstLine { it.top >= bottom } - 1
        val range = if (first in lines.indices && last >= first) {
            TextRange(lines[first].start, max(lines[last].end - lines[first].start, 0))
        } else {
            column.page(top, height).characterRange
        }
        return RenderedPage(ChapterColumn.VIEWPORT_INDEX, yOffset = top, height = height, contentBottom = bottom, characterRange = range)
    }

    /**
     * Where one screen on, or back, begins: the line cut off or last seen at
     * one edge is the first or the last at the other, so the eye has a line to
     * go on from. Null at the end it is asked to go past.
     */
    fun topStepping(top: Double, forward: Boolean, extent: ScrollExtent): Double? {
        val seen = column.page(top, extent.viewport)
        val wanted = if (forward) {
            if (extent.isAtEnd(top)) return null
            val last = lines.getOrNull(firstLine { it.end > seen.characterRange.end } - 1)?.top ?: top
            // A picture as tall as the screen is the only line there is, and
            // the next screen is what is under it.
            if (last > top + ScrollExtent.EDGE_TOLERANCE) last else top + extent.viewport
        } else {
            if (extent.isAtStart(top)) return null
            val first = lines.getOrNull(firstLine { it.start >= seen.characterRange.location })?.bottom ?: top
            val raw = min(first, top + extent.viewport / 2) - extent.viewport
            // To the top of a line; and part way up a picture taller than the
            // screen, where the next line down is no way back at all.
            val line = column.offsetOfCharacter(column.characterAtOrBelow(raw))
            if (raw <= 0) 0.0 else if (line < top - ScrollExtent.EDGE_TOLERANCE) line else raw
        }
        return extent.clamped(wanted).takeIf { abs(it - top) > ScrollExtent.EDGE_TOLERANCE }
    }

    /** The first line a condition holds for, when it holds for every line after it too; the count when it holds for none. */
    private fun firstLine(holds: (LineBox) -> Boolean): Int {
        var low = 0
        var high = lines.size
        while (low < high) {
            val middle = (low + high) ushr 1
            if (holds(lines[middle])) high = middle else low = middle + 1
        }
        return low
    }

    companion object {
        /**
         * How many lines a tile draws past each of its edges. Two, because the
         * shape of a mark on one line is decided by the line either side of it.
         */
        private const val OVERLAP_LINES = 2

        /** How far two heights that are the same line's may be apart. */
        private const val JOIN = 0.01
    }
}
