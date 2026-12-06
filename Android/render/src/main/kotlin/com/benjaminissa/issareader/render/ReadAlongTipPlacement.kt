package com.benjaminissa.issareader.render

/**
 * Where the reader's read-along tip stands in the window, and where its arrow
 * points.
 *
 * The tip hangs from the menu button, and the button is not always in the
 * same place: last in the top bar on a phone, wider in E-Ink mode, and under
 * whatever the status bar takes. So the tip is placed from the button's own
 * frame, and this is the arithmetic, apart from the view so the edges can be
 * tested: a card that runs off a 360-dp phone, or an arrow drawn on the curve
 * of its corner, is the kind of fault only a contact sheet would otherwise
 * catch.
 *
 * Lengths are in the reader's layout units: points on the Swift side, density
 * independent pixels here.
 *
 * @property x the card's left edge, in the window's coordinates.
 * @property top the card's top edge. The arrow stands above it.
 * @property arrowX the arrow's centre along the card's top edge, from the
 *   card's left edge.
 * @property maxHeight the most the card may be tall before it has to scroll,
 *   so that it never runs off the bottom of the window at a large text size.
 */
data class ReadAlongTipPlacement(
    val x: Double,
    val top: Double,
    val width: Double,
    val arrowX: Double,
    val maxHeight: Double,
) {
    companion object {
        /** The card's width where the window has room for it. */
        const val WIDTH = 308.0

        /** How far the card stands from the window's edge. */
        const val EDGE_GAP = 12.0
        const val CORNER_RADIUS = 22.0
        const val ARROW_WIDTH = 18.0
        const val ARROW_HEIGHT = 9.0

        /** From the button's bottom edge to the tip of the arrow: where the button's own menu opens. */
        const val GAP_BELOW_BUTTON = 6.0

        /** The least room kept between the card and the bottom of the window. */
        const val BOTTOM_GAP = 24.0

        /**
         * @param windowWidth the reader's whole window.
         * @param button the menu button's frame in the window, when it is
         *   known.
         * @param barBottom where the top bar ends, for a button not yet known.
         */
        fun resolve(windowWidth: Double, windowHeight: Double, button: PageRect?, barBottom: Double): ReadAlongTipPlacement {
            val room = maxOf(windowWidth - EDGE_GAP * 2, 0.0)
            val width = minOf(WIDTH, room)

            // Against the right edge, where the button is on every phone.
            val x = windowWidth - EDGE_GAP - width
            val top = (button?.maxY ?: barBottom) + GAP_BELOW_BUTTON + ARROW_HEIGHT
            // The arrow under the button's middle, but only along the straight
            // part of the edge: any nearer the corner and it would stand on
            // the curve, joined to the card on one side only.
            val inset = CORNER_RADIUS + ARROW_WIDTH / 2
            val wanted = (button?.midX ?: windowWidth) - x
            val arrowX = if (width >= inset * 2) wanted.coerceIn(inset, width - inset) else width / 2
            return ReadAlongTipPlacement(x, top, width, arrowX, maxOf(windowHeight - top - BOTTOM_GAP, 0.0))
        }
    }
}
