package com.benjaminissa.issareader.ui

import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import com.benjaminissa.issareader.render.Rgba

/**
 * The Issa Reader palette, taken from the design canvas.
 *
 * Warm paper rather than stock system grey, so these are literal values rather
 * than Material's dynamic colour — and every one of them is a light/dark pair.
 * The app's chrome follows the system's dark theme; the reading themes
 * (`ReaderTheme`) deliberately do not.
 */
@Immutable
data class IssaColors(
    // Ground and surfaces
    val paper: Color,
    val surface: Color,
    val surfaceRaised: Color,
    val border: Color,
    val borderStrong: Color,
    // Ink
    val ink: Color,
    val inkSecondary: Color,
    val inkTertiary: Color,
    val inkQuaternary: Color,
    // Accents, lifted in the dark so they keep their contrast against a near
    // black ground rather than sinking into it.
    val tangerine: Color,
    val tangerinePressed: Color,
    val moss: Color,
    val slate: Color,
    /** Something went wrong, or is missing. */
    val alert: Color,
    val isDark: Boolean,
    // The tints Ask AI's disclosures are drawn on, each with the ink that
    // reads at least 4.5:1 on it (`AskDisclosureBand`): green for what stays
    // on this phone, tangerine for what is sent, the alert's for a warning.
    /** The accent as text, links and filled pills: tangerine dark enough to read at 4.5:1 on paper. */
    val accentText: Color = tangerinePressed,
    /** A pale accent: the ground of a tinted pill or an icon's circle. */
    val accentTint: Color = surfaceRaised,
    /** What is drawn on [accentTint], and the ink of [bandProvider]. */
    val accentDeep: Color = ink,
    /** A quiet circle or chip behind an icon that is neither sent nor kept. */
    val neutralTint: Color = surfaceRaised,
    val bandDevice: Color = surfaceRaised,
    val bandDeviceInk: Color = ink,
    val bandProvider: Color = surfaceRaised,
    val bandWarning: Color = surfaceRaised,
    val bandWarningInk: Color = ink,
    /** Drawing for an E Ink panel: state is shape and position, never colour. */
    val isEInk: Boolean = false,
    // The sign-in screen's own tokens (1.11.0), and those of the screens it
    // leads to: adding books, catalogs.
    /** The fill behind a primary button's white label: 6:1 in both modes. */
    val tangerineButton: Color = tangerinePressed,
    /**
     * Captions, helper lines and small-caps labels: 4.6:1 on the paper, where
     * [inkTertiary] is 3.2:1 and was never meant for a sentence.
     */
    val inkCaption: Color = inkTertiary,
    /**
     * The border of an outlined button: strong enough to read as a control
     * beside the filled one, which the card border is not.
     */
    val outline: Color = borderStrong,
    /** The badge that says a catalog was found: its fill, and the tick on it. */
    val foundBadge: Color = surfaceRaised,
    val foundMark: Color = ink,
) {
    companion object {
        val Light = IssaColors(
            paper = hex(0xEFE8DC), surface = hex(0xFFFDF8), surfaceRaised = hex(0xF6F1E9),
            border = hex(0xE7DED0), borderStrong = hex(0xD8CCB8),
            ink = hex(0x221F1A), inkSecondary = hex(0x5F584C), inkTertiary = hex(0x8A8172), inkQuaternary = hex(0xA89E8D),
            tangerine = hex(0xE2853A), tangerinePressed = hex(0xC26A25), moss = hex(0x7C8A5A), slate = hex(0x2F3A3F),
            alert = hex(0x7A2F2A), isDark = false,
            accentText = hex(0x9A4E14), accentTint = hex(0xF8E1CC), accentDeep = hex(0x7A3B0B), neutralTint = hex(0xEDE6DA),
            bandDevice = hex(0xEAF0E0), bandDeviceInk = hex(0x3D4824), bandProvider = hex(0xFBEEE2),
            bandWarning = hex(0xF6E7E1), bandWarningInk = hex(0x7A2F2A),
            tangerineButton = hex(0x9A4E14), inkCaption = hex(0x6E6657), outline = hex(0x8F8268),
            foundBadge = hex(0xDDE3C8), foundMark = hex(0x3E4A22),
        )
        val Dark = IssaColors(
            paper = hex(0x17150F), surface = hex(0x1C1915), surfaceRaised = hex(0x26302F),
            border = hex(0x3A342A), borderStrong = hex(0x4A4133),
            ink = hex(0xF4EFE3), inkSecondary = hex(0xC9BEAC), inkTertiary = hex(0x9A9080), inkQuaternary = hex(0x7A7263),
            tangerine = hex(0xEE9B57), tangerinePressed = hex(0xF0AC74), moss = hex(0x9DAE74), slate = hex(0x8FA6B0),
            alert = hex(0xE08C84), isDark = true,
            accentText = hex(0xF0AC74), accentTint = hex(0x4A3020), accentDeep = hex(0xF5C49A), neutralTint = hex(0x2E2A24),
            bandDevice = hex(0x232B1C), bandDeviceInk = hex(0xC5D6A0), bandProvider = hex(0x33241A),
            bandWarning = hex(0x3A221F), bandWarningInk = hex(0xF0A39A),
            tangerineButton = hex(0x9A4E14), inkCaption = hex(0xA89F8E), outline = hex(0x8A806E),
            foundBadge = hex(0x2A3522), foundMark = hex(0xC2D3A0),
        )

        /**
         * E-Ink mode. Pure black on pure white, because a panel renders two
         * levels fast and cleanly and greys slowly, with ghosting, plus the one
         * grey text needs: #595959 is 7:1 on white.
         */
        val EInk = IssaColors(
            paper = hex(0xFFFFFF), surface = hex(0xFFFFFF), surfaceRaised = hex(0xFFFFFF),
            border = hex(0x000000), borderStrong = hex(0x000000),
            ink = hex(0x000000), inkSecondary = hex(0x000000), inkTertiary = hex(0x595959), inkQuaternary = hex(0x595959),
            tangerine = hex(0x000000), tangerinePressed = hex(0x000000), moss = hex(0x000000), slate = hex(0x000000),
            alert = hex(0x000000), isDark = false, isEInk = true,
            // No tints: a band is outlined instead, as every other card is.
            accentText = hex(0x000000), accentTint = hex(0xFFFFFF), accentDeep = hex(0x000000), neutralTint = hex(0xFFFFFF),
            bandDevice = hex(0xFFFFFF), bandDeviceInk = hex(0x000000), bandProvider = hex(0xFFFFFF),
            bandWarning = hex(0xFFFFFF), bandWarningInk = hex(0x000000),
            // A filled button is black, an outline is the one line a panel
            // draws, and a caption the one grey text may be.
            tangerineButton = hex(0x000000), inkCaption = hex(0x595959), outline = hex(0x000000),
            foundBadge = hex(0xFFFFFF), foundMark = hex(0x000000),
        )
    }
}

val LocalIssaColors = staticCompositionLocalOf { IssaColors.Light }

/**
 * The palette tokens, resolved for the composition's appearance — written
 * `Palette.ink` at every call site, as the Swift views write it.
 */
object Palette {
    val paper: Color @Composable @ReadOnlyComposable get() = LocalIssaColors.current.paper
    val surface: Color @Composable @ReadOnlyComposable get() = LocalIssaColors.current.surface
    val surfaceRaised: Color @Composable @ReadOnlyComposable get() = LocalIssaColors.current.surfaceRaised
    val border: Color @Composable @ReadOnlyComposable get() = LocalIssaColors.current.border
    val borderStrong: Color @Composable @ReadOnlyComposable get() = LocalIssaColors.current.borderStrong
    val ink: Color @Composable @ReadOnlyComposable get() = LocalIssaColors.current.ink
    val inkSecondary: Color @Composable @ReadOnlyComposable get() = LocalIssaColors.current.inkSecondary
    val inkTertiary: Color @Composable @ReadOnlyComposable get() = LocalIssaColors.current.inkTertiary
    val inkQuaternary: Color @Composable @ReadOnlyComposable get() = LocalIssaColors.current.inkQuaternary
    val tangerine: Color @Composable @ReadOnlyComposable get() = LocalIssaColors.current.tangerine
    val tangerinePressed: Color @Composable @ReadOnlyComposable get() = LocalIssaColors.current.tangerinePressed
    val moss: Color @Composable @ReadOnlyComposable get() = LocalIssaColors.current.moss
    val slate: Color @Composable @ReadOnlyComposable get() = LocalIssaColors.current.slate
    val alert: Color @Composable @ReadOnlyComposable get() = LocalIssaColors.current.alert
    val accentText: Color @Composable @ReadOnlyComposable get() = LocalIssaColors.current.accentText
    val accentTint: Color @Composable @ReadOnlyComposable get() = LocalIssaColors.current.accentTint
    val accentDeep: Color @Composable @ReadOnlyComposable get() = LocalIssaColors.current.accentDeep
    val neutralTint: Color @Composable @ReadOnlyComposable get() = LocalIssaColors.current.neutralTint
    val bandDevice: Color @Composable @ReadOnlyComposable get() = LocalIssaColors.current.bandDevice
    val bandDeviceInk: Color @Composable @ReadOnlyComposable get() = LocalIssaColors.current.bandDeviceInk
    val bandProvider: Color @Composable @ReadOnlyComposable get() = LocalIssaColors.current.bandProvider
    val bandProviderInk: Color @Composable @ReadOnlyComposable get() = LocalIssaColors.current.accentDeep
    val bandWarning: Color @Composable @ReadOnlyComposable get() = LocalIssaColors.current.bandWarning
    val bandWarningInk: Color @Composable @ReadOnlyComposable get() = LocalIssaColors.current.bandWarningInk
    val tangerineButton: Color @Composable @ReadOnlyComposable get() = LocalIssaColors.current.tangerineButton
    val inkCaption: Color @Composable @ReadOnlyComposable get() = LocalIssaColors.current.inkCaption
    val outline: Color @Composable @ReadOnlyComposable get() = LocalIssaColors.current.outline
    val foundBadge: Color @Composable @ReadOnlyComposable get() = LocalIssaColors.current.foundBadge
    val foundMark: Color @Composable @ReadOnlyComposable get() = LocalIssaColors.current.foundMark
    val isDark: Boolean @Composable @ReadOnlyComposable get() = LocalIssaColors.current.isDark
    val isEInk: Boolean @Composable @ReadOnlyComposable get() = LocalIssaColors.current.isEInk

    // A symbol is a shape, and on a panel only text can carry the grey.
    val symbolTertiary: Color @Composable @ReadOnlyComposable get() = if (isEInk) ink else inkTertiary
    val symbolQuaternary: Color @Composable @ReadOnlyComposable get() = if (isEInk) ink else inkQuaternary
}

/** A `0xRRGGBB` literal, which is how the design canvas expresses every colour. */
fun hex(rgb: Int, alpha: Float = 1f): Color = Color(0xFF000000.toInt() or rgb).copy(alpha = alpha)

/** A renderer colour (`ReaderTheme`, highlighters) as a Compose colour. */
val Rgba.color: Color get() = Color(red.toFloat(), green.toFloat(), blue.toFloat(), alpha.toFloat())

/**
 * A `"#RRGGBB"` string, which is how the server states a source's colour.
 *
 * Fails rather than defaulting to black: a colour that could not be read is
 * better replaced by a palette token at the call site than drawn wrong.
 */
fun colorFromHexString(string: String?): Color? {
    var text = string?.trim()?.takeIf { it.isNotEmpty() } ?: return null
    if (text.startsWith("#")) text = text.drop(1)
    if (text.length != 6) return null
    val value = text.toIntOrNull(16) ?: return null
    return hex(value)
}
