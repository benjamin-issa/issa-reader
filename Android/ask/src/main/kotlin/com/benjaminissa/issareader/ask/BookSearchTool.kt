package com.benjaminissa.issareader.ask

import com.benjaminissa.issareader.core.diagnostics.IssaLog
import kotlinx.coroutines.CancellationException

/**
 * The one way a model is allowed to ask for more of the book, in terms any
 * model can call: one string in, numbered excerpts out. Swift's
 * `BookSearchTool`, offered on Android to a reader's own provider only —
 * Gemini Nano cannot call tools.
 *
 * Everything about its shape is a bound rather than a capability:
 *
 * - **The book and the boundary are captured at construction**, from the same
 *   values the first-pass retrieval used, and every call goes through the same
 *   [AskRetriever] with the same SQL clause. There is no path through this
 *   type that can reach a passage the reader has not read, or a passage from a
 *   book they are not reading, whatever the model asks for.
 * - **A few calls**, after which it says so in words the model can act on.
 * - **A token cap on what comes back**, because the answer still has to fit
 *   in the window beside what is already there.
 * - **Calls run one at a time.** A model that issues two searches in one turn
 *   would otherwise have both read the same next ordinal before either
 *   recorded what it emitted, numbering two different excerpts `[7]`. The
 *   wires also ask for one call per turn; this makes the numbering right
 *   whatever a model does.
 *
 * @param render applied to the excerpts' text before the model sees it: a
 *   reader's own key gets it scrubbed of the book's name, as the prompt is.
 * @param embedder the on-device embedding model, so a follow-up search finds
 *   scenes by meaning as the first pass did, once what has been read is
 *   embedded. With [semanticOptions] null, or no embedder, a search is the
 *   keyword retrieval.
 * @param scope the conversation's scope, shared with the engine that narrows
 *   it: a series, when the earlier volumes are searched beside the open book.
 */
class BookSearchTool(
    private val store: AskIndexStore,
    private val bookUuid: String,
    private val boundary: ReadingBoundary,
    private val render: AskPromptBuilder.Render = AskPromptBuilder.asStored,
    override val callLimit: Int = 2,
    /** How many passages one search may return, before the token cap trims it further. */
    private val passageLimit: Int = DEFAULT_PASSAGE_LIMIT,
    /** Roughly how many tokens of them, by the builder's character estimate. */
    private val tokenCap: Int = DEFAULT_TOKEN_CAP,
    private val embedder: EmbeddingModel? = null,
    private val semanticOptions: AskProfile.SemanticOptions? = null,
    scope: AskScopeBox = AskScopeBox(null),
) : AskTool {
    override val name: String = "searchBook"

    private val scopeBox: AskScopeBox = scope

    /**
     * Written in the second person and stating the bound, because the model
     * reads this as instructions and behaves better when it knows the limit
     * before it hits it.
     */
    override val toolDescription: String
        get() {
            if (scopeBox.scope?.isSeries == true) {
                val limit = if (callLimit == 2) "twice" else "$callLimit times"
                return "Search the earlier books the reader has finished and the part of this book they have already read " +
                    "for more excerpts. Use this only when the excerpts you were given do not answer the question. " +
                    "You may search at most $limit."
            }
            return if (callLimit == 2) DESCRIPTION else DESCRIPTION.replace("You may search at most twice.", "You may search at most $callLimit times.")
        }

    override val parametersJsonSchema: String get() = PARAMETERS_JSON_SCHEMA

    private val budget = SearchBudget()

    /** One call at a time, so each numbers from where the last one stopped. */
    private val gate = AskTurnstile()

    override suspend fun beginGeneration(numberingFrom: Int) = budget.begin(numberingFrom, emptyList())

    override suspend fun beginGeneration(numberingFrom: Int, excluding: List<Passage>) = budget.begin(numberingFrom, excluding)

    override suspend fun passagesShown(): Map<Int, Passage> = budget.shown()

    override suspend fun call(query: String): String = gate.withTurn { search(query) }

    private suspend fun search(query: String): String {
        val firstOrdinal = budget.spend(callLimit) ?: return EXHAUSTED
        // The same retrieval the first pass used, with the book's own names.
        // No fast path: the model has already been called, and a finished
        // sentence is not a search result. No recency padding: the pages just
        // read are already in the prompt, and a search should return what
        // matched it.
        //
        // Spans only where the cap comfortably holds them: a span is some 300
        // tokens, and under a tight cap the short passages of the keyword
        // search come back whole where a span would be cut mid-paragraph.
        val useSemantic = tokenCap >= MINIMUM_SEMANTIC_TOKEN_CAP
        val excluded = budget.excludedPassages()
        // A first question's searches are as they always were. Only a
        // follow-up's widen, to make up for the excerpts already shown, and
        // take the span either side where the cap holds them.
        val toolNeighbours = if (excluded.isNotEmpty() && tokenCap >= PROVIDER_TOKENS) 1 else 0
        val fetchLimit = if (excluded.isEmpty()) passageLimit else minOf(48, passageLimit * 2 + excluded.size / 2)
        // What matched the search, and nothing else: none of the reader's
        // chapter, which the prompt already carries.
        val toolSemanticOptions = if (useSemantic && semanticOptions != null) {
            AskProfile.SemanticOptions.search(passages = fetchLimit, neighbourRadius = toolNeighbours)
        } else {
            null
        }
        // The scope as the engine has narrowed it: the search looks where the
        // question did, and nowhere else.
        val scope = scopeBox.scope
        val retrieval = try {
            AskRetriever.retrieve(
                question = query,
                store = store, bookUuid = bookUuid, boundary = boundary, scope = scope,
                limit = fetchLimit,
                allowsFastPath = false,
                recencyPassages = 0,
                reservesCurrentFloor = false,
                embedder = if (useSemantic) embedder else null,
                semanticOptions = toolSemanticOptions,
            ).retrieval
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            null
        }
        // The best, not the first: retrieval hands these back in book order.
        // On a follow-up, what the conversation has already shown is left out.
        val found = (retrieval as? AskRetriever.Retrieval.Found)?.ranked ?: emptyList()
        val fresh = if (excluded.isEmpty()) found else found.filter { !it.passage.isCovered(excluded) }
        val ranked = PassageRanker.best(fresh, passageLimit)
        // Counts only, never the query.
        IssaLog.debug("ask tool searched", mapOf("found" to ranked.size.toString()))
        if (ranked.isEmpty()) return if (found.isNotEmpty()) ALREADY_SHOWN else NO_MATCHES
        val bookLabel = AskPromptBuilder.BookLabel { passage -> scope?.bookLabel(passage) }
        val (text, shown) = excerpts(ranked.map { it.passage }, firstOrdinal, render, tokenCap, bookLabel)
        budget.record(shown)
        return text
    }

    companion object {
        const val DESCRIPTION =
            "Search the part of the book the reader has already read for more excerpts. " +
                "Use this only when the excerpts you were given do not answer the question. " +
                "You may search at most twice."

        /** The argument's description. */
        const val QUERY_DESCRIPTION = "Words to look for, such as a character's name or a thing that happened."

        /**
         * The tool's one argument as a JSON schema. Strict-mode shaped
         * (`additionalProperties: false`, every property required), which both
         * providers accept.
         */
        const val PARAMETERS_JSON_SCHEMA =
            "{\"type\":\"object\",\"properties\":{\"query\":{\"type\":\"string\",\"description\":\"$QUERY_DESCRIPTION\"}}," +
                "\"required\":[\"query\"],\"additionalProperties\":false}"

        /**
         * What the model is told once it has spent its searches. Phrased as an
         * instruction rather than an error, so the model answers from what it
         * has.
         */
        const val EXHAUSTED = "No more searches are available; answer from what you have."
        internal const val NO_MATCHES = "Nothing in the part of the book the reader has read matches that."
        internal const val ALREADY_SHOWN =
            "Matching passages were already shown earlier in the conversation; check those excerpts or search with different terms."

        const val DEFAULT_TOKEN_CAP = 300
        const val DEFAULT_PASSAGE_LIMIT = 2

        /** The smallest token cap under which a search returns semantic spans rather than the keyword search's short passages. */
        internal const val MINIMUM_SEMANTIC_TOKEN_CAP = 600

        /** The search a reader's own provider gets: four searches of up to eight passages, about 3,000 tokens each. */
        const val PROVIDER_CALLS = 4
        const val PROVIDER_PASSAGES = 8
        const val PROVIDER_TOKENS = 3_000

        /**
         * Numbered excerpts in the prompt's plain format, continuing its
         * numbering, capped at roughly [tokenCap]. The last passage is cut at a
         * word rather than dropped when it is the only one.
         *
         * @return the text, and the passages that made it into it by ordinal.
         */
        internal fun excerpts(
            passages: List<Passage>,
            numberingFrom: Int,
            render: AskPromptBuilder.Render = AskPromptBuilder.asStored,
            tokenCap: Int = DEFAULT_TOKEN_CAP,
            bookLabel: AskPromptBuilder.BookLabel = AskPromptBuilder.noBookLabel,
        ): Pair<String, Map<Int, Passage>> {
            val lines = ArrayList<String>()
            val shown = LinkedHashMap<Int, Passage>()
            var spent = 0
            for ((offset, passage) in passages.withIndex()) {
                val ordinal = numberingFrom + offset
                val head = "[$ordinal] (${AskPromptBuilder.location(passage, bookLabel.label(passage))}) "
                val room = tokenCap - spent - AskPromptBuilder.estimatedTokens(head)
                if (room <= 20 && lines.isNotEmpty()) break
                val body = truncated(render.text(passage), maxOf(room, 20))
                lines.add(head + body)
                shown[ordinal] = passage
                spent += AskPromptBuilder.estimatedTokens(head + body)
                if (spent >= tokenCap) break
            }
            return lines.joinToString("\n\n") to shown
        }

        internal fun truncated(text: String, tokens: Int): String {
            if (AskPromptBuilder.estimatedTokens(text) <= tokens) return text
            val characters = (tokens * AskPromptBuilder.Budget.charactersPerToken).toInt()
            val clipped = text.graphemePrefix(maxOf(characters, 1))
            val lastSpace = clipped.lastIndexOf(' ')
            return if (lastSpace < 0) clipped else clipped.substring(0, lastSpace) + "…"
        }
    }
}

/**
 * The tool's per-generation state: how many calls are spent, where the next
 * one numbers from, and every excerpt handed over. Cleared by [begin], because
 * a context-window retry is a fresh generation with a different prompt.
 */
private class SearchBudget {
    private var used = 0
    private var nextOrdinal = 1
    private val shown = LinkedHashMap<Int, Passage>()

    /**
     * What the conversation showed before this generation, so a follow-up's
     * searches skip repeats and bring back new evidence.
     */
    private var priorExcluded: List<Passage> = emptyList()

    @Synchronized
    fun begin(numberingFrom: Int, excluding: List<Passage>) {
        used = 0
        nextOrdinal = maxOf(numberingFrom, 1)
        shown.clear()
        priorExcluded = excluding.toList()
    }

    /**
     * What a search leaves out: nothing on a first question, so its searches
     * are as they always were; on a follow-up, what earlier turns showed and
     * what this generation's searches have shown so far.
     */
    @Synchronized
    fun excludedPassages(): List<Passage> = if (priorExcluded.isEmpty()) emptyList() else priorExcluded + shown.values

    /** The ordinal to number this call's excerpts from, or null when the budget is spent. */
    @Synchronized
    fun spend(limit: Int): Int? {
        if (used >= limit) return null
        used += 1
        return nextOrdinal
    }

    /** What a call actually emitted, so the next one numbers from where it stopped. */
    @Synchronized
    fun record(excerpts: Map<Int, Passage>) {
        shown.putAll(excerpts)
        nextOrdinal += excerpts.size
    }

    @Synchronized
    fun shown(): Map<Int, Passage> = LinkedHashMap(shown)
}
