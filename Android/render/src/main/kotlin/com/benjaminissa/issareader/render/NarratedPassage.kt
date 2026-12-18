package com.benjaminissa.issareader.render

/**
 * The paragraph the voice is in, and where its sentence sits in it: what a
 * foldable propped open like a laptop shows above the fold while a narrated
 * book plays, large enough to follow from across a desk (1.12.1). Ported from
 * `ReaderModel.narratedPassage` in Swift, as a value with no model attached so
 * the cutting is tested.
 *
 * @param text the paragraph, without the line break that ends it.
 * @param sentence the sentence being read, in [text]'s own offsets.
 */
data class NarratedPassage(val text: String, val sentence: TextRange) {
    companion object {
        /**
         * The paragraph of [chapter] around [sentence], or null for a range
         * outside the chapter. A paragraph runs between line breaks — the
         * parser ends each block with one — as `NSString.paragraphRange(for:)`
         * reads them: a line feed, a carriage return (with the line feed after
         * it), U+2029 or U+0085.
         */
        fun of(chapter: String, sentence: TextRange): NarratedPassage? {
            if (sentence.location < 0 || sentence.location > chapter.length || sentence.length < 0) return null
            var start = sentence.location
            while (start > 0 && !isBreak(chapter[start - 1])) start -= 1
            // The paragraph runs on to the break that ends the sentence's last
            // character's line, as Foundation's does for a range ending
            // inside one.
            var stop = maxOf(sentence.end - 1, sentence.location)
            while (stop < chapter.length && !isBreak(chapter[stop])) stop += 1
            var text = chapter.substring(start, minOf(stop, chapter.length))
            // Foundation keeps the terminator; Swift trims every trailing
            // newline, which leaves the same text this does.
            while (text.isNotEmpty() && isNewline(text.last())) text = text.dropLast(1)
            // Held to the paragraph's text, as Swift intersects it: a sentence
            // whose range ran past it is lit only where it is.
            val within = TextRange(sentence.location - start, sentence.length)
            return NarratedPassage(text, within.intersection(TextRange(0, text.length)))
        }

        private fun isBreak(c: Char): Boolean = c == '\n' || c == '\r' || c == '\u2029' || c == '\u0085'

        /** What Swift's `Character.isNewline` counts at the end of a paragraph. */
        private fun isNewline(c: Char): Boolean =
            c == '\n' || c == '\r' || c == '\u000B' || c == '\u000C' || c == '\u0085' || c == '\u2028' || c == '\u2029'
    }
}
