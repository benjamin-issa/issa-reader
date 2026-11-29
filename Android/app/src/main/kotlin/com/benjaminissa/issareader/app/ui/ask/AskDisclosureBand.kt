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
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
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
 * A heading, and — wherever anything is sent — the two things that are:
 * "Your question" and "The book so far". The same band on every card, consent
 * page, key page, manage page and as the Ask sheet's caption, so a reader
 * learns it once.
 */
data class AskDisclosure(val kind: Kind, val heading: String, val carriesLabels: Boolean) {
    /** Green for what stays here, tangerine for what is sent, the alert's for what cannot be. */
    enum class Kind { DEVICE, PROVIDER, WARNING }

    companion object {
        fun device(noun: String = AskDevice.noun) = AskDisclosure(Kind.DEVICE, AskAICopy.bandDevice(noun), carriesLabels = false)

        val accounts = AskDisclosure(Kind.PROVIDER, AskAICopy.BAND_ACCOUNTS, carriesLabels = true)

        val chatGpt = AskDisclosure(Kind.PROVIDER, AskAICopy.BAND_CHATGPT, carriesLabels = true)

        fun provider(kind: ProviderKind) = AskDisclosure(Kind.PROVIDER, AskAICopy.bandProvider(kind), carriesLabels = true)

        fun key(kind: ProviderKind) = AskDisclosure(Kind.PROVIDER, AskAICopy.bandKey(kind), carriesLabels = true)

        fun warning(sentence: String) = AskDisclosure(Kind.WARNING, sentence, carriesLabels = false)

        /**
         * The Ask sheet's caption for where this question goes: the phone's
         * band, or what a provider is sent and on whose bill.
         *
         * @param chatGptPlan whether the reader asks the provider through a
         *   ChatGPT sign-in rather than a key.
         */
        fun caption(answerer: AskAnswerer, chatGptPlan: Boolean = false, noun: String = AskDevice.noun): AskDisclosure {
            val provider = answerer.provider ?: return device(noun)
            return AskDisclosure(
                Kind.PROVIDER,
                if (chatGptPlan) AskAICopy.CAPTION_CHATGPT else AskAICopy.captionKey(provider),
                carriesLabels = true,
            )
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
 * kept. TalkBack reads it as one sentence: the heading, then the two labels.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun AskDisclosureBand(disclosure: AskDisclosure, modifier: Modifier = Modifier) {
    val shape = RoundedCornerShape(if (Palette.isEInk) EInk.radius else BandRadius)
    val ink = disclosure.kind.ink()
    val spoken = if (disclosure.carriesLabels) {
        "${disclosure.heading}: ${AskAICopy.LABEL_QUESTION}, ${AskAICopy.LABEL_BOOK}"
    } else {
        disclosure.heading
    }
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
        if (disclosure.carriesLabels) {
            FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                BandLabel(Symbols.bubbleLeft, AskAICopy.LABEL_QUESTION)
                BandLabel(Symbols.bookClosed, AskAICopy.LABEL_BOOK)
            }
        }
    }
}

/** One thing that is sent, in a capsule on the band. */
@Composable
private fun BandLabel(icon: Int, text: String) {
    Row(
        Modifier
            .background(Palette.surface, CircleShape)
            .border(if (Palette.isEInk) EInk.outline else 1.dp, if (Palette.isEInk) Palette.ink else Palette.border, CircleShape)
            .padding(start = 8.dp, end = 10.dp, top = 4.dp, bottom = 4.dp),
        horizontalArrangement = Arrangement.spacedBy(5.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(painterResource(icon), contentDescription = null, tint = Palette.inkSecondary, modifier = Modifier.size(14.dp))
        Text(text, style = SystemText.footnote, color = Palette.ink, maxLines = 1)
    }
}
