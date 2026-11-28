package com.benjaminissa.issareader.ask

import com.benjaminissa.issareader.core.diagnostics.IssaLog
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive

/**
 * Semantic retrieval over grouped spans of 175 to 250 words, blended with the
 * keyword search's BM25 by reciprocal rank fusion (`k = 60`), with a bounded
 * `±1` neighbour expansion and the spans the reader has just read pinned
 * ahead of the weaker hits.
 *
 * In its own class rather than inside [AskIndexStore] for the same reason
 * [AskRetriever] is: the store also deletes index files when a download goes,
 * so a cosine scan over a whole book and the fusion must not run under its
 * lock.
 */
class SemanticRetriever(
    private val store: AskIndexStore,
    private val bookUuid: String,
    private val boundary: ReadingBoundary,
    private val embedder: EmbeddingModel,
) {
    /**
     * Every tuned constant for grouping, indexing and ranking spans, kept
     * together so a test asserts against the shipped numbers rather than
     * copies of them.
     */
    object Limits {
        /**
         * A span's bounds in words, over the existing ~85-word `passage` rows.
         * The passages and their FTS index stay as they are, and the embedder
         * is given a coherent scene of about 210 words (measured across eight
         * novels and four hundred questions).
         */
        const val spanMinWords = 175
        const val spanMaxWords = 250

        /**
         * The most unembedded spans of what has been read that a question will
         * finish inline — a second or two. Beyond it (a book opened halfway
         * through from another device), retrieval falls back at once to the
         * keyword search rather than score half a book.
         */
        const val inlineEmbeddingCap = 16

        /**
         * Spans committed per transaction while indexing, so going to the
         * background or a cancellation loses a fraction of a second's work.
         */
        const val indexingBatchSize = 8

        /** The keyword search's candidates, projected onto their spans for the fusion. */
        const val ftsCandidatePool = 120

        /** Reciprocal rank fusion's smoothing constant: `1 / (k + rank)`. */
        const val rrfK = 60.0

        /** Adjacent spans of the same chapter pulled in around a top hit, for the story's continuity. */
        const val neighbourRadius = 1

        /** How many of the top hits are given their neighbours. */
        const val neighbourTopK = 12

        /**
         * What the model is asked to embed when every span of a batch has
         * failed, to tell spans it cannot embed from a model that cannot
         * embed. Short, plain, and nothing to do with any book.
         */
        const val controlText = "The quick brown fox jumps over the lazy dog."

        /**
         * How many of the last spans in the reader's own chapter are pinned
         * ahead of the secondary hits and the neighbours, so trimming to a
         * small window never drops the paragraph on screen.
         */
        const val immediateRecencySpans = 2
    }

    /**
     * Runs the bounded semantic retrieval if every span up to the reader's
     * chapter is embedded, or within [Limits.inlineEmbeddingCap] of it, which
     * is finished here first.
     *
     * @return null when more spans than that remain, when the book has none,
     *   when the question's own vector is not one (not finite, all zeros, or
     *   not the spans' dimension), or when nothing came of it — the caller
     *   then falls back to the keyword retrieval, and a half-embedded book is
     *   never searched.
     */
    suspend fun retrieveIfReady(
        sanitisedQuestion: String,
        knownNames: List<String>,
        bookNames: Set<String>,
        options: AskProfile.SemanticOptions,
        fallbackLimit: Int,
    ): List<PassageRanker.Ranked>? {
        val progress = store.embeddingProgress(
            bookUuid, embedder.modelId, upToSpine = boundary.spineIndex, ensureSpans = true,
        )
        val missing = maxOf(0, progress.total - progress.embedded)
        if (progress.total <= 0) return null
        if (missing > Limits.inlineEmbeddingCap) {
            IssaLog.info(
                "ask semantic skipped",
                mapOf(
                    "book" to bookUuid,
                    "embedded" to progress.embedded.toString(),
                    "total" to progress.total.toString(),
                    "missing" to missing.toString(),
                ),
            )
            return null
        }
        var catchUpMs = 0L
        if (missing > 0) {
            val catchUpStart = System.nanoTime()
            store.ensureEmbeddings(
                bookUuid, embedder, upToSpine = boundary.spineIndex, batchSize = Limits.indexingBatchSize,
            )
            catchUpMs = millisecondsSince(catchUpStart)
        }
        currentCoroutineContext().ensureActive()

        val queryStart = System.nanoTime()
        val queryVector = embedder.embed(listOf(sanitisedQuestion), EmbeddingMode.QUERY).firstOrNull()
        // Held to what a span's vector is held to. Scored against a NaN or an
        // all-zero question every span ties, and the "ranking" that came back
        // was book order, sent to the model as the best of the book.
        if (queryVector == null || !EmbeddingMath.isValidVector(queryVector)) {
            IssaLog.info("ask semantic skipped", mapOf("book" to bookUuid, "query" to "invalid"))
            return null
        }
        val queryMs = millisecondsSince(queryStart)

        val scoreStart = System.nanoTime()
        // The vectors are read under the store's lock, bounded by the reader's
        // position; the scoring and the fusion run here, off it.
        val admittedSpans = store.embeddedSpans(bookUuid, embedder.modelId, boundary)
        if (admittedSpans.isEmpty()) return null
        // And of the spans' own dimension: a cosine over the shorter of two
        // lengths is a number, but not a similarity.
        if (queryVector.size != AskIndexStore.expectedDimension(admittedSpans.map { it.vector })) {
            IssaLog.info("ask semantic skipped", mapOf("book" to bookUuid, "query" to "dimension"))
            return null
        }

        val limit = options.excerptLimit ?: fallbackLimit
        var ftsHits: List<RetrievedPassage> = emptyList()
        if (sanitisedQuestion.trimmingWhitespaceAndNewlines().isNotEmpty()) {
            val terms = QueryTerms.extract(sanitisedQuestion, knownNames = knownNames, bookNames = bookNames)
            val pattern = FtsQuery.any(terms.searchTokens)
            if (pattern != null) {
                ftsHits = store.passages(pattern, bookUuid, boundary, PassageOrder.RELEVANCE, Limits.ftsCandidatePool)
            }
        }

        val selected = selectSpans(
            queryVector = queryVector,
            admittedSpans = admittedSpans,
            ftsHits = ftsHits,
            boundary = boundary,
            limit = limit,
            neighbourRadius = options.neighbourRadius,
            neighbourTopK = minOf(Limits.neighbourTopK, limit),
            recencySpans = options.recencySpans,
            rrfK = Limits.rrfK,
        )
        if (selected.isEmpty()) return null

        val reconstructed = store.reconstructSpans(selected, bookUuid, boundary)
        IssaLog.info(
            "ask semantic retrieval",
            mapOf(
                "book" to bookUuid,
                "candidates" to admittedSpans.size.toString(),
                "returned" to reconstructed.size.toString(),
                "catchUpSpans" to missing.toString(),
                "catchUpMs" to catchUpMs.toString(),
                "queryMs" to queryMs.toString(),
                "scoreMs" to millisecondsSince(scoreStart).toString(),
            ),
        )
        return reconstructed
    }

    /** A span chosen for the prompt, and how badly the question wants it (zero is best). */
    data class Selected(val span: EmbeddedSpan, val priority: Int)

    companion object {
        private fun millisecondsSince(start: Long): Long = (System.nanoTime() - start) / 1_000_000

        private data class SpanKey(val spineIndex: Int, val spanOrdinal: Int)

        private class OrdinalRange(val startOrdinal: Int, val endOrdinal: Int, val key: SpanKey)

        /**
         * The ranking and the selection, with no model and no database in it,
         * so it is tested directly.
         *
         * @param admittedSpans the embedded spans behind the boundary, in book
         *   order. Neighbours and the recency spans are only ever drawn from
         *   these, which is what keeps both behind the boundary too.
         * @param ftsHits the keyword search's passages, best first.
         * @return the chosen spans in book order, each with its priority.
         */
        internal fun selectSpans(
            queryVector: FloatArray,
            admittedSpans: List<EmbeddedSpan>,
            ftsHits: List<RetrievedPassage>,
            boundary: ReadingBoundary,
            limit: Int,
            neighbourRadius: Int = Limits.neighbourRadius,
            neighbourTopK: Int = Limits.neighbourTopK,
            recencySpans: Int = 3,
            rrfK: Double = Limits.rrfK,
        ): List<Selected> {
            if (admittedSpans.isEmpty() || limit <= 0) return emptyList()

            val scoredDense = admittedSpans
                .map { it to EmbeddingMath.cosine(queryVector, it.vector) }
                .sortedByDescending { it.second }

            val rangesBySpine = HashMap<Int, MutableList<OrdinalRange>>()
            val spanByKey = HashMap<SpanKey, EmbeddedSpan>(admittedSpans.size * 2)
            for (span in admittedSpans) {
                val key = SpanKey(span.spineIndex, span.spanOrdinal)
                spanByKey[key] = span
                rangesBySpine.getOrPut(span.spineIndex) { ArrayList() }
                    .add(OrdinalRange(span.startOrdinal, span.endOrdinal, key))
            }

            // A keyword hit is a passage; its rank goes to the span that holds
            // it, and a span is ranked once, by its best passage.
            val ftsRanks = HashMap<SpanKey, Int>()
            var nextRank = 1
            for (hit in ftsHits) {
                val ordinal = hit.passage.ordinal
                val match = rangesBySpine[hit.passage.spineIndex]
                    ?.firstOrNull { ordinal >= it.startOrdinal && ordinal <= it.endOrdinal }
                    ?: continue
                if (match.key !in ftsRanks) {
                    ftsRanks[match.key] = nextRank
                    nextRank += 1
                }
            }
            val orderedSpans = if (ftsRanks.isEmpty()) {
                scoredDense.map { it.first }
            } else {
                scoredDense
                    .mapIndexed { index, item ->
                        val key = SpanKey(item.first.spineIndex, item.first.spanOrdinal)
                        val denseScore = 1.0 / (rrfK + (index + 1).toDouble())
                        val ftsScore = ftsRanks[key]?.let { 1.0 / (rrfK + it.toDouble()) } ?: 0.0
                        item.first to denseScore + ftsScore
                    }
                    .sortedByDescending { it.second }
                    .map { it.first }
            }

            // The priorities are laid out for `PassageRanker.best`, which breaks
            // a tie by book order, where the reader's own chapter comes last:
            //   0             the top hit
            //   1             the last two spans of the reader's chapter
            //   2, 4, 6, …    the other primary hits
            //   3, 5, 7, …    their ±1 neighbours (never past the boundary:
            //                 `spanByKey` holds only the admitted spans)
            //   10,000+       the earlier spans of the reader's chapter, the
            //                 nearest to the reader lowest
            val selectedPriorities = LinkedHashMap<SpanKey, Int>()
            var rank = 0
            for (span in orderedSpans) {
                if (selectedPriorities.size >= limit) break
                val key = SpanKey(span.spineIndex, span.spanOrdinal)
                val primaryPriority = if (rank == 0) 0 else rank * 2
                val neighbourPriority = primaryPriority + 1 + (if (rank == 0) 2 else 0)
                val currentRank = rank
                rank += 1

                if (key !in selectedPriorities) selectedPriorities[key] = primaryPriority
                if (currentRank < neighbourTopK && neighbourRadius > 0) {
                    for (delta in -neighbourRadius..neighbourRadius) {
                        if (delta == 0) continue
                        if (selectedPriorities.size >= limit) break
                        val neighbourKey = SpanKey(span.spineIndex, span.spanOrdinal + delta)
                        if (neighbourKey in spanByKey && neighbourKey !in selectedPriorities) {
                            selectedPriorities[neighbourKey] = neighbourPriority
                        }
                    }
                }
            }

            if (recencySpans > 0) {
                val chapterSpans = admittedSpans.filter { it.spineIndex == boundary.spineIndex }.takeLast(recencySpans)
                val immediateCount = minOf(Limits.immediateRecencySpans, chapterSpans.size)
                val immediateStart = chapterSpans.size - immediateCount
                for ((index, span) in chapterSpans.withIndex()) {
                    val key = SpanKey(span.spineIndex, span.spanOrdinal)
                    if (index >= immediateStart) {
                        selectedPriorities[key] = minOf(selectedPriorities[key] ?: 1, 1)
                    } else if (key !in selectedPriorities) {
                        // The lower number is kept longer: when a full prompt
                        // trims its tail, the oldest of these goes first.
                        selectedPriorities[key] = 10_000 + (immediateStart - 1 - index)
                    }
                }
            }

            return selectedPriorities.entries
                .sortedWith(compareBy({ it.key.spineIndex }, { it.key.spanOrdinal }))
                .mapNotNull { (key, priority) -> spanByKey[key]?.let { Selected(it, priority) } }
        }
    }
}

/**
 * One embedded span as `embed_span` holds it: where it lies in the book, and
 * its L2-normalised vector.
 *
 * A plain class, not a data class: an array compares by identity, so a
 * generated `equals` would call two spans holding the same numbers different.
 */
class EmbeddedSpan(
    val spineIndex: Int,
    val spanOrdinal: Int,
    val startOrdinal: Int,
    val endOrdinal: Int,
    val startOffset: Int,
    val endOffset: Int,
    val vector: FloatArray,
)
