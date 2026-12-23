package com.benjaminissa.issareader.app.ui.reader

import androidx.compose.animation.core.animate
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.focusable
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.absoluteOffset
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.foundation.scrollableArea
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.remember
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEvent
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isShiftPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.PointerType
import androidx.compose.ui.input.pointer.changedToDownIgnoreConsumed
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.ScrollAxisRange
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.pageDown
import androidx.compose.ui.semantics.pageUp
import androidx.compose.ui.semantics.scrollBy
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.semantics.verticalScrollAxisRange
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.benjaminissa.issareader.app.model.Clipboard
import com.benjaminissa.issareader.app.reader.PageSnapshot
import com.benjaminissa.issareader.app.reader.ReaderLinks
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.app.reader.chapterName
import com.benjaminissa.issareader.app.reader.hasChapter
import com.benjaminissa.issareader.app.reader.wayBackTitle
import com.benjaminissa.issareader.core.model.Annotation
import com.benjaminissa.issareader.render.ChapterPull
import com.benjaminissa.issareader.render.ReaderTheme
import com.benjaminissa.issareader.render.ScrollTile
import com.benjaminissa.issareader.ui.Metrics
import com.benjaminissa.issareader.ui.Typography
import com.benjaminissa.issareader.ui.WaitingIndicator
import com.benjaminissa.issareader.ui.color
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlin.math.abs
import kotlin.math.roundToInt

/** What a chapter that scrolls says at its ends. Few words, and each names what letting go or pressing does. */
internal object ScrollCopy {
    const val NEXT = "Next chapter"

    /** For a next chapter with no name to show: a book's own divisions are not always chapters. */
    const val NEXT_UNNAMED = "Keep reading"
    const val PULLING_ON = "Keep pulling"
    const val ON = "Let go to continue"
    const val PREVIOUS = "Previous chapter"
    const val BACK = "Let go to go back"
    const val END = "End of book"
}

/**
 * How tall what stands after a chapter's last line is, in pixels.
 *
 * A height of its own and not whatever the words come to, because the chapter
 * is laid out before they are known: the next one's name arrives once it has
 * been read, and must not move the lines above it.
 */
internal fun chapterFootHeight(density: Density): Double = with(density) {
    (footMargin.toPx() * 2 + (footLines.toPx() + Metrics.spacing4.toPx()).coerceAtLeast(footTarget.toPx())).roundToInt().toDouble()
}

private val footMargin = Metrics.spacing24

/** Three lines: what it does, and a name that runs to a second. */
private val footLines = 72.sp

/** The least a finger is given to press. */
private val footTarget = 48.dp

/** How far a pull goes before the words answer it: less, and they flicker under a thumb at rest. */
private val pullSpeaks = 6.dp

/**
 * One chapter as one long page, under a finger: the page area, what is at
 * either end of the chapter, and what TalkBack makes of it.
 *
 * The lines are drawn from the chapter's own pages, set one under another, so
 * a scroll moves layers and lays nothing out. [overlay] is drawn over them and
 * inside their touches, as [ReaderPageContainer]'s is.
 *
 * @param pageWidth the column's width, and [pageHeight] the height it is seen
 *   through; [column] is its left edge.
 * @param width the whole page area's, which a finger scrolls anywhere on.
 * @param bottom what is left under the page.
 * @param topBar how much of the page the top bar is standing over.
 */
@Composable
internal fun ReaderScrollView(
    model: ReaderModel,
    placement: PagePlacement,
    pageWidth: Dp,
    pageHeight: Dp,
    column: Dp,
    width: Dp,
    bottom: Dp,
    topBar: Dp,
    reduceMotion: Boolean,
    scope: CoroutineScope,
    modifier: Modifier = Modifier,
    overlay: @Composable BoxScope.() -> Unit,
) {
    val view = LocalView.current
    val context = LocalContext.current
    val density = LocalDensity.current
    val haptics = LocalHapticFeedback.current
    val page = remember(model, scope) { ScrollingPage(model, scope) }
    fun announce() {
        @Suppress("DEPRECATION")
        view.announceForAccessibility(model.spokenPagePosition)
    }
    SideEffect {
        page.density = density.density
        page.reduceMotion = reduceMotion
        page.haptic = { haptics.performHapticFeedback(HapticFeedbackType.GestureThresholdActivate) }
        page.arrived = ::announce
    }
    ScrollEffects(model, page, reduceMotion)

    val focus = remember { FocusRequester() }
    LaunchedEffect(focus) { focus.requestFocus() }
    val pointer = remember { Pointer() }
    val touches = ScrollTouches(
        PageTouches(model, placement, NoEdges, remember { TouchState() }, scope),
        page,
        isMouse = { pointer.isMouse },
    )

    Box(
        modifier
            .size(width, pageHeight + bottom)
            .onPreviewKeyEvent { event -> stepping(event)?.let { forward -> page.step(forward) } ?: false }
            .focusRequester(focus)
            .focusable()
            .nestedScroll(page.connection)
            .watchingPointers(pointer, onFirst = page::aboutToBeTouched, onSecond = page::secondFinger)
            .scrollableArea(page.state, Orientation.Vertical)
            .pageGestures(touches),
    ) {
        Box(Modifier.size(width, pageHeight).clipToBounds()) {
            page.leaving?.let { LeavingChapter(it, page, column, pageWidth, Modifier.size(width, pageHeight)) }
            Box(
                Modifier
                    .size(width, pageHeight)
                    .graphicsLayer {
                        translationY = page.liveShift
                        alpha = page.liveAlpha
                    },
            ) {
                ChapterColumn(
                    model, column, pageWidth, pageHeight,
                    Modifier.size(width, pageHeight).testTag("reader.scroll").takesFocusAfterNote(model.links).chapterAccessibility(
                        model,
                        step = { forward -> page.step(forward, carriesNarration = true, onArrived = ::announce) },
                        goOn = page::goOn,
                        copyPage = { Clipboard.copy(context, model.spokenPageText) },
                        playPage = { scope.launch { model.playFirstSentenceOnPage() } },
                    ),
                )
                ChapterFoot(model, page, column, pageWidth, pageHeight)
            }
            ChapterHead(model, page, column, pageWidth, topBar)
        }
        overlay()
    }
}

/** What kind of pointer is on the page, and how many: known before anything on it is asked what a touch means. */
private class Pointer {
    var isMouse = false
}

private fun Modifier.watchingPointers(pointer: Pointer, onFirst: () -> Unit, onSecond: () -> Unit): Modifier = pointerInput(pointer) {
    awaitPointerEventScope {
        while (true) {
            // On the way in, before the scroll and the words have seen it.
            val changes = awaitPointerEvent(PointerEventPass.Initial).changes
            changes.firstOrNull()?.let { pointer.isMouse = it.type == PointerType.Mouse }
            val down = changes.count { it.pressed }
            if (down == 1 && changes.any { it.changedToDownIgnoreConsumed() }) onFirst()
            if (down > 1) onSecond()
        }
    }
}

/** Which way a key steps the chapter, or null for one that does not. */
private fun stepping(event: KeyEvent): Boolean? {
    if (event.type != KeyEventType.KeyDown) return null
    return when (event.key) {
        Key.PageDown -> true
        Key.PageUp -> false
        Key.Spacebar -> !event.isShiftPressed
        else -> null
    }
}

/** Keeps the page told of what the model has done, and the model of when the page has come to rest. */
@Composable
private fun ScrollEffects(model: ReaderModel, page: ScrollingPage, reduceMotion: Boolean) {
    LaunchedEffect(model, page) {
        // Whatever the page turn is set to: what is after the last line is
        // named at the foot of every chapter, and is where a pull lands.
        model.keepsNeighbours = true
        // Made ready again when the type or the page colour they were set in is another.
        var chapter = model.chapterIndex
        snapshotFlow { Triple(model.layoutRevision, model.chapterIndex, model.style.layoutProjection) }.collectLatest { (_, now, _) ->
            // One chapter giving way to the next is an animation, and laying
            // out the one after that would be done in its frames. Come to any
            // other way it is simply there, perhaps at its end, where what is
            // next is named: that is not kept waiting.
            if (now != chapter && page.isTurning) {
                delay(PREFETCH_AFTER_MILLIS)
                snapshotFlow { page.leaving == null && !page.state.isScrollInProgress }.first { it }
            }
            chapter = now
            model.prefetchNeighbours()
        }
    }
    LaunchedEffect(model, page) {
        snapshotFlow { model.landing?.serial to model.layoutRevision }.drop(1).collect { page.chapterMoved() }
    }
    DisposableEffect(page) { onDispose(page::leave) }
    LaunchedEffect(page) {
        snapshotFlow { page.state.isScrollInProgress }.drop(1).collect(page::scrolling)
    }
    LaunchedEffect(model, reduceMotion) {
        model.scroll.glides = !reduceMotion
        snapshotFlow { model.landing?.serial }.collectLatest {
            var drawn = model.scroll.glide
            if (drawn == 0.0) return@collectLatest
            animate(drawn.toFloat(), 0f, animationSpec = tween(GLIDE_MILLIS)) { value, _ ->
                // Whoever else has set it has taken hold of the page where it
                // was, and what is left of the way there with it.
                if (model.scroll.glide == drawn) {
                    model.scroll.glide = value.toDouble()
                    drawn = model.scroll.glide
                }
            }
        }
    }
}

/** How long after a chapter has come before the one after it is got ready: the wait pages make, for the same reason. */
private const val PREFETCH_AFTER_MILLIS = 250L

/** How long the page takes to follow the voice to its next sentence. */
private const val GLIDE_MILLIS = 420

/** The pieces of the chapter that are on screen, and a screen either side of them, so that a scroll draws nothing it has not drawn. */
@Composable
private fun ChapterColumn(model: ReaderModel, column: Dp, pageWidth: Dp, pageHeight: Dp, modifier: Modifier) {
    val layout = model.layout
    val content = model.scroll.content
    val pixels = with(LocalDensity.current) { pageHeight.toPx() }
    val near by remember(content, pixels) {
        derivedStateOf {
            val top = model.scroll.drawnTop.toDouble()
            content?.pageIndices(top - pixels, top + pixels * 2) ?: IntRange.EMPTY
        }
    }
    // Read here, so the pieces are told when the chapter is laid out again in
    // place: the same piece, with other lines on it.
    val revision = model.layoutRevision
    Box(modifier) {
        Box(Modifier.graphicsLayer { translationY = -model.scroll.drawnTop.toFloat() }) {
            if (layout == null || content == null) return@Box
            for (index in near) {
                val tile = content.tile(index) ?: continue
                key(revision, index) { Piece(tile, model.snapshot(layout, tile.page), column, pageWidth) }
            }
        }
    }
}

/** One piece of a chapter, at its own height in it, cut to its own lines. */
@Composable
private fun Piece(tile: ScrollTile, snapshot: PageSnapshot, column: Dp, pageWidth: Dp) {
    val density = LocalDensity.current
    val (shown, drawn) = with(density) { tile.height.toDp() to tile.page.height.toFloat().toDp() }
    Box(
        Modifier
            .absoluteOffset { IntOffset(column.roundToPx(), tile.top) }
            .size(pageWidth, shown)
            .clipToBounds(),
    ) {
        PageSurface(
            snapshot, pageWidth, drawn,
            Modifier
                .wrapContentHeight(Alignment.Top, unbounded = true)
                .absoluteOffset { IntOffset(0, -tile.overlap) },
        )
    }
}

/** The chapter just left, as it stood, on its way off. */
@Composable
private fun LeavingChapter(leaving: ScrollingPage.Leaving, page: ScrollingPage, column: Dp, pageWidth: Dp, modifier: Modifier) {
    // Two layers: one that fades is cut to its own bounds, so those have to be
    // the screen's and not the chapter's.
    Box(
        modifier.graphicsLayer {
            translationY = page.leavingShift(leaving)
            alpha = page.leavingAlpha
        },
    ) {
        Box(Modifier.graphicsLayer { translationY = -leaving.top.toFloat() }) {
            for ((tile, snapshot) in leaving.pieces) key(tile.index) { Piece(tile, snapshot, column, pageWidth) }
        }
    }
}

/**
 * What stands after the last line: the next chapter by name, and a button to
 * it. A pull from the end changes what it says, in place.
 */
@Composable
private fun ChapterFoot(model: ReaderModel, page: ScrollingPage, column: Dp, pageWidth: Dp, pageHeight: Dp) {
    val density = LocalDensity.current
    val content = model.scroll.content ?: return
    val pixels = with(density) { pageHeight.toPx() }
    val top = content.tile(content.pages.lastIndex)?.bottom ?: 0
    val near by remember(top, pixels) { derivedStateOf { top < model.scroll.drawnTop + pixels } }
    if (!near) return
    val theme = model.style.theme
    val name = model.chapterName(forward = true)
    val phase = page.phase
    val speaks by remember(page) { derivedStateOf { abs(page.pulledDp) > pullSpeaks.value } }
    // The way back from a linked place stands over the foot of the page, which
    // is where these are at the end of a chapter. They make room for it.
    val sharesTheFoot = model.wayBackTitle != null
    val label = when {
        !model.hasChapter(forward = true) -> ScrollCopy.END
        phase == ChapterPull.Phase.Armed(ChapterPull.Edge.BOTTOM) -> ScrollCopy.ON
        phase == ChapterPull.Phase.Pulling(ChapterPull.Edge.BOTTOM) && speaks -> ScrollCopy.PULLING_ON
        name == null -> ScrollCopy.NEXT_UNNAMED
        else -> ScrollCopy.NEXT
    }
    Box(
        Modifier
            .absoluteOffset { IntOffset(column.roundToPx(), top - model.scroll.drawnTop) }
            .size(pageWidth, with(density) { chapterFootHeight(density).toFloat().toDp() }),
        contentAlignment = if (sharesTheFoot) Alignment.TopCenter else Alignment.Center,
    ) {
        if (page.waitingFor == ChapterPull.Edge.BOTTOM) {
            WaitingIndicator(theme.textSecondary.color, strokeWidth = 2.5.dp, size = 24.dp, Modifier.testTag("reader.scroll.waiting"))
        } else if (model.hasChapter(forward = true)) {
            EndWords(
                theme, label, name, isReady = phase is ChapterPull.Phase.Armed,
                Modifier
                    .heightIn(min = footTarget)
                    .widthIn(min = 160.dp)
                    // Behind an open note any press puts the note away, and that is all.
                    .clickable(role = Role.Button) { if (model.links.note != null) model.links.closeNote() else page.goOn(forward = true) }
                    .testTag("reader.scroll.next"),
                nameLines = if (sharesTheFoot) 1 else 2,
            )
        } else {
            EndWords(theme, label, name = null, isReady = false, Modifier.testTag("reader.scroll.end"))
        }
    }
}

/** What is above the first line, once it is pulled down: the chapter before. Nothing at rest, where a chapter opens with its own heading. */
@Composable
private fun ChapterHead(model: ReaderModel, page: ScrollingPage, column: Dp, pageWidth: Dp, topBar: Dp) {
    val waiting = page.waitingFor == ChapterPull.Edge.TOP
    val shows by remember(page) { derivedStateOf { page.phase == ChapterPull.Phase.Pulling(ChapterPull.Edge.TOP) || page.phase == ChapterPull.Phase.Armed(ChapterPull.Edge.TOP) } }
    if (!shows && !waiting) return
    val theme = model.style.theme
    val armed = page.phase is ChapterPull.Phase.Armed
    Box(
        Modifier
            .absoluteOffset { IntOffset(column.roundToPx(), 0) }
            // As tall as what the pull has uncovered, with the words at its
            // foot: they come down with the page. From under the top bar,
            // where that is over the page, and on a ground of their own.
            .graphicsLayer {
                translationY = (-page.drawnPull.toFloat() - size.height).coerceAtLeast(topBar.toPx())
                alpha = (-page.drawnPull.toFloat() / size.height.coerceAtLeast(1f)).coerceIn(0f, 1f)
            }
            .size(pageWidth, headHeight())
            .then(if (topBar > 0.dp) Modifier.background(theme.ground(0.94).color) else Modifier),
        contentAlignment = Alignment.BottomCenter,
    ) {
        if (waiting) {
            WaitingIndicator(theme.textSecondary.color, strokeWidth = 2.5.dp, size = 24.dp, Modifier.padding(bottom = Metrics.spacing12))
        } else {
            // The name first, so that what to do is beside the page and the
            // first of it to be seen.
            Column(
                Modifier.padding(bottom = Metrics.spacing12).clearAndSetSemantics {}.testTag("reader.scroll.previous"),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                model.chapterName(forward = false)?.let { EndName(theme, it, lines = 1) }
                EndLabel(theme, if (armed) ScrollCopy.BACK else ScrollCopy.PREVIOUS, isReady = armed)
            }
        }
    }
}

@Composable
private fun headHeight(): Dp = with(LocalDensity.current) { 46.sp.toDp() } + Metrics.spacing12

/** What an end of the chapter says: what it does, and on a line of its own the chapter it leads to. */
@Composable
private fun EndWords(theme: ReaderTheme, label: String, name: String?, isReady: Boolean, modifier: Modifier, nameLines: Int = 2) {
    Column(
        modifier.padding(horizontal = Metrics.spacing12),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(Metrics.spacing4, Alignment.CenterVertically),
    ) {
        EndLabel(theme, label, isReady)
        if (name != null) EndName(theme, name, lines = nameLines)
    }
}

@Composable
private fun EndLabel(theme: ReaderTheme, text: String, isReady: Boolean) {
    // Darker as it comes to count, and in other words, for whoever cannot tell the one ink from the other.
    Text(text, style = Typography.footnote, color = (if (isReady) theme.text else theme.textSecondary).color, textAlign = TextAlign.Center, maxLines = 1)
}

@Composable
private fun EndName(theme: ReaderTheme, name: String, lines: Int) {
    Text(
        name, style = Typography.bookTitle, color = theme.text.color, textAlign = TextAlign.Center,
        maxLines = lines, overflow = TextOverflow.Ellipsis,
    )
}

/**
 * What TalkBack makes of a chapter that scrolls: one element with the words in
 * view, that scrolls a screen at a time and says when there is no more.
 *
 * At the end the scroll and the double tap do nothing, and TalkBack goes on to
 * the footer's button. Reading on by swiping must not put a listener in
 * another chapter unasked, any more than a flick does a reader.
 */
private fun Modifier.chapterAccessibility(
    model: ReaderModel,
    step: (forward: Boolean) -> Boolean,
    goOn: (forward: Boolean) -> Unit,
    copyPage: () -> Unit,
    playPage: () -> Unit,
): Modifier = clearAndSetSemantics {
    contentDescription = model.spokenPageText
    stateDescription = model.spokenPagePosition
    onClick { step(true) }
    verticalScrollAxisRange = ScrollAxisRange(
        value = { model.scroll.top.toFloat() },
        maxValue = { model.scroll.extent.furthest.toFloat() },
    )
    scrollBy { _, y -> step(y > 0) }
    pageDown { step(true) }
    pageUp { step(false) }
    customActions = buildList {
        // As on a page: the way back first, while there is one, and then the
        // links that can be seen.
        model.wayBackTitle?.let { add(CustomAccessibilityAction(it) { model.links.goBack(); true }) }
        for ((name, link) in model.links.onPage().take(ReaderLinks.MOST_SPOKEN)) add(CustomAccessibilityAction(name) { model.links.follow(link); true })
        if (model.hasChapter(forward = true)) add(CustomAccessibilityAction(ScrollCopy.NEXT) { goOn(true); true })
        if (model.hasChapter(forward = false)) add(CustomAccessibilityAction(ScrollCopy.PREVIOUS) { goOn(false); true })
        // Named for what it will actually do, since it is a toggle.
        add(CustomAccessibilityAction(if (model.isPageBookmarked) "Remove bookmark" else "Bookmark this page") { model.toggleBookmark(); true })
        add(CustomAccessibilityAction("Copy page") { copyPage(); true })
        if (model.hasNarration) add(CustomAccessibilityAction("Play from this page") { playPage(); true })
        for (tint in Annotation.Tint.entries) {
            add(CustomAccessibilityAction("Highlight page in ${tint.title}") { model.annotatePage(tint); true })
        }
    }
}
