package com.benjaminissa.issareader.app.ui.catalogs

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsFocusedAsState
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.input.KeyboardActionHandler
import androidx.compose.foundation.text.input.TextFieldLineLimits
import androidx.compose.foundation.text.input.TextFieldState
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.benjaminissa.issareader.ui.EInk
import com.benjaminissa.issareader.ui.Metrics
import com.benjaminissa.issareader.ui.Palette
import com.benjaminissa.issareader.ui.PrimaryButton
import com.benjaminissa.issareader.ui.Symbols
import com.benjaminissa.issareader.ui.SystemText
import com.benjaminissa.issareader.ui.einkOutline
import com.benjaminissa.issareader.ui.hex

/**
 * The type of the sign-in screen and the screens a reader without
 * Storyteller goes on to, as 1.11.0's design draws them.
 *
 * The system's face at the iPhone's sizes, as Settings and the Ask AI pages
 * are here: Roboto where the iPhone draws SF Pro. The design is drawn at
 * exactly those sizes — 34, 17, 16, 15, 13, 12 — in `sp`, so they follow the
 * reader's text size, which the design counts on ("at larger text sizes the
 * button label wraps to a second line and the button grows").
 */
internal object BoardType {
    /** "Welcome.", "Add your books.": 34 semibold, a line height of 1.12, tracking −.01 em. */
    val title: TextStyle
        get() = SystemText.largeTitle.copy(fontWeight = FontWeight.SemiBold, lineHeight = 38.sp, letterSpacing = TITLE_TRACKING.sp)

    /** "On this phone": 34 bold. */
    val listTitle: TextStyle get() = SystemText.largeTitle.copy(letterSpacing = TITLE_TRACKING.sp)

    /** The line under a title, a field's text: 17, a line height of 1.35. */
    val body: TextStyle get() = SystemText.body.copy(lineHeight = 23.sp)

    /** A filled button's label, a card's title, a page's title: 17 semibold. */
    val emphasis: TextStyle get() = SystemText.headline

    /** An outlined button's label, a row's title: 16 semibold. */
    val row: TextStyle get() = SystemText.callout.copy(fontWeight = FontWeight.SemiBold)

    /** A card's description, the list's own lead: 15. */
    val detail: TextStyle get() = SystemText.subheadline

    /** A found chip's title: 15 semibold. */
    val detailEmphasis: TextStyle get() = SystemText.subheadline.copy(fontWeight = FontWeight.SemiBold)

    /** A quiet link: 15 medium. */
    val link: TextStyle get() = SystemText.subheadline.copy(fontWeight = FontWeight.Medium)

    /** Helpers, captions, a row's second line: 13. */
    val caption: TextStyle get() = SystemText.footnote

    /** The small-caps label over a field or a section: 12 medium, tracking .14 em. */
    val label: TextStyle get() = SystemText.caption1.copy(fontWeight = FontWeight.Medium, letterSpacing = LABEL_TRACKING.sp)

    /** The label's letter-spacing: .14 em of 12 points. */
    private const val LABEL_TRACKING = 1.68f

    /** A title's: −.01 em of 34 points. */
    private const val TITLE_TRACKING = -0.34f
}

/** The small-caps label: "ISSA READER", "SERVER", "CATALOGS". */
@Composable
internal fun BoardLabel(text: String, modifier: Modifier = Modifier, color: Color = Palette.inkCaption) {
    Text(text.uppercase(), modifier = modifier, style = BoardType.label, color = color)
}

/** A helper or caption: 13 points in the caption ink. */
@Composable
internal fun BoardCaption(
    text: String,
    modifier: Modifier = Modifier,
    color: Color = Palette.inkCaption,
    textAlign: TextAlign? = null,
) {
    Text(text, modifier = modifier, style = BoardType.caption, color = color, textAlign = textAlign)
}

/**
 * A text field as the design draws one: at least 48 tall, a 12 radius, a
 * 1-point border, the surface behind it. The border turns the accent while
 * the field has focus, where Material's outlined field would.
 *
 * @param label the field's name to a screen reader: its prompt is an example,
 *   not a name.
 */
@Composable
internal fun BoardField(
    value: String,
    onValueChange: (String) -> Unit,
    label: String,
    modifier: Modifier = Modifier,
    placeholder: String? = null,
    keyboardOptions: KeyboardOptions = KeyboardOptions.Default,
    keyboardActions: KeyboardActions = KeyboardActions.Default,
    visualTransformation: VisualTransformation = VisualTransformation.None,
) {
    val interaction = remember { MutableInteractionSource() }
    val focused by interaction.collectIsFocusedAsState()
    BasicTextField(
        value = value,
        onValueChange = onValueChange,
        modifier = modifier.fillMaxWidth().semantics { contentDescription = label },
        textStyle = BoardType.body.copy(color = Palette.ink),
        singleLine = true,
        cursorBrush = SolidColor(Palette.tangerine),
        interactionSource = interaction,
        keyboardOptions = keyboardOptions,
        keyboardActions = keyboardActions,
        visualTransformation = visualTransformation,
        decorationBox = { field -> BoardFieldBox(focused, placeholder.takeIf { value.isEmpty() }, field) },
    )
}

/**
 * The same field over a [TextFieldState], which holds its own text: the one
 * a dialog uses.
 *
 * The field above, in a dialog's window, never lets a Robolectric test come
 * to rest — any value-and-callback field does it there, focused or not —
 * and a dialog that cannot be opened in a test cannot have its button tested.
 * This is the field Compose's text input is moving to, and it is quiet there.
 */
@Composable
internal fun BoardField(
    state: TextFieldState,
    label: String,
    modifier: Modifier = Modifier,
    keyboardOptions: KeyboardOptions = KeyboardOptions.Default,
    onKeyboardAction: KeyboardActionHandler? = null,
) {
    val interaction = remember { MutableInteractionSource() }
    val focused by interaction.collectIsFocusedAsState()
    BasicTextField(
        state = state,
        modifier = modifier.fillMaxWidth().semantics { contentDescription = label },
        textStyle = BoardType.body.copy(color = Palette.ink),
        keyboardOptions = keyboardOptions,
        onKeyboardAction = onKeyboardAction,
        lineLimits = TextFieldLineLimits.SingleLine,
        interactionSource = interaction,
        cursorBrush = SolidColor(Palette.tangerine),
        decorator = { field -> BoardFieldBox(focused, placeholder = null, field) },
    )
}

/** What either field is drawn in: the surface, the border that turns the accent with the focus, and the prompt of an empty one. */
@Composable
private fun BoardFieldBox(focused: Boolean, placeholder: String?, field: @Composable () -> Unit) {
    val shape = RoundedCornerShape(BoardRadius)
    Box(
        Modifier
            .fillMaxWidth()
            .heightIn(min = 48.dp)
            .background(Palette.surface, shape)
            .border(if (focused && Palette.isEInk) EInk.focusRing else 1.dp, if (focused) Palette.tangerine else Palette.borderStrong, shape)
            .padding(horizontal = Metrics.spacing12),
        contentAlignment = Alignment.CenterStart,
    ) {
        if (placeholder != null) Text(placeholder, style = BoardType.body, color = Palette.inkCaption, maxLines = 1)
        field()
    }
}

/** The radius of a field and of a button. */
internal val BoardRadius: Dp = 12.dp

/** A card: a 1-point border on the surface. */
@Composable
internal fun Modifier.boardCard(radius: Dp = 16.dp, border: Color = Palette.borderStrong): Modifier {
    val shape = RoundedCornerShape(radius)
    return background(Palette.surface, shape).border(if (Palette.isEInk) EInk.outline else 1.dp, border, shape)
}

/**
 * The screen's one filled button: deep tangerine under a white label, at
 * least 50 tall, darker while it is held.
 *
 * The fill used to be the lighter tangerine, which white text reads poorly
 * on (2.7:1); this one is 6:1.
 *
 * E-Ink mode's is the design system's own, which has no second shade to
 * darken to and says so in outline.
 *
 * @param dimsWhenDisabled whether the button fades while it cannot be
 *   pressed. Not on the sign-in form, whose button waits on an address in
 *   full colour, as it always has and as the design draws it.
 */
@Composable
internal fun BoardFilledButton(
    title: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    working: Boolean = false,
    trailingIcon: Int? = null,
    dimsWhenDisabled: Boolean = true,
) {
    if (Palette.isEInk) {
        PrimaryButton(title, onClick, modifier, enabled = enabled, working = working, trailingIcon = trailingIcon)
        return
    }
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val shape = RoundedCornerShape(BoardRadius)
    Row(
        modifier
            .fillMaxWidth()
            .alpha(if (enabled || !dimsWhenDisabled) 1f else 0.5f)
            .heightIn(min = 50.dp)
            .clip(shape)
            .background(Palette.tangerineButton.copy(alpha = if (pressed) 0.82f else 1f))
            .clickable(interactionSource = interaction, indication = null, enabled = enabled && !working, role = Role.Button, onClick = onClick)
            .padding(horizontal = Metrics.spacing16, vertical = 10.dp),
        horizontalArrangement = Arrangement.spacedBy(Metrics.spacing8, Alignment.CenterHorizontally),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (working) CircularProgressIndicator(color = Color.White, strokeWidth = 2.dp, modifier = Modifier.size(18.dp))
        Text(title, style = BoardType.emphasis, color = Color.White, textAlign = TextAlign.Center, modifier = Modifier.weight(1f, fill = false))
        if (!working && trailingIcon != null) {
            Icon(painterResource(trailingIcon), contentDescription = null, tint = Color.White, modifier = Modifier.size(18.dp))
        }
    }
}

/** The ordinary outlined button, or the one that warns. */
internal enum class BoardTone {
    PLAIN,

    /**
     * A red edge and red words, for the sign-in that would cross the network
     * in the clear.
     */
    WARNING,
}

/**
 * An outlined button: at least 52 tall, growing with a label that wraps, on
 * the surface.
 */
@Composable
internal fun BoardOutlinedButton(
    title: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    working: Boolean = false,
    tone: BoardTone = BoardTone.PLAIN,
    leadingIcon: Int? = null,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val warning = tone == BoardTone.WARNING
    val ink = if (warning) Palette.alert else Palette.ink
    val edge = if (warning) Palette.alert else Palette.outline
    val shape = RoundedCornerShape(BoardRadius)
    // A panel draws no half-tones: a button that cannot be pressed is dashed
    // there, as the filled one is, and a held one is not faded.
    val faded = !Palette.isEInk && (pressed || !enabled)
    Row(
        modifier
            .fillMaxWidth()
            .alpha(if (!faded) 1f else if (pressed) 0.7f else 0.5f)
            .heightIn(min = 52.dp)
            .background(Palette.surface, shape)
            .border(if (warning || Palette.isEInk) 1.5.dp else 1.dp, if (Palette.isEInk && !enabled) Palette.inkTertiary else edge, shape)
            .clip(shape)
            .clickable(interactionSource = interaction, indication = null, enabled = enabled && !working, role = Role.Button, onClick = onClick)
            .padding(horizontal = Metrics.spacing16, vertical = 10.dp),
        horizontalArrangement = Arrangement.spacedBy(Metrics.spacing8, Alignment.CenterHorizontally),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (working && !Palette.isEInk) {
            CircularProgressIndicator(color = ink, strokeWidth = 2.dp, modifier = Modifier.size(18.dp))
        } else if (leadingIcon != null) {
            Icon(painterResource(leadingIcon), contentDescription = null, tint = ink, modifier = Modifier.size(22.dp))
        }
        Text(
            title,
            style = BoardType.row,
            color = if (Palette.isEInk && !enabled) Palette.inkTertiary else ink,
            textAlign = TextAlign.Center,
            modifier = Modifier.weight(1f, fill = false),
        )
    }
}

/**
 * A quiet link: a full-width target with one underlined line in it, 44 tall.
 *
 * Fainter while it is held, and not while it waits: the sign-in form's
 * device-code link waits on an address beside a button that waits in full
 * colour, and fading it would wash it out.
 */
@Composable
internal fun BoardLink(title: String, onClick: () -> Unit, modifier: Modifier = Modifier, enabled: Boolean = true) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val underline = if (Palette.isEInk) Palette.ink else Palette.borderStrong
    Box(
        modifier
            .fillMaxWidth()
            .heightIn(min = if (Palette.isEInk) EInk.target else 44.dp)
            .clickable(interactionSource = interaction, indication = null, enabled = enabled, role = Role.Button, onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            title,
            style = BoardType.link,
            color = Palette.inkCaption,
            textAlign = TextAlign.Center,
            modifier = Modifier
                .alpha(if (pressed && !Palette.isEInk) 0.6f else 1f)
                // The design's underline sits 3 under the text, in the
                // border's colour; a text decoration's cannot be moved.
                .padding(bottom = 3.dp)
                .drawBehind {
                    val y = size.height + 3.dp.toPx() - 0.5.dp.toPx()
                    drawLine(underline, Offset(0f, y), Offset(size.width, y), strokeWidth = 1.dp.toPx())
                },
        )
    }
}

/**
 * A cover with a book's spine drawn down its leading edge: the design's row
 * thumbnail, 44 by 62 with a 4 radius.
 *
 * The spine is 5 of shading: ink at 18% on a light cover, white at 14% on a
 * dark one. Which a cover is cannot be known without reading its pixels, so
 * both are laid on, each in the blend that only shows on its own kind:
 * multiply does nothing to a dark cover, screen nothing to a light one.
 *
 * A panel would dither the shading to grey, so E-Ink mode draws the spine as
 * one line instead.
 */
@Composable
internal fun SpineCover(
    modifier: Modifier = Modifier,
    width: Dp = 44.dp,
    height: Dp = 62.dp,
    content: @Composable BoxScope.() -> Unit,
) {
    val eink = Palette.isEInk
    val ink = Palette.ink
    val shape = RoundedCornerShape(4.dp)
    Box(
        modifier
            .size(width, height)
            .clip(shape)
            // Its own layer, so the two blends read the cover and nothing
            // that happens to be behind it.
            .graphicsLayer { compositingStrategy = CompositingStrategy.Offscreen }
            .drawWithContent {
                drawContent()
                val spine = Size(5.dp.toPx(), size.height)
                if (eink) {
                    drawLine(ink, Offset(spine.width, 0f), Offset(spine.width, size.height), strokeWidth = 1.dp.toPx())
                } else {
                    drawRect(hex(0x221F1A, alpha = 0.18f), size = spine, blendMode = BlendMode.Multiply)
                    drawRect(Color.White.copy(alpha = 0.14f), size = spine, blendMode = BlendMode.Screen)
                }
            }
            .border(if (eink) 1.dp else 0.5.dp, if (eink) ink else ink.copy(alpha = 0.10f), shape)
            .clearAndSetSemantics {},
    ) {
        content()
    }
}

/**
 * An icon on a rounded tile of the paper's colour: a card's 44 tile, a
 * catalog row's 36 one.
 */
@Composable
internal fun BoardIconTile(symbol: Int, modifier: Modifier = Modifier, size: Dp = 44.dp, radius: Dp = 12.dp) {
    val shape = RoundedCornerShape(radius)
    Box(
        modifier.size(size).background(Palette.paper, shape).einkOutline(shape, 1.dp),
        contentAlignment = Alignment.Center,
    ) {
        Icon(painterResource(symbol), contentDescription = null, tint = Palette.ink, modifier = Modifier.size(size * 0.55f))
    }
}

/** A row's trailing chevron. */
@Composable
internal fun BoardChevron(modifier: Modifier = Modifier) {
    Icon(
        painterResource(Symbols.chevronRight),
        contentDescription = null,
        tint = if (Palette.isEInk) Palette.ink else Palette.inkCaption,
        modifier = modifier.size(20.dp),
    )
}

/** A hairline between the rows of a grouped card. */
@Composable
internal fun BoardDivider(modifier: Modifier = Modifier, color: Color = Palette.border) {
    Box(modifier.fillMaxWidth().height(1.dp).background(color))
}
