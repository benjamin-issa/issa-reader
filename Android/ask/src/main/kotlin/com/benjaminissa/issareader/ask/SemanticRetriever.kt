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
     * @return null when the model is not in memory, when more spans than that
     *   remain, when the book has none, when the question's own vector is not
     *   one (not finite, all zeros, or not the spans' dimension), or when
     *   nothing came of it — the caller then falls back to the keyword
     *   retrieval, and a half-embedded book is never searched.
     * @param isBookText the text is a highlighted passage, not a question:
     *   its keyword half reads it as [QueryTerms.extract] reads book text.
     */
    suspend fun retrieveIfReady(
        sanitisedQuestion: String,
        knownNames: List<String>,
        bookNames: Set<String>,
        options: AskProfile.SemanticOptions,
        fallbackLimit: Int,
        isBookText: Boolean = false,
    ): List<PassageRanker.Ranked>? {
        val catchUp = catchUpForQuery() ?: return null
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
            val terms = QueryTerms.extract(sanitisedQuestion, knownNames = knownNames, bookNames = bookNames, isBookText = isBookText)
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
                "catchUpSpans" to catchUp.spans.toString(),
                "catchUpMs" to catchUp.milliseconds.toString(),
                "queryMs" to queryMs.toString(),
                "scoreMs" to millisecondsSince(scoreStart).toString(),
            ),
        )
        return reconstructed
    }

    /**
     * Whether a live question can search this book's read chapters by meaning
     * right now, finishing a short tail of unembedded spans on the way.
     *
     * The one gate for the open book, whether it is asked about alone or as
     * the last volume of a series: the model has to be in memory, and the
     * spans up to the boundary embedded or few enough to finish here
     * ([Limits.inlineEmbeddingCap]).
     *
     * @return how many spans were finished inline and how long that took, or
     *   null when the caller should fall back to the keyword search.
     */
    internal suspend fun catchUpForQuery(): CatchUp? {
        // A live question never waits for the model to be loaded: it is
        // answered from the keyword search, or everything read, and the model
        // that is being warmed meanwhile serves the next one.
        if (!embedder.isReadyForImmediateQuery()) return null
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
        if (missing == 0) return CatchUp(0, 0)
        val catchUpStart = System.nanoTime()
        store.ensureEmbeddings(
            bookUuid, embedder, upToSpine = boundary.spineIndex, batchSize = Limits.indexingBatchSize,
        )
        return CatchUp(missing, millisecondsSince(catchUpStart))
    }

    /** A span chosen for the prompt, and how badly the question wants it (zero is best). */
    data class Selected(val span: EmbeddedSpan, val priority: Int)

    /** One book's embedded span among several books': which volume of the scope it is from. */
    internal class PooledSpan(val volumeIndex: Int, val span: EmbeddedSpan)

    /** One volume's keyword hits, best first. */
    internal class VolumeHits(val volumeIndex: Int, val hits: List<RetrievedPassage>)

    /** A span chosen from several books', its volume, and its priority. */
    internal data class PooledSelected(val volumeIndex: Int, val span: EmbeddedSpan, val priority: Int)

    /** What [catchUpForQuery] finished on the way: how many spans, and how long it took. */
    internal data class CatchUp(val spans: Int, val milliseconds: Long)

    companion object {
        private fun millisecondsSince(start: Long): Long = (System.nanoTime() - start) / 1_000_000

        private data class SpanKey(val volumeIndex: Int, val spineIndex: Int, val spanOrdinal: Int)

        private data class SpineKey(val volumeIndex: Int, val spineIndex: Int)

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
        ): List<Selected> = selectPooledSpans(
            queryVector = queryVector,
            admittedSpans = admittedSpans.map { PooledSpan(0, it) },
            ftsHitsByVolume = if (ftsHits.isEmpty()) emptyList() else listOf(VolumeHits(0, ftsHits)),
            currentVolumeIndex = 0,
            currentBoundary = boundary,
            limit = limit,
            currentFloor = 0,
            neighbourRadius = neighbourRadius,
            neighbourTopK = neighbourTopK,
            recencySpans = recencySpans,
            rrfK = rrfK,
        ).map { Selected(it.span, it.priority) }

        /**
         * The same selection over the spans of one book or of several: one
         * book is volume 0 with no floor. Each volume's keyword hits are
         * taken turn about by rank, never compared by `bm25()`, which is
         * relative to each book's own index.
         *
         * @param currentVolumeIndex which volume is the open book.
         * @param currentBoundary the reader's place in it, for the spans of
         *   their own chapter.
         * @param currentFloor how many of the [limit] slots the open book's
         *   best hits are guaranteed. The ones the pooled ranking would not
         *   have reached are promoted into it.
         * @return the chosen spans in series order, each with its priority.
         */
        internal fun selectPooledSpans(
            queryVector: FloatArray,
            admittedSpans: List<PooledSpan>,
            ftsHitsByVolume: List<VolumeHits>,
            currentVolumeIndex: Int,
            currentBoundary: ReadingBoundary,
            limit: Int,
            currentFloor: Int,
            neighbourRadius: Int = Limits.neighbourRadius,
            neighbourTopK: Int = Limits.neighbourTopK,
            recencySpans: Int = 3,
            rrfK: Double = Limits.rrfK,
        ): List<PooledSelected> {
            if (admittedSpans.isEmpty() || limit <= 0) return emptyList()

            fun key(item: PooledSpan, offsetBy: Int = 0) =
                SpanKey(item.volumeIndex, item.span.spineIndex, item.span.spanOrdinal + offsetBy)

            val scoredDense = admittedSpans
                .map { it to EmbeddingMath.cosine(queryVector, it.span.vector) }
                .sortedByDescending { it.second }

            val ordinalRanges = HashMap<SpineKey, MutableList<OrdinalRange>>()
            val spanByKey = HashMap<SpanKey, PooledSpan>(admittedSpans.size * 2)
            for (item in admittedSpans) {
                spanByKey[key(item)] = item
                ordinalRanges.getOrPut(SpineKey(item.volumeIndex, item.span.spineIndex)) { ArrayList() }
                    .add(OrdinalRange(item.span.startOrdinal, item.span.endOrdinal, key(item)))
            }

            // A keyword hit is a passage; its rank goes to the span that holds
            // it, and a span is ranked once, by its best passage. The volumes'
            // hits are taken turn about — one book's are simply its own, in
            // their order — so one index's scores never outweigh another's.
            val ftsRanks = HashMap<SpanKey, Int>()
            val ftsHits = interleave(ftsHitsByVolume.map { group -> group.hits.map { group.volumeIndex to it.passage } })
            for ((volumeIndex, passage) in ftsHits) {
                val ordinal = passage.ordinal
                val match = ordinalRanges[SpineKey(volumeIndex, passage.spineIndex)]
                    ?.firstOrNull { ordinal >= it.startOrdinal && ordinal <= it.endOrdinal }
                    ?: continue
                if (match.key !in ftsRanks) ftsRanks[match.key] = ftsRanks.size + 1
            }
            val ordered: List<PooledSpan> = if (ftsRanks.isEmpty()) {
                scoredDense.map { it.first }
            } else {
                scoredDense
                    .mapIndexed { index, scored ->
                        val denseScore = 1.0 / (rrfK + (index + 1).toDouble())
                        val ftsScore = ftsRanks[key(scored.first)]?.let { 1.0 / (rrfK + it.toDouble()) } ?: 0.0
                        scored.first to denseScore + ftsScore
                    }
                    .sortedByDescending { it.second }
                    .map { it.first }
            }

            // The primaries, best first. With a floor, the open book's best
            // hits that the pooled ranking would have left out of its share
            // are promoted and taken turn about with the pooled ones, so
            // neither band outranks the other wholesale; everything else
            // follows in pooled order.
            var primaries = ordered
            val promoted = HashSet<SpanKey>()
            val floor = minOf(maxOf(0, currentFloor), limit)
            if (floor > 0) {
                val pooled = ordered.take(limit - floor)
                val rest = ordered.drop(limit - floor)
                val owed = floor - pooled.count { it.volumeIndex == currentVolumeIndex }
                val promotedHits = rest.filter { it.volumeIndex == currentVolumeIndex }.take(maxOf(0, owed))
                promoted.addAll(promotedHits.map { key(it) })
                val waiting = promoted.toSet()
                primaries = interleave(listOf(pooled, promotedHits)) + rest.filter { key(it) !in waiting }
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
            //
            // One pass, so a priority is given once and only ever grows.
            val selectedPriorities = LinkedHashMap<SpanKey, Int>()
            var rank = 0
            for (item in primaries) {
                // A promoted hit keeps its place until it is taken: the hits
                // ahead of it, and their neighbours, fill only the room left
                // over.
                promoted.remove(key(item))
                val cap = limit - promoted.count { it !in selectedPriorities }
                if (selectedPriorities.size >= limit) break
                if (selectedPriorities.size >= cap) continue
                val primaryPriority = if (rank == 0) 0 else rank * 2
                val neighbourPriority = primaryPriority + 1 + (if (rank == 0) 2 else 0)
                val currentRank = rank
                rank += 1

                if (key(item) !in selectedPriorities) selectedPriorities[key(item)] = primaryPriority
                if (currentRank < neighbourTopK && neighbourRadius > 0) {
                    for (delta in -neighbourRadius..neighbourRadius) {
                        if (delta == 0) continue
                        if (selectedPriorities.size >= cap) break
                        val neighbourKey = key(item, offsetBy = delta)
                        if (neighbourKey in spanByKey && neighbourKey !in selectedPriorities) {
                            selectedPriorities[neighbourKey] = neighbourPriority
                        }
                    }
                }
            }

            if (recencySpans > 0) {
                val chapterSpans = admittedSpans
                    .filter { it.volumeIndex == currentVolumeIndex && it.span.spineIndex == currentBoundary.spineIndex }
                    .takeLast(recencySpans)
                val immediateCount = minOf(Limits.immediateRecencySpans, chapterSpans.size)
                val immediateStart = chapterSpans.size - immediateCount
                for ((index, item) in chapterSpans.withIndex()) {
                    if (index >= immediateStart) {
                        selectedPriorities[key(item)] = minOf(selectedPriorities[key(item)] ?: 1, 1)
                    } else if (key(item) !in selectedPriorities) {
                        // The lower number is kept longer: when a full prompt
                        // trims its tail, the oldest of these goes first.
                        selectedPriorities[key(item)] = 10_000 + (immediateStart - 1 - index)
                    }
                }
            }

            return selectedPriorities.entries
                .sortedWith(compareBy({ it.key.volumeIndex }, { it.key.spineIndex }, { it.key.spanOrdinal }))
                .mapNotNull { (key, priority) -> spanByKey[key]?.let { PooledSelected(it.volumeIndex, it.span, priority) } }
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
