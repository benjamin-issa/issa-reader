package com.benjaminissa.issareader.app.ui.ask

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.graphics.toPixelMap
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import com.benjaminissa.issareader.ask.ProviderKind
import com.benjaminissa.issareader.ui.IssaColors
import com.benjaminissa.issareader.ui.IssaTheme
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow

/**
 * Every sentence about where a question goes reads at 4.5:1 or better (the
 * design's rule 2.6): the band's ink on its tint, and the quiet ink the cards'
 * facts, governed-by lines and footnotes are drawn in, on whatever they sit
 * on — in light, dark and E-Ink. Colour is not in the accessibility tree, so
 * the palette is held to it by arithmetic, and a drawn band by its pixels.
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w402dp-h874dp-xxhdpi")
class AskContrastTest {
    @get:Rule val compose = createComposeRule()

    private fun luminance(color: Color): Double {
        fun channel(c: Float): Double = if (c <= 0.03928f) c / 12.92 else ((c + 0.055) / 1.055).pow(2.4)
        return 0.2126 * channel(color.red) + 0.7152 * channel(color.green) + 0.0722 * channel(color.blue)
    }

    private fun contrast(a: Color, b: Color): Double {
        val la = luminance(a)
        val lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    private val palettes = mapOf("light" to IssaColors.Light, "dark" to IssaColors.Dark, "E-Ink" to IssaColors.EInk)

    @Test
    fun `each band's ink reads on its tint`() {
        for ((name, colors) in palettes) {
            for (kind in AskDisclosure.Kind.entries) {
                val (ground, ink) = kind.colors(colors)
                val ratio = contrast(ink, ground)
                assertTrue("$name $kind band: %.2f".format(ratio), ratio >= 4.5)
            }
        }
    }

    @Test
    fun `the quiet ink of every disclosure reads on what it sits on`() {
        for ((name, colors) in palettes) {
            val pairs = mapOf(
                // Facts and governed-by lines, on a card.
                "inkSecondary on surface" to (colors.inkSecondary to colors.surface),
                // The accounts card's rows, on their raised inset.
                "inkSecondary on surfaceRaised" to (colors.inkSecondary to colors.surfaceRaised),
                // Footers, under the cards on paper.
                "inkSecondary on paper" to (colors.inkSecondary to colors.paper),
                // The band's labels' icons and words, on their capsules.
                "ink on surface" to (colors.ink to colors.surface),
                // A link in a governed-by line or a footer, and the DEFAULT badge.
                "accentText on surface" to (colors.accentText to colors.surface),
                "accentText on paper" to (colors.accentText to colors.paper),
                // A tinted pill, and the set-up prompt's words on the provider's tint.
                "accentDeep on accentTint" to (colors.accentDeep to colors.accentTint),
                "inkSecondary on bandProvider" to (colors.inkSecondary to colors.bandProvider),
                // A filled pill's label.
                "surface on accentText" to (colors.surface to colors.accentText),
                // A refused key, said in the alert colour on paper.
                "alert on paper" to (colors.alert to colors.paper),
                // The Recommended chip.
                "inkSecondary on neutralTint" to (colors.inkSecondary to colors.neutralTint),
                // The series' download card when a download failed: its
                // reason, and its close button, on the warning's tint.
                "inkSecondary on bandWarning" to (colors.inkSecondary to colors.bandWarning),
                "bandWarningInk on bandWarning" to (colors.bandWarningInk to colors.bandWarning),
            )
            for ((pair, colours) in pairs) {
                val ratio = contrast(colours.first, colours.second)
                assertTrue("$name $pair: %.2f".format(ratio), ratio >= 4.5)
            }
        }
    }

    /**
     * The band as drawn: its ground is the tint, and its heading is set in a
     * colour that reads on it — not the tertiary ink the old captions failed
     * at 3.2:1 in.
     */
    @Test
    fun `a drawn band's words read on its ground, in each appearance`() {
        var appearance by mutableStateOf(false to false)
        var drawn by mutableStateOf(AskDisclosure.device("phone"))
        compose.setContent { IssaTheme(darkTheme = appearance.first, eink = appearance.second) { AskDisclosureBand(drawn) } }
        for ((dark, eink) in listOf(false to false, true to false, false to true)) {
            for (disclosure in listOf(AskDisclosure.device("phone"), AskDisclosure.key(ProviderKind.ANTHROPIC), AskDisclosure.warning("Gemini Nano isn’t available on this phone."))) {
                appearance = dark to eink
                drawn = disclosure
                compose.waitForIdle()
                val pixels = compose.onNodeWithTag("ask.band.${disclosure.kind.name.lowercase()}").captureToImage().toPixelMap()
                val counts = HashMap<Int, Int>()
                for (x in 0 until pixels.width) for (y in 0 until pixels.height) {
                    val argb = pixels[x, y].toArgb()
                    counts[argb] = (counts[argb] ?: 0) + 1
                }
                val ground = Color(counts.maxBy { it.value }.key)
                val strongest = counts.keys.maxOf { contrast(Color(it), ground) }
                assertTrue(
                    "dark=$dark eink=$eink ${disclosure.kind}: the band's text reaches only %.2f".format(strongest),
                    strongest >= 4.5,
                )
            }
        }
    }
}
