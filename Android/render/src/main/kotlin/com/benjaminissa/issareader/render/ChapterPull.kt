package com.benjaminissa.issareader.render

import kotlin.math.abs
import kotlin.math.min

/**
 * Pulling a chapter that scrolls past its end, to go on to the next, or past
 * its start, to go back.
 *
 * The rules and nothing else: the view says what the finger did and when, and
 * is told what that comes to. They are strict on purpose. A reader who flings
 * down a long chapter meets its end without having asked for the next, and a
 * chapter that changed under them has lost their place. So it counts only when
 * the finger went down on a page already at rest at that end, drew it past the
 * end as far as it takes, held it there, and was lifted.
 *
 * `ChapterPull.swift` in `IssaRender` is the same table of rules. Distances
 * there are how far the page is drawn past its end, which the scroll view has
 * already made less than the finger's travel; here they are the finger's
 * travel itself, because the resistance is ours to draw ([drawn]).
 *
 * Times are in seconds on any one clock, distances in dp.
 */
class ChapterPull {
    enum class Edge {
        /** The start of the chapter, for the one before it. */
        TOP,

        /** The end of it, for the one after. */
        BOTTOM,
        ;

        val isForward: Boolean get() = this == BOTTOM
    }

    /** Which chapter is on screen, and which layout of it. A pull belongs to the one it began on. */
    data class Source(val chapter: Int, val revision: Int)

    sealed interface Phase {
        data object Idle : Phase

        /** Past an end and not far enough. */
        data class Pulling(val edge: Edge) : Phase

        /** Far enough: letting go now changes the chapter. */
        data class Armed(val edge: Edge) : Phase
    }

    var phase: Phase = Phase.Idle
        private set

    /** The ends this touch may pull past. Empty for one that may not at all. */
    private var ends: Set<Edge> = emptySet()
    private var source: Source? = null
    private var armedAt: Double? = null

    /** Whether the touch may pull past an end at all: what the view asks before it takes any travel for it. */
    fun mayPull(edge: Edge): Boolean = edge in ends

    /**
     * A finger went down.
     *
     * @param stillSince when the page last moved, or null while it is moving.
     * @param ends the ends of the chapter it is at that have a chapter past
     *   them. Both, for a chapter shorter than the screen.
     * @param source the chapter on screen.
     */
    fun began(at: Double, stillSince: Double?, ends: Set<Edge>, source: Source) {
        phase = Phase.Idle
        armedAt = null
        this.source = source
        this.ends = if (stillSince != null && at - stillSince >= REST) ends else emptySet()
    }

    /**
     * The page moved under the finger.
     *
     * @param pulled how far past an end the finger has drawn it: past the last
     *   line, positive; before the first, negative.
     * @return true the moment it has gone far enough: one tap of the haptic
     *   for each time it does.
     */
    fun moved(pulled: Double, viewport: Double, at: Double): Boolean {
        val edge = if (pulled < 0) Edge.TOP else Edge.BOTTOM
        val distance = abs(pulled)
        if (distance <= 0 || edge !in ends) {
            phase = Phase.Idle
            armedAt = null
            return false
        }
        val threshold = threshold(viewport)
        if (phase == Phase.Armed(edge)) {
            if (distance < threshold * EASED) {
                phase = Phase.Pulling(edge)
                armedAt = null
            }
            return false
        }
        if (distance < threshold) {
            phase = Phase.Pulling(edge)
            return false
        }
        phase = Phase.Armed(edge)
        armedAt = at
        return true
    }

    /**
     * The finger lifted.
     *
     * @param source the chapter on screen now. Another one, or the same one
     *   laid out again, is not the one that was pulled.
     * @return the end to go past, or null to spring back.
     */
    fun ended(at: Double, source: Source): Edge? {
        val armed = phase as? Phase.Armed
        val since = armedAt
        val same = source == this.source
        cancelled()
        return armed?.edge?.takeIf { same && since != null && at - since >= HOLD }
    }

    /**
     * The touch was taken away, a second finger came down, or the page was
     * laid out again: whatever was being pulled springs back.
     */
    fun cancelled() {
        phase = Phase.Idle
        ends = emptySet()
        source = null
        armedAt = null
    }

    companion object {
        /** How long the page has to have been still before the finger goes down. */
        const val REST = 0.3

        /**
         * How long a pull has to have been far enough when the finger lifts. A
         * flick crosses the line and is gone again inside this.
         */
        const val HOLD = 0.12

        /** How far the finger travels past the end before it counts, on a screen tall enough for it. */
        const val DISTANCE = 160.0

        /** And as a share of the screen, on one that is not. */
        const val SHARE = 0.30

        /**
         * How much of that the finger has to ease back under before it no
         * longer counts, so one trembling on the line is not a tap for every
         * tremble.
         */
        const val EASED = 0.8

        /** How far past the end counts, on a screen this tall. */
        fun threshold(viewport: Double): Double = min(DISTANCE, viewport * SHARE)

        /**
         * How far the page is drawn past its end for a finger that has
         * travelled this far: about half at first, and less and less of each
         * step after, so the page is felt to resist. Half the screen is the
         * furthest it ever comes, for a finger that never stopped.
         */
        fun drawn(pulled: Double, viewport: Double): Double {
            if (viewport <= 0) return 0.0
            val distance = abs(pulled)
            val shown = (1 - 1 / (distance * RESISTANCE / viewport + 1)) * viewport * FURTHEST
            return if (pulled < 0) -shown else shown
        }

        private const val RESISTANCE = 1.1
        private const val FURTHEST = 0.5
    }
}
