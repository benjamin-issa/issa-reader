package com.benjaminissa.issareader.render

/**
 * The one rule for how the app lays itself out on a phone that folds: a
 * book-style foldable's inner display, open flat or partly folded (1.12.1).
 * Ported from `AdaptiveLayout.swift`, iPhone Duo's rule, which this follows
 * wherever an Android foldable says the same things.
 *
 * Pure, so every decision is tested without a window. The app's side reads
 * the window's size and the folds Jetpack WindowManager reports, and hands
 * them in as [Signals]; nothing here asks which device it is on. Every signal
 * absent is the layout 1.12.0 drew, and that is what every phone, every
 * tablet without a hinge and every Boox panel hands in: the new layouts are
 * reached only through what a foldable reports.
 *
 * Not ported: the edge the system runs its bars down and the occlusion
 * regions (an Android foldable keeps its bars across the top and bottom, and
 * has no sensor bar down a side), and the fallback that divides a window with
 * its bars down a side at its centre. A spread on Android needs a hinge the
 * system names.
 *
 * Lengths are in dp, in the window's own coordinates.
 */
object AdaptiveLayout {
    /**
     * SwiftUI's `UserInterfaceSizeClass`, read from the window's size as
     * Android's own window size classes do: regular from [REGULAR_WIDTH] wide
     * and [REGULAR_HEIGHT] tall.
     */
    enum class SizeClass {
        COMPACT,
        REGULAR,
        ;

        companion object {
            /** Android's medium width class starts here: a foldable's inner display, a tablet, a phone held sideways. */
            const val REGULAR_WIDTH = 600.0

            /** And its medium height class: anything but a phone held sideways. */
            const val REGULAR_HEIGHT = 480.0

            fun horizontal(width: Double): SizeClass = if (width >= REGULAR_WIDTH) REGULAR else COMPACT

            fun vertical(height: Double): SizeClass = if (height >= REGULAR_HEIGHT) REGULAR else COMPACT
        }
    }

    /**
     * EXPANDED only when both size classes are regular: a foldable's inner
     * display, and a tablet.
     *
     * Width alone is not enough. A phone held sideways is regular width and
     * compact height, and two panes there would each be a sliver of height.
     * An unknown size class (null, before the first measure) counts as
     * compact, so nothing new is ever drawn on a guess.
     */
    enum class Mode { STANDARD, EXPANDED }

    /**
     * How the display is held.
     *
     * FLAT is fully open or closed: no fold in force. BOOK is partly folded
     * down a vertical crease, TABLE partly folded across a horizontal one,
     * propped on a desk with its lower half flat. Read from the folds alone,
     * so there is no second source, such as the hinge angle, to disagree with
     * them part-way through a fold.
     */
    enum class Pose { FLAT, BOOK, TABLE }

    /** A width and a height. */
    data class Size(val width: Double, val height: Double) {
        companion object {
            val ZERO = Size(0.0, 0.0)
        }
    }

    /**
     * A fold, in window coordinates.
     *
     * @param isActive whether it is in force now. A fold is present but
     *   inactive when the phone is open flat, and active when it is partly
     *   folded (WindowManager's HALF_OPENED).
     */
    data class Region(val frame: PageRect, val isActive: Boolean) {
        /**
         * Taller than it is wide: the phone folds like a book. A hinge with no
         * width of its own, as most foldables report theirs, is vertical when
         * it runs from top to bottom.
         */
        val isVertical: Boolean get() = frame.height > frame.width
    }

    /** `EdgeInsets`, without Compose. */
    data class Insets(
        val top: Double = 0.0,
        val leading: Double = 0.0,
        val bottom: Double = 0.0,
        val trailing: Double = 0.0,
    ) {
        companion object {
            val ZERO = Insets()
        }
    }

    /**
     * Everything the system can say, with nothing said as the default.
     *
     * @param folds every fold WindowManager reports, active or not, in the
     *   coordinates of [window].
     * @param window the window the folds were read in.
     */
    data class Signals(
        val horizontal: SizeClass? = null,
        val vertical: SizeClass? = null,
        val folds: List<Region> = emptyList(),
        val window: Size = Size.ZERO,
    ) {
        val mode: Mode get() = mode(horizontal, vertical)
        val pose: Pose get() = pose(folds)

        /** [divider] for the window the signals were read in. */
        val divider: Double? get() = if (window == Size.ZERO) null else divider(window)

        /**
         * Where a two-pane layout divides, in window coordinates, or null for
         * one pane: the centre of a vertical fold inside a window with both
         * size classes regular. A foldable's inner display held like a book.
         * Never on a tablet, which reports no fold, and never on a phone held
         * sideways, which is compact in height.
         */
        fun divider(window: Size): Double? {
            if (mode != Mode.EXPANDED) return null
            val bounds = PageRect(0.0, 0.0, window.width, window.height)
            return verticalFold(folds, bounds)?.frame?.midX
        }

        companion object {
            val NONE = Signals()

            /**
             * The signals for a window of [window], measured, with [folds]
             * read in it: the size classes from its size.
             */
            fun of(window: Size, folds: List<Region> = emptyList()): Signals = Signals(
                horizontal = SizeClass.horizontal(window.width),
                vertical = SizeClass.vertical(window.height),
                folds = folds,
                window = window,
            )
        }
    }

    fun mode(horizontal: SizeClass?, vertical: SizeClass?): Mode =
        if (horizontal == SizeClass.REGULAR && vertical == SizeClass.REGULAR) Mode.EXPANDED else Mode.STANDARD

    fun pose(folds: List<Region>): Pose {
        val fold = folds.firstOrNull { it.isActive } ?: return Pose.FLAT
        return if (fold.isVertical) Pose.BOOK else Pose.TABLE
    }

    /**
     * The fold that would divide a two-pane layout: a vertical one, active or
     * not, inside [bounds]. A hinge on the window's edge, as a window beside
     * another in split screen can have, divides nothing.
     */
    fun verticalFold(folds: List<Region>, bounds: PageRect): Region? =
        folds.firstOrNull { it.isVertical && it.frame.intersects(bounds) }
}
