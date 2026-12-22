package com.benjaminissa.issareader.app.ui.reader

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.focusable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.systemBarsIgnoringVisibility
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.BottomSheet
import androidx.compose.material3.BottomSheetDefaults
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.SheetValue
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.paneTitle
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.reader.OpenNote
import com.benjaminissa.issareader.app.reader.ReaderLinks
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.render.ChapterLink
import com.benjaminissa.issareader.render.ReaderTheme
import com.benjaminissa.issareader.render.android.ChapterLayout
import com.benjaminissa.issareader.render.android.PageDrawing
import com.benjaminissa.issareader.ui.EInk
import com.benjaminissa.issareader.ui.Metrics
import com.benjaminissa.issareader.ui.Typography
import com.benjaminissa.issareader.ui.color
import kotlin.math.ceil

/** What the note's panel measures by. */
@OptIn(ExperimentalMaterial3Api::class)
internal object NotePanelMetrics {
    /** As much of the window as a note takes at first: the page it was called from stays in sight. */
    const val SHARE_OF_HEIGHT = 0.5f

    /** What a short window gives it instead, which is a phone on its side: less would be the handle and one line. */
    val leastHeight: Dp = 240.dp

    /** Material's own limit, which is also about as long as a line of text should be. */
    val maxWidth: Dp = BottomSheetDefaults.SheetMaxWidth

    fun maxHeight(window: Dp): Dp = maxOf(window * SHARE_OF_HEIGHT, minOf(leastHeight, window * 0.8f))
}

/**
 * A panel at the foot of the page that leaves the page alone: nothing behind it
 * dims, moves or stops answering a finger. [PaperSheet][com.benjaminissa.issareader.ui.PaperSheet]
 * is the modal kind, for everything else.
 *
 * On the page's own paper, with an edge to say where one ends and the other
 * begins; on an E Ink page a heavier edge and no shadow. It has one height, so
 * one swipe or one Back closes it.
 *
 * It has to be given the whole window to stand at the foot of, and takes the
 * finger only where it is.
 *
 * @param isOpen false plays its way out, and [onGone] says when it is over.
 * @param onDismiss swiped away, or closed by its handle or the back gesture.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun PaperNotePanel(
    theme: ReaderTheme,
    title: String,
    isOpen: Boolean,
    onDismiss: () -> Unit,
    onGone: () -> Unit,
    content: @Composable ColumnScope.() -> Unit,
) {
    val state = rememberBottomSheetState(
        // Already up on an E Ink panel, where a frame of it on its way is a ghost.
        initialValue = if (theme.isEInk) SheetValue.Expanded else SheetValue.Hidden,
        enabledValues = setOf(SheetValue.Hidden, SheetValue.Expanded),
    )
    LaunchedEffect(isOpen) {
        if (isOpen) {
            state.show()
        } else {
            if (!theme.isEInk) state.hide()
            onGone()
        }
    }
    val paper = theme.background.color
    val edge = if (theme.isEInk) EInk.dialogOutline else 1.dp
    // The bars' own places whether or not they are showing: the panel must not
    // jump when the controls come back over the page behind it. What is at the
    // sides moves the panel, and what is below is under its last line.
    val insets = WindowInsets.systemBarsIgnoringVisibility.union(WindowInsets.displayCutout)
    Box(
        Modifier.fillMaxSize().windowInsetsPadding(insets.only(WindowInsetsSides.Horizontal)),
        contentAlignment = Alignment.TopCenter,
    ) {
        BottomSheet(
            state = state,
            onDismissRequest = onDismiss,
            maxWidth = NotePanelMetrics.maxWidth,
            backHandlerEnabled = isOpen,
            // The handle and the insets are inside the edge, which goes round
            // both. The sheet itself is the edge: a border on it would stay
            // where the sheet is laid out, not where it is drawn.
            dragHandle = null,
            contentWindowInsets = { WindowInsets(0) },
            shape = BottomSheetDefaults.ExpandedShape,
            containerColor = theme.ink(0.15).color.compositeOver(paper),
            contentColor = theme.text.color,
            tonalElevation = 0.dp,
            shadowElevation = if (theme.isEInk) 0.dp else 12.dp,
        ) {
            Column(
                Modifier
                    .fillMaxWidth()
                    .padding(start = edge, top = edge, end = edge)
                    .background(paper, BottomSheetDefaults.ExpandedShape)
                    .semantics { paneTitle = title }
                    .testTag("reader.note")
                    .windowInsetsPadding(insets.only(WindowInsetsSides.Bottom)),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                BottomSheetDefaults.DragHandle(
                    Modifier
                        .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null, role = Role.Button, onClick = onDismiss)
                        .semantics { contentDescription = "Close note" }
                        .testTag("reader.note.handle"),
                    color = theme.textTertiary.color,
                )
                content()
            }
        }
    }
}

/**
 * The footnote the reader has tapped, over the page: its own words in the
 * reader's face and size, "Close", and "Go to note" where it has a page to go
 * to.
 *
 * Mounted over the whole screen and always there, so that it can play its way
 * out after the note itself has gone.
 */
@Composable
internal fun NotePanel(model: ReaderModel, windowHeight: Dp) {
    val links = model.links
    val open = links.note
    var shown by remember(model) { mutableStateOf(open) }
    if (open != null && open !== shown) shown = open
    val note = shown ?: return
    val theme = model.style.theme
    PaperNotePanel(
        theme,
        title = note.note.marker?.let { "Note $it" } ?: "Note",
        isOpen = open != null,
        onDismiss = links::closeNote,
        onGone = { if (links.note == null) shown = null },
    ) {
        Column(Modifier.fillMaxWidth().heightIn(max = NotePanelMetrics.maxHeight(windowHeight) - HandleHeight)) {
            // Wraps where the words are at their largest and the phone is not.
            FlowRow(
                Modifier.fillMaxWidth().padding(horizontal = Metrics.spacing12),
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                NoteButton("Close", theme, "reader.note.close", links::closeNote)
                if (note.place != null) NoteButton("Go to note", theme, "reader.note.goTo", links::goToNote)
            }
            // A note followed from this one starts at its own first line.
            key(note) {
                Column(
                    Modifier
                        .weight(1f, fill = false)
                        .verticalScroll(rememberScrollState())
                        // Level with the words of the buttons over it.
                        .padding(start = Metrics.spacing24, end = Metrics.spacing24, top = Metrics.spacing8, bottom = Metrics.spacing24),
                ) {
                    NoteText(model, note, links)
                    if (note.note.isCut) {
                        Text(
                            NOTE_GOES_ON,
                            style = Typography.footnote,
                            color = theme.textSecondary.color,
                            modifier = Modifier.padding(top = Metrics.spacing12),
                        )
                    }
                }
            }
        }
    }
}

/** Said under a note longer than is shown here. */
internal const val NOTE_GOES_ON = "This note goes on in the book."

/** Material's handle, with its own padding. */
private val HandleHeight = 48.dp

@Composable
private fun NoteButton(label: String, theme: ReaderTheme, tag: String, onClick: () -> Unit) {
    TextButton(
        onClick = onClick,
        shape = if (theme.isEInk) RoundedCornerShape(EInk.radius) else ButtonDefaults.textShape,
        colors = ButtonDefaults.textButtonColors(contentColor = theme.link.color),
        border = if (theme.isEInk) BorderStroke(EInk.outline, theme.text.color) else null,
        modifier = Modifier.testTag(tag),
    ) {
        Text(label, style = Typography.callout, maxLines = 1)
    }
}

/** The note's words, laid out and drawn by what lays out and draws the page's. */
@Composable
private fun NoteText(model: ReaderModel, note: OpenNote, links: ReaderLinks) {
    val density = LocalDensity.current
    val style = model.style
    val focus = remember { FocusRequester() }
    val exploring = rememberTouchExploration()
    LaunchedEffect(note, exploring) { if (exploring) runCatching { focus.requestFocus() } }
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        val width = constraints.maxWidth
        val layout = remember(note, style, width) { model.layOutNote(note, width.toDouble()) }
        val page = layout.pages.firstOrNull() ?: return@BoxWithConstraints
        val height = with(density) { ceil(layout.contentHeight(page)).toFloat().toDp() }
        val reach = with(density) { LINK_REACH.toPx().toDouble() }
        Box(
            Modifier
                .fillMaxWidth()
                .height(height)
                .testTag("reader.note.text")
                .focusRequester(focus)
                .focusable(enabled = exploring)
                .clearAndSetSemantics {
                    contentDescription = layout.spokenText(page)
                    customActions = layout.links.take(ReaderLinks.MOST_SPOKEN).map { link ->
                        CustomAccessibilityAction(spokenName(link, layout)) {
                            links.followFromNote(link)
                            true
                        }
                    }
                }
                .pointerInput(layout) {
                    detectTapGestures { at -> layout.link(at.x.toDouble(), at.y.toDouble(), page, reach)?.let(links::followFromNote) }
                },
        ) {
            Canvas(Modifier.matchParentSize()) {
                drawIntoCanvas { PageDrawing.draw(it.nativeCanvas, layout, page) }
            }
        }
    }
}

/** A link by its own words in the text it stands in: see [ReaderLinks.spokenName]. */
internal fun spokenName(link: ChapterLink, layout: ChapterLayout): String =
    ReaderLinks.spokenName(link, layout.text.substring(link.range.location, link.range.end))
