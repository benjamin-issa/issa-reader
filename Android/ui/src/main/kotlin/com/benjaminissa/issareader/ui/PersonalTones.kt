package com.benjaminissa.issareader.ui

import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.luminance
import kotlin.math.max
import kotlin.math.min

/**
 * How one of Storyteller's read-along grades is drawn: the letter, the circle
 * it stands on, and the line round that. `PersonalTones.swift`.
 *
 * Its own colours, as the website has them, so the same book looks the same in
 * both. The letter says the grade; the colour only helps.
 */
@Immutable
data class GradeTone(val ink: Color, val fill: Color, val line: Color) {
    companion object {
        /** By the grade's letter, light and then dark. */
        val all: Map<String, Pair<GradeTone, GradeTone>> = mapOf(
            "S" to (of(0x007ACB, 0xDFF1FF, 0xA5D0F6) to of(0x4DACF6, 0x172B3B, 0x244B6B)),
            "A" to (of(0x31983D, 0xDFF6DE, 0xAAD9AB) to of(0x68C36D, 0x1A2F1B, 0x29532B)),
            "B" to (of(0xBF9100, 0xFEEFCB, 0xECCE83) to of(0xE6B731, 0x382C0C, 0x614900)),
            "C" to (of(0xE46A00, 0xFFE9D5, 0xFFBF94) to of(0xFF8D39, 0x412615, 0x733D18)),
            "D" to (of(0xD7352D, 0xFFE6E2, 0xFEBAB1) to of(0xFD7466, 0x41211D, 0x773730)),
            "F" to (of(0x9B0C28, 0xFFE3E1, 0xF2A7A6) to of(0xE75F66, 0x3B1C1C, 0x703133)),
        )

        /** A panel has no colours: an outlined letter. */
        private val EInk = of(0x000000, 0xFFFFFF, 0x000000)

        private fun of(ink: Int, fill: Int, line: Int) = GradeTone(hex(ink), hex(fill), hex(line))

        /** A grade by its letter, and null for one this version has not heard of. */
        fun of(letter: String, isDark: Boolean, isEInk: Boolean): GradeTone? {
            val (light, dark) = all[letter] ?: return null
            return if (isEInk) EInk else if (isDark) dark else light
        }
    }
}

@Composable
@ReadOnlyComposable
fun Palette.grade(letter: String): GradeTone? = GradeTone.of(letter, isDark = isDark, isEInk = isEInk)

/**
 * A shelf's own colour, chosen on Storyteller's website from every colour there
 * is, and the mark drawn on it.
 */
@Immutable
data class ShelfTint(val fill: Color) {
    /**
     * White or black, whichever can be told from it. One of the two is always
     * 4.5:1 or better.
     */
    val ink: Color get() = if (contrast(fill, Color.White) >= contrast(fill, Color.Black)) Color.White else Color.Black

    companion object {
        /** Null for a shelf with no colour, or one that cannot be read. */
        fun of(text: String?): ShelfTint? {
            val digits = text?.trim()?.removePrefix("#") ?: return null
            val whole = if (digits.length == 3) digits.map { "$it$it" }.joinToString("") else digits
            return whole.takeIf { it.all { digit -> digit.digitToIntOrNull(16) != null } }?.let(::colorFromHexString)?.let(::ShelfTint)
        }

        fun contrast(one: Color, other: Color): Float {
            val (a, b) = one.luminance() to other.luminance()
            return (max(a, b) + 0.05f) / (min(a, b) + 0.05f)
        }
    }
}
