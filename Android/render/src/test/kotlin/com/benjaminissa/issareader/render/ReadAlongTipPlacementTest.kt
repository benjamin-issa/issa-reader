package com.benjaminissa.issareader.render

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Where the read-along tip stands, from the menu button's own frame. Ported
 * from `ReadAlongTipPlacementTests.swift`, whose four rail cases are iPhone
 * Duo's and have no reader here to apply to (PORTING.md).
 */
class ReadAlongTipPlacementTest {
    /**
     * The top bar's last square as the iPhone has it: 44 wide, 4 from the
     * edge, under a 59-point sensor housing.
     */
    private fun moreButton(width: Double, top: Double = 59.0) = PageRect(width - 4 - 44, top, 44.0, 44.0)

    private fun resolve(width: Double, height: Double, button: PageRect?, barBottom: Double) =
        ReadAlongTipPlacement.resolve(width, height, button, barBottom)

    @Test
    fun `on the 390-wide phone the design is drawn on - 308 wide, 12 from the right edge, top 118`() {
        val placement = resolve(390.0, 844.0, moreButton(390.0), barBottom = 103.0)
        assertEquals(308.0, placement.width, 0.0)
        assertEquals(70.0, placement.x, 0.0)
        // 12 from the right edge of 390.
        assertEquals(378.0, placement.x + placement.width, 0.0)
        assertEquals(118.0, placement.top, 0.0)
        // The arrow's tip is where the button's own menu opens, 6 under the
        // bar's 103.
        assertEquals(109.0, placement.top - ReadAlongTipPlacement.ARROW_HEIGHT, 0.0)
    }

    @Test
    fun `the card holds on a 375-wide phone, with its margins`() {
        val placement = resolve(375.0, 667.0, moreButton(375.0, top = 20.0), barBottom = 64.0)
        assertEquals(308.0, placement.width, 0.0)
        assertEquals(55.0, placement.x, 0.0)
        assertTrue(placement.x >= 12)
        // 12 from the right edge of 375, and 15 under the bar's 64.
        assertEquals(363.0, placement.x + placement.width, 0.0)
        assertEquals(79.0, placement.top, 0.0)
    }

    /** Android's own narrowest phone, with the bar's 38-wide square 10 from the edge. */
    @Test
    fun `the card holds on a 360-wide phone, with its margins`() {
        val button = PageRect(360.0 - 10 - 38, 40.0, 38.0, 44.0)
        val placement = resolve(360.0, 800.0, button, barBottom = 84.0)
        assertEquals(308.0, placement.width, 0.0)
        assertEquals(40.0, placement.x, 0.0)
        assertEquals(348.0, placement.x + placement.width, 0.0)
        assertEquals(99.0, placement.top, 0.0)
        // The button's middle is 29 from the edge and the card's straight
        // edge ends 43 from it, so the arrow stands 14 left of the middle,
        // still under the button's own square.
        assertEquals(277.0, placement.arrowX, 0.0)
        val absolute = placement.x + placement.arrowX
        assertTrue(absolute >= button.minX && absolute <= button.maxX)
    }

    @Test
    fun `a window narrower than the card keeps 12 either side`() {
        val placement = resolve(320.0, 568.0, moreButton(320.0, top = 20.0), barBottom = 64.0)
        assertEquals(296.0, placement.width, 0.0)
        assertEquals(12.0, placement.x, 0.0)
    }

    /** Nearer the corner it would stand on the curve, joined on one side only. */
    @Test
    fun `the arrow is under the button, as near its middle as the straight edge reaches`() {
        val button = moreButton(390.0)
        val placement = resolve(390.0, 844.0, button, barBottom = 103.0)
        val inset = ReadAlongTipPlacement.CORNER_RADIUS + ReadAlongTipPlacement.ARROW_WIDTH / 2
        assertEquals(placement.width - inset, placement.arrowX, 0.0)
        // Still under the button's own square.
        val absolute = placement.x + placement.arrowX
        assertTrue(absolute >= button.minX && absolute <= button.maxX)
    }

    @Test
    fun `with the button further in, the arrow is under its middle exactly`() {
        // A narrow tablet window, the menu not at the very end.
        val button = PageRect(500.0, 24.0, 44.0, 44.0)
        val placement = resolve(640.0, 900.0, button, barBottom = 68.0)
        assertEquals(button.midX, placement.x + placement.arrowX, 0.0)
    }

    @Test
    fun `a button left of the card still gets an arrow on the card's straight edge`() {
        val button = PageRect(100.0, 24.0, 44.0, 44.0)
        val placement = resolve(820.0, 1180.0, button, barBottom = 68.0)
        assertEquals(ReadAlongTipPlacement.CORNER_RADIUS + ReadAlongTipPlacement.ARROW_WIDTH / 2, placement.arrowX, 0.0)
    }

    @Test
    fun `before the button's frame is known, the tip stands under the bar's end`() {
        val placement = resolve(390.0, 844.0, button = null, barBottom = 103.0)
        assertEquals(118.0, placement.top, 0.0)
        assertEquals(70.0, placement.x, 0.0)
        // 31 from the card's right edge: its 22 corner and half the arrow.
        assertEquals(277.0, placement.arrowX, 0.0)
    }

    @Test
    fun `the card never reaches the bottom of the window`() {
        val placement = resolve(390.0, 844.0, moreButton(390.0), barBottom = 103.0)
        // The window's 844, less the card's top at 118 and 24 kept clear below.
        assertEquals(702.0, placement.maxHeight, 0.0)
        val squat = resolve(390.0, 100.0, moreButton(390.0), barBottom = 103.0)
        assertEquals(0.0, squat.maxHeight, 0.0)
    }

    @Test
    fun `a window too narrow for an arrow's straight edge centres it`() {
        val placement = resolve(80.0, 400.0, button = null, barBottom = 60.0)
        // 80 less 12 either side, and half of that.
        assertEquals(56.0, placement.width, 0.0)
        assertEquals(28.0, placement.arrowX, 0.0)
    }

    @Test
    fun `the measures are the design's`() {
        assertEquals(308.0, ReadAlongTipPlacement.WIDTH, 0.0)
        assertEquals(12.0, ReadAlongTipPlacement.EDGE_GAP, 0.0)
        assertEquals(22.0, ReadAlongTipPlacement.CORNER_RADIUS, 0.0)
        assertEquals(18.0, ReadAlongTipPlacement.ARROW_WIDTH, 0.0)
        assertEquals(9.0, ReadAlongTipPlacement.ARROW_HEIGHT, 0.0)
    }
}
