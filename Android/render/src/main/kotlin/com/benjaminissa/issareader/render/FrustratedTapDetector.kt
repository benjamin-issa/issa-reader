package com.benjaminissa.issareader.render

import kotlin.math.hypot

/**
 * Notices a reader tapping the same spot of the page over and over.
 *
 * In an ebook with no narration the double tap that plays a sentence is not
 * waited for, so a reader trying it sees two single taps show and hide the
 * controls, tries again, and has no way to learn that the book's read-along is
 * a download away. Three taps in two seconds, each within a finger's width of
 * the first, is that reader; this says so, and the reader's tip answers.
 *
 * It is fed from the single-tap handler the page already has and adds no
 * recogniser of its own, so a page turn is exactly as quick as it was.
 *
 * The clock is handed in, so the two limits can be tested at their edges.
 * Swift's is a struct that mutates in place; this is a class holding its own
 * burst, with the same rule.
 */
class FrustratedTapDetector {
    private class Tap(val time: Double, val x: Double, val y: Double)

    /** The burst so far, oldest first. */
    private val taps = ArrayDeque<Tap>()

    /**
     * Takes one single tap, and says whether it completes a burst.
     *
     * A tap on a page-turn edge is not looked at: it turned the page, which
     * is a reader reading. It neither counts nor breaks a burst going on in
     * the middle of the page.
     *
     * A tap too late or too far to belong to the burst so far starts a new
     * one from the oldest tap it can still belong to, so a slow first tap
     * does not cost the three quick ones after it.
     *
     * @param x where the tap landed, in any one coordinate space, in the
     *   reader's layout units ([RADIUS] is in them).
     * @param time when, in seconds on any one clock.
     * @param zone what that part of the page does ([ReaderTapZone]).
     * @return true on the tap that completes a burst, which is then
     *   forgotten: the next burst needs three taps of its own.
     */
    fun tap(x: Double, y: Double, time: Double, zone: ReaderTapZone): Boolean {
        if (zone != ReaderTapZone.MIDDLE) return false
        taps.addLast(Tap(time, x, y))
        while (taps.isNotEmpty() && !holdsTogether(taps.first())) taps.removeFirst()
        if (taps.size < TAPS_NEEDED) return false
        taps.clear()
        return true
    }

    /** Whether every tap held is within the window and the radius of [first]. */
    private fun holdsTogether(first: Tap): Boolean = taps.all { tap ->
        val elapsed = tap.time - first.time
        val distance = hypot(tap.x - first.x, tap.y - first.y)
        elapsed >= 0 && elapsed <= WINDOW && distance <= RADIUS
    }

    companion object {
        /** How many taps make a burst. */
        const val TAPS_NEEDED = 3

        /** The longest a burst may take, first tap to last, in seconds. */
        const val WINDOW = 2.0

        /**
         * How far from the burst's first tap each of the others may land, in
         * layout units (points on the Swift side, density independent pixels
         * here): the size of the smallest thing a finger is asked to hit.
         */
        const val RADIUS = 44.0
    }
}
