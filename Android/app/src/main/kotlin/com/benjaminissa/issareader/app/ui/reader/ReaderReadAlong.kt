package com.benjaminissa.issareader.app.ui.reader

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.LinearOutSlowInEasing
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.dropShadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Outline
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.shadow.Shadow
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.paneTitle
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.DpOffset
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntRect
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Popup
import androidx.compose.ui.window.PopupPositionProvider
import androidx.compose.ui.window.PopupProperties
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.core.download.ReadAlongOffer
import com.benjaminissa.issareader.render.PageRect
import com.benjaminissa.issareader.render.ReadAlongTipPlacement
import com.benjaminissa.issareader.render.ReaderTheme
import com.benjaminissa.issareader.ui.EInk
import com.benjaminissa.issareader.ui.Palette
import com.benjaminissa.issareader.ui.Symbols
import com.benjaminissa.issareader.ui.SystemText
import com.benjaminissa.issareader.ui.color
import com.benjaminissa.issareader.ui.hex

// The read-along, offered from inside an ebook: the menu's row, the ring
// around the menu button while it downloads, and the tip.
//
// Everything here that reads `ReaderModel.readAlongOffer` is a composable of
// its own. The offer changes with every chunk of a download that arrives, and
// only what reads it is recomposed for it: read by the top bar, it would
// recompose the whole bar several times a second for a ring 31 dp across.

/** The glyph beside the row. */
internal val ReadAlongOffer.symbol: Int
    get() = when (intent) {
        ReadAlongOffer.Intent.DOWNLOAD, null -> Symbols.arrowDownCircle
        ReadAlongOffer.Intent.CANCEL -> Symbols.xmarkCircle
        ReadAlongOffer.Intent.SWITCH_TO_READ_ALONG -> Symbols.headphones
    }

/** What the ring and the tip measure, where it is not [ReadAlongTipPlacement]'s to say. */
internal object ReadAlongMetrics {
    /** From the menu button's centre to the middle of the ring's line. */
    val ringRadius: Dp = 15.5.dp
    val ringLine: Dp = 2.5.dp

    /** How much of the page's ink the ring's track is drawn in. */
    const val RING_TRACK_ALPHA = 0.14

    /** Room kept around the card inside its window, for the shadow to fall in. */
    val shadowRoom: Dp = 44.dp
}

// The ring

/**
 * The determinate ring drawn around the menu button while the read-along
 * downloads: from twelve o'clock, clockwise, with round ends, about the
 * centre of whatever it is laid over.
 *
 * E-Ink mode has no faint ink for a track and no second colour for the
 * progress, so there the track is a hairline and the progress a heavier arc
 * over it, with square ends.
 */
@Composable
internal fun ReadAlongRing(fraction: Double, theme: ReaderTheme, modifier: Modifier = Modifier) {
    val drawn by animateFloatAsState(
        fraction.coerceIn(0.0, 1.0).toFloat(), tween(200, easing = LinearEasing), label = "read-along ring",
    )
    // A picture, with nothing for a screen reader in it: the button it is
    // drawn around says the same in words.
    Canvas(modifier.testTag("reader.readAlongRing")) {
        val radius = ReadAlongMetrics.ringRadius.toPx()
        val line = ReadAlongMetrics.ringLine.toPx()
        val corner = Offset(center.x - radius, center.y - radius)
        val box = Size(radius * 2, radius * 2)
        if (theme.isEInk) {
            drawCircle(theme.text.color, radius, style = Stroke(1.dp.toPx()))
            drawArc(theme.text.color, -90f, 360f * drawn, useCenter = false, topLeft = corner, size = box, style = Stroke(line + 1.dp.toPx()))
        } else {
            drawCircle(theme.text.withAlpha(ReadAlongMetrics.RING_TRACK_ALPHA).color, radius, style = Stroke(line))
            drawArc(theme.accent.color, -90f, 360f * drawn, useCenter = false, topLeft = corner, size = box, style = Stroke(line, cap = StrokeCap.Round))
        }
    }
}

// The menu row

/**
 * The read-along's row in the reader's menu: "Download Read-Along" and its
 * size, "Cancel Download" and how far it has got, or "Switch to Read-Along".
 *
 * It hands the model what it said it would do, not whatever the offer has
 * become by the time the tap lands (`ReaderModel.performReadAlong`).
 *
 * @param onChosen closes the menu the row is in.
 */
@Composable
internal fun ReadAlongMenuRow(model: ReaderModel, onChosen: () -> Unit) {
    val offer = model.readAlongOffer
    val title = offer.menuTitle ?: return
    val intent = offer.intent ?: return
    val subtitle = offer.menuSubtitle
    DropdownMenuItem(
        text = {
            Column(Modifier.padding(vertical = 8.dp)) {
                Text(title, style = SystemText.body, color = Palette.ink)
                if (subtitle != null) Text(subtitle, style = SystemText.footnote, color = Palette.inkSecondary)
            }
        },
        trailingIcon = { Icon(painterResource(offer.symbol), contentDescription = null, tint = Palette.ink) },
        modifier = Modifier.testTag("reader.readAlong"),
        onClick = {
            onChosen()
            model.performReadAlongSoon(intent)
        },
    )
}

// The tip

/** The tip's words: the design's, and the same on every platform. */
internal object ReadAlongTipCopy {
    const val TITLE = "Listen with the read-along"
    const val MESSAGE = "Only the ebook is on this device. Download the read-along to hear this book read aloud."
    const val CLOSE = "Close"
}

/**
 * The colours the tip is drawn in.
 *
 * Over the page it follows the page's theme, as everything the reader draws
 * there does: the design's own values on the two light pages, the page's
 * surface and inks on the two dark ones, and on E-Ink's page black on white
 * with outlines where the others have tints.
 */
internal class ReadAlongTipInk(theme: ReaderTheme) {
    val surface: Color
    val title: Color
    val body: Color
    val iconFill: Color
    val iconGlyph: Color
    val hairline: Color

    /** Null where nothing casts one: an E Ink page. */
    val shadow: Color?
    val closeFill: Color

    /** The Download button: the same fill and white label on every ground but E-Ink's, which has black. */
    val button: Color
    val buttonLabel: Color = Color.White
    val isEInk: Boolean = theme.isEInk

    init {
        when {
            theme.isEInk -> {
                surface = theme.background.color
                title = theme.text.color
                body = theme.text.color
                iconFill = theme.background.color
                iconGlyph = theme.text.color
                hairline = theme.text.color
                shadow = null
                closeFill = theme.background.color
                button = theme.text.color
            }
            theme.isDark -> {
                surface = theme.background.color
                title = theme.text.color
                body = theme.textSecondary.color
                iconFill = theme.accent.withAlpha(0.18).color
                iconGlyph = theme.accent.color
                hairline = theme.text.withAlpha(0.16).color
                shadow = Color.Black.copy(alpha = 0.4f)
                closeFill = theme.text.withAlpha(0.08).color
                button = hex(BUTTON)
            }
            else -> {
                surface = hex(0xFCFAF5)
                title = hex(INK)
                body = hex(0x5F584C)
                iconFill = hex(0xF8E6D3)
                iconGlyph = hex(BUTTON)
                hairline = hex(INK, 0.16f)
                shadow = hex(INK, 0.24f)
                closeFill = hex(INK, 0.08f)
                button = hex(BUTTON)
            }
        }
    }

    private companion object {
        const val INK = 0x221F1A
        const val BUTTON = 0x9A4E14
    }
}

/**
 * The tip's outline: a card with round corners and an arrow rising from its
 * top edge towards the menu button. One contour, so the hairline around it
 * does not cross where the arrow joins.
 *
 * @param arrowX the arrow's centre from the left edge.
 */
internal class ReadAlongTipBubble(private val arrowX: Dp, private val cornerRadius: Dp) : Shape {
    override fun createOutline(size: Size, layoutDirection: LayoutDirection, density: Density): Outline = with(density) {
        val top = ReadAlongTipPlacement.ARROW_HEIGHT.dp.toPx()
        val half = ReadAlongTipPlacement.ARROW_WIDTH.dp.toPx() / 2
        val radius = minOf(cornerRadius.toPx(), size.width / 2, (size.height - top) / 2).coerceAtLeast(0f)
        val x = arrowX.toPx()
        val path = Path().apply {
            moveTo(radius, top)
            lineTo(x - half, top)
            lineTo(x, 0f)
            lineTo(x + half, top)
            lineTo(size.width - radius, top)
            arcTo(Rect(size.width - radius * 2, top, size.width, top + radius * 2), -90f, 90f, false)
            lineTo(size.width, size.height - radius)
            arcTo(Rect(size.width - radius * 2, size.height - radius * 2, size.width, size.height), 0f, 90f, false)
            lineTo(radius, size.height)
            arcTo(Rect(0f, size.height - radius * 2, radius * 2, size.height), 90f, 90f, false)
            lineTo(0f, top + radius)
            arcTo(Rect(0f, top, radius * 2, top + radius * 2), 180f, 90f, false)
            close()
        }
        Outline.Generic(path)
    }
}

/**
 * The tip over the page: the card hanging from the menu button, in a window
 * of its own, so a tap anywhere outside it closes it and nothing under it —
 * the bar's own buttons, the page — also acts on the way out, and a screen
 * reader stays on the tip.
 *
 * It reads the offer for one thing, to go when there is no longer a download
 * to ask for: one started from the book's own screen, or the read-along
 * arriving by itself.
 *
 * @param button the menu button's frame in the reader's window, in pixels.
 */
@Composable
internal fun ReadAlongTip(model: ReaderModel, button: Rect) {
    val density = LocalDensity.current
    val root = LocalView.current.rootView
    val ink = remember(model.style.theme) { ReadAlongTipInk(model.style.theme) }
    val reduceMotion = rememberReduceMotion()
    val placement = with(density) {
        ReadAlongTipPlacement.resolve(
            windowWidth = root.width.toDp().value.toDouble(),
            windowHeight = root.height.toDp().value.toDouble(),
            button = PageRect(
                button.left.toDp().value.toDouble(), button.top.toDp().value.toDouble(),
                button.width.toDp().value.toDouble(), button.height.toDp().value.toDouble(),
            ),
            barBottom = button.bottom.toDp().value.toDouble(),
        )
    }
    // The card's window is a little larger than the card, for its shadow:
    // below it, and beside it as far as the window's own edges allow.
    val room = if (ink.shadow == null) 0.dp else ReadAlongMetrics.shadowRoom
    val leftRoom = minOf(room, placement.x.dp)
    val rightRoom = minOf(room, ReadAlongTipPlacement.EDGE_GAP.dp)
    val arrow = ReadAlongTipPlacement.ARROW_HEIGHT.dp
    val position = remember(placement, leftRoom, density) {
        val x = with(density) { (placement.x.dp - leftRoom).roundToPx() }
        val y = with(density) { (placement.top.dp - arrow).roundToPx() }
        object : PopupPositionProvider {
            override fun calculatePosition(
                anchorBounds: IntRect,
                windowSize: IntSize,
                layoutDirection: LayoutDirection,
                popupContentSize: IntSize,
            ): IntOffset = IntOffset(x, y)
        }
    }

    val offered = model.readAlongOffer.intent == ReadAlongOffer.Intent.DOWNLOAD
    LaunchedEffect(offered) { if (!offered) model.dismissReadAlongTip() }
    // And if the bar it hangs from goes, by any route, so does the tip.
    DisposableEffect(model) { onDispose { model.dismissReadAlongTip() } }

    val shown = remember { Animatable(if (reduceMotion) 1f else 0f) }
    LaunchedEffect(Unit) { shown.animateTo(1f, tween(200, easing = LinearOutSlowInEasing)) }

    Popup(
        popupPositionProvider = position,
        onDismissRequest = { model.dismissReadAlongTip() },
        properties = PopupProperties(focusable = true),
    ) {
        val bubble = ReadAlongTipBubble(placement.arrowX.dp, if (ink.isEInk) EInk.radius else ReadAlongTipPlacement.CORNER_RADIUS.dp)
        Box(
            Modifier
                .graphicsLayer {
                    alpha = shown.value
                    val scale = 0.96f + 0.04f * shown.value
                    scaleX = scale
                    scaleY = scale
                    transformOrigin = TransformOrigin(1f, 0f)
                }
                // The room around the card is not the card: a tap there is a
                // tap outside it.
                .pointerInput(model) { detectTapGestures { model.dismissReadAlongTip() } }
                .padding(start = leftRoom, end = rightRoom, bottom = room),
        ) {
            Box(
                Modifier
                    .width(placement.width.dp)
                    .heightIn(max = (placement.maxHeight + ReadAlongTipPlacement.ARROW_HEIGHT).dp)
                    .then(
                        ink.shadow?.let { Modifier.dropShadow(bubble, Shadow(radius = 24.dp, color = it, offset = DpOffset(0.dp, 18.dp))) }
                            ?: Modifier,
                    )
                    .background(ink.surface, bubble)
                    .border(if (ink.isEInk) EInk.outline else 0.5.dp, ink.hairline, bubble)
                    .clip(bubble)
                    // Taken by the card, so a tap on its own words is not one outside it.
                    .pointerInput(Unit) { detectTapGestures {} }
                    .semantics { paneTitle = ReadAlongTipCopy.TITLE }
                    .testTag("reader.readAlongTip")
                    .padding(top = arrow)
                    // Scrolling only if it has outgrown the window: at the
                    // largest text sizes on the smallest phone.
                    .verticalScroll(rememberScrollState()),
            ) {
                ReadAlongTipCard(model, ink, onDownload = model::downloadFromReadAlongTip, onClose = model::dismissReadAlongTip)
            }
        }
    }
}

/**
 * What the tip says and offers: the headphones, two sentences, Download and a
 * way to close it. In the system's face, as the design draws it, growing with
 * the reader's text size.
 */
@Composable
private fun ReadAlongTipCard(model: ReaderModel, ink: ReadAlongTipInk, onDownload: () -> Unit, onClose: () -> Unit) {
    val target = if (ink.isEInk) EInk.target else 44.dp
    Box {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.Top) {
                Box(
                    Modifier
                        .size(36.dp)
                        .background(ink.iconFill, CircleShape)
                        .then(if (ink.isEInk) Modifier.border(EInk.outline, ink.hairline, CircleShape) else Modifier),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(painterResource(Symbols.headphones), contentDescription = null, tint = ink.iconGlyph, modifier = Modifier.size(20.dp))
                }
                Column(
                    Modifier.weight(1f).semantics(mergeDescendants = true) {},
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    Text(
                        ReadAlongTipCopy.TITLE,
                        style = SystemText.callout.copy(fontWeight = FontWeight.SemiBold, lineHeight = 20.sp),
                        color = ink.title,
                        // Clear of the close button, which stands in the
                        // card's corner beside the first line.
                        modifier = Modifier.padding(end = target - 20.dp),
                    )
                    Text(
                        ReadAlongTipCopy.MESSAGE,
                        style = SystemText.subheadline.copy(fontSize = 14.sp, lineHeight = 19.sp),
                        color = ink.body,
                    )
                }
            }
            // A composable of its own for the size on it, which is the offer's.
            ReadAlongTipButton(model, ink, onDownload)
        }
        Box(
            Modifier
                .align(Alignment.TopEnd)
                .size(target)
                .clip(CircleShape)
                .clickable(role = Role.Button, onClick = onClose)
                .semantics { contentDescription = ReadAlongTipCopy.CLOSE }
                .testTag("reader.readAlongTip.close"),
            contentAlignment = Alignment.Center,
        ) {
            Box(
                Modifier
                    .size(28.dp)
                    .background(ink.closeFill, CircleShape)
                    .then(if (ink.isEInk) Modifier.border(EInk.outline, ink.hairline, CircleShape) else Modifier),
                contentAlignment = Alignment.Center,
            ) {
                Icon(painterResource(Symbols.xmark), contentDescription = null, tint = ink.body, modifier = Modifier.size(14.dp))
            }
        }
    }
}

/** The tip's Download button, which names the read-along's size. */
@Composable
private fun ReadAlongTipButton(model: ReaderModel, ink: ReadAlongTipInk, onClick: () -> Unit) {
    val shape = if (ink.isEInk) RoundedCornerShape(EInk.radius) else RoundedCornerShape(22.dp)
    Box(
        Modifier
            .fillMaxWidth()
            .heightIn(min = if (ink.isEInk) EInk.target else 44.dp)
            .clip(shape)
            .background(ink.button)
            .clickable(role = Role.Button, onClick = onClick)
            .padding(horizontal = 16.dp, vertical = 8.dp)
            .testTag("reader.readAlongTip.download"),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            model.readAlongOffer.tipButtonTitle,
            style = SystemText.callout.copy(fontWeight = FontWeight.SemiBold),
            color = ink.buttonLabel,
            textAlign = TextAlign.Center,
        )
    }
}
