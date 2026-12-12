package com.benjaminissa.issareader.ask

/**
 * Whether this passage's span lies wholly inside a passage already shown to
 * the model in this conversation.
 */
internal fun Passage.isCovered(shown: Iterable<Passage>): Boolean =
    shown.any { it.bookUuid == bookUuid && it.spineIndex == spineIndex && start >= it.start && end <= it.end }

/**
 * Follow-up retrieval, deduplication and context-window helpers, kept out of
 * [AskEngine] so a single question stays compact and easy to read.
 */
internal object AskFollowUp {
    /**
     * One vetted question and its answer: what a follow-up's retrieval is
     * anchored to. With the passage the question was about, when the reader
     * highlighted one.
     */
    data class Exchange(val question: String, val answer: String, val highlight: String? = null)

    /**
     * The fewest tokens left after a committed turn for another full-quality
     * follow-up to be offered: enough for a continuation's excerpts and the
     * question and reminder around them, without cutting off an ordinary
     * follow-up early.
     */
    const val MINIMUM_HEADROOM = 2_048

    fun retrievalLimit(isContinuation: Boolean, shownCount: Int): Int {
        val base = if (isContinuation) 12 else 16
        return if (shownCount > 24) minOf(48, base + shownCount / 2) else base
    }

    fun passageCeiling(isContinuation: Boolean): Int = if (isContinuation) 4_500 else 6_500

    /**
     * Whether enough room remains after a committed turn to offer another
     * full-quality follow-up without quietly shrinking its excerpts.
     *
     * @param tokenScale the model's tokens per estimated one: the headroom is
     *   an estimate, and is counted in the model's own tokens.
     */
    fun canContinue(committedTokens: Int, contextSize: Int, responseTokens: Int, tokenScale: Double = 1.0): Boolean {
        val headroom = kotlin.math.ceil(MINIMUM_HEADROOM * tokenScale).toInt()
        return committedTokens + headroom + responseTokens + AskPromptBuilder.Budget.margin <= contextSize
    }

    /**
     * Whether a built full-quality follow-up prompt fits in the model's
     * window on top of the conversation's committed tokens.
     */
    fun fitsPreflight(priorTokens: Int, addedTokens: Int, contextSize: Int, responseTokens: Int): Boolean =
        priorTokens + addedTokens + responseTokens + AskPromptBuilder.Budget.margin <= contextSize

    /**
     * The candidates no excerpt of an earlier turn already covers, so a
     * follow-up carries only text the model has not seen.
     */
    fun unseen(ranked: List<PassageRanker.Ranked>, excluding: Map<Int, Passage>): List<PassageRanker.Ranked> {
        if (excluding.isEmpty()) return ranked
        return ranked.filter { !it.passage.isCovered(excluding.values) }
    }

    /**
     * The ordinals of excerpts already shown that cover a follow-up's
     * best-ranked matches, so the model is pointed back to them rather than
     * seeing only unrelated new hits.
     */
    fun matchingPriorOrdinals(ranked: List<PassageRanker.Ranked>, shown: Map<Int, Passage>, limit: Int = 4): List<Int> {
        if (shown.isEmpty() || ranked.isEmpty()) return emptyList()
        val ordered = shown.entries.sortedBy { it.key }
        val seen = HashSet<Int>()
        val picked = ArrayList<Int>()
        for (candidate in ranked.sortedBy { it.priority }) {
            val match = ordered.firstOrNull { candidate.passage.isCovered(listOf(it.value)) } ?: continue
            if (seen.add(match.key)) {
                picked.add(match.key)
                if (picked.size >= limit) break
            }
        }
        return picked.sorted()
    }

    /**
     * Two ranked lists as one, each passage once, given back in the order
     * they are read — earlier books of a series first — with priorities in
     * relevance order.
     *
     * @param interleaving for the contextualised follow-up's hits and the raw
     *   ones, which are taken turn about so neither list crowds out the other
     *   under a tight cap. Otherwise the primary list ranks ahead of the
     *   secondary.
     * @param volumeOrder where a book stands in the series; one book alone
     *   needs none.
     */
    fun mergingRanked(
        primary: List<PassageRanker.Ranked>,
        secondary: List<PassageRanker.Ranked>,
        interleaving: Boolean = false,
        volumeOrder: (String) -> Int = { 0 },
    ): List<PassageRanker.Ranked> {
        val seen = HashSet<Passage>()
        val merged = ArrayList<PassageRanker.Ranked>()
        val first = primary.sortedBy { it.priority }
        val second = secondary.sortedBy { it.priority }
        val byRelevance = if (interleaving) interleave(listOf(first, second)) else first + second
        for (item in byRelevance) {
            if (seen.add(item.passage)) merged.add(PassageRanker.Ranked(item.retrieved, priority = merged.size))
        }
        return merged.sortedWith(
            compareBy({ volumeOrder(it.passage.bookUuid) }, { it.passage.spineIndex }, { it.passage.start }),
        )
    }

    /** The most of a highlighted passage's words a follow-up's retrieval is anchored on. */
    const val HIGHLIGHT_ANCHORS = 5

    private val topicJumpStarters: Set<String> = setOf(
        "switching", "unrelated", "unrelatedly", "changing", "completely",
        "totally", "separate", "separately", "different", "tangentially",
        "pivoting", "elsewhere",
    )

    /**
     * Openings of more than one word that change the subject, whose first
     * word is not already in [topicJumpStarters]. Deliberately without
     * "earlier,", "back to" and "speaking of", which so often come before a
     * pronoun that continues the topic.
     */
    private val topicJumpPhrases: List<List<String>> = listOf(
        listOf("change", "of", "subject"),
        listOf("new", "topic"),
        listOf("another", "topic"),
        listOf("another", "scene"),
        listOf("on", "another", "note"),
        listOf("quick", "change"),
    )

    private val continuationCues: Set<String> = setOf(
        "he", "him", "his", "himself", "she", "her", "hers", "herself",
        "they", "them", "their", "theirs", "themselves", "it", "its", "itself",
        "this", "that", "these", "those", "there", "one", "ones", "both",
        "either", "other", "guy", "man", "woman", "boy", "girl", "else",
    )

    /**
     * Whether a follow-up leans on the last turn's topic — pronouns,
     * demonstratives, or a short elliptical continuation — rather than
     * opening an unrelated one.
     */
    fun isContinuation(question: String): Boolean {
        val tokens = QueryTerms.tokens(question)
        val firstIndex = tokens.indexOfFirst { !QueryTerms.isFiller(it) }
        if (firstIndex < 0) return false
        val head = tokens.subList(firstIndex, tokens.size)
        if (head[0] in topicJumpStarters) return false
        for (phrase in topicJumpPhrases) {
            if (head.startsWith(phrase)) return false
            if (head.size > phrase.size && head.subList(1, head.size).startsWith(phrase)) return false
        }
        return tokens.size <= 7 || tokens.any { it in continuationCues }
    }

    private fun List<String>.startsWith(prefix: List<String>): Boolean = size >= prefix.size && subList(0, prefix.size) == prefix

    /**
     * A query for retrieval only: [question] whole at the front, then the
     * salient words of the last vetted exchange, so a follow-up that says
     * "she" retrieves the scene in play rather than a look-alike.
     *
     * A highlighted passage's own words come first of all — its names first,
     * and no more than [HIGHLIGHT_ANCHORS] of them, so the question and the
     * answer still have room. "What does this mean?" about a highlight leaves
     * the question nothing to anchor on but "mean", and a follow-up "Why did
     * she do that?" then found nothing of the scene (the 11 Dec review of PR
     * #27, finding 12).
     */
    fun contextualQuery(question: String, after: Exchange): String {
        val existing = QueryTerms.tokens(question).toSet()
        val answerNames = AskEngine.unvettedNames(after.answer)
        val questionTerms = QueryTerms.extract(after.question).terms
        val highlightTerms = after.highlight?.let { QueryTerms.extract(it, isBookText = true).terms.take(HIGHLIGHT_ANCHORS) } ?: emptyList()
        val anchors = ArrayList<String>()
        val seen = HashSet(existing)
        // The question's own words first: under the length cap they are what
        // the follow-up is about, ahead of whoever else the answer named.
        for (term in highlightTerms + questionTerms + answerNames) {
            if (term.graphemeCount() >= 3 && seen.add(term)) {
                anchors.add(term)
                if (anchors.size >= 10) break
            }
        }
        if (anchors.isEmpty()) return question
        var combined = question
        val maxLength = QueryTerms.maximumQuestionLength - 10
        for (anchor in anchors) {
            if (combined.graphemeCount() + 1 + anchor.graphemeCount() > maxLength) break
            combined += " $anchor"
        }
        return combined
    }
}
