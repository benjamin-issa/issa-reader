package com.benjaminissa.issareader.render

import com.benjaminissa.issareader.render.PageCurl.Corner
import com.benjaminissa.issareader.render.PageCurl.Point
import com.benjaminissa.issareader.render.PageTurn.Direction
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs
import kotlin.math.hypot

/**
 * Curl's geometry: the page as a sheet bound at its spine, one corner lifted
 * and folded over. Android's own — the iPhone's curl is UIKit's and has no
 * geometry of the app's to test — so each rule is checked against the page
 * itself: its area, its spine, and the mirror the flap must be.
 */
class PageCurlTest {
    /** A phone's page track, in dp: the reader's width and a page's height under the top bar. */
    private val w = 402.0
    private val h = 680.0

    private val steps = (0..40).map { it / 40.0 }
    private val inside = steps.filter { it > 0 && it < 1 }

    /** Lifts each corner can be given: none, a tap's, a finger's, a finger's far past the page, and the wrong way. */
    private fun lifts(corner: Corner): List<Double> {
        val away = if (corner == Corner.BOTTOM) -1.0 else 1.0
        return listOf(0.0, away * PageCurl.TAP_LIFT, away * 200.0, away * 5000.0, -away * 150.0)
    }

    private fun shape(p: Double, corner: Corner = Corner.BOTTOM, lift: Double = 0.0, direction: Direction = Direction.FORWARD) =
        PageCurl.shape(w, h, p, direction, corner, lift)

    private fun area(polygon: List<Point>): Double {
        var twice = 0.0
        for (i in polygon.indices) {
            val a = polygon[i]
            val b = polygon[(i + 1) % polygon.size]
            twice += a.x * b.y - b.x * a.y
        }
        return abs(twice) / 2
    }

    private fun distance(a: Point, b: Point) = hypot(a.x - b.x, a.y - b.y)

    private fun assertClose(message: String, expected: Point, actual: Point, within: Double = 1e-6) {
        assertTrue("$message: $actual, not $expected", distance(expected, actual) <= within)
    }

    /** [point] mirrored across the line through [a] and [b], worked out here rather than taken from the shape. */
    private fun mirrored(point: Point, a: Point, b: Point): Point {
        val length = distance(a, b)
        val dx = (b.x - a.x) / length
        val dy = (b.y - a.y) / length
        val vx = point.x - a.x
        val vy = point.y - a.y
        val along = vx * dx + vy * dy
        return Point(a.x + 2 * along * dx - vx, a.y + 2 * along * dy - vy)
    }

    /** Which side of the crease [point] is: positive where the page has turned, negative where it stays. */
    private fun side(fold: PageCurl.Fold, point: Point): Double =
        (point.x - fold.middle.x) * fold.normal.x + (point.y - fold.middle.y) * fold.normal.y

    private val pageCorners = listOf(Point(0.0, 0.0), Point(w, 0.0), Point(w, h), Point(0.0, h))

    @Test
    fun `at rest nothing is folded, whatever the finger's height, and the whole page stays`() {
        for (corner in Corner.entries) {
            for (lift in lifts(corner)) {
                val shape = shape(0.0, corner, lift)
                assertNull("$corner $lift", shape.fold)
                assertTrue(shape.turned.isEmpty())
                assertTrue(shape.flap.isEmpty())
                assertEquals(pageCorners.toSet(), shape.stay.toSet())
                assertEquals(w * h, area(shape.stay), 1e-6)
                assertEquals("the corner has not moved", shape.corner, shape.tip)
            }
        }
    }

    @Test
    fun `turned all the way, nothing of the page is left, and it lies beyond the spine`() {
        for (corner in Corner.entries) {
            for (lift in lifts(corner)) {
                val shape = shape(1.0, corner, lift)
                assertTrue("$corner $lift: ${shape.stay}", shape.stay.isEmpty())
                assertEquals(w * h, area(shape.turned), 1e-6)
                val fold = requireNotNull(shape.fold) { "turned all the way, the crease is the spine" }
                assertEquals("the crease is the spine", 0.0, fold.start.x, 1e-6)
                assertEquals(0.0, fold.end.x, 1e-6)
                assertTrue("the page lies flat beyond it: ${shape.flap}", shape.flap.all { it.x <= 1e-6 })
            }
        }
    }

    @Test
    fun `what stays and what has turned make up the page between them`() {
        for (corner in Corner.entries) {
            for (lift in lifts(corner)) {
                for (p in steps) {
                    val shape = shape(p, corner, lift)
                    assertEquals("$corner $lift at $p", w * h, area(shape.stay) + area(shape.turned), 1e-6 * w * h)
                }
            }
        }
    }

    /** The flap is the back of the turned part, lying where the fold puts it: the same area, and every corner of it the mirror of one. */
    @Test
    fun `the flap is the turned part reflected across the crease`() {
        for (corner in Corner.entries) {
            for (lift in lifts(corner)) {
                for (p in inside) {
                    val shape = shape(p, corner, lift)
                    val fold = requireNotNull(shape.fold) { "$corner $lift at $p" }
                    assertEquals(area(shape.turned), area(shape.flap), 1e-6 * w * h)
                    assertEquals(shape.turned.size, shape.flap.size)
                    for ((turned, flap) in shape.turned.zip(shape.flap)) {
                        assertClose("$corner $lift at $p", mirrored(turned, fold.start, fold.end), flap)
                        assertTrue("the flap lies over the part that stays", side(fold, flap) <= 1e-6)
                    }
                    assertClose("the corner lands on its tip", shape.tip, mirrored(shape.corner, fold.start, fold.end))
                    assertClose("and the matrix the drawing uses agrees", shape.tip, shape.reflection.map(shape.corner))
                    assertEquals("the flap reaches as far as the corner has come", distance(shape.corner, shape.tip) / 2, fold.depth, 1e-6)
                }
            }
        }
    }

    @Test
    fun `the page stays bound at its spine, however far the finger lifts`() {
        for (corner in Corner.entries) {
            for (lift in listOf(-100_000.0, -5000.0, 5000.0, 100_000.0)) {
                for (p in steps) {
                    val shape = shape(p, corner, lift)
                    val spineEnd = Point(0.0, if (corner == Corner.BOTTOM) h else 0.0)
                    assertTrue("$corner $lift at $p: ${shape.tip}", distance(shape.tip, spineEnd) <= w * (1 + 1e-9))
                    assertTrue("held to half the page's height", abs(shape.tip.y - spineEnd.y) <= h / 2 + 1e-9)
                    val fold = shape.fold ?: continue
                    if (p >= 1) continue
                    for (end in listOf(Point(0.0, 0.0), Point(0.0, h))) {
                        assertTrue("$corner $lift at $p: the spine's end $end has come away", side(fold, end) <= 1e-6 * w)
                    }
                }
            }
        }
    }

    /** A bottom corner pulled down, or a top one pushed up, would fold the page off itself. */
    @Test
    fun `only a lift away from the corner's own edge moves it`() {
        for (p in inside) {
            assertEquals(shape(p, Corner.BOTTOM, 0.0), shape(p, Corner.BOTTOM, 200.0))
            assertEquals(shape(p, Corner.TOP, 0.0), shape(p, Corner.TOP, -200.0))
        }
    }

    @Test
    fun `the crease moves one way as the page turns, keeping pace with the finger`() {
        for (corner in Corner.entries) {
            for (lift in lifts(corner)) {
                var turned = -1.0
                for (step in 0..400) {
                    val shape = shape(step / 400.0, corner, lift)
                    val now = area(shape.turned)
                    assertTrue("$corner $lift at ${step / 400.0}: $now after $turned", now >= turned - 1e-6)
                    turned = now
                }
            }
        }
        // With no lift it stands upright, as far from the page's edge as the
        // finger has come: a Slide's page edge, or a Cover's.
        for (p in inside) {
            val fold = requireNotNull(shape(p).fold) { "at $p" }
            assertEquals(w * (1 - p), fold.start.x, 1e-9)
            assertEquals(w * (1 - p), fold.end.x, 1e-9)
        }
    }

    /** The property that lets a finger catch a page mid-curl and carry it back without a jump. */
    @Test
    fun `going back at p is going forward at 1 − p`() {
        for (corner in Corner.entries) {
            for (lift in lifts(corner)) {
                for (p in steps) {
                    assertEquals(
                        "$corner $lift at $p",
                        shape(1 - p, corner, lift, Direction.FORWARD),
                        shape(p, corner, lift, Direction.BACKWARD),
                    )
                }
            }
        }
    }

    @Test
    fun `the top corner is the bottom one, upside down`() {
        fun flip(point: Point) = Point(point.x, h - point.y)
        fun assertSamePoints(message: String, expected: List<Point>, actual: List<Point>) {
            assertEquals(message, expected.size, actual.size)
            for (point in expected) {
                assertTrue("$message: $point is not in $actual", actual.any { distance(it, point) <= 1e-6 })
            }
        }
        for (lift in listOf(0.0, PageCurl.TAP_LIFT, 200.0, 5000.0)) {
            for (p in steps) {
                val top = shape(p, Corner.TOP, lift)
                val bottom = shape(p, Corner.BOTTOM, -lift)
                val message = "$lift at $p"
                assertSamePoints(message, bottom.stay.map(::flip), top.stay)
                assertSamePoints(message, bottom.turned.map(::flip), top.turned)
                assertSamePoints(message, bottom.flap.map(::flip), top.flap)
                assertClose(message, flip(bottom.tip), top.tip)
                assertEquals(message, bottom.fold == null, top.fold == null)
                assertEquals(message, bottom.fold?.depth ?: 0.0, top.fold?.depth ?: 0.0, 1e-9)
            }
        }
    }

    @Test
    fun `a finger in the top half lifts the top corner, and anywhere else the bottom one`() {
        assertEquals(Corner.TOP, Corner.of(startY = 10.0, height = h))
        assertEquals(Corner.TOP, Corner.of(startY = h / 2 - 1, height = h))
        assertEquals(Corner.BOTTOM, Corner.of(startY = h / 2, height = h))
        assertEquals(Corner.BOTTOM, Corner.of(startY = h - 10, height = h))
    }

    /** A tap, a key and TalkBack turn by the bottom corner, lifted a little: no finger says which or how far. */
    @Test
    fun `a turn no finger made lifts the bottom corner, gently`() {
        assertEquals(Corner.BOTTOM, PageCurl.Hold.TAP.corner)
        assertEquals(-PageCurl.TAP_LIFT, PageCurl.Hold.TAP.lift, 0.0)
        val middle = shape(0.5, PageCurl.Hold.TAP.corner, PageCurl.Hold.TAP.lift)
        assertEquals("the corner is lifted by the whole of it halfway", h - PageCurl.TAP_LIFT, middle.tip.y, 1e-9)
    }

    @Test
    fun `the corner takes up the finger's lift as it leaves rest and lets it go as it lands`() {
        assertEquals(0.0, PageCurl.liftShare(0.0), 0.0)
        assertEquals(0.0, PageCurl.liftShare(1.0), 1e-12)
        assertEquals(1.0, PageCurl.liftShare(0.5), 1e-12)
        for (p in steps) assertEquals("read the same from either end", PageCurl.liftShare(p), PageCurl.liftShare(1 - p), 1e-12)
        assertTrue("most of it soon after rest", PageCurl.liftShare(0.2) > 0.8)
    }

    @Test
    fun `the shading never appears or vanishes in a single step`() {
        assertEquals(0.0, shape(0.0).shading, 0.0)
        assertEquals(0.0, shape(1.0).shading, 1e-12)
        assertEquals(1.0, shape(0.5).shading, 0.0)
        var previous = 0.0
        for (step in 1..1000) {
            val now = shape(step / 1000.0, Corner.BOTTOM, -PageCurl.TAP_LIFT).shading
            assertTrue(abs(now - previous) < 0.011)
            previous = now
        }
    }

    @Test
    fun `a page with no size draws nothing`() {
        val shape = PageCurl.shape(0.0, h, 0.5, Direction.FORWARD, Corner.BOTTOM, 0.0)
        assertTrue(shape.stay.isEmpty() && shape.turned.isEmpty() && shape.flap.isEmpty())
        assertNull(shape.fold)
    }
}
