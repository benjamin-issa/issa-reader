package com.benjaminissa.issareader.ask

import com.benjaminissa.issareader.core.diagnostics.IssaLog
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlin.math.roundToInt

/**
 * Retrieval over an [AskScope]: the earlier, finished volumes of a series and
 * the open book up to the reader's place.
 *
 * Made of the per-book [AskIndexStore], [AskRetriever] and
 * [SemanticRetriever] as they are, with no merged database and no change to
 * any index:
 *
 * - One spoiler guard for the whole series ([AskIndexStore.unmetWords]), so a
 *   character from an earlier book is answered about while one the open book
 *   has not reached is still refused.
 * - An earlier volume is always read without its front and back matter, the
 *   next book's preview included.
 * - One pooled ranking ([SemanticRetriever.selectPooledSpans]), with a floor
 *   of two fifths for the open book when it uses the names asked about.
 * - Mixed, where it has to be: the volumes that are embedded are searched by
 *   meaning and by keyword together, and an earlier volume that is not yet
 *   embedded gives keyword hits their own slots.
 *
 * @param recencyPassages how many of the passages just read in the open book
 *   are added behind what the search found; none for the `searchBook` tool.
 * @param reservesCurrentFloor whether the open book is kept its share of the
 *   excerpts, and a question's subject pinned. Off for the `searchBook` tool,
 *   which returns what matched the search and nothing else.
 */
class SeriesRetriever(
    private val store: AskIndexStore,
    private val scope: AskScope,
    private val recencyPassages: Int = AskRetriever.Limits.recencyPassages,
    private val reservesCurrentFloor: Boolean = true,
) {
    object Limits {
        /**
         * The share of the excerpts kept for the book being read when it has
         * something that matches, so a question about how things stand now
         * ("who is king now?") stays anchored there, while a character only
         * the earlier books know is given the whole budget.
         */
        const val currentBookFloorShare = 0.40
    }

    /**
     * The series' guard, the recap and ending routes, and the pooled
     * retrieval: by meaning and by keyword when the embeddings are ready, by
     * keyword otherwise.
     *
     * @param isBookText [question] is a passage the reader highlighted: a
     *   plain search for its words, never the route to the previous book's
     *   ending, however its words read.
     */
    suspend fun retrieveWithSemantic(
        question: String,
        limit: Int = AskRetriever.Limits.excerpts,
        embedder: EmbeddingModel? = null,
        semanticOptions: AskProfile.SemanticOptions? = null,
        isBookText: Boolean = false,
    ): AskRetriever.SemanticRetrieval {
        val known = store.topNames(scope, AskRetriever.Limits.knownNames)
        val bookNames = store.nameWords(scope)
        val terms = QueryTerms.extract(question, knownNames = known, bookNames = bookNames, isBookText = isBookText)

        // The store's one guard for the series, over every name the question
        // may be asking about.
        val unmet = store.unmetWords(terms.nameCandidates, scope)
        if (unmet.isNotEmpty()) return notYet(unmet)

        // "How did the previous book end?", "How did book 4 wrap up?": the
        // last story chapter of the book before this one, and only when the
        // question asks for the ending or a recap with no topic of its own —
        // "What happened to the ring in the last book?" is still a search of
        // that book.
        val previousNumber = scope.current.bookNumber?.let { it - 1 }
        if (!isBookText &&
            terms.names.none { it.lowercasedSwift() !in QueryTerms.stopWords } &&
            asksAboutPreviousBook(question, terms, previousNumber)
        ) {
            val previous = scope.earlier.lastOrNull()
            if (previousNumber != null && previous != null && previous.bookNumber == previousNumber) {
                val tail = store.lastStoryRecapPassages(
                    previous.bookUuid, previous.source.epubPackage, limit = maxOf(limit, 60), paratext = previous.paratext,
                )
                if (tail.isNotEmpty()) return found(AskRetriever.recapRanked(tail), QuestionKind.Recap, usedSemantic = false)
            }
            return notYet()
        }

        // "What has happened so far?" stays on the open book, so the earlier
        // volumes never bury the chapter the reader is in.
        if (terms.isRecap && !AskRetriever.namesATopic(terms)) {
            val recap = store.recapPassages(scope.current.bookUuid, scope.current.boundary, limit)
            if (recap.isEmpty()) return notYet()
            return found(AskRetriever.recapRanked(recap), QuestionKind.Recap, usedSemantic = false)
        }

        // Where to look: the volumes that use a proper name the question
        // asks about (a common word that is a name only in some other
        // volume's name table does not choose the volumes), or every volume
        // when the question names nobody.
        val matchingVolumes: Set<String> = if (terms.nameCandidates.isEmpty()) {
            scope.volumes.map { it.bookUuid }.toSet()
        } else {
            val properTokens = terms.names.flatMap { name -> QueryTerms.tokens(name).map(QueryTerms::strippingPossessive) }.toSet()
            val routingNames = terms.nameCandidates.filter { it in properTokens }
            store.volumesMentioning(routingNames.ifEmpty { terms.nameCandidates }, scope)
        }
        val currentHasAskedNames = scope.current.bookUuid in matchingVolumes

        if (embedder != null && semanticOptions != null) {
            val targetLimit = semanticOptions.excerptLimit ?: limit
            val semanticFloor = currentFloor(targetLimit, currentHasAskedNames)
            try {
                val semantic = retrieveSemanticMixed(
                    sanitisedQuestion = if (isBookText) QueryTerms.collapsed(question) else QueryTerms.sanitise(question),
                    terms = terms,
                    matchingVolumes = matchingVolumes,
                    embedder = embedder,
                    options = semanticOptions,
                    targetLimit = targetLimit,
                    currentFloor = semanticFloor,
                )
                if (!semantic.isNullOrEmpty()) {
                    return found(pinningSubjectBoundaryPassages(terms, semantic), terms.kind, usedSemantic = true)
                }
            } catch (failure: Exception) {
                // As for one book: a cancelled question stops here, and
                // anything else is the embedder's failure, not the reader's.
                currentCoroutineContext().ensureActive()
                IssaLog.info("ask series semantic fell back", mapOf("kind" to failure.javaClass.simpleName))
            }
        }

        val fts = retrieveFts(terms, matchingVolumes, limit, currentFloor(limit, currentHasAskedNames))
        if (fts.isEmpty()) return notYet()
        return found(pinningSubjectBoundaryPassages(terms, fts), terms.kind, usedSemantic = false)
    }

    private fun notYet(unmet: List<String> = emptyList()) =
        AskRetriever.SemanticRetrieval(AskRetriever.Retrieval.NotYet(unmet), usedSemantic = false)

    private fun found(ranked: List<PassageRanker.Ranked>, kind: QuestionKind, usedSemantic: Boolean) =
        AskRetriever.SemanticRetrieval(AskRetriever.Retrieval.Found(ranked, kind), usedSemantic)

    private fun currentFloor(limit: Int, currentHasAskedNames: Boolean): Int {
        if (!reservesCurrentFloor || !currentHasAskedNames || limit <= 0) return 0
        return minOf(limit, maxOf(1, (limit * Limits.currentBookFloorShare).roundToInt()))
    }

    // By meaning and by keyword together

    private suspend fun retrieveSemanticMixed(
        sanitisedQuestion: String,
        terms: QueryTerms,
        matchingVolumes: Set<String>,
        embedder: EmbeddingModel,
        options: AskProfile.SemanticOptions,
        targetLimit: Int,
        currentFloor: Int,
    ): List<PassageRanker.Ranked>? {
        // The open book has to pass the gate a question about it alone would:
        // never wait for the model to be loaded, never search a book whose
        // read chapters are mostly unembedded.
        val current = scope.current
        SemanticRetriever(store, current.bookUuid, current.boundary, embedder).catchUpForQuery() ?: return null

        // An earlier volume is searched by meaning once all of it is
        // embedded, and by keyword until then.
        val readyVolumes = ArrayList<IndexedValue<AskScope.Volume>>()
        val unembeddedEarlier = ArrayList<AskScope.Volume>()
        for ((index, volume) in scope.volumes.withIndex()) {
            if (volume.isEarlier) {
                val progress = store.embeddingProgress(volume.bookUuid, embedder.modelId, paratext = volume.paratext)
                if (progress.total <= 0 || progress.embedded < progress.total) {
                    unembeddedEarlier.add(volume)
                    continue
                }
            }
            readyVolumes.add(IndexedValue(index, volume))
        }
        currentCoroutineContext().ensureActive()

        // Keyword slots of their own for any earlier volume not yet embedded.
        // When an embedded volume matches too (the open book, during a
        // `searchBook` call with no floor), they are capped at half of what
        // the floor leaves, so the embedded book is never starved.
        val anyReadyMatches = readyVolumes.any { it.value.bookUuid in matchingVolumes }
        var unembeddedFts: List<PassageRanker.Ranked> = emptyList()
        if (unembeddedEarlier.isNotEmpty()) {
            val maxUnembedded = if (anyReadyMatches) maxOf(1, (targetLimit - currentFloor) / 2) else targetLimit
            if (maxUnembedded > 0) {
                val lists = keywordRanked(unembeddedEarlier.filter { it.bookUuid in matchingVolumes }, terms, maxUnembedded)
                unembeddedFts = interleave(lists, maxUnembedded)
            }
        }

        // When the names asked about are only in earlier volumes that are not
        // embedded (the first day, with the open book alone embedded, asking
        // about a character it never mentions), their keyword evidence is the
        // answer, with no unrelated hits by meaning added to it.
        if (!anyReadyMatches && unembeddedFts.isNotEmpty()) return chronological(renumbered(unembeddedFts))

        val semanticBudget = maxOf(0, targetLimit - unembeddedFts.size)
        if (semanticBudget == 0) return if (unembeddedFts.isEmpty()) null else chronological(renumbered(unembeddedFts))

        val queryVector = embedder.embed(listOf(sanitisedQuestion), EmbeddingMode.QUERY).firstOrNull()
        // Held to what a span's vector is held to, as one book's question is
        // ([SemanticRetriever.retrieveIfReady]).
        if (queryVector == null || !EmbeddingMath.isValidVector(queryVector)) {
            IssaLog.info("ask series semantic skipped", mapOf("query" to "invalid"))
            return null
        }

        val ftsPattern = FtsQuery.any(terms.searchTokens)
        val pooledSpans = ArrayList<SemanticRetriever.PooledSpan>()
        val ftsHitsByVolume = ArrayList<SemanticRetriever.VolumeHits>()

        // The newest volume first, which is what breaks a tie when the
        // volumes' keyword hits are taken turn about.
        for ((index, volume) in readyVolumes.reversed()) {
            val spans = store.embeddedSpans(volume.bookUuid, embedder.modelId, volume.boundary, volume.paratext)
            for (span in spans) pooledSpans.add(SemanticRetriever.PooledSpan(index, span))

            if (ftsPattern != null && volume.bookUuid in matchingVolumes) {
                val hits = store.passages(
                    ftsPattern, volume.bookUuid, volume.boundary, PassageOrder.RELEVANCE,
                    SemanticRetriever.Limits.ftsCandidatePool, volume.paratext,
                )
                if (hits.isNotEmpty()) ftsHitsByVolume.add(SemanticRetriever.VolumeHits(index, hits))
            }
        }
        if (pooledSpans.isEmpty()) return null
        // And of the spans' own dimension, as for one book.
        if (queryVector.size != AskIndexStore.expectedDimension(pooledSpans.map { it.span.vector })) {
            IssaLog.info("ask series semantic skipped", mapOf("query" to "dimension"))
            return null
        }

        val selected = SemanticRetriever.selectPooledSpans(
            queryVector = queryVector,
            admittedSpans = pooledSpans,
            ftsHitsByVolume = ftsHitsByVolume,
            currentVolumeIndex = scope.earlier.size,
            currentBoundary = current.boundary,
            limit = semanticBudget,
            currentFloor = minOf(currentFloor, semanticBudget),
            neighbourRadius = options.neighbourRadius,
            neighbourTopK = minOf(SemanticRetriever.Limits.neighbourTopK, semanticBudget),
            recencySpans = if (recencyPassages > 0) options.recencySpans else 0,
            rrfK = SemanticRetriever.Limits.rrfK,
        )

        val reconstructed = ArrayList<PassageRanker.Ranked>()
        for ((index, volume) in readyVolumes) {
            val spans = selected.filter { it.volumeIndex == index }.map { SemanticRetriever.Selected(it.span, it.priority) }
            reconstructed += store.reconstructSpans(spans, volume.bookUuid, volume.boundary, volume.paratext)
        }

        if (unembeddedFts.isEmpty()) return chronological(reconstructed)
        return chronological(blendSemantic(reconstructed, unembeddedFts))
    }

    // By keyword alone

    private suspend fun retrieveFts(
        terms: QueryTerms,
        matchingVolumes: Set<String>,
        limit: Int,
        currentFloor: Int,
    ): List<PassageRanker.Ranked> {
        // The open book is searched when it uses a name asked about, and
        // whenever the question has no subject to require of it.
        val searchesCurrent = scope.current.bookUuid in matchingVolumes || terms.kind.subject == null
        val currentRanked = if (searchesCurrent) keywordRanked(scope.current, terms, limit) else emptyList()
        val earlierLists = keywordRanked(scope.earlier.filter { it.bookUuid in matchingVolumes }, terms, limit)

        val picked = if (currentFloor == 0) {
            // With no floor kept (the `searchBook` tool), the open book is
            // taken turn about with the earlier volumes, so their hits never
            // starve its own.
            interleave(listOf(currentRanked) + earlierLists, limit)
        } else {
            val earlierMerged = interleave(earlierLists, limit)
            val currentCap = minOf(currentRanked.size, maxOf(minOf(currentFloor, limit), limit - earlierMerged.size))
            val earlierCap = maxOf(0, minOf(earlierMerged.size, limit - currentCap))
            interleave(listOf(currentRanked.take(currentCap), earlierMerged.take(earlierCap)))
        }

        var result = renumbered(picked)
        if (recencyPassages > 0) {
            val recent = store.recapPassages(scope.current.bookUuid, scope.current.boundary, recencyPassages)
            result = AskRetriever.withRecency(result, AskRetriever.inReadersChapter(recent, scope.current.boundary))
        }
        return chronological(result)
    }

    /**
     * Each volume's keyword evidence, for those that have any, the newest
     * volume first: taken turn about, a tie goes to how things stood most
     * recently.
     */
    private suspend fun keywordRanked(
        volumes: List<AskScope.Volume>,
        terms: QueryTerms,
        limit: Int,
    ): List<List<PassageRanker.Ranked>> {
        val lists = ArrayList<List<PassageRanker.Ranked>>()
        for (volume in volumes.reversed()) {
            val ranked = keywordRanked(volume, terms, limit)
            if (ranked.isNotEmpty()) lists.add(ranked)
        }
        return lists
    }

    /**
     * One volume's keyword evidence, best first: the same search a question
     * about that book alone runs ([AskRetriever.keywordEvidence]).
     */
    private suspend fun keywordRanked(volume: AskScope.Volume, terms: QueryTerms, limit: Int): List<PassageRanker.Ranked> {
        val retriever = AskRetriever(
            store, volume.bookUuid, volume.boundary,
            allowsFastPath = false, recencyPassages = 0, paratext = volume.paratext,
        )
        val found = retriever.keywordEvidence(terms, limit)
        return EvidenceFinder.ranked(found).sortedBy { it.priority }
    }

    private fun renumbered(items: List<PassageRanker.Ranked>): List<PassageRanker.Ranked> =
        items.mapIndexed { index, item -> PassageRanker.Ranked(item.retrieved, priority = index) }

    /**
     * Pins at most two mentions of the question's subject, from inside each
     * volume's bound, at the top priority:
     *
     * - "Who is X?": the earliest two mentions already read, across the
     *   series — what [AskRetriever.mergingIdentityIntros] does for one book.
     * - A recap that names someone ("What happened to X so far?"): the
     *   newest two mentions already read, across the series, so a brief
     *   update late in a book is never crowded out by the denser scenes
     *   before it.
     */
    private suspend fun pinningSubjectBoundaryPassages(
        terms: QueryTerms,
        base: List<PassageRanker.Ranked>,
    ): List<PassageRanker.Ranked> {
        if (!reservesCurrentFloor || base.isEmpty()) return base

        val tokens: List<String>
        val order: PassageOrder
        val volumes: List<AskScope.Volume>
        val kind = terms.kind
        if (kind is QuestionKind.Identity) {
            tokens = kind.subject.tokens
            order = PassageOrder.BOOK_ORDER
            volumes = scope.volumes
        } else if (terms.isRecap && AskRetriever.namesATopic(terms)) {
            val seen = HashSet<String>()
            tokens = terms.names
                .flatMap { name -> QueryTerms.tokens(name).map(QueryTerms::strippingPossessive) }
                .filter {
                    it.graphemeCount() > 1 &&
                        it !in QueryTerms.stopWords &&
                        it !in AskRetriever.genericRecapWords &&
                        seen.add(it)
                }
            if (tokens.isEmpty() || tokens.size > 3) return base
            order = PassageOrder.NEWEST_FIRST
            volumes = scope.volumes.reversed()
        } else {
            return base
        }

        var pinned = boundaryHits(tokens, volumes, order, limit = 2)
        // A name of several words is often only its surname by the end of a
        // book ("Mr. Whitcombe" for "Daniel Whitcombe"). The newest mention
        // of the surname is kept beside the newest of the whole name, so
        // neither crowds out the other.
        if (order == PassageOrder.NEWEST_FIRST && tokens.size > 1) {
            val headHit = boundaryHits(listOf(tokens.last()), volumes, PassageOrder.NEWEST_FIRST, limit = 1).firstOrNull()
            if (headHit != null &&
                pinned.none { it.passage.isCovered(listOf(headHit.passage)) || headHit.passage.isCovered(listOf(it.passage)) }
            ) {
                pinned = listOf(headHit) + pinned.take(1)
            }
        }
        if (pinned.isEmpty()) return base
        return chronological(
            AskRetriever.mergingIdentityIntros(pinned.map { PassageRanker.Ranked(it, priority = 0) }, base),
        )
    }

    private suspend fun boundaryHits(
        tokens: List<String>,
        volumes: List<AskScope.Volume>,
        order: PassageOrder,
        limit: Int,
    ): List<RetrievedPassage> {
        val pattern = FtsQuery.all(tokens) ?: return emptyList()
        if (limit <= 0) return emptyList()
        val hits = ArrayList<RetrievedPassage>()
        for (volume in volumes) {
            val remaining = limit - hits.size
            if (remaining <= 0) break
            hits += store.passages(pattern, volume.bookUuid, volume.boundary, order, remaining, volume.paratext)
        }
        return hits
    }

    /** The order the series is read in: by volume, then by place in the book. */
    private fun chronological(items: List<PassageRanker.Ranked>): List<PassageRanker.Ranked> = items.sortedWith(
        compareBy(
            { scope.volumeOrder(it.passage.bookUuid) }, { it.passage.spineIndex }, { it.passage.start }, { it.passage.ordinal },
        ),
    )

    companion object {
        /**
         * The spans found by meaning and the keyword hits of the volumes not
         * yet embedded, as one list with no two priorities alike: the top
         * span (0), the reader's last spans (1) and the older ones of their
         * chapter (10,000 and up) keep their places, and the rest of the
         * spans and the keyword hits are taken turn about from 2 upward.
         */
        internal fun blendSemantic(
            semantic: List<PassageRanker.Ranked>,
            fts: List<PassageRanker.Ranked>,
        ): List<PassageRanker.Ranked> {
            val pinned = ArrayList<PassageRanker.Ranked>()
            val middleSemantic = ArrayList<PassageRanker.Ranked>()
            val trailingRecency = ArrayList<PassageRanker.Ranked>()
            for (item in semantic) {
                when {
                    item.priority <= 1 -> pinned.add(item)
                    item.priority >= 10_000 -> trailingRecency.add(item)
                    else -> middleSemantic.add(item)
                }
            }
            val interleaved = interleave(listOf(middleSemantic.sortedBy { it.priority }, fts))
                .mapIndexed { index, item -> PassageRanker.Ranked(item.retrieved, priority = 2 + index) }
            return pinned + interleaved + trailingRecency
        }

        private val previousBookCues: Set<String> = setOf(
            "end", "ended", "ending", "happened", "recap", "summary", "summarize", "summarise", "wrap", "wrapped",
        )

        /**
         * A few more of the words a book's ending is asked for in, beyond
         * [AskRetriever.genericRecapWords], so "How did the prior volume
         * finish?" is not taken for a question about something in
         * particular, while "ring" and "sword" still are.
         */
        private val previousBookEndingWords: Set<String> = setOf(
            "prior", "earlier", "novel", "volume", "installment",
            "finish", "finished", "conclude", "concluded", "leave", "left", "off",
        )

        /**
         * Whether a question that names nobody and nothing asks for the
         * ending, or a recap, of the book before this one ("How did the
         * previous book end?", "How did book 4 wrap up?").
         *
         * By whole tokens, so "friend" and "defend" never count as "end";
         * and with [AskRetriever.genericRecapWords], so a question about
         * something in particular ("ring", "battle") is still a search and
         * not the last chapter.
         *
         * Public, and not internal, so the app's device suite can run it on
         * the regex engine a phone has (`SeriesPatternTest`).
         */
        fun asksAboutPreviousBook(question: String, terms: QueryTerms? = null, previousNumber: Int? = null): Boolean {
            val lower = question.lowercasedSwift()
            var referencesPrevious = lower.contains("previous book") ||
                lower.contains("last book") ||
                lower.contains("prior book") ||
                lower.contains("book before")
            if (!referencesPrevious && previousNumber != null && previousNumber >= 1) {
                // `\b` and `\s` as `NSRegularExpression` reads them: by
                // Unicode's own classes, spelled out ([Patterns.BOUNDARY],
                // [Patterns.SPACE]) rather than asked for with `(?U)`. The
                // JVM reads that flag; Android's ICU engine rejects it, and
                // every series question that named nobody threw on a phone.
                referencesPrevious = Regex("${Patterns.BOUNDARY}book${Patterns.SPACE}+$previousNumber${Patterns.BOUNDARY}").containsMatchIn(lower)
            }
            if (!referencesPrevious) return false
            val rawTokens = terms?.terms ?: QueryTerms.tokens(question)
            val hasSpecificTopic = rawTokens.any { raw ->
                val token = raw.lowercasedSwift()
                token.graphemeCount() > 1 &&
                    token !in QueryTerms.stopWords &&
                    token !in QueryTerms.personWords &&
                    token !in QueryTerms.questionImperatives &&
                    token !in AskRetriever.genericRecapWords &&
                    token !in previousBookCues &&
                    token !in previousBookEndingWords &&
                    !isNumber(token)
            }
            if (hasSpecificTopic) return false
            return QueryTerms.tokens(question).any { it in previousBookCues }
        }

        /** Swift's `Int(_:) != nil` for a token: ASCII digits that fit. */
        private fun isNumber(token: String): Boolean = token.all { it in '0'..'9' } && token.toLongOrNull() != null
    }
}

/**
 * Round-robin over ranked lists: every list's best, then every list's second,
 * and so on, until [limit] are taken or the lists run out.
 *
 * How results that cannot be compared by score are merged — hits from
 * different books' indexes, whose bm25 is relative to each book's own
 * vocabulary, or two retrievals of one question — so no list crowds out
 * another however long it is.
 */
internal fun <Element : Any> interleave(lists: List<List<Element>>, limit: Int = Int.MAX_VALUE): List<Element> {
    val merged = ArrayList<Element>()
    var depth = 0
    while (merged.size < limit) {
        val row = lists.mapNotNull { it.getOrNull(depth) }
        if (row.isEmpty()) break
        merged.addAll(row.take(limit - merged.size))
        depth += 1
    }
    return merged
}
