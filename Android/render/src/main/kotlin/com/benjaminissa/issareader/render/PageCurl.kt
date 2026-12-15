package com.benjaminissa.issareader.render

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin

/**
 * Where a curling page is, at one moment of its turn: Curl, as Android draws
 * it.
 *
 * The iPhone's curl is UIKit's own (`UIPageViewController`'s `.pageCurl`,
 * `PageCurlView`), and Android has nothing like it, so the curl is drawn here.
 * The page is a flat sheet pinned along its spine, its left edge. One of its
 * free corners — the bottom one unless the finger went down in the top half
 * of the page — is taken across the page towards its mirror image beyond the
 * spine, and the page folds where it must for that corner to be where it is:
 * along the line every point of which is as far from where the corner was as
 * from where it is now. What lies past that line turns over and lands, face
 * down, on the part that stays. UIKit rolls the page round a cylinder instead;
 * the drawing shades this flat flap so that it reads as curved.
 *
 * Pure, and in the page's own coordinates — the origin at its top-left corner,
 * y growing down, in whatever unit the caller measures in — so every rule here
 * is tested without a screen. The drawing is `PageCurlLayer`'s.
 */
object PageCurl {
    /** Which free corner of the page is lifted. */
    enum class Corner {
        TOP,
        BOTTOM,
        ;

        companion object {
            /**
             * The corner nearer a finger that went down [startY] from the top
             * of a page [height] tall: the bottom one unless the touch began
             * in the top half, as a reader reaches for a book's corner.
             */
            fun of(startY: Double, height: Double): Corner = if (startY < height / 2) TOP else BOTTOM
        }
    }

    /** A point on the page. */
    data class Point(val x: Double, val y: Double)

    /**
     * An affine map of the plane, in Core Graphics' order:
     * `x′ = a·x + c·y + tx`, `y′ = b·x + d·y + ty`.
     */
    data class Affine(val a: Double, val b: Double, val c: Double, val d: Double, val tx: Double, val ty: Double) {
        fun map(point: Point): Point = Point(a * point.x + c * point.y + tx, b * point.x + d * point.y + ty)

        companion object {
            val IDENTITY = Affine(1.0, 0.0, 0.0, 1.0, 0.0, 0.0)

            /** The reflection across the line through [through] at right angles to the unit vector [normal]. */
            fun reflection(through: Point, normal: Point): Affine {
                val (nx, ny) = normal
                // p − 2((p − m)·n)n, written out: the linear part is I − 2nnᵀ
                // and the translation 2(m·n)n.
                val offset = 2 * (through.x * nx + through.y * ny)
                return Affine(
                    a = 1 - 2 * nx * nx, b = -2 * nx * ny,
                    c = -2 * nx * ny, d = 1 - 2 * ny * ny,
                    tx = offset * nx, ty = offset * ny,
                )
            }
        }
    }

    /**
     * How the page is being held: which corner, and how far the finger has
     * carried it up or down from its own edge, positive down.
     *
     * A turn no finger made — a tap, a key, TalkBack — holds it by [TAP]: the
     * bottom corner, gently lifted.
     */
    data class Hold(val corner: Corner, val lift: Double) {
        companion object {
            val TAP = Hold(Corner.BOTTOM, -TAP_LIFT)
        }
    }

    /**
     * The crease, where it crosses the page.
     *
     * @property start one end, on the page's edge.
     * @property end the other.
     * @property normal a unit vector at right angles to it, towards the part
     *   that has turned over.
     * @property depth how far the flap reaches from it: half the corner's
     *   travel, since the corner's tip lands as far beyond the crease as it
     *   started before it.
     */
    data class Fold(val start: Point, val end: Point, val normal: Point, val depth: Double) {
        val middle: Point get() = Point((start.x + end.x) / 2, (start.y + end.y) / 2)
    }

    /**
     * The page at one moment of its turn: three convex polygons, each listed
     * in order round its edge, any of them empty.
     *
     * @property stay the part of the curling page still lying where it was.
     * @property turned where the rest of it used to be, which now shows the
     *   page beneath.
     * @property flap the turned part as it now lies, face down over [stay]:
     *   [turned] mapped through [reflection].
     * @property reflection the mirror across the fold, which takes every point
     *   of the turned part to where it now lies.
     * @property fold the crease, or `null` while nothing has turned.
     * @property corner where the lifted corner started.
     * @property tip where it is now.
     * @property progress how far through the turn this page is, as a forward
     *   turn: what the shape was drawn for.
     */
    data class Shape(
        val stay: List<Point>,
        val turned: List<Point>,
        val flap: List<Point>,
        val reflection: Affine,
        val fold: Fold?,
        val corner: Point,
        val tip: Point,
        val progress: Double,
    ) {
        /**
         * How strongly the shading is drawn, 0 to 1: faded over the first and
         * last tenth of the turn, so no shadow appears or vanishes in a single
         * frame as the page leaves rest or comes to it — Cover's rule.
         */
        val shading: Double get() = min(1.0, min(progress, 1 - progress) / SHADING_FADE).coerceAtLeast(0.0)
    }

    /**
     * Where the page is, [progress] of the way through a turn.
     *
     * Going forward, the page on screen is the one that curls, from rest at 0
     * to turned right over at 1. Going back, the page arriving is the one
     * that curls, uncurling onto the page on screen; a backward turn at `p` is
     * drawn exactly as a forward one at `1 − p`, as [PageTurn.placement] has
     * every style drawn, which is what lets a finger catch a page mid-turn and
     * carry it back without a jump.
     *
     * The corner moves from where it is towards its mirror image beyond the
     * spine, twice as far as the crease, which travels with the finger as a
     * Slide's or a Cover's page edge does. Its height follows the finger's
     * [lift], eased in as the page leaves rest and out as it reaches the other
     * side ([liftShare]): a lift with nothing turned would be a fold with no
     * turn, and a page fully turned has to lie flat beyond the spine, or the
     * last frame would differ from the page at rest. The corner is held no
     * further from the spine than the page is wide, since the spine is where
     * the page is bound.
     *
     * @param width the page's width; [height] likewise.
     * @param progress 0 at rest to 1 turned; held inside that range, where a
     *   released page's spring may overshoot it.
     * @param corner the corner lifted.
     * @param lift how far the finger has carried the corner, positive down.
     *   Only away from its own edge counts — up for the bottom corner, down
     *   for the top one — and at most half the page's height.
     */
    fun shape(
        width: Double,
        height: Double,
        progress: Double,
        direction: PageTurn.Direction,
        corner: Corner,
        lift: Double,
    ): Shape {
        val p = (if (direction == PageTurn.Direction.FORWARD) progress else 1 - progress).coerceIn(0.0, 1.0)
        val edgeY = if (corner == Corner.BOTTOM) height else 0.0
        val c = Point(width, edgeY)
        if (!(width > 0) || !(height > 0)) {
            return Shape(emptyList(), emptyList(), emptyList(), Affine.IDENTITY, null, c, c, p)
        }
        val away = if (corner == Corner.BOTTOM) min(lift, 0.0) else max(lift, 0.0)
        val held = away.coerceIn(-height / 2, height / 2)
        var tip = Point(width - 2 * width * p, edgeY + held * liftShare(p))
        // Pinned at the spine: no point of the page can be further from the
        // spine's end on the corner's edge than the page is wide.
        val spine = Point(0.0, edgeY)
        val reach = hypot(tip.x - spine.x, tip.y - spine.y)
        if (reach > width) tip = Point(spine.x + (tip.x - spine.x) * width / reach, spine.y + (tip.y - spine.y) * width / reach)

        val page = listOf(Point(0.0, 0.0), Point(width, 0.0), Point(width, height), Point(0.0, height))
        val travel = hypot(c.x - tip.x, c.y - tip.y)
        if (travel <= EPSILON * max(width, height)) {
            return Shape(page, emptyList(), emptyList(), Affine.IDENTITY, null, c, tip, p)
        }
        val normal = Point((c.x - tip.x) / travel, (c.y - tip.y) / travel)
        val middle = Point((c.x + tip.x) / 2, (c.y + tip.y) / 2)
        val scale = max(width, height)
        fun side(point: Point) = (point.x - middle.x) * normal.x + (point.y - middle.y) * normal.y
        val stay = clip(page, scale) { -side(it) }
        val turned = clip(page, scale) { side(it) }
        val reflection = Affine.reflection(middle, normal)
        val flap = turned.map(reflection::map)
        val onFold = turned.filter { abs(side(it)) <= EPSILON * scale }
        val fold = if (onFold.size >= 2) {
            // The two furthest apart, should a corner of the page lie on the crease too.
            var best = onFold[0] to onFold[1]
            for (i in onFold.indices) for (j in i + 1 until onFold.size) {
                if (distance(onFold[i], onFold[j]) > distance(best.first, best.second)) best = onFold[i] to onFold[j]
            }
            Fold(best.first, best.second, normal, travel / 2)
        } else {
            null
        }
        return Shape(stay, turned, flap, reflection, fold, c, tip, p)
    }

    /**
     * How much of the finger's lift the corner takes at [progress]: none at
     * rest and none turned over, all of it halfway, and most of it soon after
     * the page leaves rest — `1 − (1 − sin πp)²`, which rises twice as fast as
     * a sine from either end and is the same read from either end, so a
     * backward turn at `p` is still a forward one at `1 − p`.
     */
    fun liftShare(progress: Double): Double {
        val p = progress.coerceIn(0.0, 1.0)
        val under = 1 - sin(PI * p)
        return (1 - under * under).coerceIn(0.0, 1.0)
    }

    /**
     * The part of the convex [polygon] where [keep] is not negative: one pass
     * of Sutherland–Hodgman's clipping, which is all a page's four corners
     * cut by one straight line need. Empty when nothing of any area is left.
     */
    private fun clip(polygon: List<Point>, scale: Double, keep: (Point) -> Double): List<Point> {
        val out = mutableListOf<Point>()
        fun add(point: Point) {
            val last = out.lastOrNull()
            if (last == null || distance(last, point) > EPSILON * scale) out.add(point)
        }
        for (i in polygon.indices) {
            val from = polygon[(i + polygon.size - 1) % polygon.size]
            val to = polygon[i]
            val a = keep(from)
            val b = keep(to)
            if ((a < 0) != (b < 0)) {
                val t = a / (a - b)
                add(Point(from.x + t * (to.x - from.x), from.y + t * (to.y - from.y)))
            }
            if (b >= 0) add(to)
        }
        if (out.size >= 2 && distance(out.first(), out.last()) <= EPSILON * scale) out.removeAt(out.size - 1)
        if (out.size < 3 || area(out) <= EPSILON * scale * scale) return emptyList()
        return out
    }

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

    /** Small enough, against the page's size, to be no distance at all. */
    private const val EPSILON = 1e-9

    // The drawing's numbers. In layout units (dp) where they are lengths.

    /** How far a tap's turn lifts the bottom corner, at the middle of the turn: enough to read as a hand turning it. */
    const val TAP_LIFT = 48.0

    /** The fraction of the turn at each end over which the shading fades in or out. */
    const val SHADING_FADE = 0.1

    /**
     * The shadow the lifted page casts on the page beneath, darkest along the
     * crease: as dark as Cover's edge, and as wide.
     */
    const val FOLD_SHADOW_OPACITY = PageTurn.SHADOW_OPACITY
    const val FOLD_SHADOW_WIDTH = PageTurn.SHADOW_WIDTH

    /**
     * The paper colour laid over the back of the page, which lets the ink on
     * its front show through faintly, as it does through paper: what the
     * iPhone's curl could only get by private API, and went without.
     */
    const val BACK_WASH = 0.86

    /** The light along the flap's crest, where a curled page catches it. */
    const val CREST_LIGHT = 0.16

    /** The shade at the flap's far edge, where the page lies back down. */
    const val EDGE_SHADE = 0.1

    /** Where across the flap, from the crease to its far edge, the light has gone and the shade begins. */
    const val CREST_REACH = 0.45

    /** The faint shadow the flap's free edges cast on the page under them. */
    const val FLAP_SHADOW_OPACITY = 0.12
    const val FLAP_SHADOW_WIDTH = 4.0
}
