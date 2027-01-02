package com.benjaminissa.issareader.app.ui.personal

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.BottomSheetDefaults
import androidx.compose.material3.CenterAlignedTopAppBar
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.SheetValue
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.Saver
import androidx.compose.ui.Alignment
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTagsAsResourceId
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.model.Allowed
import com.benjaminissa.issareader.app.model.BookAlert
import com.benjaminissa.issareader.app.ui.book.BookAlertDialog
import com.benjaminissa.issareader.app.ui.shell.appModel
import com.benjaminissa.issareader.core.IssaJson
import com.benjaminissa.issareader.core.Session
import com.benjaminissa.issareader.ui.BackButton
import com.benjaminissa.issareader.ui.DialogTextButton
import com.benjaminissa.issareader.ui.EInk
import com.benjaminissa.issareader.ui.Metrics
import com.benjaminissa.issareader.ui.Overline
import com.benjaminissa.issareader.ui.Palette
import com.benjaminissa.issareader.ui.PaperSheet
import com.benjaminissa.issareader.ui.Symbols
import com.benjaminissa.issareader.ui.SystemText
import com.benjaminissa.issareader.ui.Typography
import com.benjaminissa.issareader.ui.dashedOutline

/** What the signed-in account may do, kept up with what the server says. */
@Composable
internal fun allowed(): Allowed {
    val app = appModel
    val session = app.session
    val state = session?.state?.collectAsState()?.value
    return Allowed.of((state as? Session.State.SignedIn)?.user, app.shelves.state.collectAsState().value)
}

/** Keeps something half-made over the app being drawn again from nothing, as a change of theme or text size does. */
internal inline fun <reified T : Any> jsonSaver(): Saver<T, String> =
    Saver(save = { IssaJson.encodeToString(it) }, restore = { runCatching { IssaJson.decodeFromString<T>(it) }.getOrNull() })

/**
 * A sheet for something about a book that is the reader's own.
 *
 * @param wholeHeight the full height from the start, for one with a bar and a
 *   list of its own. Otherwise as tall as what is in it.
 * @param holds while true it does not go with a swipe or Back: something
 *   half-made would go with it.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun PersonalSheet(onDismiss: () -> Unit, wholeHeight: Boolean = true, holds: Boolean = false, content: @Composable () -> Unit) {
    val isHeld by rememberUpdatedState(holds)
    val app = appModel
    if (holds) {
        DisposableEffect(app) {
            app.sheetsHeld += 1
            onDispose { app.sheetsHeld -= 1 }
        }
    }
    PaperSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(
            skipPartiallyExpanded = true,
            confirmValueChange = { it != SheetValue.Hidden || !isHeld },
        ),
        dragHandle = { BottomSheetDefaults.DragHandle(color = Palette.borderStrong) },
        contentColor = Palette.ink,
        tonalElevation = 0.dp,
        contentWindowInsets = { WindowInsets.navigationBars.union(WindowInsets.ime) },
    ) {
        // A panel's sheet is outlined, and Material draws the outline of one
        // that stops part-way up in the wrong place.
        Box(if (wholeHeight || Palette.isEInk) Modifier.fillMaxSize() else Modifier.fillMaxWidth()) { content() }
    }
}

/** One screen of a sheet: its bar, what it holds, and what stays along the bottom. */
@OptIn(ExperimentalMaterial3Api::class, ExperimentalComposeUiApi::class)
@Composable
internal fun SheetPage(
    title: String,
    tag: String,
    modifier: Modifier = Modifier,
    onBack: (() -> Unit)? = null,
    leading: @Composable () -> Unit = {},
    trailing: @Composable RowScope.() -> Unit = {},
    bottom: @Composable () -> Unit = {},
    content: @Composable (Modifier) -> Unit,
) {
    Column(modifier.fillMaxSize().background(Palette.paper).semantics { testTagsAsResourceId = true }.testTag(tag)) {
        CenterAlignedTopAppBar(
            title = {
                Text(
                    title, style = SystemText.navigationTitle, maxLines = 1, overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.semantics { heading() },
                )
            },
            navigationIcon = { if (onBack != null) BackButton(onBack, Modifier.padding(start = Metrics.spacing8)) else leading() },
            actions = trailing,
            windowInsets = WindowInsets(0),
            colors = TopAppBarDefaults.topAppBarColors(containerColor = Palette.paper, titleContentColor = Palette.ink),
        )
        content(Modifier.weight(1f).fillMaxWidth())
        bottom()
    }
}

/** A word in a sheet's bar: "Cancel", "Save". */
@Composable
internal fun BarButton(title: String, onClick: () -> Unit, modifier: Modifier = Modifier, enabled: Boolean = true, strong: Boolean = false) {
    // A panel draws no half-tones: what cannot be pressed is dashed instead.
    val dashed = if (Palette.isEInk && !enabled) Modifier.dashedOutline(Palette.ink, EInk.radius) else Modifier
    DialogTextButton(onClick, modifier = modifier.then(dashed), enabled = enabled) {
        Text(
            title,
            style = SystemText.body.copy(fontWeight = if (strong) FontWeight.SemiBold else FontWeight.Normal),
            color = if (enabled) Palette.accentText else Palette.inkTertiary,
            maxLines = 1,
        )
    }
}

/** A heading with what can be done about it at the other end. */
@Composable
internal fun SectionHeading(title: String, modifier: Modifier = Modifier, action: String? = null, actionLabel: String? = null, actionTag: String = "", onAction: () -> Unit = {}) {
    Row(modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Overline(title, Modifier.weight(1f).semantics { heading() })
        if (action != null) {
            Box(
                // A full target around the word, which leaves the heading as far
                // from its section as the ones with no button.
                Modifier
                    .height(20.dp)
                    .wrapContentHeight(unbounded = true)
                    .widthIn(min = 44.dp)
                    .heightIn(min = if (Palette.isEInk) EInk.target else 44.dp)
                    .clickable(role = Role.Button, onClick = onAction)
                    .testTag(actionTag)
                    .then(if (actionLabel != null) Modifier.semantics { contentDescription = actionLabel } else Modifier),
                contentAlignment = Alignment.CenterEnd,
            ) { LinkText(action) }
        }
    }
}

/** A word that is a button: in the accent, and underlined where there is no accent. */
@Composable
internal fun LinkText(text: String, modifier: Modifier = Modifier) {
    Text(
        text,
        modifier = modifier,
        style = Typography.callout.copy(
            fontWeight = FontWeight.SemiBold, textDecoration = if (Palette.isEInk) TextDecoration.Underline else null,
        ),
        color = Palette.accentText,
        maxLines = 1,
    )
}

/** The card the book page's own sections stand on. */
@Composable
internal fun Modifier.card(): Modifier {
    val shape = RoundedCornerShape(if (Palette.isEInk) EInk.radius else Metrics.radiusMedium)
    val drawn = fillMaxWidth().clip(shape).background(Palette.surface)
    return if (Palette.isEInk) drawn.border(EInk.outline, Palette.ink, shape) else drawn
}

/** An outlined button for something done to this book. */
@Composable
internal fun Pill(title: String, onClick: () -> Unit, modifier: Modifier = Modifier, symbol: Int? = null, enabled: Boolean = true) {
    val eink = Palette.isEInk
    val shape = if (eink) RoundedCornerShape(EInk.radius) else CircleShape
    val color = if (enabled) Palette.accentText else Palette.inkTertiary
    Box(
        modifier
            .heightIn(min = if (eink) EInk.target else 44.dp)
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        Row(
            Modifier
                .heightIn(min = 36.dp)
                .then(
                    if (eink && !enabled) Modifier.dashedOutline(Palette.ink, EInk.radius)
                    else Modifier.border(if (eink) EInk.outline else 1.dp, if (enabled) Palette.outline else Palette.borderStrong, shape),
                )
                .padding(horizontal = Metrics.spacing16),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(Metrics.spacing8),
        ) {
            if (symbol != null) Icon(painterResource(symbol), contentDescription = null, tint = color, modifier = Modifier.size(18.dp))
            Text(title, style = Typography.callout.copy(fontWeight = FontWeight.SemiBold), color = color, maxLines = 1)
        }
    }
}

/**
 * Chosen, or not: Material's checkbox, drawn so that it is told by its shape as
 * well as its colour. The row it is on is what is pressed.
 */
@Composable
internal fun TickMark(isOn: Boolean, size: Dp = 24.dp) {
    val shape = RoundedCornerShape(4.dp)
    Box(
        Modifier
            .size(size)
            .then(
                if (isOn) Modifier.background(Palette.tangerineButton, shape)
                else Modifier.border(if (Palette.isEInk) EInk.outline else 1.5.dp, Palette.outline, shape),
            ),
        contentAlignment = Alignment.Center,
    ) {
        if (isOn) Icon(painterResource(Symbols.checkmark), contentDescription = null, tint = Color.White, modifier = Modifier.size(size - 6.dp))
    }
}

/** Says what the server would not do. */
@Composable
internal fun Tells(problem: String?, title: String = "That didn’t work", onDismiss: () -> Unit) {
    if (problem != null) BookAlertDialog(BookAlert(title, problem), onDismiss)
}

/** A row's two lines: what it is, and a line about it. */
@Composable
internal fun RowScope.TwoLines(title: String, caption: String?, modifier: Modifier = Modifier) {
    Column(modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
        Text(title, style = Typography.body, color = Palette.ink)
        if (caption != null) Text(caption, style = Typography.footnote, color = Palette.inkSecondary)
    }
}

@Composable
internal fun Gap(size: Dp) = Spacer(Modifier.size(size))

/** "6 books". */
internal fun bookCount(count: Int): String = if (count == 1) "1 book" else "$count books"
