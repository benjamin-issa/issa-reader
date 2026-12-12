package com.benjaminissa.issareader.ask

import com.benjaminissa.issareader.core.diagnostics.IssaLog
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive

/**
 * Everything between a reader's question and the excerpts the model is shown.
 *
 * The shape is "FTS narrows, sentences decide". The store returns a bounded,
 * book-ordered set of passages that must contain the subject; [EvidenceFinder]
 * splits only those and keeps the sentences that say something; the kinship
 * table answers outright when the book states one name and only one.
 *
 * The splitting runs here rather than inside [AskIndexStore] on purpose. The
 * store also deletes index files when a download goes, and a
 * two-thousand-sentence scan holding its lock would queue that deletion behind
 * CPU work for no reason.
 *
 * @param bookUuid which book, captured beside the boundary and for the same
 *   reason: one store serves every book on the shelf, so a retriever that left
 *   the book to be settled per query could have its second query answered
 *   from a different one than its first.
 * @param allowsFastPath whether the deterministic kinship table may answer
 *   without the model: [AskEngine.usesKinshipFastPath] for the engine.
 * @param recencyPassages how many of the passages just read to add behind what
 *   the search found.
 * @param paratext how this book's front and back matter is read: the reader's
 *   switch for the open book, forced filtering and its guard for an earlier
 *   volume of a series.
 */
class AskRetriever(
    private val store: AskIndexStore,
    private val bookUuid: String,
    private val boundary: ReadingBoundary,
    private val allowsFastPath: Boolean = true,
    private val recencyPassages: Int = Limits.recencyPassages,
    private val paratext: ParatextPolicy = ParatextPolicy.READER_SETTING,
) {
    /** What retrieval decided. */
    sealed interface Retrieval {
        /**
         * The question names something the book has not used yet, or nothing
         * matched at all. Either way the honest answer is that the story has
         * not revealed it, and the model is never asked.
         */
        data class NotYet(val unmet: List<String>) : Retrieval

        /** Excerpts for the model, and what kind of question produced them. */
        data class Found(val ranked: List<PassageRanker.Ranked>, val kind: QuestionKind) : Retrieval

        /**
         * The book states the answer in so many words. The evidence comes with
         * it so the caller can still show what it rests on.
         */
        data class Answered(val answer: AskAnswer, val evidence: List<PassageRanker.Ranked>) : Retrieval
    }

    /** Every number retrieval has an opinion about, in one place so a test can assert against the shipped ones. */
    object Limits {
        /**
         * How many of the book's names a question is read against. Generous:
         * it costs one indexed query, and a name the list misses is a question
         * that silently retrieves the wrong paragraphs.
         */
        const val knownNames = 200

        /**
         * Excerpts for a question, whatever kind of question it is.
         *
         * Fifteen, not six. A 280-answer trial against a novel the model has
         * *not* memorised scored six excerpts at 3.40/10 and twenty at 5.10;
         * the earlier "fewer is better" finding came from books it knew by
         * heart, where thin retrieval was quietly covered by recall.
         *
         * One number for all four kinds of question, because until this was
         * written down it reached exactly one of them.
         */
        const val excerpts = 15

        /**
         * The most excerpts any window is given, however large. Twenty is the
         * most any trial has scored; thirty leaves room to measure past it
         * without letting a future window send a quarter of the book.
         */
        const val excerptsCeiling = 30

        /**
         * Excerpts for a window this size: [excerpts] at the 4,096 tokens the
         * number was measured against, growing in proportion above it, and
         * never fewer — a smaller window is trimmed by the prompt builder,
         * which is the layer that can count.
         */
        fun excerpts(contextSize: Int): Int {
            val tuned = AskPromptBuilder.Budget.tunedContextSize
            val scaled = excerpts * maxOf(contextSize, tuned) / tuned
            return minOf(excerptsCeiling, scaled)
        }

        /** The BM25 pool a general question ranks. Raised from 40, which is where the sentence naming Ryn's brother was sitting at rank 50. */
        const val generalPool = 120

        /** The evidence scan's ceiling. In book order, so the three hundred it keeps are the earliest — where introductions live. */
        const val evidencePool = 300

        /**
         * The passages just before the reader's position that every non-recap
         * question is also shown, behind what the search found. Twelve
         * passages is about 1,100 words — the page or two the reader has just
         * turned. Measured in the 1.4.0 Ask review: it took hand-graded
         * answers from 19.5 to 23.5 of 26, with no spoiler and no passage past
         * the boundary.
         */
        const val recencyPassages = 12

        /**
         * Below this a kinship question is topped up with ordinary passages,
         * so a book that states a relationship once is not answered from one
         * sentence with no context around it. It is topped up to the limit.
         */
        const val kinshipFloor = 3
    }

    // Asking

    suspend fun retrieve(question: String, limit: Int = Limits.excerpts): Retrieval =
        retrieveWithSemantic(question, limit, semanticRetriever = null, semanticOptions = null).retrieval

    /** What [retrieveWithSemantic] decided, and whether the excerpts are semantic spans. */
    data class SemanticRetrieval(val retrieval: Retrieval, val usedSemantic: Boolean)

    /**
     * The engine's one way in: the same unmet-word guard, the same recap and
     * the same kinship fast path as ever, and only then — when a retriever and
     * its options are handed in — the semantic spans. [Retrieval] is unchanged
     * for every other caller.
     *
     * @param isBookText [question] is a passage the reader highlighted, read
     *   as [QueryTerms.extract] reads book text: a plain search for its words,
     *   with no question kind and no spoiler probe (the reader has read it).
     */
    suspend fun retrieveWithSemantic(
        question: String,
        limit: Int = Limits.excerpts,
        semanticRetriever: SemanticRetriever?,
        semanticOptions: AskProfile.SemanticOptions?,
        isBookText: Boolean = false,
    ): SemanticRetrieval {
        // The book's own names, bounded by the position, so an invented one the
        // general-purpose finder misses ("Cheshire", "Ryn") is still recognised
        // as a name — and a character not yet met is still not.
        val known = runCatching { store.topNames(bookUuid, boundary, Limits.knownNames, paratext) }.getOrElse {
            if (it is kotlinx.coroutines.CancellationException) throw it
            emptyList()
        }
        // Thrown rather than defaulted: these decide which of the reader's
        // lower-case words the probe below checks, and an empty set would
        // quietly check fewer.
        val bookNames = store.nameWords(bookUuid)
        val terms = QueryTerms.extract(question, knownNames = known, bookNames = bookNames, isBookText = isBookText)

        // Every question, a recap's included. "What has happened so far?" names
        // nobody and probes nothing — but "What has happened to the Cheshire
        // Cat?" is a recap by its pattern, and skipping the probe for it took
        // the recap passages and let the model describe the Cat from memory
        // (R-04).
        val unmet = store.unmetWords(terms.nameCandidates, bookUuid, boundary, paratext)
        // Retrieval is skipped when the answer is already known to be "not
        // yet": it would only cost a query whose results are thrown away.
        if (unmet.isNotEmpty()) return SemanticRetrieval(Retrieval.NotYet(unmet), usedSemantic = false)

        if (terms.isRecap) {
            // A recap that names someone or something ("What has happened to
            // Alice so far?", "Remind me what happened at the bridge") is a
            // search, and with the spans on it is answered from them — the
            // spans of the reader's chapter come with every such answer —
            // rather than from the last passages read, or the whole book for
            // a profile that sends it.
            val isTargetedRecap = namesATopic(terms)
            if (isTargetedRecap && semanticRetriever != null && semanticOptions != null) {
                try {
                    val semantic = semanticRetriever.retrieveIfReady(
                        sanitisedQuestion = QueryTerms.sanitise(question),
                        knownNames = known,
                        bookNames = bookNames,
                        options = semanticOptions,
                        fallbackLimit = limit,
                    )
                    if (!semantic.isNullOrEmpty()) {
                        return SemanticRetrieval(Retrieval.Found(semantic, QuestionKind.Recap), usedSemantic = true)
                    }
                } catch (failure: Exception) {
                    // As below: a cancelled question stops here, and anything
                    // else is the embedder's failure, not the reader's.
                    currentCoroutineContext().ensureActive()
                    IssaLog.info("ask semantic recap fell back", mapOf("kind" to failure.javaClass.simpleName))
                }
            }

            // "What has happened so far?" names nothing: the last passages
            // read, in order, exactly as without the spans.
            val recap = store.recapPassages(bookUuid, boundary, limit, paratext)
            // A reader who opens the sheet before reading a word. The recap is
            // the first chip on it, so this is one tap away — and without the
            // guard it ran a generation over no excerpts at all.
            if (recap.isEmpty()) return SemanticRetrieval(Retrieval.NotYet(emptyList()), usedSemantic = false)
            return SemanticRetrieval(Retrieval.Found(recapRanked(recap), QuestionKind.Recap), usedSemantic = false)
        }

        val kind = terms.kind
        // Semantic spans, when the engine has an embedder: spans of about 210
        // words, fused with the keyword search. Nothing comes back while more
        // than `inlineEmbeddingCap` spans of what has been read are still to
        // embed, and the keyword retrieval below then answers as it always has.
        if (semanticRetriever != null && semanticOptions != null) {
            // The deterministic kinship answer — the book's own sentence, cited
            // exactly — comes before the spans, so turning them on never costs
            // a reader the one answer that needs no model. Without an embedder
            // it is asked where it always was, below.
            kinshipAnswer(terms, evidence = { evidence(terms, limit) }, known)?.let { return it }
            try {
                val semantic = semanticRetriever.retrieveIfReady(
                    sanitisedQuestion = if (isBookText) QueryTerms.collapsed(question) else QueryTerms.sanitise(question),
                    knownNames = known,
                    bookNames = bookNames,
                    options = semanticOptions,
                    fallbackLimit = limit,
                    isBookText = isBookText,
                )
                if (!semantic.isNullOrEmpty()) {
                    // "Who is X?" keeps the earliest passages that introduce X
                    // beside the semantic hits, so on a long book an
                    // introduction is never displaced by later scenes.
                    if (kind is QuestionKind.Identity) {
                        val introductions = try {
                            evidence(terms, limit = 2)
                        } catch (_: Exception) {
                            // The spans answer without them, as they would for
                            // any other kind of question.
                            currentCoroutineContext().ensureActive()
                            emptyList()
                        }
                        val merged = mergingIdentityIntros(EvidenceFinder.ranked(introductions), semantic)
                        return SemanticRetrieval(Retrieval.Found(merged, kind), usedSemantic = true)
                    }
                    return SemanticRetrieval(Retrieval.Found(semantic, kind), usedSemantic = true)
                }
            } catch (failure: Exception) {
                // A cancelled question stops here. Anything else — the model
                // would not load, a batch failed, the embedder's own timeout,
                // which arrives as a cancellation this coroutine never asked
                // for — is the embedder's failure, and the reader is answered
                // from the keyword retrieval instead.
                currentCoroutineContext().ensureActive()
                IssaLog.info("ask semantic retrieval fell back", mapOf("kind" to failure.javaClass.simpleName))
            }
        }

        val found = keywordEvidence(terms, limit)
        if (found.isEmpty()) {
            if (!isBookText || recencyPassages <= 0) return SemanticRetrieval(Retrieval.NotYet(emptyList()), usedSemantic = false)
            // A highlight none of whose words the search matched — all stop
            // words, or a heading — still has the page it sits on around it:
            // the passages just read, in the reader's own chapter and nowhere
            // else. Swift fell back to the recent passages of any chapter when
            // that left none, which on a book's first pages is its title and
            // copyright pages (R-26; the 11 Dec review of PR #27, finding 3).
            // With nothing in the chapter it is "not yet", as it was before a
            // highlight could be asked about.
            val nearby = inReadersChapter(store.recapPassages(bookUuid, boundary, recencyPassages, paratext), boundary)
            if (nearby.isEmpty()) return SemanticRetrieval(Retrieval.NotYet(emptyList()), usedSemantic = false)
            return SemanticRetrieval(Retrieval.Found(recapRanked(nearby), QuestionKind.General(null)), usedSemantic = false)
        }

        kinshipAnswer(terms, evidence = { found }, known)?.let { return it }

        val ranked = EvidenceFinder.ranked(found)
        if (recencyPassages <= 0) return SemanticRetrieval(Retrieval.Found(ranked, terms.kind), usedSemantic = false)
        val recent = store.recapPassages(bookUuid, boundary, recencyPassages, paratext)
        return SemanticRetrieval(
            Retrieval.Found(withRecency(ranked, inReadersChapter(recent, boundary)), terms.kind),
            usedSemantic = false,
        )
    }

    /**
     * "Who is X's brother?" answered from the book's own sentence, where the
     * fast path is allowed and the evidence states it; null otherwise, and
     * for every other kind of question, without the evidence being fetched.
     */
    private suspend fun kinshipAnswer(
        terms: QueryTerms,
        evidence: suspend () -> List<Evidence>,
        known: List<String>,
    ): SemanticRetrieval? {
        val kind = terms.kind
        if (!allowsFastPath || kind !is QuestionKind.Kinship) return null
        val found = evidence()
        val answer = KinshipExtractor.answer(
            subject = kind.subject, relation = kind.relation, form = kind.form, evidence = found,
            knownNames = known.map { NameFinder.Name.key(it) }.toSet(),
        ) ?: return null
        IssaLog.info("ask answered from the book's own sentence")
        return SemanticRetrieval(Retrieval.Answered(answer, EvidenceFinder.ranked(found)), usedSemantic = false)
    }

    /**
     * What the keyword search has for this question: the evidence, or — for a
     * subject the book uses but never says anything about — any paragraph
     * that mentions the question's words. Better that than the sentinel.
     *
     * The whole of a book's keyword retrieval, shared by a single book's
     * question and by each volume [SeriesRetriever] searches.
     */
    internal suspend fun keywordEvidence(terms: QueryTerms, limit: Int): List<Evidence> {
        val found = evidence(terms, limit)
        if (found.isNotEmpty() || terms.kind.subject == null) return found
        return general(terms, subject = null, limit = limit)
    }

    /**
     * The sentences, before they are packaged. Public so a test can assert on
     * the evidence itself rather than on what the prompt did with it.
     *
     * @param limit the ceiling on excerpts, and it reaches every branch.
     */
    suspend fun evidence(terms: QueryTerms, limit: Int = Limits.excerpts): List<Evidence> =
        when (val kind = terms.kind) {
            QuestionKind.Recap ->
                // A recap that names someone or something ("What has happened
                // to X so far?") is a search for them, not the last pages
                // read. Only a volume of a series asks it here: one book's
                // recap is settled in `retrieveWithSemantic` before the
                // evidence is looked for.
                if (namesATopic(terms)) {
                    general(terms, subject = null, limit = limit)
                } else {
                    EvidenceFinder.passages(recapRanked(store.recapPassages(bookUuid, boundary, limit, paratext)))
                }
            is QuestionKind.Identity -> identity(kind.subject, limit)
            is QuestionKind.Kinship -> kinship(terms, kind.subject, kind.relation, kind.other, limit)
            is QuestionKind.General -> general(terms, kind.subject, limit)
        }

    // Identity

    /**
     * "Who is X?" — the sentences that introduce X and the sentences that say
     * what X is.
     *
     * Two queries for a multi-word name, because a book uses the full name
     * once and the short form thereafter: *Alice* meets "a White Rabbit with
     * pink eyes" in one paragraph and "the Rabbit" with its watch and its
     * waistcoat in the next, and requiring both words of every passage throws
     * away the second — which is the only one that says anything about him.
     *
     * The short form is admitted only from the full name's first appearance
     * onwards. Before it, the head is a different thing entirely: "cat" ten
     * chapters before the Cheshire Cat is Dinah.
     */
    private suspend fun identity(subject: Subject, limit: Int): List<Evidence> {
        val strict = FtsQuery.all(subject.tokens) ?: return emptyList()
        var passages = store.passages(strict, bookUuid, boundary, PassageOrder.BOOK_ORDER, Limits.evidencePool, paratext)
        val introduction = passages.firstOrNull()
        val short = FtsQuery.all(listOf(subject.head))
        if (subject.tokens.size > 1 && introduction != null && short != null) {
            val anchor = introduction.passage.spineIndex to introduction.passage.start
            val shortForm = store.passages(short, bookUuid, boundary, PassageOrder.BOOK_ORDER, Limits.evidencePool, paratext)
                .filter { compare(it.passage.spineIndex to it.passage.start, anchor) >= 0 }
            passages = merged(passages, shortForm)
        }
        logIfCapped(passages.size, "identity")
        // Both ceilings: what this question is allowed, and what the finder
        // thinks is worth reading about one person however much room there is.
        return EvidenceFinder.identity(subject, passages, minOf(limit, EvidenceFinder.Limits.identityExcerpts))
    }

    // Kinship

    /**
     * "Who is X's brother?" — sentences with a family word that are about X.
     *
     * The query requires X and asks for the relation's whole group, because a
     * novel introduces a brother once and then uses his name: the sentence
     * that answers the question may say "sibling" and never "brother".
     */
    private suspend fun kinship(
        terms: QueryTerms,
        subject: Subject,
        relation: KinRelation?,
        other: Subject?,
        limit: Int,
    ): List<Evidence> {
        val pattern = if (other != null) {
            // "How are X and Y related?" and "Is Y X's brother?" are both
            // answered by the paragraph where the two of them appear together.
            FtsQuery.all(subject.tokens + other.tokens)
        } else {
            val words = relation?.let { (it.forms.toSet() + it.group).toList() } ?: KinRelation.allForms
            FtsQuery.all(subject.tokens, andAnyOf = words)
        } ?: return emptyList()

        val passages = store.passages(pattern, bookUuid, boundary, PassageOrder.BOOK_ORDER, Limits.evidencePool, paratext)
        logIfCapped(passages.size, "kinship")
        // Both ceilings, as on the identity path.
        val found = EvidenceFinder.kinship(subject, relation, passages, minOf(limit, EvidenceFinder.Limits.kinshipSentences))
        if (found.size >= Limits.kinshipFloor) return found

        // Too little to read. Top up with ordinary passages that still have to
        // contain the subject, so the model has some context rather than one
        // sentence standing on its own — up to the limit, which a constant of
        // six here once overrode.
        val extra = general(terms, subject, limit - found.size)
        return toppedUp(found, extra)
    }

    // General

    /**
     * Everything else: BM25, with the subject required when there is one.
     *
     * The fallback to a plain OR matters. A subject the classifier picked up
     * from a capital that was not a name would otherwise retrieve nothing at
     * all, and the reader would be told the story had not revealed something
     * it had.
     */
    private suspend fun general(terms: QueryTerms, subject: Subject?, limit: Int): List<Evidence> {
        var candidates: List<RetrievedPassage> = emptyList()
        if (subject != null) {
            val others = optionalTerms(terms, subject)
            val pattern = FtsQuery.all(subject.tokens, andAnyOf = others)
            if (pattern != null) {
                candidates = store.passages(pattern, bookUuid, boundary, PassageOrder.RELEVANCE, Limits.generalPool, paratext)
            }
        }
        if (candidates.isEmpty()) candidates = store.retrieve(terms, bookUuid, boundary, Limits.generalPool, paratext)
        if (candidates.isEmpty()) return emptyList()
        return EvidenceFinder.passages(PassageRanker.rank(candidates, terms, maxOf(1, limit)))
    }

    // Logging

    /**
     * Never the question and never the words: a log is exported by the reader
     * and pasted into an email. The count is what says whether the cap is
     * biting on a long book, which is the only thing that would need tuning.
     */
    private fun logIfCapped(count: Int, kind: String) {
        if (count < Limits.evidencePool) return
        IssaLog.debug("ask evidence scan hit the cap", mapOf("kind" to kind, "passages" to count.toString()))
    }

    companion object {
        /**
         * The words a recap is asked in — "What has happened so far?", "Catch
         * me up", "Summarize the story" — which say nothing of whom or what
         * it is about.
         *
         * Any word that is not here makes a recap a search, so the list has
         * to hold the ordinary ways of asking for one, not only its verbs:
         * how much ("everything", "the last chapter"), up to when ("up to
         * now", "until this point"), and the asking itself ("what I've read",
         * "can I get"). Without those, "Recap the last chapter" and
         * "Summarize everything so far" were searched for the words "last"
         * and "everything" and answered from whichever scenes matched, in
         * place of the story in order. None of them names anyone or anything
         * in a book. The Swift list is the same (`AskRetriever.genericRecapWords`),
         * and the two are changed together.
         */
        internal val genericRecapWords = setOf(
            "happened", "happen", "happening", "recap", "summarise", "summarize",
            "summary", "catch", "remind", "read", "reading", "story", "book",
            "chapter", "give", "brief", "quick", "short", "events", "plot",
            // How much of it.
            "everything", "anything", "whole", "entire", "main", "important",
            "last", "previous", "latest", "recent", "few", "couple", "past",
            "chapters", "page", "pages", "part", "parts", "section", "sections",
            "things", "thing", "stuff", "points", "details", "overview",
            // Up to when.
            "now", "point", "until", "since", "beginning", "start", "time",
            "recently", "lately", "already", "yet", "today", "currently",
            // The asking.
            "i've", "i'm", "i'd", "we've", "get", "got", "need", "want", "like",
            "know", "let", "show", "write", "make", "help", "going", "gone",
            "went", "occurred", "briefly", "quickly", "basically",
        )

        /**
         * Whether a recap question names someone or something, and so is a
         * search and not the story in order.
         *
         * A word names nothing when it is one a recap is asked in
         * ([genericRecapWords]) or carries no signal at all
         * ([QueryTerms.stopWords]). That goes for the question's names too,
         * because [QueryTerms] calls a word a name whenever the book's name
         * table has it, or has a name beginning with it: a book with "The
         * Queen" in it makes "the" a name, one that opens a sentence with
         * "Quick!" makes "quick" one, and every recap with either word in it
         * was a search.
         *
         * A name the reader wrote as one, with its capital, always counts,
         * whatever the word: a character may be called Will.
         */
        internal fun namesATopic(terms: QueryTerms): Boolean {
            fun saysNothing(word: String) = word in genericRecapWords || word in QueryTerms.stopWords
            val named = terms.names.any { name ->
                val lowered = name.lowercasedSwift()
                name != lowered || !saysNothing(lowered)
            }
            return named || terms.terms.any { !saysNothing(it.lowercasedSwift()) }
        }

        /**
         * The semantic spans for a "Who is X?" question, with the passages
         * that first introduce X among them at the top priority.
         *
         * An introduction a span already covers is left out rather than sent
         * twice, and the whole is put back into reading order.
         *
         * [SeriesRetriever] pins a series question's boundary mentions through
         * this too, and puts the result back into the series' order.
         */
        internal fun mergingIdentityIntros(
            intros: List<PassageRanker.Ranked>,
            semantic: List<PassageRanker.Ranked>,
        ): List<PassageRanker.Ranked> {
            if (intros.isEmpty()) return semantic
            val covering = semantic.map { it.passage }
            val pinned = intros
                .filter { !it.passage.isCovered(covering) }
                .map { PassageRanker.Ranked(it.retrieved, priority = 0) }
            return (semantic + pinned).sortedWith(
                compareBy({ it.passage.spineIndex }, { it.passage.start }, { it.passage.ordinal }),
            )
        }

        /**
         * One question's retrieval, over the open book alone or over a
         * series.
         *
         * The dispatch [AskEngine] and the `searchBook` tool share, so a
         * search the model asks for can never look somewhere the question
         * itself did not: a scope with earlier volumes admitted to it goes to
         * [SeriesRetriever], anything else is the single-book path it always
         * was.
         */
        internal suspend fun retrieve(
            question: String,
            store: AskIndexStore,
            bookUuid: String,
            boundary: ReadingBoundary,
            scope: AskScope?,
            limit: Int,
            allowsFastPath: Boolean,
            recencyPassages: Int,
            reservesCurrentFloor: Boolean = true,
            embedder: EmbeddingModel?,
            semanticOptions: AskProfile.SemanticOptions?,
            isBookText: Boolean = false,
        ): SemanticRetrieval {
            if (scope != null && scope.isSeries) {
                return SeriesRetriever(store, scope, recencyPassages, reservesCurrentFloor)
                    .retrieveWithSemantic(question, limit, embedder, semanticOptions, isBookText)
            }
            return AskRetriever(store, bookUuid, boundary, allowsFastPath, recencyPassages).retrieveWithSemantic(
                question = question,
                limit = limit,
                semanticRetriever = embedder?.let { SemanticRetriever(store, bookUuid, boundary, it) },
                semanticOptions = semanticOptions,
                isBookText = isBookText,
            )
        }

        /**
         * A supplemental retrieval — the search for a highlighted passage —
         * blended into a question's. It can only add excerpts: it never drops
         * one, never overrides a refusal for a name the question asked about
         * and the book has not reached, and never changes the question's kind.
         *
         * An excerpt that overlaps one the question already found is left
         * out, as [withRecency] leaves out a recent passage that overlaps a
         * found one: Swift's merge dropped only identical passages, and a
         * sentence window or a semantic span is never identical to the whole
         * passage around it, so the same text went to the model twice (the 11
         * Dec review of PR #27, finding 2). The rest are taken turn about with
         * the question's, best first, so neither crowds out the other; the
         * prompt builder's budget then decides how many of them go.
         */
        internal fun adding(
            supplemental: Retrieval,
            primary: Retrieval,
            volumeOrder: (String) -> Int = { 0 },
        ): Retrieval {
            val extra = (supplemental as? Retrieval.Found)?.ranked
            if (extra.isNullOrEmpty()) return primary
            return when (primary) {
                is Retrieval.Answered -> primary
                is Retrieval.NotYet -> if (primary.unmet.isEmpty()) Retrieval.Found(extra, QuestionKind.General(null)) else primary
                is Retrieval.Found -> {
                    val fresh = extra.filter { candidate -> primary.ranked.none { overlaps(it.passage, candidate.passage) } }
                    Retrieval.Found(
                        AskFollowUp.mergingRanked(primary.ranked, fresh, interleaving = true, volumeOrder = volumeOrder),
                        primary.kind,
                    )
                }
            }
        }

        /** The same book, the same spine item, and ranges that share at least one character. */
        internal fun overlaps(first: Passage, second: Passage): Boolean =
            first.bookUuid == second.bookUuid && first.spineIndex == second.spineIndex &&
                first.start < second.end && second.start < first.end

        /**
         * The recent passages that are in the spine item the reader is in.
         *
         * The recap query walks back across spine items, which for a recap is
         * the point. For the top-up it is not: on the first pages of a book
         * the twelve passages before the reader reach past Chapter 1 into
         * whatever came before it, and a title page or copyright page the book
         * never tagged is indexed like any chapter — so every question asked
         * there sent the title and the author's name, which the prompt never
         * sends (R-26). The spine item the reader is standing in is story by
         * definition.
         */
        internal fun inReadersChapter(recent: List<RetrievedPassage>, boundary: ReadingBoundary): List<RetrievedPassage> =
            recent.filter { it.passage.spineIndex == boundary.spineIndex }

        /**
         * What the search found, with the pages just read behind it.
         *
         * The search finds the sentences that name the question's words; the
         * answer is very often in the paragraphs around where the reader is,
         * which name none of them. They rank behind everything the search
         * found, so a small window drops them first, and a recent passage that
         * overlaps a found excerpt is left out rather than sent twice. Book
         * order, which is what the builder numbers and the model reads.
         */
        internal fun withRecency(found: List<PassageRanker.Ranked>, recent: List<RetrievedPassage>): List<PassageRanker.Ranked> {
            val offset = (found.maxOfOrNull { it.priority } ?: -1) + 1
            val extra = recapRanked(recent).filter { candidate ->
                found.none { overlaps(it.passage, candidate.passage) }
            }.map { PassageRanker.Ranked(it.retrieved, it.priority + offset) }
            return (found + extra).sortedWith(compareBy({ it.passage.spineIndex }, { it.passage.start }))
        }

        /**
         * A recap, read in order but priced by recency.
         *
         * The store hands these back in reading order, which is what the model
         * must see. But "what has happened so far" is a question about the end
         * of what has happened, so when the prompt will not fit it is the
         * opening that should go, not the chapter the reader has just closed.
         */
        internal fun recapRanked(recap: List<RetrievedPassage>): List<PassageRanker.Ranked> =
            recap.mapIndexed { index, passage -> PassageRanker.Ranked(passage, recap.size - 1 - index) }

        /** Two bounded results as one, in book order and still capped. */
        internal fun merged(first: List<RetrievedPassage>, second: List<RetrievedPassage>): List<RetrievedPassage> {
            val seen = HashSet<Pair<Int, Int>>()
            return (first + second)
                .filter { seen.add(it.passage.spineIndex to it.passage.ordinal) }
                .sortedWith(compareBy({ it.passage.spineIndex }, { it.passage.start }))
                .take(Limits.evidencePool)
        }

        /**
         * Kin sentences, with ordinary passages behind them for context.
         *
         * A top-up passage is a whole paragraph, and the paragraph a kin
         * sentence was lifted *from* is one of the passages the same query
         * returns. It is the same text twice, and it is the wider of the two
         * windows, so it sorts ahead of the sentence and `inBookOrder` keeps the
         * paragraph and drops the sentence — which is how a fast path with the
         * answer in front of it stopped firing. So any top-up whose range
         * covers a kin sentence goes.
         *
         * And the offset is one past the *highest* priority found, not the
         * count of them: `inBookOrder` drops overlapping windows, so the
         * priorities it hands back can have gaps in them, and counting gives a
         * context paragraph the same priority as a kin sentence.
         */
        internal fun toppedUp(found: List<Evidence>, extra: List<Evidence>): List<Evidence> {
            val context = extra.filter { passage ->
                found.none {
                    it.excerpt.spineIndex == passage.excerpt.spineIndex &&
                        it.sentence.location in passage.excerpt.range
                }
            }
            val offset = (found.maxOfOrNull { it.priority } ?: -1) + 1
            return EvidenceFinder.inBookOrder(found + context.map { it.copy(priority = it.priority + offset) })
        }

        /**
         * The words a passage about the subject must have at least one of,
         * beside the subject itself.
         *
         * **Not the subject's own family.** A subject that is a family word
         * drags its whole group into the search tokens — "father" brings
         * "mother", "parents", "papa" — and those are other ways of saying the
         * subject, not further things a passage about it has to say.
         *
         * **And not "who" on its own.** "who", "whom" and "whose" stay search
         * tokens because the ranker reads them as the sign that the answer is a
         * person, and beside a content word they only widen the net. But when
         * nothing else is left to require, requiring one of them asks every
         * passage for a relative pronoun, so the subject is required alone.
         *
         * Together they lost a reported case: "Who is the author's father?" on
         * *Franklin* took `father` as its subject, and every passage had to
         * contain "father" and one of "who", "mother", "parents"… — which
         * "Josiah, my father, married young" does not.
         */
        internal fun optionalTerms(terms: QueryTerms, subject: Subject): List<String> {
            val family = Kinship.groups(subject.tokens).flatten().toSet()
            val others = terms.searchTokens.filter { it !in subject.tokens && it !in family }
            return if (others.all { it in QueryTerms.personWords }) emptyList() else others
        }

        private fun compare(left: Pair<Int, Int>, right: Pair<Int, Int>): Int =
            if (left.first != right.first) left.first.compareTo(right.first) else left.second.compareTo(right.second)
    }
}
