package com.benjaminissa.issareader.app.ui.reader

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animate
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.gestures.ScrollableState
import androidx.compose.foundation.gestures.animateScrollBy
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.MotionDurationScale
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.unit.Velocity
import com.benjaminissa.issareader.app.reader.PageSnapshot
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.app.reader.hasChapter
import com.benjaminissa.issareader.app.reader.isChapterPending
import com.benjaminissa.issareader.app.reader.scrollBy
import com.benjaminissa.issareader.app.reader.scrollSettled
import com.benjaminissa.issareader.app.reader.topOfNextScreen
import com.benjaminissa.issareader.render.ChapterPull
import com.benjaminissa.issareader.render.ScrollTile
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlin.math.abs
import kotlin.math.roundToInt

/**
 * A chapter that scrolls, under a finger: what moves it, what pulling it past
 * an end comes to, and one chapter leaving as the next arrives.
 *
 * Where it stands is the model's (`ReaderModel.scroll`), so that the screen and
 * the saved place can never disagree; this only asks it to move. The rules of
 * the pull are [ChapterPull]'s; this says what the finger did, and when.
 *
 * @param now the clock everything here goes by, in seconds.
 */
@Stable
internal class ScrollingPage(
    private val model: ReaderModel,
    private val scope: CoroutineScope,
    private val now: () -> Double = clock,
) {
    /** Pixels to a dp, which is what the pull is measured in. */
    var density = 1f

    /** Whether the reader has asked for less motion: one chapter then fades into the next. */
    var reduceMotion = false

    /** The one tap of the haptic, as a pull comes to count. */
    var haptic: () -> Unit = {}

    /** Told once a chapter has been turned to, for whoever cannot see that it has. */
    var arrived: () -> Unit = {}

    // Scrolling.

    /** When the page last moved for any reason. A finger that comes down just after is still scrolling. */
    private var lastMoved = now()

    private val mover = ScrollableState { delta ->
        val moved = model.scrollBy(delta.toDouble()).toFloat()
        if (moved != 0f) {
            lastMoved = now()
            // They have gone back to reading here, and the chapter they asked
            // for is not to come in under their finger. Only for the chapter
            // moving: pulling again at the same end moves nothing.
            if (waitingFor != null) turning?.cancel()
        }
        moved
    }

    /** What a finger, a wheel and a fling move the chapter by. */
    val state: ScrollableState = object : ScrollableState by mover {
        override val canScrollForward: Boolean get() = !model.scroll.extent.isAtEnd(model.scroll.top)
        override val canScrollBackward: Boolean get() = model.scroll.top > 0
    }

    /** The page began to move, or came to rest, under a finger or by itself. */
    fun scrolling(isInProgress: Boolean) {
        if (isInProgress) {
            model.scroll.isMoving = true
            return
        }
        lastMoved = now()
        // Stopped, but still held: it may go on from here.
        if (finger == Finger.DOWN) restsUnderFinger = true else comeToRest()
    }

    private fun comeToRest() {
        restsUnderFinger = false
        model.scroll.isMoving = false
        model.scrollSettled()
    }

    /** Whether the page has stopped under a finger that is still down. */
    private var restsUnderFinger = false

    /** The chapter was put somewhere, or laid out again: whatever was being pulled is not there any more. */
    fun chapterMoved() {
        lastMoved = now()
        if (busy) return
        pull.cancelled()
        phase = pull.phase
        springing?.cancel()
        pulled = 0.0
    }

    /**
     * A screen on, or back: Page Down, Space, and TalkBack's scroll. It stops at
     * either end, where nothing but the reader asking for the next chapter
     * goes on.
     *
     * @param carriesNarration whether a playing voice moves with the page: for a
     *   screen reader, to whom the page is the scrubber.
     */
    fun step(forward: Boolean, carriesNarration: Boolean = false, onArrived: (() -> Unit)? = null): Boolean {
        val target = model.topOfNextScreen(forward) ?: return false
        scope.launch {
            val wasPlaying = model.isPlaying
            state.animateScrollBy((target - model.scroll.top).toFloat(), tween(STEP_MILLIS, easing = FastOutSlowInEasing))
            // The rest of a pixel the animation's own arithmetic left.
            model.scrollBy(target - model.scroll.top)
            if (carriesNarration && wasPlaying) model.narrationTargetOnVisiblePage()?.let { model.carryNarration(it) }
            onArrived?.invoke()
        }
        return true
    }

    // The finger.

    private enum class Finger { NONE, DOWN, LIFTED, TAKEN }

    private var finger = Finger.NONE
    private val pull = ChapterPull()

    /** How far past an end the finger has drawn the page, in pixels: past the last line, positive. */
    private var pulled by mutableDoubleStateOf(0.0)
    private var springing: Job? = null

    /** Whether a point of the page area, in dp, is past the chapter's last line: on the footer, or on nothing. */
    fun isPastTheEnd(y: Float): Boolean = model.scroll.drawnTop + y * density > (model.scroll.content?.contentHeight ?: 0.0)

    /** The view is going. The voice is no longer kept from a page nobody holds, nor sent to one by degrees. */
    fun leave() {
        finger = Finger.NONE
        model.scroll.isMoving = false
        model.scroll.glides = false
        model.scroll.glide = 0.0
    }

    /** What letting go now would do. */
    var phase: ChapterPull.Phase by mutableStateOf(ChapterPull.Phase.Idle)
        private set

    /** How far the page is drawn past its end, in pixels: up from its place, positive. */
    val drawnPull: Double get() = ChapterPull.drawn(pulled / density, viewport / density) * density
    /** The same, as the finger went, in dp. */
    val pulledDp: Double get() = pulled / density
    private val viewport: Double get() = model.scroll.extent.viewport

    /** Whether this touch came down on a page that was moving, which it has stopped: all it does. */
    var stoppedThePage = false
        private set
    private var touchedAt = Double.NEGATIVE_INFINITY

    private val source: ChapterPull.Source get() = ChapterPull.Source(model.chapterIndex, model.layoutRevision)

    /**
     * A finger is about to be on the page. Asked before the scroll hears of
     * it, which is what stops a page that is moving: the words hear last, and
     * may find it already still.
     */
    fun aboutToBeTouched() {
        wasMoving = state.isScrollInProgress || springing?.isActive == true || busy
    }

    private var wasMoving = false

    fun touchBegan(isMouse: Boolean) {
        val at = now()
        val moving = wasMoving || state.isScrollInProgress || busy
        wasMoving = false
        // And the second of two quick taps, the first of which stopped it.
        stoppedThePage = moving || (stoppedThePage && at - touchedAt < DOUBLE_TAP_SECONDS)
        touchedAt = at
        finger = Finger.DOWN
        model.scroll.isMoving = true
        val top = model.scroll.top
        val extent = model.scroll.extent
        val ends = buildSet {
            // A mouse scrolls by its wheel, which is never holding the page.
            // And behind an open note the page is there to be looked at.
            if (isMouse || model.links.note != null) return@buildSet
            if (extent.isAtStart(top) && model.hasChapter(forward = false)) add(ChapterPull.Edge.TOP)
            if (extent.isAtEnd(top) && model.hasChapter(forward = true)) add(ChapterPull.Edge.BOTTOM)
        }
        pull.began(at, stillSince = if (moving) null else lastMoved, ends, source)
    }

    /** A second finger is not a pull. */
    fun secondFinger() {
        pull.cancelled()
        if (pulled != 0.0) springBack()
    }

    /** @param moved whether the touch was ever a drag. One that was not leaves nothing for a wheel to pull by. */
    fun lifted(moved: Boolean) {
        finger = Finger.LIFTED
        if (!moved && pulled == 0.0) pull.cancelled()
        letGo()
    }

    private fun letGo() {
        if (state.isScrollInProgress) return
        if (restsUnderFinger) comeToRest() else model.scroll.isMoving = false
    }

    /**
     * The system took the touch away, for its own gesture or a call. That
     * reaches the scroll as a lift at no speed, which is also how a finger that
     * held the page still and let go looks; so it is noted here, first.
     */
    fun taken() {
        finger = Finger.TAKEN
        pull.cancelled()
        if (pulled != 0.0) springBack()
        letGo()
    }

    /**
     * What is left of a finger's travel once the chapter is at its end, taken
     * for the pull. Only for a touch that may pull: everything else, which is
     * nearly every scroll there is, goes on to the system's own bounce.
     */
    val connection = object : NestedScrollConnection {
        override fun onPreScroll(available: Offset, source: NestedScrollSource): Offset {
            // Down the chapter is the finger moving up.
            val delta = -available.y.toDouble()
            if (source != NestedScrollSource.UserInput || pulled == 0.0 || delta * pulled >= 0 || busy) return Offset.Zero
            // Easing back is the pull's until there is none left.
            val eased = if (abs(delta) >= abs(pulled)) 0.0 else pulled + delta
            val used = eased - pulled
            pullTo(eased)
            return Offset(0f, -used.toFloat())
        }

        override fun onPostScroll(consumed: Offset, available: Offset, source: NestedScrollSource): Offset {
            val delta = -available.y.toDouble()
            if (source != NestedScrollSource.UserInput || delta == 0.0 || busy) return Offset.Zero
            if (!pull.mayPull(if (delta > 0) ChapterPull.Edge.BOTTOM else ChapterPull.Edge.TOP)) return Offset.Zero
            pullTo(pulled + delta)
            return Offset(0f, available.y)
        }

        override suspend fun onPreFling(available: Velocity): Velocity {
            if (pulled == 0.0) {
                pull.cancelled()
                phase = pull.phase
                return Velocity.Zero
            }
            val edge = if (finger == Finger.LIFTED) pull.ended(now(), this@ScrollingPage.source) else null
            pull.cancelled()
            if (edge != null) goOn(edge.isForward) else springBack()
            // Whatever the finger was doing, it was doing it to the pull.
            return available
        }
    }

    private fun pullTo(distance: Double) {
        pulled = distance
        val counts = pull.moved(distance / density, viewport / density, now())
        phase = pull.phase
        if (counts) haptic()
    }

    private fun springBack() {
        phase = ChapterPull.Phase.Idle
        springing?.cancel()
        springing = scope.launch {
            animate(pulled.toFloat(), 0f, animationSpec = spring(stiffness = Spring.StiffnessMediumLow)) { value, _ -> pulled = value.toDouble() }
            pulled = 0.0
            lastMoved = now()
        }
    }

    // One chapter to the next.

    /** A chapter on its way off the screen: what was on it, where it stood, and which way it goes. */
    class Leaving(val pieces: List<Pair<ScrollTile, PageSnapshot>>, val top: Int, val pull: Int, val forward: Boolean)

    var leaving: Leaving? by mutableStateOf(null)
        private set

    /** How much of the way the next chapter has come. */
    private val coming = Animatable(1f)

    /** Which end is held while the chapter past it is still being made ready. Nothing in it is true for a pull alone. */
    var waitingFor: ChapterPull.Edge? by mutableStateOf(null)
        private set

    /** Whether one chapter is giving way to another, and a touch has nothing to hold. */
    private var busy = false

    /** Whether it is a pull or the button that is bringing the next chapter, with an animation to keep clear of. */
    val isTurning: Boolean get() = busy

    /** The turn under way, which a scroll calls off while it is only waiting. */
    private var turning: Job? = null

    /**
     * The next chapter, or the one before: a pull let go, the footer's button,
     * and a screen reader's action. Never a page turn, and never asked for by
     * anything that only scrolls.
     */
    fun goOn(forward: Boolean) {
        if (busy || !model.hasChapter(forward)) return
        busy = true
        springing?.cancel()
        // Read here and not in the task: the voice may be about to load the
        // next chapter itself, and this would then go one further.
        val from = source
        // One that nothing has prepared yet, or this would find nothing to wait for.
        model.prefetchNeighbours()
        turning = scope.launch {
            var turned = false
            try {
                if (model.isChapterPending(forward)) {
                    waitingFor = if (forward) ChapterPull.Edge.BOTTOM else ChapterPull.Edge.TOP
                    model.neighbourSettled(forward)
                }
                val left = snapshotLeaving(forward)
                // Not for a chapter that was turned, folded or set again
                // meanwhile: it is not the one that was pulled.
                turned = source == from && model.turnChapter(forward)
                waitingFor = null
                if (turned) {
                    // In the one frame: the old chapter where it was, and the new one still out of sight.
                    coming.snapTo(0f)
                    leaving = left
                    pulled = 0.0
                    phase = ChapterPull.Phase.Idle
                    arrived()
                    arrive()
                }
            } finally {
                leaving = null
                waitingFor = null
                busy = false
                lastMoved = now()
                // Nothing that way would open, and the reader has been told; or
                // something else has moved them since.
                if (!turned) springBack()
            }
        }
    }

    private suspend fun arrive() {
        if (reduceMotion) {
            // A fade is what is left of the motion for a reader who has turned
            // it off, and the system's scale for them is nothing at all.
            withContext(FullLength) { coming.animateTo(1f, tween(FADE_MILLIS)) }
        } else {
            coming.animateTo(1f, tween(SLIDE_MILLIS, easing = FastOutSlowInEasing))
        }
    }

    private object FullLength : MotionDurationScale {
        override val scaleFactor = 1f
    }

    private fun snapshotLeaving(forward: Boolean): Leaving? {
        val layout = model.layout ?: return null
        val content = model.scroll.content ?: return null
        val top = model.scroll.drawnTop
        val pieces = content.pageIndices(top.toDouble(), top + viewport).mapNotNull { index ->
            content.tile(index)?.let { it to model.snapshot(layout, it.page) }
        }
        return Leaving(pieces, top, drawnPull.roundToInt(), forward)
    }

    // Where each stands, in pixels down the page area, and how solid it is. Read in the layers' own blocks.

    val liveShift: Float
        get() {
            val leaving = leaving ?: return -drawnPull.toFloat()
            if (reduceMotion) return 0f
            val away = (1 - coming.value) * viewport.toFloat()
            return if (leaving.forward) away else -away
        }

    val liveAlpha: Float get() = if (leaving != null && reduceMotion) coming.value else 1f

    fun leavingShift(leaving: Leaving): Float {
        if (reduceMotion) return -leaving.pull.toFloat()
        val gone = coming.value * (viewport.toFloat())
        // From where the pull had drawn it, and all the way off.
        return if (leaving.forward) -(leaving.pull * (1 - coming.value) + gone) else -leaving.pull * (1 - coming.value) + gone
    }

    val leavingAlpha: Float get() = if (reduceMotion) 1 - coming.value else 1f

    companion object {
        /** What time it is, in seconds. A test's own where its fingers move in a time of theirs. */
        internal var clock: () -> Double = { System.nanoTime() / 1e9 }

        private const val STEP_MILLIS = 260
        private const val SLIDE_MILLIS = 340
        private const val FADE_MILLIS = 200

        /** Android's own double-tap window. */
        private const val DOUBLE_TAP_SECONDS = 0.3
    }
}

/**
 * What a finger on a chapter that scrolls means. On the words, all it means on
 * a page: [PageTouches] decides, over a [PageCarrier] that has no edges to tap
 * and does not take the drag, because the scroll underneath does.
 */
internal class ScrollTouches(
    private val words: PageTouches,
    private val page: ScrollingPage,
    private val isMouse: () -> Boolean,
) : PageGestures by words {
    private var dragged = false

    override fun touchBegan() {
        dragged = false
        page.touchBegan(isMouse())
        words.touchBegan()
    }

    // Never the moment it became a move of the page: that would take the
    // finger's travel from the scroll.
    override fun moved(startX: Float, translationX: Float, startY: Float, translationY: Float): Boolean {
        if (abs(translationX) > DRAG_SLOP || abs(translationY) > DRAG_SLOP) dragged = true
        return false
    }

    // A finger that is scrolling, or that has just stopped the page, is not
    // holding a word however still it is now.
    override fun longPressed(at: Offset): Boolean =
        if (page.stoppedThePage || page.state.isScrollInProgress || page.isPastTheEnd(at.y)) false else words.longPressed(at)

    override fun lifted(startX: Float, translationX: Float, startY: Float, translationY: Float, velocityX: Float, selecting: Boolean) =
        page.lifted(moved = dragged && !selecting)

    override fun cancelled() = page.taken()

    override fun tapped(at: Offset) {
        if (!page.stoppedThePage) words.tapped(at)
    }

    override fun doubleTapped(at: Offset) {
        if (!page.stoppedThePage) words.doubleTapped(at)
    }

    private companion object {
        /** In dp. Less than any drag begins with, so no pull is taken for a tap. */
        const val DRAG_SLOP = 3f
    }
}

/** The page of a chapter that scrolls, to the touches on its words: it has nothing to turn, and every tap is the middle's. */
internal object NoEdges : PageCarrier {
    override fun settle() = Unit
    override fun dragged(startX: Float, translationX: Float, startY: Float, translationY: Float): Boolean = false
    override fun released(startX: Float, translationX: Float, translationY: Float, velocityX: Float) = Unit
    override fun letGo() = Unit
    override fun tapped(at: Offset): Boolean = false
}
