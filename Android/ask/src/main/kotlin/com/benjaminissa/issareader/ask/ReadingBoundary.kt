package com.benjaminissa.issareader.ask

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/**
 * How far into the book the reader has actually got — the line past which the
 * model is never shown anything.
 *
 * A value captured on the main thread at the moment of asking, then carried
 * through retrieval, ranking, the prompt and the answer's footer. It is
 * deliberately not a live reading of the reader's position: an answer that
 * takes twenty seconds must be bounded by where the reader was when they
 * asked, not by wherever they have turned to since.
 */
@Serializable
data class ReadingBoundary(
    /** Index into `EpubPackage.spine`. */
    val spineIndex: Int,
    /**
     * UTF-16 offset into the chapter's *rendered* string — the same string the
     * index stores, which is why `ArchiveImageSource` is not optional.
     */
    val charOffset: Int,
    /**
     * For the answer's footer only. Never sent to the model: a navigation
     * title such as "Down the Rabbit-Hole" identifies the book outright.
     */
    val chapterTitle: String = "",
    /**
     * One-based page within the chapter, for the footer. Null when the caller
     * has no pagination (a test, or an index built before any layout).
     */
    val pageNumber: Int? = null,
    val kind: Kind = Kind.PAGE_END,
) {
    /**
     * What fixed the boundary here, which is the difference between "the end
     * of the page you can see" and "the sentence being read to you".
     */
    @Serializable
    enum class Kind(val rawValue: String) {
        /** The end of the painted range of the page on screen. */
        @SerialName("pageEnd")
        PAGE_END("pageEnd"),

        /** The end of the sentence narration is currently speaking. */
        @SerialName("narratedSentence")
        NARRATED_SENTENCE("narratedSentence"),
    }

    /**
     * What the answer's footer says under every answer.
     *
     * Fixed, and no longer naming the chapter and page: "from Chapter I, page
     * 6 — no further" reads as a guarantee, and it is not one. The boundary
     * bounds what retrieval may *show* the model; the model still has its own
     * idea of the world and can say something the excerpts never contained. A
     * sentence precise about a limit that is only best-effort is more
     * misleading than a vaguer sentence that is true, so the place is kept for
     * logs — where it is a fact about the SQL — and left out of the sheet.
     *
     * On the boundary rather than in the view because the claim is about the
     * boundary, and no two screens may word it differently.
     */
    val footer: String
        get() = "Answered based on content from the book up to this point. " +
            "The AI model can hallucinate or generate incorrect answers."

    /**
     * Lifts the boundary to the end of a visible highlight in the same
     * chapter, for when narration is running behind where the reader
     * highlighted on screen. A highlight in another chapter, or one that ends
     * before the boundary, leaves it as it is.
     *
     * The app hands it only a highlight already clamped to the page on screen
     * (`ReaderModel.askBoundary(reaching)`): one carried over from an earlier
     * place must not lift the boundary past where the reader now is.
     */
    fun reaching(highlight: AskHighlight): ReadingBoundary {
        if (highlight.spineIndex != spineIndex || highlight.end <= charOffset) return this
        return copy(charOffset = highlight.end)
    }

    companion object {
        /**
         * A finished earlier volume: [AskIndexStore.readClause] admits every
         * passage that is not hidden, and
         * [FrontMatterClassifier.Classification.hidden] hides all of the front
         * and back matter, a next book's preview at the back included.
         */
        val END_OF_BOOK = ReadingBoundary(spineIndex = Int.MAX_VALUE, charOffset = Int.MAX_VALUE)
    }
}

/**
 * Text the reader highlighted on the page they are reading, to ask about.
 *
 * Carried by value on the first question only — never stored as engine
 * state — so a follow-up stays on its topic or moves on, while the first
 * turn's quote stays in the conversation.
 */
@Serializable
data class AskHighlight(
    /** The highlighted excerpt, trimmed of outer whitespace. */
    val text: String,
    /** Index into `EpubPackage.spine` where the highlight lives. */
    val spineIndex: Int,
    /** UTF-16 end offset into the chapter's rendered string. */
    val end: Int,
) {
    /**
     * The highlight as far as [boundary] reaches, or null when none of it
     * is before it (the 11 Dec review of PR #27, finding 7). Android's
     * first; Swift has had it since 1.13.0.
     *
     * Applied on every send. A highlight attached at one place and sent
     * from another — "Try again" after going back to an earlier chapter —
     * otherwise put text past the reader's boundary into the prompt. A
     * highlight in an earlier chapter is all read and is kept whole; one in
     * a later chapter is dropped; one that runs past the boundary in its own
     * chapter loses its end. The text ends at or before [end] (it was
     * trimmed), so cutting the overrun's length from it cuts back to the
     * boundary or a little before, never past it, and never through a
     * surrogate pair.
     */
    fun clamped(boundary: ReadingBoundary): AskHighlight? {
        if (spineIndex < boundary.spineIndex) return this
        if (spineIndex > boundary.spineIndex) return null
        if (end <= boundary.charOffset) return this
        val overrun = end - maxOf(boundary.charOffset, 0)
        var cut = text.length - overrun
        if (cut <= 0) return null
        if (Character.isLowSurrogate(text[cut]) && Character.isHighSurrogate(text[cut - 1])) cut -= 1
        val kept = text.substring(0, cut).trim()
        if (kept.isEmpty()) return null
        return AskHighlight(kept, spineIndex, boundary.charOffset)
    }
}
