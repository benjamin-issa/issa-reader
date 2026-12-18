package com.benjaminissa.issareader.app.ui.ask

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.benjaminissa.issareader.app.ask.AskAICopy
import com.benjaminissa.issareader.app.ask.AskDevice
import com.benjaminissa.issareader.ask.AskAnswerer
import com.benjaminissa.issareader.ask.ProviderKind
import com.benjaminissa.issareader.ui.EInk
import com.benjaminissa.issareader.ui.IssaColors
import com.benjaminissa.issareader.ui.Metrics
import com.benjaminissa.issareader.ui.Palette
import com.benjaminissa.issareader.ui.Symbols
import com.benjaminissa.issareader.ui.SystemText

/**
 * What leaves the phone, said one way everywhere: Swift's `AskDisclosure`.
 *
 * A heading, and — wherever anything is sent — the same labels: "Your
 * question", "The book so far" and "Earlier books, if you ask across the
 * series". The same band on every card, consent page, key page, manage page
 * and as the Ask sheet's caption, so a reader learns it once.
 *
 * @param sent what the labels under the heading name, in order. Empty where
 *   nothing leaves, and then no label is drawn.
 */
data class AskDisclosure(val kind: Kind, val heading: String, val sent: List<Sent>) {
    /** Green for what stays here, tangerine for what is sent, the alert's for what cannot be. */
    enum class Kind { DEVICE, PROVIDER, WARNING }

    /** One thing a place is sent, as the band names it in a label. */
    enum class Sent {
        QUESTION,
        BOOK,

        /**
         * Passages from the earlier books of a series, and only for a
         * question asked across it (1.11.0). Until build 79 no band named
         * it: the one sentence about it was the caption under the Ask
         * sheet's send buttons.
         */
        EARLIER_BOOKS,
        ;

        val title: String
            get() = when (this) {
                QUESTION -> AskAICopy.LABEL_QUESTION
                BOOK -> AskAICopy.LABEL_BOOK
                EARLIER_BOOKS -> AskAICopy.LABEL_EARLIER_BOOKS
            }

        val symbol: Int
            get() = when (this) {
                QUESTION -> Symbols.bubbleLeft
                BOOK -> Symbols.bookClosed
                EARLIER_BOOKS -> Symbols.booksVertical
            }
    }

    /** Whether any label is drawn: whenever something is sent. */
    val carriesLabels: Boolean get() = sent.isNotEmpty()

    /** The band as TalkBack reads it: the heading, then everything it names as sent. */
    val spoken: String
        get() = if (carriesLabels) "$heading: ${sent.joinToString(", ") { it.title }}" else heading

    /**
     * This band as the Ask sheet draws it for the book that is open.
     *
     * The sheet speaks for one book, so where it has no earlier book to send
     * it does not name any; Settings, which speaks for every book, always
     * does. A band that lists nothing — the phone's — lists nothing either
     * way: the phone is sent nothing, series or not.
     *
     * @param offered whether the sheet is offering to ask this question
     *   across the series: the condition its series button is drawn on.
     */
    fun offeringSeries(offered: Boolean): AskDisclosure = when {
        sent.isEmpty() -> this
        offered -> copy(sent = Sent.entries)
        else -> copy(sent = sent - Sent.EARLIER_BOOKS)
    }

    companion object {
        fun device(noun: String = AskDevice.noun) = AskDisclosure(Kind.DEVICE, AskAICopy.bandDevice(noun), sent = emptyList())

        val accounts = AskDisclosure(Kind.PROVIDER, AskAICopy.BAND_ACCOUNTS, Sent.entries)

        val chatGpt = AskDisclosure(Kind.PROVIDER, AskAICopy.BAND_CHATGPT, Sent.entries)

        fun provider(kind: ProviderKind) = AskDisclosure(Kind.PROVIDER, AskAICopy.bandProvider(kind), Sent.entries)

        fun key(kind: ProviderKind) = AskDisclosure(Kind.PROVIDER, AskAICopy.bandKey(kind), Sent.entries)

        /** A reader's own server, named by its address: Swift's `AskDisclosure.server`. */
        fun server(host: String) = AskDisclosure(Kind.PROVIDER, AskAICopy.bandServer(host), Sent.entries)

        fun warning(sentence: String) = AskDisclosure(Kind.WARNING, sentence, sent = emptyList())

        /**
         * The Ask sheet's caption for where this question goes: the phone's
         * band, or what a provider is sent and on whose bill. For one book:
         * the sheet adds the earlier books where it offers to send them
         * ([offeringSeries]).
         *
         * @param chatGptPlan whether the reader asks the provider through a
         *   ChatGPT sign-in rather than a key.
         * @param serverHost the reader's own server by its address, for that
         *   answerer; without one the caption says "your AI server".
         */
        fun caption(answerer: AskAnswerer, chatGptPlan: Boolean = false, noun: String = AskDevice.noun, serverHost: String? = null): AskDisclosure {
            val provider = answerer.provider ?: return device(noun)
            val heading = when {
                provider == ProviderKind.OPENAI_COMPATIBLE -> serverHost?.let(AskAICopy::captionServer) ?: AskAICopy.captionKey(provider)
                chatGptPlan -> AskAICopy.CAPTION_CHATGPT
                else -> AskAICopy.captionKey(provider)
            }
            return AskDisclosure(Kind.PROVIDER, heading, sent = listOf(Sent.QUESTION, Sent.BOOK))
        }
    }
}

/** The band's ground and its ink, for [kind], in [colors]: what the contrast suite measures. */
fun AskDisclosure.Kind.colors(colors: IssaColors): Pair<Color, Color> = when (this) {
    AskDisclosure.Kind.DEVICE -> colors.bandDevice to colors.bandDeviceInk
    AskDisclosure.Kind.PROVIDER -> colors.bandProvider to colors.accentDeep
    AskDisclosure.Kind.WARNING -> colors.bandWarning to colors.bandWarningInk
}

@Composable
@ReadOnlyComposable
private fun AskDisclosure.Kind.ground(): Color = when (this) {
    AskDisclosure.Kind.DEVICE -> Palette.bandDevice
    AskDisclosure.Kind.PROVIDER -> Palette.bandProvider
    AskDisclosure.Kind.WARNING -> Palette.bandWarning
}

@Composable
@ReadOnlyComposable
private fun AskDisclosure.Kind.ink(): Color = when (this) {
    AskDisclosure.Kind.DEVICE -> Palette.bandDeviceInk
    AskDisclosure.Kind.PROVIDER -> Palette.bandProviderInk
    AskDisclosure.Kind.WARNING -> Palette.bandWarningInk
}

private val AskDisclosure.Kind.symbol: Int
    get() = when (this) {
        AskDisclosure.Kind.DEVICE -> Symbols.lock
        AskDisclosure.Kind.PROVIDER -> Symbols.arrowUpRight
        AskDisclosure.Kind.WARNING -> Symbols.infoCircle
    }

/** The corner a band is rounded to: inside a card's 20, as the design draws it. */
private val BandRadius = 14.dp

/**
 * The band. Tinted, its heading in the ink that reads on the tint; in E-Ink
 * mode outlined and untinted, like every other card there, with the icons
 * kept. TalkBack reads it as one sentence: the heading, then its labels
 * ([AskDisclosure.spoken]).
 *
 * @param sentence one line that says what is sent, drawn in place of the
 *   labels (1.12.1): the accounts' card on Ask AI's page says it in the
 *   words the Default picker uses ([AskAICopy.sent]). TalkBack then reads
 *   "heading: sentence". Null everywhere else, which keeps the labels.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun AskDisclosureBand(disclosure: AskDisclosure, modifier: Modifier = Modifier, sentence: String? = null) {
    val shape = RoundedCornerShape(if (Palette.isEInk) EInk.radius else BandRadius)
    val ink = disclosure.kind.ink()
    val spoken = if (sentence != null) "${disclosure.heading}: $sentence" else disclosure.spoken
    Column(
        modifier
            .fillMaxWidth()
            .then(
                if (Palette.isEInk) {
                    Modifier.border(EInk.outline, Palette.ink, shape)
                } else {
                    Modifier.background(disclosure.kind.ground(), shape)
                },
            )
            .padding(horizontal = Metrics.spacing12, vertical = 10.dp)
            .semantics(mergeDescendants = true) { contentDescription = spoken }
            .testTag("ask.band.${disclosure.kind.name.lowercase()}"),
        verticalArrangement = Arrangement.spacedBy(Metrics.spacing8),
    ) {
        Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.Top) {
            Icon(painterResource(disclosure.kind.symbol), contentDescription = null, tint = ink, modifier = Modifier.padding(top = 1.dp).size(16.dp))
            Text(disclosure.heading, style = SystemText.footnote.copy(fontWeight = FontWeight.SemiBold), color = ink)
        }
        if (sentence != null) {
            // Under the heading, where the labels would start, in the
            // page's ink: a sentence to read, not a label to pick out.
            Text(
                sentence,
                style = SystemText.footnote,
                color = Palette.ink,
                modifier = Modifier.padding(start = 22.dp).testTag("ask.band.sentence"),
            )
        } else if (disclosure.carriesLabels) {
            // Wrapped, and a label wider than the band wraps inside its own
            // chip: the third is a clause, not two words, and on a 360 dp
            // phone or at the larger text sizes it does not fit on a line.
            FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                for (sent in disclosure.sent) BandLabel(sent.symbol, sent.title)
            }
        }
    }
}

/** The size a band label's icon is drawn at. */
private val BandLabelIcon = 14.dp

/** One thing that is sent, in a chip on the band. */
@Composable
private fun BandLabel(icon: Int, text: String) {
    val style = SystemText.footnote
    val density = LocalDensity.current
    // A capsule while the label is on one line, at any text size: a corner
    // wider than half the chip is drawn as half of it. A label that has
    // wrapped keeps this corner, where a capsule two lines tall would be all
    // curve.
    val shape = RoundedCornerShape(with(density) { BandLabelCorner.toDp() })
    // The icon stands on the label's first line, centred in it, so it stays
    // beside the first words when the label wraps.
    val iconTop = with(density) { ((style.lineHeight.toDp() - BandLabelIcon) / 2).coerceAtLeast(0.dp) }
    Row(
        Modifier
            .background(Palette.surface, shape)
            .border(if (Palette.isEInk) EInk.outline else 1.dp, if (Palette.isEInk) Palette.ink else Palette.border, shape)
            .padding(start = 8.dp, end = 10.dp, top = 4.dp, bottom = 4.dp),
        horizontalArrangement = Arrangement.spacedBy(5.dp),
        verticalAlignment = Alignment.Top,
    ) {
        Icon(painterResource(icon), contentDescription = null, tint = Palette.inkSecondary, modifier = Modifier.padding(top = iconTop).size(BandLabelIcon))
        Text(text, style = style, color = Palette.ink)
    }
}

/** A band label's corner, in the text's own units so it grows with the reader's text size. */
private val BandLabelCorner = 14.sp
