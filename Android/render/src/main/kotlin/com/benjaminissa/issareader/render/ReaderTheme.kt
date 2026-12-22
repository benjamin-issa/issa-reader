package com.benjaminissa.issareader.render

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/**
 * Reading themes offered in the reader, from the design's "Page theme" control.
 *
 * Fixed values, deliberately not the app palette. The page's appearance is the
 * reader's own choice: someone who picks Paper while the system is in dark
 * theme has asked for a light page, and should get one. Drawing these from the
 * adaptive palette made Paper and Sepia turn dark with the system, so the four
 * themes collapsed to two and the picker offered a choice that did nothing.
 */
@Serializable
enum class ReaderTheme(
    private val backgroundHex: Int,
    private val textHex: Int,
    private val accentHex: Int,
    private val linkHex: Int,
) {
    @SerialName("paper") PAPER(0xFFFDF8, 0x221F1A, 0xE2853A, 0x9A4E14),
    @SerialName("sepia") SEPIA(0xF4EFE3, 0x221F1A, 0xE2853A, 0x9A4E14),
    @SerialName("night") NIGHT(0x17150F, 0xE0D6C6, 0xEE9B57, 0xF0AC74),
    @SerialName("slate") SLATE(0x1C2422, 0x9FB3AF, 0xEE9B57, 0xF0AC74),

    /**
     * E-Ink mode's page, which stands in for the reader's choice and is never
     * offered or stored: [offered] leaves it out, and a stored style goes on
     * holding the page colour the reader chose. Android only.
     */
    @SerialName("eink") EINK(0xFFFFFF, 0x000000, 0x000000, 0x000000),
    ;

    /** The persisted spelling, shared with the Swift client's `rawValue`. */
    val rawValue: String get() = name.lowercase()

    val background: Rgba get() = Rgba.hex(backgroundHex)
    val text: Rgba get() = Rgba.hex(textHex)

    /**
     * Quieter inks, for the reader's own furniture. The progress readout, the
     * controls and the messages shown while a book is opening are drawn *on the
     * page*, so they take their colour from the page.
     */
    val textSecondary: Rgba get() = ink(0.75)
    val textTertiary: Rgba get() = if (isEInk) Rgba.hex(EINK_GREY) else text.withAlpha(0.55)

    /** Whether this is E-Ink mode's page, where a mark has to be a shape. */
    val isEInk: Boolean get() = this == EINK

    /** The page's ink at [alpha], for what is drawn on it: full on an E Ink page, which has no faint ink to give. */
    fun ink(alpha: Double): Rgba = if (isEInk) text else text.withAlpha(alpha)

    /** The page's ground at [alpha], for what floats over it: solid on an E Ink page. */
    fun ground(alpha: Double): Rgba = if (isEInk) background else background.withAlpha(alpha)

    /** The accent for anything interactive drawn on the page. */
    val accent: Rgba get() = Rgba.hex(accentHex)

    /**
     * The ink of a link in the book's own text: the palette's `tangerineText`,
     * taken for the page's colour and not the system's, and black on an E Ink
     * page, where the line under the words is what says it is a link.
     *
     * [accent] is for a button. It is 2.7:1 on paper, and these are words the
     * reader has to be able to read: at least 5:1 on every page.
     */
    val link: Rgba get() = Rgba.hex(linkHex)

    /**
     * Fill behind the currently-narrated sentence, when the reader has not
     * chosen a highlighter of their own: the default preset at this ground's
     * alpha, so the swatch the picker draws first and the colour an untouched
     * page paints are the same value by construction.
     */
    val highlight: Rgba get() = Rgba.hex(defaultHighlighter.hex, highlightAlpha)

    /** Fill behind selected text. */
    val selection: Rgba get() = accent.withAlpha(0.28)

    val isDark: Boolean get() = this == NIGHT || this == SLATE

    /** The name under the swatch. */
    val title: String
        get() = when (this) {
            PAPER -> "Paper"
            SEPIA -> "Sepia"
            NIGHT -> "Night"
            SLATE -> "Slate"
            EINK -> "E-Ink"
        }

    /**
     * The four swatches this ground is worth reading on, in the order the
     * picker draws them — the default first.
     */
    val highlighterPresets: List<HighlighterPreset>
        get() = if (isDark) {
            listOf(HighlighterPreset.AMBER, HighlighterPreset.SAGE, HighlighterPreset.BLUSH, HighlighterPreset.IRIS)
        } else {
            listOf(HighlighterPreset.TANGERINE, HighlighterPreset.MOSS, HighlighterPreset.ROSE, HighlighterPreset.PLUM)
        }

    /** What this page colour highlights with when the reader has chosen nothing. */
    val defaultHighlighter: HighlighterPreset
        get() = if (isDark) HighlighterPreset.AMBER else HighlighterPreset.TANGERINE

    /**
     * How much of the paper a preset lets through. A dark page needs more of
     * the marker to read as marked at all. A *custom* colour keeps whatever
     * opacity the reader picked instead — see [highlightColor].
     */
    val highlightAlpha: Double get() = if (isDark) 0.30 else 0.22

    /** The fill behind the narrated sentence, given this page colour's choice. */
    fun highlightColor(choice: HighlighterChoice?): Rgba = when (choice) {
        null -> highlight
        is HighlighterChoice.Preset -> Rgba.hex(choice.preset.hex, highlightAlpha)
        is HighlighterChoice.Custom -> choice.tint.rgba
    }

    companion object {
        fun fromRawValue(raw: String): ReaderTheme? = entries.firstOrNull { it.rawValue == raw }

        /** The page colours a reader can choose. */
        val offered: List<ReaderTheme> get() = entries - EINK

        /** The one grey on an E Ink page, for text only: 7:1 on white. */
        private const val EINK_GREY = 0x595959
    }
}
