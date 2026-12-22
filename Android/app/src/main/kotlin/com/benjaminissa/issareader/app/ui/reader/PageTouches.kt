package com.benjaminissa.issareader.app.ui.reader

import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.reader.ReaderModel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch

/**
 * What holds the page, and moves it under a finger. Pages turn
 * ([TurningPage]); a page that scrolls holds the same text another way, and
 * what a touch on the words means does not change with it ([PageTouches]).
 *
 * Lengths are dp, in the page area, as [PageGestures] has them.
 */
internal interface PageCarrier {
    /** Comes to rest where it was going, now, so that the words under a finger are the words that will be there. */
    fun settle()

    /** The finger moved, with nothing held. True the moment that becomes a move of the page, which it is until the finger lifts. */
    fun dragged(startX: Float, translationX: Float, startY: Float, translationY: Float): Boolean

    /** The finger lifted, with nothing held: where the page lands is the carrier's. */
    fun released(startX: Float, translationX: Float, translationY: Float, velocityX: Float)

    /** The touch is not the carrier's after all: it became a selection, or the system took it away. */
    fun letGo()

    /** A tap that neither the selection nor the text wanted. True when it moved the page; false leaves it to the controls. */
    fun tapped(at: Offset): Boolean

    /** Whether a tap here would move the page, so that a link has to be pressed more nearly on its words. False where taps never do. */
    fun turnsPage(at: Offset): Boolean = false
}

/** How far outside a link's own words a finger still means it. A note's number is some eight across, so this makes it the 48 of any target. */
internal val LINK_REACH = 20.dp

/** And in the strips where a tap turns the page, which is what most taps there are for. */
internal val LINK_REACH_IN_STRIP = 8.dp

/**
 * What one touch has done so far. Whether it moved the page: a quick,
 * slightly sloppy tap can travel far enough to be a drag and lift fast enough
 * to be a throw; it has moved the page already and must not move it again as
 * a tap.
 */
internal class TouchState {
    var movedPage = false
}

/**
 * What a finger on the page's text means, whatever carries the page: press
 * and hold to select, drag to adjust it, a tap to dismiss it or to follow a
 * link, a double tap to hear the sentence. How the page itself moves is
 * [carrier]'s.
 *
 * Made afresh with each composition, over the placement of that moment;
 * [touch] is what outlives it.
 */
internal class PageTouches(
    private val model: ReaderModel,
    private val placement: PagePlacement,
    private val carrier: PageCarrier,
    private val touch: TouchState,
    private val scope: CoroutineScope,
) : PageGestures {
    override val doubleTapEnabled: Boolean get() = model.hasNarration && model.style.tapToPlay

    override fun touchBegan() {
        touch.movedPage = false
    }

    override fun moved(startX: Float, translationX: Float, startY: Float, translationY: Float): Boolean {
        if (!carrier.dragged(startX, translationX, startY, translationY)) return false
        touch.movedPage = true
        // Starting to move the page lets go of a selection, as a swipe
        // always has.
        if (model.selection != null) model.clearSelection()
        return true
    }

    override fun longPressed(at: Offset): Boolean {
        // Selecting on a page still sliding would select what is under
        // the finger now, which is not where the words will be.
        carrier.settle()
        // Behind an open note any press puts the note away, and that is all.
        if (model.links.note != null) {
            model.links.closeNote()
            return false
        }
        val point = placement.pagePoint(at)
        model.beginSelection(point.x, point.y, point.facing)
        // Claimed only if there was text under it: a long press on an
        // illustration or a margin leaves the finger free to turn the page.
        val selecting = model.selection != null
        if (selecting) carrier.letGo()
        return selecting
    }

    override fun selectionMoved(to: Offset) {
        val point = placement.pagePoint(to)
        model.extendSelection(point.x, point.y, point.facing)
    }

    override fun lifted(startX: Float, translationX: Float, startY: Float, translationY: Float, velocityX: Float, selecting: Boolean) {
        // A press-and-drag that was adjusting a selection is not a turn.
        if (selecting) carrier.letGo() else carrier.released(startX, translationX, translationY, velocityX)
    }

    override fun cancelled() = carrier.letGo()

    override fun tapped(at: Offset) {
        if (touch.movedPage) return
        // A tap on the page behind an open note puts the note away, and does
        // nothing more.
        if (model.links.note != null) {
            model.links.closeNote()
            return
        }
        // A tap with something selected dismisses it, and does nothing more.
        if (model.selection != null) {
            model.clearSelection()
            return
        }
        if (followedLink(at)) return
        if (carrier.tapped(at)) return
        // The third of a burst of taps on an ebook whose read-along is a
        // download away is answered with the tip; every other tap here is the
        // toggle it was.
        if (model.middleTapAsksForReadAlong(at.x.toDouble(), at.y.toDouble())) {
            model.presentReadAlongTip()
        } else {
            model.toggleChrome()
        }
    }

    /** Follows the link under a tap, on a page at rest. False when there is none. */
    private fun followedLink(at: Offset): Boolean {
        if (model.links.isCovered || !model.followsLinks || model.layout?.links.isNullOrEmpty()) return false
        carrier.settle()
        val point = placement.pagePoint(at)
        val page = model.shownPages.getOrNull(if (point.facing) 1 else 0) ?: return false
        val reach = placement.pixels(if (carrier.turnsPage(at)) LINK_REACH_IN_STRIP else LINK_REACH)
        val link = model.layout?.link(point.x, point.y, page, reach) ?: return false
        model.links.follow(link)
        return true
    }

    override fun doubleTapped(at: Offset) {
        // The sentence under the finger, on a page at rest.
        carrier.settle()
        model.links.closeNote()
        model.clearSelection()
        val point = placement.pagePoint(at)
        scope.launch { model.playSentence(point.x, point.y, point.facing) }
    }
}
