package com.benjaminissa.issareader.ask

/**
 * Android's recogniser, read as [AskVoiceAlternative] expects to be told.
 *
 * Apple's recogniser hands back each stretch of a dictation with the other
 * things it might have been. Android's hands back the whole utterance several
 * times over, best first (`SpeechRecognizer.RESULTS_RECOGNITION`), and two of
 * those can differ in more than one place: "Who is coastal and where is
 * marin" against "Who is Kestrel and where is Maren". Taken whole, that
 * second reading is a five-word difference, which no chip is offered for.
 *
 * So each runner-up is lined up with the best reading word by word, and every
 * place the two differ becomes an alternative of its own: the best reading
 * with that one place changed and nothing else. The chip's rules are then
 * [AskVoiceAlternative.suggestions]' as they stand — one word for one, one for
 * two or two for one, and only for a name the reader has met.
 *
 * No Swift counterpart: the port's own, for the shape Android reports in.
 */
object AskVoiceHypotheses {
    /**
     * The segments to offer chips from, for a recogniser's [hypotheses], best
     * first. One segment, the best reading itself, with an alternative for
     * each place a runner-up differs from it; none when there is nothing to
     * choose between.
     */
    fun segments(hypotheses: List<String>): List<AskVoiceAlternative.Segment> {
        val best = hypotheses.firstOrNull()?.trim().orEmpty()
        if (best.isEmpty()) return emptyList()
        val bestWords = best.splitOnWhitespace()
        val bestKeys = bestWords.map(::key)

        val alternatives = ArrayList<String>()
        val seen = hashSetOf(bestKeys.joinToString(" "))
        for (hypothesis in hypotheses.drop(1)) {
            val words = hypothesis.trim().splitOnWhitespace()
            if (words.isEmpty()) continue
            for (difference in differences(bestKeys, words.map(::key))) {
                // A word only one of them heard is not a word heard differently.
                if (difference.best.isEmpty() || difference.other.isEmpty()) continue
                val changed = bestWords.subList(0, difference.best.first) +
                    words.subList(difference.other.first, difference.other.last + 1) +
                    bestWords.subList(difference.best.last + 1, bestWords.size)
                if (seen.add(changed.joinToString(" ", transform = ::key))) alternatives.add(changed.joinToString(" "))
            }
        }
        if (alternatives.isEmpty()) return emptyList()
        return listOf(AskVoiceAlternative.Segment(best, alternatives))
    }

    /** One place two readings differ: the words of each that do not line up, either of which may be none. */
    private class Difference(val best: IntRange, val other: IntRange)

    /** A word as it is compared: folded as a chip's words are, with its possessive kept apart. */
    private fun key(raw: String): String {
        val word = Words.word(raw) ?: return raw.lowercase()
        return if (word.isPossessive) word.token + "'s" else word.token
    }

    /**
     * Where [other] departs from [best], in order: the stretches between the
     * words of their longest common subsequence.
     */
    private fun differences(best: List<String>, other: List<String>): List<Difference> {
        // lengths[i][j]: the longest common subsequence of best[i...] and other[j...].
        val lengths = Array(best.size + 1) { IntArray(other.size + 1) }
        for (i in best.indices.reversed()) {
            for (j in other.indices.reversed()) {
                lengths[i][j] = if (best[i] == other[j]) lengths[i + 1][j + 1] + 1 else maxOf(lengths[i + 1][j], lengths[i][j + 1])
            }
        }
        val found = ArrayList<Difference>()
        var i = 0
        var j = 0
        var bestStart = 0
        var otherStart = 0
        fun close() {
            if (i > bestStart || j > otherStart) found.add(Difference(bestStart until i, otherStart until j))
        }
        while (i < best.size && j < other.size) {
            if (best[i] == other[j]) {
                close()
                i += 1
                j += 1
                bestStart = i
                otherStart = j
            } else if (lengths[i + 1][j] >= lengths[i][j + 1]) {
                i += 1
            } else {
                j += 1
            }
        }
        i = best.size
        j = other.size
        close()
        return found
    }
}
