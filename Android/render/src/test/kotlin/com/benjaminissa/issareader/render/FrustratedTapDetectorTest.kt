package com.benjaminissa.issareader.render

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test

/**
 * Three taps in two seconds, each within 44 dp of the first, in the middle of
 * the page: a reader trying to play a sentence that has no voice. Ported from
 * `FrustratedTapDetectorTests.swift`.
 *
 * The limits are tested at their edges, because that is where a detector like
 * this is wrong without anyone noticing: a burst a hair too slow that still
 * fires teaches the tip to interrupt ordinary reading.
 */
class FrustratedTapDetectorTest {
    private class Tap(val time: Double, val x: Double = SPOT_X, val y: Double = SPOT_Y, val zone: ReaderTapZone = ReaderTapZone.MIDDLE)

    /** Feeds taps in order to one detector and returns what each one answered. */
    private fun feed(vararg taps: Tap): List<Boolean> {
        val detector = FrustratedTapDetector()
        return taps.map { detector.tap(it.x, it.y, it.time, it.zone) }
    }

    @Test
    fun `three quick taps on one spot fire on the third`() {
        assertEquals(listOf(false, false, true), feed(Tap(10.0), Tap(10.4), Tap(10.8)))
    }

    @Test
    fun `two taps, which is one attempted double tap, are not enough`() {
        assertEquals(listOf(false, false), feed(Tap(10.0), Tap(10.3)))
    }

    // Two seconds

    @Test
    fun `a third tap exactly two seconds after the first still counts`() {
        assertEquals(listOf(false, false, true), feed(Tap(10.0), Tap(11.0), Tap(12.0)))
    }

    @Test
    fun `a third tap just past two seconds does not`() {
        assertEquals(listOf(false, false, false), feed(Tap(10.0), Tap(11.0), Tap(12.001)))
    }

    /**
     * The window slides: the slow first tap is dropped, and the burst is
     * counted from the oldest tap the newest can still belong to.
     */
    @Test
    fun `a slow first tap does not cost the three quick ones after it`() {
        assertEquals(listOf(false, false, false, true), feed(Tap(10.0), Tap(13.0), Tap(13.5), Tap(14.0)))
        // And a tap late for the first but in time for the second fires on
        // the next one, not at once: only two belong together so far.
        assertEquals(listOf(false, false, false, true), feed(Tap(10.0), Tap(11.5), Tap(12.5), Tap(13.0)))
    }

    @Test
    fun `taps spread over a page of reading never fire`() {
        val taps = (0 until 12).map { Tap(it * 1.5) }
        assertFalse(feed(*taps.toTypedArray()).contains(true))
    }

    // Forty-four dp

    @Test
    fun `a tap exactly 44 dp from the first still counts`() {
        assertEquals(
            listOf(false, false, true),
            feed(Tap(10.0), Tap(10.4, x = SPOT_X + 44), Tap(10.8, y = SPOT_Y - 44)),
        )
    }

    @Test
    fun `a tap just past 44 dp from the first does not`() {
        assertEquals(listOf(false, false, false), feed(Tap(10.0), Tap(10.4), Tap(10.8, x = SPOT_X + 44.5)))
    }

    /**
     * Measured from the burst's first tap, not from one tap to the next: a
     * finger walking across the page in short steps is not tapping one spot.
     */
    @Test
    fun `each tap is measured from the first, so taps that walk away do not fire`() {
        assertEquals(
            listOf(false, false, false, false, false),
            feed(
                Tap(10.0),
                Tap(10.3, x = SPOT_X + 30),
                Tap(10.6, x = SPOT_X + 60),
                Tap(10.9, x = SPOT_X + 90),
                Tap(11.2, x = SPOT_X + 120),
            ),
        )
    }

    @Test
    fun `the distance is the straight line, not either axis alone`() {
        // 40 across and 40 down is 56.6 away.
        assertEquals(
            listOf(false, false, false),
            feed(Tap(10.0), Tap(10.4), Tap(10.8, x = SPOT_X + 40, y = SPOT_Y + 40)),
        )
        // 30 and 30 is 42.4.
        assertEquals(
            listOf(false, false, true),
            feed(Tap(10.0), Tap(10.4), Tap(10.8, x = SPOT_X + 30, y = SPOT_Y + 30)),
        )
    }

    @Test
    fun `a far tap starts a new burst where it landed`() {
        val elsewhere = SPOT_Y + 200
        assertEquals(
            listOf(false, false, false, false, true),
            feed(Tap(10.0), Tap(10.3), Tap(10.6, y = elsewhere), Tap(10.9, y = elsewhere), Tap(11.2, y = elsewhere)),
        )
    }

    // The page-turn edges

    @Test
    fun `taps on the page-turn edges never count, however many`() {
        val back = (0 until 6).map { Tap(10 + it * 0.2, zone = ReaderTapZone.BACK) }
        val forward = (0 until 6).map { Tap(20 + it * 0.2, zone = ReaderTapZone.FORWARD) }
        assertFalse(feed(*(back + forward).toTypedArray()).contains(true))
    }

    @Test
    fun `an edge tap in the middle of a burst neither counts nor breaks it`() {
        // Two middle taps and an edge tap between them are still two.
        assertEquals(
            listOf(false, false, false),
            feed(Tap(10.0), Tap(10.3, x = 10.0, zone = ReaderTapZone.BACK), Tap(10.6)),
        )
        // And the third middle tap completes the burst the edge tap fell in.
        assertEquals(
            listOf(false, false, false, true),
            feed(Tap(10.0), Tap(10.3, x = 10.0, zone = ReaderTapZone.FORWARD), Tap(10.6), Tap(10.9)),
        )
    }

    /**
     * The edge tap's own place is nowhere near the burst. Counted as a tap it
     * would break it for being too far; looked at not at all, it cannot.
     */
    @Test
    fun `an edge tap far from the burst does not start it again`() {
        assertEquals(
            listOf(false, false, false, true),
            feed(Tap(10.0), Tap(10.2), Tap(10.4, x = 2.0, y = 2.0, zone = ReaderTapZone.BACK), Tap(10.6)),
        )
    }

    @Test
    fun `an edge tap does not hold the window open`() {
        assertEquals(
            listOf(false, false, false, false),
            feed(Tap(10.0), Tap(11.0), Tap(11.9, zone = ReaderTapZone.BACK), Tap(12.5)),
        )
    }

    // After a burst

    @Test
    fun `a burst is spent when it fires - the next needs three taps of its own`() {
        assertEquals(
            listOf(false, false, true, false, false, true),
            feed(Tap(10.0), Tap(10.2), Tap(10.4), Tap(10.6), Tap(10.8), Tap(11.0)),
        )
    }

    @Test
    fun `the limits are the design's - three taps, two seconds, 44 dp`() {
        assertEquals(3, FrustratedTapDetector.TAPS_NEEDED)
        assertEquals(2.0, FrustratedTapDetector.WINDOW, 0.0)
        assertEquals(44.0, FrustratedTapDetector.RADIUS, 0.0)
    }

    private companion object {
        const val SPOT_X = 200.0
        const val SPOT_Y = 400.0
    }
}
