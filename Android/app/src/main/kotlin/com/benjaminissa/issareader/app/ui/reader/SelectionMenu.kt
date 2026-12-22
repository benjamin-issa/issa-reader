package com.benjaminissa.issareader.app.ui.reader

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.dropShadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.shadow.Shadow
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.DpOffset
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.model.Clipboard
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.app.reader.lookUpTerm
import com.benjaminissa.issareader.core.model.Annotation
import com.benjaminissa.issareader.render.LookUpTerm
import com.benjaminissa.issareader.render.ReaderTheme
import com.benjaminissa.issareader.ui.EInk
import com.benjaminissa.issareader.ui.Metrics
import com.benjaminissa.issareader.ui.Palette
import com.benjaminissa.issareader.ui.PaperMenu
import com.benjaminissa.issareader.ui.Symbols
import com.benjaminissa.issareader.ui.SystemText
import com.benjaminissa.issareader.ui.color
import kotlinx.coroutines.launch

/** The tint a highlight made on an E Ink page is stored with, for the devices that can show it. */
internal val EInkHighlightTint = Annotation.Tint.entries.first()

/**
 * What to do with the selected text. Copy first, because that is what a
 * selection is usually for. On the page's own surface, not a system one: the
 * reader's theme has nothing to do with the device's.
 *
 * @param onAsk Ask about the selection (PR #27), where Ask is offered.
 * @param onLookUp the meaning of the word pressed, offered where there is one
 *   word or a short phrase to look up. Null where the app has no dictionary or
 *   the reader has turned this off.
 */
@Composable
internal fun SelectionMenu(
    model: ReaderModel,
    modifier: Modifier = Modifier,
    onAsk: (() -> Unit)? = null,
    onLookUp: ((LookUpTerm) -> Unit)? = null,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val theme = model.style.theme
    var tints by remember { mutableStateOf(false) }
    Row(
        modifier
            .then(if (theme.isEInk) Modifier else Modifier.dropShadow(CircleShape, Shadow(radius = 12.dp, color = Color.Black.copy(alpha = 0.15f), offset = DpOffset(0.dp, 4.dp))))
            .background(theme.background.color, CircleShape)
            .border(if (theme.isEInk) EInk.outline else 1.dp, theme.ink(0.15).color, CircleShape)
            .padding(horizontal = Metrics.spacing8, vertical = Metrics.spacing4),
        // Six of E-Ink mode's larger targets are as wide as the smallest phone, with nothing between them.
        horizontalArrangement = Arrangement.spacedBy(if (theme.isEInk) 0.dp else Metrics.spacing4),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        MenuGlyph(Symbols.docOnDoc, "Copy", theme) {
            model.selectedText?.let { Clipboard.copy(context, it) }
            model.clearSelection()
        }
        Box {
            MenuGlyph(Symbols.highlighter, "Highlight", theme) {
                // A page that can't show a tint has none to offer: one action.
                if (theme.isEInk) model.annotate(Annotation.Kind.HIGHLIGHT, EInkHighlightTint) else tints = true
            }
            PaperMenu(expanded = tints, onDismissRequest = { tints = false }) {
                for (tint in Annotation.Tint.entries) {
                    DropdownMenuItem(
                        text = { Text(tint.title, style = SystemText.body, color = Palette.ink) },
                        // A filled circle in the tint with a 0.5 dp ring at 50% grey (alpha 0.6),
                        // as the iPhone draws it, so Slate does not vanish on a dark menu.
                        trailingIcon = {
                            Box(
                                Modifier
                                    .size(18.dp)
                                    .background(ReaderPalette.color(tint), CircleShape)
                                    .border(0.5.dp, Color(0.5f, 0.5f, 0.5f, 0.6f), CircleShape)
                                    .testTag("reader.swatch.${tint.name}"),
                            )
                        },
                        onClick = {
                            tints = false
                            model.annotate(Annotation.Kind.HIGHLIGHT, tint)
                        },
                    )
                }
            }
        }
        val term = if (onLookUp != null) model.lookUpTerm else null
        if (onLookUp != null && term != null) {
            MenuGlyph(Symbols.characterBookClosed, "Look Up", theme, tag = "reader.selection.lookUp") { onLookUp(term) }
        }
        if (model.hasNarration) {
            MenuGlyph(Symbols.playCircle, "Play", theme) {
                scope.launch {
                    model.playSelection()
                    model.clearSelection()
                }
            }
        }
        if (onAsk != null) MenuGlyph(Symbols.sparkles, "Ask", theme, tag = "reader.selection.ask", onClick = onAsk)
        MenuGlyph(Symbols.xmark, "Done", theme) { model.clearSelection() }
    }
}

@Composable
private fun MenuGlyph(icon: Int, label: String, theme: ReaderTheme, tag: String? = null, onClick: () -> Unit) {
    Box(
        Modifier
            .then(if (tag != null) Modifier.testTag(tag) else Modifier)
            .size(if (theme.isEInk) EInk.target else 40.dp)
            .clickable(
                interactionSource = remember { MutableInteractionSource() },
                indication = glyphIndication(20.dp),
                role = Role.Button,
                onClickLabel = null,
                onClick = onClick,
            )
            .semantics { contentDescription = label },
        contentAlignment = Alignment.Center,
    ) {
        Icon(painterResource(icon), contentDescription = null, tint = theme.text.color, modifier = Modifier.size(22.dp))
    }
}
