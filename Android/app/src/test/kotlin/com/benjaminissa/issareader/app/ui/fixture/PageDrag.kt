package com.benjaminissa.issareader.app.ui.fixture

import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.junit4.ComposeContentTestRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import kotlin.math.abs
import kotlin.math.min

/**
 * Drags a settings page as a hand does, for a picture of something further
 * down it: the iPhone sweep's `reveal` and `bringToTop`.
 *
 * By touch, and not by the list's own scroll action, which moves the rows and
 * leaves the large title standing over them: a page a reader has dragged has
 * its title folded into the bar, and that is the page the pictures show.
 *
 * Slow drags with a hold before the finger lifts, so no momentum carries the
 * page on, each no longer than the distance left.
 *
 * @param listTag the page's list (`SettingsPage`'s `listTag`).
 * @param settle waits for the page to come to rest after a drag.
 */
class PageDrag(
    private val compose: ComposeContentTestRule,
    private val listTag: String,
    private val settle: () -> Unit = { compose.waitForIdle() },
) {
    private val list get() = compose.onNodeWithTag(listTag)

    /**
     * Where the node [matcher] finds begins and ends down the screen, or null
     * while it is not composed. As it is laid out, not as it is clipped: a
     * row half under the page's foot ends below the foot.
     */
    private fun span(matcher: SemanticsMatcher): ClosedFloatingPointRange<Float>? {
        val found = compose.onAllNodes(matcher, useUnmergedTree = true).fetchSemanticsNodes().firstOrNull() ?: return null
        return found.positionInRoot.y..found.positionInRoot.y + found.size.height
    }

    /** How far [dp] is on this screen, in pixels. */
    private fun px(dp: Dp): Float = dp.value * compose.density.density

    private val viewport get() = list.fetchSemanticsNode().boundsInRoot

    /**
     * Moves the page up by [distance] pixels — down, when it is negative.
     * The first of it is spent telling a drag from a tap and moves nothing;
     * whoever calls this looks at where the page came to rest and drags again.
     */
    private fun drag(distance: Float) {
        list.performTouchInput {
            val towards = if (distance > 0) -1f else 1f
            down(Offset(centerX, if (distance > 0) height * 0.8f else height * 0.2f))
            moveBy(Offset(0f, towards * viewConfiguration.touchSlop))
            repeat(STEPS) { moveBy(Offset(0f, -distance / STEPS)) }
            // Held where it stopped: a finger lifted while still moving flings.
            advanceEventTime(HOLD)
            move()
            advanceEventTime(HOLD)
            up()
        }
        settle()
    }

    /**
     * Drags until the node [matcher] finds is just under the title bar, with
     * everything after it below: far enough to be composed first, if it is
     * not yet, then to its place. Stops where the page will go no further.
     */
    fun bringToTop(matcher: SemanticsMatcher) {
        var last: Float? = null
        repeat(DRAGS) {
            val reach = viewport.height * REACH
            val found = span(matcher)
            if (found == null) {
                drag(reach)
                return@repeat
            }
            val distance = found.start - (viewport.top + px(COLLAPSED_BAR + GAP))
            if (abs(distance) <= px(1.dp) || last == found.start) return
            last = found.start
            drag(if (distance > 0) min(distance, reach) else -min(-distance, reach))
        }
    }

    /**
     * Drags until the whole of the node [matcher] finds is on screen, coming
     * up from below: it stops with the node's last line clear of the page's
     * foot, and what leads up to it above.
     *
     * @param foot what stands over the page's foot — the tab bar, the mini
     *   player — which a node under it is not yet clear of.
     */
    fun bringIntoView(matcher: SemanticsMatcher, foot: Dp = 0.dp) {
        var last: Float? = null
        repeat(DRAGS) {
            val reach = viewport.height * REACH
            val found = span(matcher)
            if (found == null) {
                drag(reach)
                return@repeat
            }
            val distance = found.endInclusive - (viewport.bottom - px(foot + GAP))
            if (distance <= px(1.dp) || last == found.endInclusive) return
            last = found.endInclusive
            drag(min(distance, reach))
        }
    }

    /** Whether the whole of the node [matcher] finds is on screen, above [foot]. */
    fun isInView(matcher: SemanticsMatcher, foot: Dp = 0.dp): Boolean {
        val found = span(matcher) ?: return false
        return found.start >= viewport.top + px(COLLAPSED_BAR) && found.endInclusive <= viewport.bottom - px(foot)
    }

    private companion object {
        /** The inline bar a page's large title folds into (`LargeTitleBar`'s collapsed height). */
        val COLLAPSED_BAR = 56.dp

        /** The air left between the bar, or the foot, and what was brought to it. */
        val GAP = 8.dp

        /** How much of the page's height one drag covers at most. */
        const val REACH = 0.5f
        const val STEPS = 10
        const val HOLD = 200L
        const val DRAGS = 24
    }
}
