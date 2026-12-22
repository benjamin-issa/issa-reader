package com.benjaminissa.issareader.render

/**
 * The chapter as one tall column, for a view that scrolls it: the arithmetic
 * over lines of the Swift client's `ChapterLayout+Viewport`.
 *
 * The layout already is one: pages are cut from it. What a scrolling view needs
 * besides the cuts is where a line is, which line is at a height, and what a
 * stretch of the column that is not one of the pages has on it. Heights are all
 * from the top of the chapter, in whatever unit the lines are in.
 *
 * @param lines every line of the chapter, top to bottom.
 * @param textLength the chapter's length.
 */
class ChapterColumn(val lines: List<LineBox>, private val textLength: Int) {
    /** The height of the whole chapter, to the foot of its last line. */
    val contentHeight: Double get() = lines.lastOrNull()?.bottom ?: 0.0

    /**
     * The height of what a page has on it, to where the next page begins. The
     * last page's ends with its last line, where `contentBottom` is infinite.
     */
    fun contentHeight(page: RenderedPage): Double {
        val bottom = if (page.contentBottom.isFinite()) page.contentBottom else contentHeight
        return maxOf(0.0, bottom - page.yOffset)
    }

    /**
     * The lines that are whole within a stretch of the column, as a page.
     *
     * It answers what a page answers (what is spoken, which links are on it,
     * which sentence begins on it, how far the reader has read) for whatever
     * the reader has scrolled to. It is not one of the chapter's pages, and its
     * `index` says so. A line cut by either edge is not on it: half a line is
     * not a line that has been read, and Ask answers from what has.
     *
     * Its top is its first line's and not [top], so a point in the view is a
     * point on it once `yOffset - top` is taken off.
     *
     * When no line fits whole, because a picture is taller than the view, the
     * line that fills most of it is the one that is on it.
     */
    fun page(top: Double, height: Double): RenderedPage {
        val bottom = top + height
        val first = lineIndex(top)
        var last = first
        while (last < lines.size && lines[last].bottom <= bottom + TOLERANCE) last += 1
        if (first < last) return synthetic(lines[first], lines[last - 1], height)
        // The line cut by the top edge and the one cut by the bottom.
        val cut = listOfNotNull(lines.getOrNull(first - 1), lines.getOrNull(first))
            .map { it to minOf(it.bottom, bottom) - maxOf(it.top, top) }
            .filter { it.second > 0 }
            .maxByOrNull { it.second }
            ?.first
        if (cut != null) return synthetic(cut, cut, height)
        // Nothing here but the space between two paragraphs, or past an end.
        return RenderedPage(
            index = VIEWPORT_INDEX, yOffset = top, height = height, contentBottom = top,
            characterRange = TextRange(lines.getOrNull(first)?.start ?: textLength, 0),
        )
    }

    private fun synthetic(first: LineBox, last: LineBox, height: Double) = RenderedPage(
        index = VIEWPORT_INDEX, yOffset = first.top, height = height, contentBottom = last.bottom,
        characterRange = TextRange(first.start, last.end - first.start),
    )

    /**
     * The top of the line holding a character: where to scroll to for the
     * reader to find it on the first line. The last line's for a character past
     * the end, and 0 for a chapter with no lines.
     */
    fun offsetOfCharacter(index: Int): Double =
        (lines.getOrNull(firstIndex { it.end > index }) ?: lines.lastOrNull())?.top ?: 0.0

    /**
     * The character that opens the first whole line at or below a height: the
     * reader's place, when that height is the top of what they can see.
     *
     * The other half of [offsetOfCharacter]: put back where it says, the same
     * line is the answer again, however many times. The last line's below all
     * of them.
     */
    fun characterAtOrBelow(y: Double): Int = (lines.getOrNull(lineIndex(y)) ?: lines.lastOrNull())?.start ?: 0

    private fun lineIndex(y: Double): Int = firstIndex { it.top >= y - TOLERANCE }

    /**
     * The first line a condition holds for, when it holds for every line after
     * that one too; the count when it holds for none. Halving rather than
     * walking, because it is asked on every frame of a scroll.
     */
    private fun firstIndex(holds: (LineBox) -> Boolean): Int {
        var low = 0
        var high = lines.size
        while (low < high) {
            val middle = (low + high) ushr 1
            if (holds(lines[middle])) high = middle else low = middle + 1
        }
        return low
    }

    companion object {
        /** The `index` of a page that is not one of the chapter's: what [page] returns. */
        const val VIEWPORT_INDEX = -1

        /**
         * How far a height may be out and still be the line's. A scrolling view
         * rounds where it stops to a pixel, and a place put back at the top of
         * a line has to come back as that line and not the next.
         */
        private const val TOLERANCE = 0.5
    }
}
