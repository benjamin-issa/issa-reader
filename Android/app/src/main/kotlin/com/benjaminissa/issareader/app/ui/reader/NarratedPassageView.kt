package com.benjaminissa.issareader.app.ui.reader

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.text.TextAutoSize
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.sp
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.app.reader.placeTitle
import com.benjaminissa.issareader.app.ui.settings.observe
import com.benjaminissa.issareader.render.NarratedPassage
import com.benjaminissa.issareader.render.ReaderTheme
import com.benjaminissa.issareader.ui.Metrics
import com.benjaminissa.issareader.ui.Typography
import com.benjaminissa.issareader.ui.color

/**
 * The sentence being read and the paragraph around it, set large enough to
 * follow from across a desk: the upright half of a foldable propped open like
 * a laptop, above the player (1.12.1). Ported from `NarratedPassageView.swift`.
 *
 * Not a page. The page stays where it was underneath, and this is only a view
 * of what the voice is on, so it never moves the reader's place.
 */
@Composable
fun NarratedPassageView(model: ReaderModel, modifier: Modifier = Modifier) {
    // Whether it is speaking is the player's to know, and no state of the model's.
    model.readalong?.player.observe()
    val theme = model.style.theme
    val dimmed = theme.text.color.copy(alpha = 0.55f)
    val large = TextStyle(fontFamily = FontFamily.Serif, fontSize = 25.sp, lineHeight = 38.sp)
    Column(
        modifier
            .fillMaxSize()
            .padding(horizontal = Metrics.spacing48)
            .padding(top = Metrics.spacing32)
            .semantics(mergeDescendants = true) {}
            .testTag("reader.narratedPassage"),
        verticalArrangement = Arrangement.spacedBy(Metrics.spacing12),
    ) {
        val title = model.placeTitle
        if (title.isNotEmpty()) {
            BasicText(
                title.uppercase(),
                style = Typography.caption.copy(fontWeight = FontWeight.SemiBold, letterSpacing = 1.6.sp, color = dimmed),
                maxLines = 1,
            )
        }
        val passage = model.narratedPassage
        if (passage != null) {
            // Shrinks to fit a long paragraph, no smaller than three fifths,
            // as the iPhone's does.
            BasicText(
                NarratedPassageText.attributed(passage, theme),
                style = large.copy(color = dimmed),
                autoSize = TextAutoSize.StepBased(minFontSize = 15.sp, maxFontSize = 25.sp),
            )
        } else if (!model.isPlaying) {
            // Not over a voice that is speaking, in a chapter the page is not
            // at: its name, above, is all there is to say of it here.
            BasicText("Press play to hear this book read aloud.", style = large.copy(color = dimmed))
        }
    }
}

/** The passage's words, as the view sets them. */
internal object NarratedPassageText {
    /** The paragraph dimmed, with the sentence being read in full ink on the reader's highlight. */
    fun attributed(passage: NarratedPassage, theme: ReaderTheme): AnnotatedString = buildAnnotatedString {
        append(passage.text)
        val sentence = passage.sentence
        if (sentence.length > 0) {
            addStyle(
                SpanStyle(color = theme.text.color, background = theme.accent.color.copy(alpha = 0.22f)),
                sentence.location,
                sentence.end,
            )
        }
    }
}
