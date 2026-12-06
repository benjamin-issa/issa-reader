package com.benjaminissa.issareader.ask

/**
 * One "Did you mean <Name>?" chip under a dictated question: a runner-up the
 * speech recogniser itself offered, kept only when it is a name the reader
 * has already met.
 *
 * No table of sound-alikes and no rewriting behind the reader's back: the
 * recogniser did the listening, and all this does is check its alternatives
 * against the book's names, bounded as every other read of them is. Tapping
 * the chip changes the one word it was offered for.
 *
 * @property original the word, or two, as it was transcribed.
 * @property replacement the name offered in its place.
 * @property matchUtf16Range where [original] stands in the transcript, in
 *   UTF-16 units — a Kotlin `String`'s own indices.
 */
data class AskVoiceAlternative(
    val original: String,
    val replacement: String,
    val matchUtf16Range: IntRange,
) {
    /**
     * One stretch of the recogniser's transcript — a sentence, or a few words
     * of one — and what else it heard there.
     */
    data class Segment(val text: String, val alternatives: List<String>)

    /**
     * [text] with this one chip applied, and no other occurrence of the word
     * touched. Unchanged when the text is no longer what the chip was made
     * for.
     */
    fun applied(text: String): String {
        val lower = matchUtf16Range.first
        val upper = matchUtf16Range.last + 1
        if (lower < 0 || upper < lower || upper > text.length) return text
        if (splitsSurrogatePair(text, lower) || splitsSurrogatePair(text, upper)) return text
        if (text.substring(lower, upper) != original) return text
        return text.replaceRange(lower, upper, replacement)
    }

    companion object {
        /**
         * Up to [limit] chips for [transcript].
         *
         * Each segment's alternatives are lined up against that segment's own
         * words — the words they share at the start and at the end set aside —
         * so an alternative for one sentence never moves a word of another.
         *
         * @param readNames the names the reader has met
         *   ([AskIndexStore.speechHintNames]'s `allReadNames`).
         */
        fun suggestions(
            transcript: String,
            segments: List<Segment>,
            readNames: List<String>,
            limit: Int = 2,
        ): List<AskVoiceAlternative> {
            if (segments.isEmpty() || readNames.isEmpty()) return emptyList()
            val baseTokens = Words.split(transcript).map { it.token }.toSet()

            val byToken = HashMap<String, String>()
            for (name in readNames) {
                for (word in Words.split(name)) {
                    if (word.token.graphemeCount() >= 3 &&
                        word.isCapitalised &&
                        word.token !in QueryTerms.stopWords &&
                        word.token !in NameFinder.honorifics &&
                        word.token !in byToken
                    ) {
                        byToken[word.token] = word.display
                    }
                }
            }
            if (byToken.isEmpty()) return emptyList()

            val results = ArrayList<AskVoiceAlternative>()
            val seenReplacements = HashSet<String>()
            val usedRanges = HashSet<IntRange>()

            for (segment in segments) {
                if (segment.alternatives.isEmpty()) continue
                val segmentSpans = wordSpans(segment.text)
                if (segmentSpans.isEmpty()) continue
                val segmentOffset = transcript.indexOf(segment.text)
                if (segmentOffset < 0) continue

                for (alternative in segment.alternatives) {
                    val alternativeWords = Words.split(alternative)
                    if (alternativeWords.isEmpty()) continue

                    // The words the segment and its alternative share at the
                    // start and at the end are set aside ("Who is coastal?"
                    // and "Who is Kestrel?", or just "coastal?" and
                    // "Kestrel?").
                    var prefix = 0
                    while (prefix < segmentSpans.size && prefix < alternativeWords.size &&
                        sameWord(segmentSpans[prefix].word, alternativeWords[prefix])
                    ) {
                        prefix += 1
                    }
                    var segmentEnd = segmentSpans.size
                    var alternativeEnd = alternativeWords.size
                    while (segmentEnd > prefix && alternativeEnd > prefix &&
                        sameWord(segmentSpans[segmentEnd - 1].word, alternativeWords[alternativeEnd - 1])
                    ) {
                        segmentEnd -= 1
                        alternativeEnd -= 1
                    }
                    if (segmentEnd <= prefix || alternativeEnd <= prefix) continue

                    val differingOriginal = segmentSpans.subList(prefix, segmentEnd)
                    val differingAlternative = alternativeWords.subList(prefix, alternativeEnd)
                    // One word for one, one for two or two for one, and
                    // nothing longer: segments of different lengths never
                    // rewrite words that have nothing to do with each other.
                    if (differingOriginal.size > 2 || differingAlternative.size > 2) continue

                    // Every differing word of the alternative has to be a
                    // name that was read and is not already in the
                    // transcript, so a difference of two words never drops an
                    // ordinary verb or a function word.
                    val matchedNames = differingAlternative.mapNotNull { word ->
                        if (word.token in baseTokens) null else byToken[word.token]
                    }
                    if (matchedNames.size != differingAlternative.size) continue
                    val replacement = matchedNames.joinToString(" ")
                    val lower = differingOriginal.first().start
                    val upper = differingOriginal.last().end
                    val originalPhrase = slice(segment.text, lower, upper)
                    if (originalPhrase.isEmpty()) continue

                    val fullRange = (segmentOffset + lower) until (segmentOffset + upper)
                    if (fullRange in usedRanges) continue
                    if (!seenReplacements.add(NameFinder.Name.key(replacement))) continue
                    usedRanges.add(fullRange)

                    results.add(AskVoiceAlternative(originalPhrase, replacement, fullRange))
                    if (results.size >= limit) return results
                }
            }
            return results
        }

        /** A word of a segment, and where it stands in the segment's text. */
        private class WordSpan(val word: Words.Word, val start: Int, val end: Int)

        private fun sameWord(left: Words.Word, right: Words.Word): Boolean =
            left.token == right.token && left.isPossessive == right.isPossessive

        private fun slice(text: String, lower: Int, upper: Int): String {
            if (lower < 0 || upper > text.length || lower >= upper) return ""
            if (splitsSurrogatePair(text, lower) || splitsSurrogatePair(text, upper)) return ""
            return text.substring(lower, upper)
        }

        /** Whether [index] falls between the two halves of one character. */
        private fun splitsSurrogatePair(text: String, index: Int): Boolean =
            index > 0 && index < text.length && text[index].isLowSurrogate() && text[index - 1].isHighSurrogate()

        private fun wordSpans(text: String): List<WordSpan> {
            val spans = ArrayList<WordSpan>()
            var index = 0
            while (index < text.length) {
                while (index < text.length && isSwiftWhitespace(text.codePointAt(index))) {
                    index += Character.charCount(text.codePointAt(index))
                }
                if (index >= text.length) break
                val start = index
                while (index < text.length && !isSwiftWhitespace(text.codePointAt(index))) {
                    index += Character.charCount(text.codePointAt(index))
                }
                val raw = text.substring(start, index)
                val word = Words.word(raw) ?: continue
                // The word itself, without the punctuation around it or its
                // possessive, when it can be found in what was printed.
                val found = raw.indexOf(word.display)
                spans.add(
                    if (found >= 0) {
                        WordSpan(word, start + found, start + found + word.display.length)
                    } else {
                        WordSpan(word, start, start + raw.length)
                    },
                )
            }
            return spans
        }
    }
}
