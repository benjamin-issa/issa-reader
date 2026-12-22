package com.benjaminissa.issareader.render

import com.benjaminissa.issareader.render.ChapterPull.Edge
import com.benjaminissa.issareader.render.ChapterPull.Phase
import com.benjaminissa.issareader.render.ChapterPull.Source
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * What pulling a chapter past its end comes to. Every way of not meaning it has
 * a case by name, because each of them, got wrong, changes the chapter under a
 * reader who was only scrolling. The cases of `ChapterPullTests.swift`.
 */
class ChapterPullTest {
    private val pull = ChapterPull()
    private val chapter = Source(chapter = 3, revision = 7)
    private val both = setOf(Edge.TOP, Edge.BOTTOM)

    /** A phone's page. */
    private val viewport = 700.0
    private val far = ChapterPull.threshold(viewport)

    private fun down(at: Double = 10.0, stillSince: Double? = 0.0, ends: Set<Edge> = setOf(Edge.BOTTOM)) =
        pull.began(at, stillSince, ends, chapter)

    @Test
    fun `pulled far enough, held and let go, it goes on`() {
        down()
        assertFalse(pull.moved(40.0, viewport, 10.1))
        assertEquals(Phase.Pulling(Edge.BOTTOM), pull.phase)
        assertTrue(pull.moved(far, viewport, 10.3))
        assertEquals(Phase.Armed(Edge.BOTTOM), pull.phase)
        assertEquals(Edge.BOTTOM, pull.ended(10.5, chapter))
        assertEquals("the next touch starts afresh", Phase.Idle, pull.phase)
    }

    @Test
    fun `pulled down from the top, it goes back`() {
        down(ends = setOf(Edge.TOP))
        assertTrue(pull.moved(-far, viewport, 10.3))
        assertEquals(Edge.TOP, pull.ended(10.5, chapter))
        assertTrue(Edge.BOTTOM.isForward && !Edge.TOP.isForward)
    }

    @Test
    fun `a chapter shorter than the screen can be pulled either way`() {
        down(ends = both)
        assertTrue(pull.moved(far, viewport, 10.2))
        assertEquals(Edge.BOTTOM, pull.ended(10.4, chapter))
        down(at = 20.0, stillSince = 11.0, ends = both)
        assertTrue(pull.moved(-far, viewport, 20.2))
        assertEquals(Edge.TOP, pull.ended(20.4, chapter))
    }

    @Test
    fun `let go too soon, it springs back`() {
        down()
        pull.moved(far - 1, viewport, 10.4)
        assertNull(pull.ended(10.6, chapter))
    }

    @Test
    fun `a finger that caught the page moving does not count`() {
        down(stillSince = null)
        assertFalse(pull.mayPull(Edge.BOTTOM))
        assertFalse(pull.moved(far * 2, viewport, 10.3))
        assertNull(pull.ended(10.6, chapter))
    }

    @Test
    fun `nor one that came down before the page had been still a moment, which is a second flick`() {
        down(at = 10.0, stillSince = 10.0 - ChapterPull.REST + 0.01)
        assertFalse(pull.moved(far * 2, viewport, 10.3))
        assertNull(pull.ended(10.6, chapter))
        down(at = 20.0, stillSince = 20.0 - ChapterPull.REST - 0.001)
        assertTrue(pull.moved(far, viewport, 20.3))
    }

    @Test
    fun `nor one that went down part way through and arrived at the end`() {
        down(ends = emptySet())
        assertFalse(pull.moved(far * 2, viewport, 10.3))
        assertEquals(Phase.Idle, pull.phase)
        assertNull(pull.ended(10.6, chapter))
    }

    @Test
    fun `nor one at the other end`() {
        down(ends = setOf(Edge.TOP))
        assertFalse(pull.moved(far * 2, viewport, 10.3))
        assertNull(pull.ended(10.6, chapter))
    }

    @Test
    fun `nor one pulling where the book has no more chapters`() {
        // The view names no end there: `ends` is what has a chapter past it.
        down(ends = emptySet())
        assertFalse(pull.mayPull(Edge.TOP) || pull.mayPull(Edge.BOTTOM))
        assertFalse(pull.moved(-far * 2, viewport, 10.3))
    }

    @Test
    fun `a flick past the line and off the screen does not count`() {
        down()
        assertTrue(pull.moved(far * 1.5, viewport, 10.05))
        assertNull(pull.ended(10.05 + ChapterPull.HOLD - 0.01, chapter))
    }

    @Test
    fun `eased back before letting go, it stays`() {
        down()
        assertTrue(pull.moved(far, viewport, 10.2))
        pull.moved(far * ChapterPull.EASED - 1, viewport, 10.5)
        assertEquals(Phase.Pulling(Edge.BOTTOM), pull.phase)
        assertNull(pull.ended(10.9, chapter))
    }

    @Test
    fun `one tap for each time it goes far enough, and none for a finger trembling there`() {
        down()
        assertTrue(pull.moved(far + 1, viewport, 10.2))
        assertFalse(pull.moved(far - 2, viewport, 10.3))
        assertFalse(pull.moved(far + 3, viewport, 10.4))
        assertEquals("still far enough all along", Phase.Armed(Edge.BOTTOM), pull.phase)
        pull.moved(far * 0.5, viewport, 10.5)
        assertTrue("and again, once it has been given up", pull.moved(far, viewport, 10.6))
        assertNull("which begins its moment again", pull.ended(10.65, chapter))
    }

    @Test
    fun `a touch taken away springs back, however far it was`() {
        down()
        pull.moved(far * 2, viewport, 10.2)
        pull.cancelled()
        assertEquals(Phase.Idle, pull.phase)
        assertNull(pull.ended(10.9, chapter))
        assertFalse("and cannot be taken up again", pull.moved(far * 2, viewport, 11.0))
    }

    @Test
    fun `another chapter under the finger, or the same one laid out again, is not the one that was pulled`() {
        for (now in listOf(chapter.copy(chapter = 4), chapter.copy(revision = 8))) {
            down()
            assertTrue(pull.moved(far, viewport, 10.2))
            assertNull(pull.ended(10.6, now))
        }
    }

    @Test
    fun `it is a share of a short screen, and no more than so far on a tall one`() {
        assertEquals(ChapterPull.DISTANCE, ChapterPull.threshold(900.0), 0.0)
        assertEquals(300 * ChapterPull.SHARE, ChapterPull.threshold(300.0), 0.0)
    }

    @Test
    fun `the page gives less the further it is drawn, and never as much as the finger`() {
        var last = 0.0
        var step = Double.MAX_VALUE
        for (pulled in 20..700 step 20) {
            val drawn = ChapterPull.drawn(pulled.toDouble(), viewport)
            assertTrue(drawn > last && drawn < pulled)
            assertTrue(drawn - last < step)
            step = drawn - last
            last = drawn
        }
        assertEquals(-ChapterPull.drawn(90.0, viewport), ChapterPull.drawn(-90.0, viewport), 0.0)
        assertEquals(0.0, ChapterPull.drawn(0.0, viewport), 0.0)
        assertEquals(0.0, ChapterPull.drawn(90.0, 0.0), 0.0)
        assertTrue("felt by the time it counts", ChapterPull.drawn(far, viewport) > 60)
    }
}
