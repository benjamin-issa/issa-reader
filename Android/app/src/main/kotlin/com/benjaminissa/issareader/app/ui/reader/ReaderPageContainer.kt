package com.benjaminissa.issareader.app.ui.reader

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.remember
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.ScrollAxisRange
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.horizontalScrollAxisRange
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.pageDown
import androidx.compose.ui.semantics.pageLeft
import androidx.compose.ui.semantics.pageRight
import androidx.compose.ui.semantics.pageUp
import androidx.compose.ui.semantics.scrollBy
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.model.Clipboard
import com.benjaminissa.issareader.app.reader.ReaderLinks
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.app.reader.wayBackTitle
import com.benjaminissa.issareader.core.model.Annotation
import com.benjaminissa.issareader.render.PageTurn
import com.benjaminissa.issareader.render.PageTurnStyle
import com.benjaminissa.issareader.render.ReaderLayout
import com.benjaminissa.issareader.render.ReaderTapZone
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.launch

/**
 * The chapter in pages, one or a spread, turned by the [turner]: the page
 * area, everything a finger does on it, and what TalkBack makes of it.
 *
 * [overlay] is drawn over the page and inside its touches, so a tap that a
 * control there does not take is still the page's. Mount [TurnerEffects]
 * beside it.
 */
@Composable
internal fun ReaderPageContainer(
    model: ReaderModel,
    turner: PageTurner,
    placement: PagePlacement,
    pageWidth: Dp,
    pageHeight: Dp,
    pageInsets: PageInsets,
    spread: ReaderLayout.Spread?,
    windowWidth: Dp,
    scope: CoroutineScope,
    overlay: @Composable BoxScope.() -> Unit,
) {
    val view = LocalView.current
    val context = LocalContext.current
    val touch = remember { TouchState() }
    val gestures = PageTouches(model, placement, TurningPage(model, turner, placement), touch, scope)

    fun turnForAccessibility(forward: Boolean) {
        turner.requestTurn(forward, carriesNarration = true) {
            @Suppress("DEPRECATION")
            view.announceForAccessibility(model.spokenPagePosition)
        }
    }

    Box(Modifier.pageGestures(gestures)) {
        val accessibility = Modifier.takesFocusAfterNote(model.links).pageAccessibility(
            model, ::turnForAccessibility,
            copyPage = { Clipboard.copy(context, model.spokenPageText) },
            playPage = { scope.launch { model.playFirstSentenceOnPage() } },
        )
        if (spread != null) {
            // Two pages, mirrored around the hinge rather than the
            // window: placed in window coordinates, which this is.
            ReaderSpreadView(
                model, pageWidth, pageHeight,
                leftX = spread.leftX.dp, rightX = spread.rightX.dp, width = windowWidth,
                bottom = pageInsets.bottom,
                modifier = Modifier.testTag("reader.spread").then(accessibility),
            )
        } else {
            PageTrackView(
                model, turner, pageWidth, pageHeight, pageInsets,
                modifier = Modifier.testTag("reader.page").then(accessibility),
            )
        }
        overlay()
    }
}

/**
 * Keeps the [turner] told what it cannot see: the page track's size, the
 * style the reader chose, and any move of the page that is not its own.
 *
 * @param width the whole width a page travels, and [height] the track's, in dp.
 */
@Composable
internal fun TurnerEffects(model: ReaderModel, turner: PageTurner, style: PageTurnStyle, width: Dp, height: Dp) {
    SideEffect {
        turner.width = width.value.toDouble()
        turner.height = height.value.toDouble()
    }
    // Anything but the turner's own turn moving the page — narration, a
    // jump — shows it where it now is, at once.
    LaunchedEffect(model, turner) {
        snapshotFlow { model.pageKey }.drop(1).collect { turner.modelKeyChanged(it) }
    }
    LaunchedEffect(turner, style) { turner.adopt(style) }
}

/**
 * Pages under a finger: they follow a sideways drag and land where it is let
 * go, and a tap in either edge turns them.
 */
internal class TurningPage(
    private val model: ReaderModel,
    private val turner: PageTurner,
    private val placement: PagePlacement,
) : PageCarrier {
    override fun settle() = turner.finish()

    override fun dragged(startX: Float, translationX: Float, startY: Float, translationY: Float): Boolean =
        turner.dragChanged(startX.toDouble(), translationX.toDouble(), startY.toDouble(), translationY.toDouble())

    override fun released(startX: Float, translationX: Float, translationY: Float, velocityX: Float) {
        // Slide, Cover and Curl: where the page lands is the turner's.
        if (turner.style != PageTurnStyle.INSTANT) {
            turner.dragEnded(velocityX.toDouble(), translationY.toDouble())
            return
        }
        val direction = PageTurn.liftOffSwipe(startX.toDouble(), translationX.toDouble()) ?: return
        // Clear a selection and turn the page in one motion.
        if (model.selection != null) model.clearSelection()
        turner.requestTurn(direction == PageTurn.Direction.FORWARD)
    }

    override fun letGo() = turner.dragCancelled()

    override fun tapped(at: Offset): Boolean {
        when (placement.tapZone(at)) {
            ReaderTapZone.BACK -> turner.requestTurn(forward = false)
            ReaderTapZone.FORWARD -> turner.requestTurn(forward = true)
            ReaderTapZone.MIDDLE -> return false
        }
        return true
    }

    override fun turnsPage(at: Offset): Boolean = placement.tapZone(at) != ReaderTapZone.MIDDLE
}

/**
 * What TalkBack makes of a drawn page: the whole accessible surface of the
 * reader, since a canvas is a picture. Activation turns forward rather than
 * starting narration at the page's centre; every other action is named.
 */
private fun Modifier.pageAccessibility(
    model: ReaderModel,
    turn: (Boolean) -> Unit,
    copyPage: () -> Unit,
    playPage: () -> Unit,
): Modifier = clearAndSetSemantics {
    contentDescription = model.spokenPageText
    stateDescription = model.spokenPagePosition
    onClick {
        turn(true)
        true
    }
    // What people try in every other paged app: TalkBack's scroll forward
    // and back, and its page actions. Towards the top or the leading edge is
    // back; anything else is forward. The range says only that both ways are
    // open; where the book ends, the turn itself goes nowhere.
    horizontalScrollAxisRange = ScrollAxisRange(value = { 1f }, maxValue = { 2f })
    scrollBy { x, y ->
        turn(if (x != 0f) x > 0 else y > 0)
        true
    }
    pageLeft {
        turn(false)
        true
    }
    pageUp {
        turn(false)
        true
    }
    pageRight {
        turn(true)
        true
    }
    pageDown {
        turn(true)
        true
    }
    customActions = buildList {
        // The way back first, while there is one, and then the page's links: a
        // number nobody can touch is a number nobody can follow.
        model.wayBackTitle?.let { add(CustomAccessibilityAction(it) { model.links.goBack(); true }) }
        for ((name, link) in model.links.onPage().take(ReaderLinks.MOST_SPOKEN)) add(CustomAccessibilityAction(name) { model.links.follow(link); true })
        add(CustomAccessibilityAction("Next page") { turn(true); true })
        add(CustomAccessibilityAction("Previous page") { turn(false); true })
        // Named for what it will actually do, since it is a toggle.
        add(CustomAccessibilityAction(if (model.isPageBookmarked) "Remove bookmark" else "Bookmark this page") { model.toggleBookmark(); true })
        add(CustomAccessibilityAction("Copy page") { copyPage(); true })
        if (model.hasNarration) add(CustomAccessibilityAction("Play from this page") { playPage(); true })
        // Selection is made with a long press and a drag, which TalkBack
        // consumes — so highlighting, and playing a sentence, are otherwise
        // unreachable. These act on the top of the page.
        if (model.style.theme.isEInk) {
            add(CustomAccessibilityAction("Highlight page") { model.annotatePage(EInkHighlightTint); true })
        } else {
            for (tint in Annotation.Tint.entries) {
                add(CustomAccessibilityAction("Highlight page in ${tint.title}") { model.annotatePage(tint); true })
            }
        }
    }
}