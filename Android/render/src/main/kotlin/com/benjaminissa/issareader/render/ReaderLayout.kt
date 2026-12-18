package com.benjaminissa.issareader.render

import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min

/**
 * Where the reader puts its pages: one, as on every phone and tablet, or two
 * either side of a foldable's hinge when its inner display is held like a
 * book (1.12.1). Ported from `ReaderLayout.swift`, without its rail: an
 * Android foldable keeps its bars across the top, so the tools stay in the
 * top bar in every pose.
 *
 * A value with no view attached, like [ReaderChrome], so the arithmetic is
 * tested. With [AdaptiveLayout.Signals.NONE] it is [STANDARD], which is what
 * every device but a foldable is handed.
 */
data class ReaderLayout(
    val spread: Spread?,
    val pose: AdaptiveLayout.Pose,
) {
    /**
     * Two pages either side of the divider: each text box's left edge in
     * window coordinates, and the width both share.
     */
    data class Spread(
        val leftX: Double,
        val rightX: Double,
        val pageWidth: Double,
        val divider: Double,
    )

    val pagesShown: Int get() = if (spread == null) 1 else 2

    companion object {
        val STANDARD = ReaderLayout(spread = null, pose = AdaptiveLayout.Pose.FLAT)

        /**
         * How far each page of a spread keeps from the centre of the fold, so
         * no line crosses the hinge when the phone bends.
         */
        const val FOLD_CLEARANCE = 24.0

        /**
         * The narrowest page a spread is made of. Narrower, and one page reads
         * better than two.
         *
         * 280 here where the iPhone's is 300, on purpose: a Galaxy Z Fold's
         * inner display is 673 to 707 dp wide, and at the Standard margin its
         * pages are 288 to 305 dp. At 300 most of those phones would keep one
         * page, at 280 they all get two, each about as wide as a compact
         * phone's. Wide margins on the narrower Folds still keep one.
         */
        const val MINIMUM_SPREAD_PAGE = 280.0

        /**
         * The layout for a reader the size of [window].
         *
         * @param insets the window's unsafe edges, as `ReaderInsets` holds them.
         * @param margin the page's own margin, [ReaderStyle.pageMargin].
         */
        fun resolve(
            signals: AdaptiveLayout.Signals,
            window: AdaptiveLayout.Size,
            insets: AdaptiveLayout.Insets,
            margin: Double,
        ): ReaderLayout {
            val current = current(signals, window)
            return ReaderLayout(spread = spread(current, window, insets, margin), pose = current.pose)
        }

        /**
         * The fold across the window when it is propped open like a laptop:
         * the read-along stands above it and the player below. Null in any
         * other pose, and for a fold read in another window.
         *
         * Only in an expanded window, a Galaxy Z Fold's or a Pixel Fold's
         * inner display turned on its side. A flip phone half-folded (a
         * Galaxy Z Flip, a Razr) reports the same pose in a window about 411
         * dp wide, where the player's row does not fit, and keeps the
         * ordinary reader: iPhone Duo folds like a book, so Swift never met
         * one.
         */
        fun tableFold(signals: AdaptiveLayout.Signals, window: AdaptiveLayout.Size): PageRect? {
            val current = current(signals, window)
            if (current.pose != AdaptiveLayout.Pose.TABLE || current.mode != AdaptiveLayout.Mode.EXPANDED) return null
            return current.folds.firstOrNull { it.isActive && !it.isVertical }?.frame
        }

        /**
         * The signals, without folds read in another window.
         *
         * Folds are in the coordinates of the window they were read in. For a
         * moment after the phone opens, closes or turns they can still
         * describe the old one, and a fold from there would put a spread or a
         * table pose on a window it does not cross. Within a dp counts as the
         * same window: the two sizes come from pixels by different roads.
         */
        private fun current(signals: AdaptiveLayout.Signals, window: AdaptiveLayout.Size): AdaptiveLayout.Signals {
            val read = signals.window
            if (read == AdaptiveLayout.Size.ZERO) return signals
            val same = kotlin.math.abs(read.width - window.width) <= 1.0 &&
                kotlin.math.abs(read.height - window.height) <= 1.0
            return if (same) signals else signals.copy(folds = emptyList())
        }

        private fun spread(
            signals: AdaptiveLayout.Signals,
            window: AdaptiveLayout.Size,
            insets: AdaptiveLayout.Insets,
            margin: Double,
        ): Spread? {
            val divider = signals.divider(window) ?: return null
            val bounds = PageRect(0.0, 0.0, window.width, window.height)
            val foldHalf = AdaptiveLayout.verticalFold(signals.folds, bounds)?.let { it.frame.width / 2 } ?: 0.0
            val gap = max(FOLD_CLEARANCE, foldHalf)
            val left = insets.leading + margin
            val right = window.width - insets.trailing - margin
            val width = floor(min(divider - gap - left, right - divider - gap))
            if (width < MINIMUM_SPREAD_PAGE) return null
            return Spread(leftX = divider - gap - width, rightX = divider + gap, pageWidth = width, divider = divider)
        }
    }
}

/** The page count in the footer, for one page or two. */
object PageNumbering {
    /** "6 / 114", or "6–7 / 114" for a spread whose right page exists. [first] is one-based. */
    fun text(first: Int, shown: Int, count: Int): String =
        if (shown > 1 && first < count) "$first–${first + 1} / $count" else "$first / $count"
}
