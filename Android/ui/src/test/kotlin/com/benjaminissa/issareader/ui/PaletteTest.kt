package com.benjaminissa.issareader.ui

import androidx.compose.material3.surfaceColorAtElevation
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.unit.dp
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The palette adapts to the system; the reading themes deliberately do not
 * (that half is `:render`'s `ReaderThemeTest`). Ported from `PaletteTests.swift`.
 */
class PaletteTest {
    @Test
    fun `the palette does follow the system`() {
        assertTrue(IssaColors.Light.paper.luminance() > 0.7f)
        assertTrue(IssaColors.Dark.paper.luminance() < 0.3f)
        assertTrue(IssaColors.Light.ink.luminance() < 0.3f)
        assertTrue(IssaColors.Dark.ink.luminance() > 0.7f)
    }

    @Test
    fun `the tokens are the canvas's values`() {
        assertEquals(hex(0xEFE8DC), IssaColors.Light.paper)
        assertEquals(hex(0x17150F), IssaColors.Dark.paper)
        assertEquals(hex(0xE2853A), IssaColors.Light.tangerine)
        assertEquals(hex(0xEE9B57), IssaColors.Dark.tangerine)
    }

    /** WCAG's contrast ratio between two colours. */
    private fun contrast(a: Color, b: Color): Float {
        val (light, dark) = listOf(a.luminance(), b.luminance()).sortedDescending()
        return (light + 0.05f) / (dark + 0.05f)
    }

    /**
     * The tokens the sign-in screen and the screens after it were given in
     * 1.11.0, each held to what it was chosen for: 4.5:1 for anything read
     * as a sentence, 3:1 for the edge of a control. Colour is the one thing
     * no layout test can see.
     */
    @Test
    fun `the sign-in screen's inks can be read on its grounds, light and dark`() {
        for (colors in listOf(IssaColors.Light, IssaColors.Dark)) {
            val mode = if (colors.isDark) "dark" else "light"
            for (ground in listOf(colors.paper, colors.surface)) {
                assertTrue("captions, $mode", contrast(colors.inkCaption, ground) >= 4.5f)
                assertTrue("the eyebrow and links, $mode", contrast(colors.accentText, ground) >= 4.5f)
                assertTrue("the sub-line, $mode", contrast(colors.inkSecondary, ground) >= 4.5f)
                assertTrue("the warning, $mode", contrast(colors.alert, ground) >= 4.5f)
                assertTrue("the outlined button's edge, $mode", contrast(colors.outline, ground) >= 3f)
            }
            assertTrue("the filled button's label, $mode", contrast(Color.White, colors.tangerineButton) >= 4.5f)
            assertTrue("the found tick, $mode", contrast(colors.foundMark, colors.foundBadge) >= 4.5f)
        }
    }

    /**
     * The design's own values, so a later edit to a pair cannot drift from
     * the board without a test saying so; and the dark halves the Swift
     * palette gives them, so the two apps are one colour.
     */
    @Test
    fun `the sign-in tokens are the design's`() {
        with(IssaColors.Light) {
            assertEquals(hex(0x6E6657), inkCaption)
            assertEquals(hex(0x8F8268), outline)
            assertEquals(hex(0xDDE3C8), foundBadge)
            assertEquals(hex(0x3E4A22), foundMark)
            assertEquals(hex(0x9A4E14), tangerineButton)
            assertEquals(hex(0xEFE8DC), paper)
            assertEquals(hex(0xFFFDF8), surface)
            assertEquals(hex(0xD8CCB8), borderStrong)
            assertEquals(hex(0xE7DED0), border)
            assertEquals(hex(0x7A2F2A), alert)
        }
        with(IssaColors.Dark) {
            assertEquals(hex(0xA89F8E), inkCaption)
            assertEquals(hex(0x8A806E), outline)
            assertEquals(hex(0x2A3522), foundBadge)
            assertEquals(hex(0xC2D3A0), foundMark)
            assertEquals(hex(0x9A4E14), tangerineButton)
        }
    }

    @Test
    fun `E-Ink mode has no colour in it`() {
        with(IssaColors.EInk) {
            val all = listOf(
                paper, surface, surfaceRaised, border, borderStrong, ink, inkSecondary, inkTertiary, inkQuaternary,
                tangerine, tangerinePressed, moss, slate, alert,
                tangerineButton, inkCaption, outline, foundBadge, foundMark,
            )
            for (token in all) {
                assertEquals("$token is not a grey", token.red, token.green)
                assertEquals("$token is not a grey", token.green, token.blue)
                assertEquals("$token is not opaque", 1f, token.alpha)
            }
        }
    }

    @Test
    fun `E-Ink mode's contrast is what the design promises`() {
        with(IssaColors.EInk) {
            assertEquals(21f, contrast(ink, paper), 0.01f)
            assertEquals("black, so white on it is a white label", ink, tangerine)
            assertTrue(contrast(Color.White, tangerine) >= 7f)
            assertTrue(contrast(inkTertiary, paper) >= 7f)
            assertTrue(contrast(inkQuaternary, paper) >= 7f)
            assertTrue(contrast(inkCaption, paper) >= 7f)
            assertTrue(contrast(Color.White, tangerineButton) >= 7f)
            assertEquals(21f, contrast(foundMark, foundBadge), 0.01f)
            assertEquals(ink, outline)
            assertTrue("drawn for a light page, whatever the system says", !isDark)
            assertTrue(isEInk)
        }
        assertTrue("and only there", !IssaColors.Light.isEInk && !IssaColors.Dark.isEInk)
    }

    /** A raised surface is tinted, and a tint on a panel is a sheet of dithered grey: the player's was. */
    @Test
    fun `nothing raised in E-Ink mode comes out grey`() {
        val scheme = colorScheme(IssaColors.EInk)
        for (elevation in listOf(1, 3, 6, 12)) {
            assertEquals(Color.White, scheme.surfaceColorAtElevation(elevation.dp))
        }
    }

    @Test
    fun `a server colour string is read or refused, never guessed`() {
        assertEquals(Color(0xFF123456), colorFromHexString(" #123456 "))
        assertEquals(Color(0xFFABCDEF), colorFromHexString("abcdef"))
        assertNull(colorFromHexString("#12345"))
        assertNull(colorFromHexString("#GGGGGG"))
        assertNull(colorFromHexString(""))
        assertNull(colorFromHexString(null))
    }
}
