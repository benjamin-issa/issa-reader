package com.benjaminissa.issareader.render

import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import kotlin.math.round

/**
 * How a chapter is laid out on screen: cut into pages, or as one long page the
 * reader scrolls. A choice in Settings. `PageLayout.swift` in `IssaRender`.
 *
 * Apart from [PageTurnStyle], which says how one page becomes the next. Turning
 * animations off switches that off, and a page that follows the finger is not
 * a motion it has anything to say about.
 */
enum class PageLayout(val rawValue: String, val title: String) {
    PAGES("pages", "Pages"),
    SCROLL("scroll", "Scroll"),
    ;

    val id: String get() = rawValue

    companion object {
        /** What was stored, or [PAGES] for nothing, and for a word this build does not know. */
        fun fromStored(raw: String?): PageLayout = entries.firstOrNull { it.rawValue == raw } ?: PAGES
    }
}

/**
 * Where the one column of a chapter that scrolls stands across the page view.
 *
 * @property x the left edge of the text, in the page view's coordinates.
 * @property width how wide the text is set.
 */
data class ScrollColumn(val x: Double, val width: Double) {
    companion object {
        /**
         * The widest a line is set, in a window with room for more.
         *
         * About thirty-six times the size of the type, which is some seventy
         * characters: past that the eye loses its line on the way back. A page
         * that turns may be as wide as the reader likes, because each one
         * starts the eye again at the top; one that scrolls has only its lines
         * to follow. Never under six hundred, so no phone and no narrow window
         * is narrowed by it.
         */
        fun widestLine(fontSize: Double): Double = max(600.0, round(fontSize * 36))

        /**
         * One column always, where pages would be a spread: two columns that
         * scroll as one are not something anybody reads. On an inner display
         * lying flat it is centred, across the fold; bent like a book, no line
         * may cross the hinge, and it takes the page after it.
         *
         * @param layout where the reader's pages would go.
         * @param width the page view's own width, margins included.
         * @param margin the page's own margin, `ReaderStyle.pageMargin`.
         * @param fontSize the size the text is set at.
         */
        fun resolve(layout: ReaderLayout, width: Double, margin: Double, fontSize: Double): ScrollColumn {
            val spread = layout.spread
            if (layout.pose == AdaptiveLayout.Pose.BOOK && spread != null) {
                return ScrollColumn(spread.rightX, spread.pageWidth)
            }
            val room = max(width - margin * 2, 1.0)
            val set = min(room, widestLine(fontSize))
            return ScrollColumn(margin + floor((room - set) / 2), set)
        }
    }
}
