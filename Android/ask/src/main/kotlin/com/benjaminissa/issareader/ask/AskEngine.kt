package com.benjaminissa.issareader.ask

import com.benjaminissa.issareader.core.diagnostics.IssaLog
import com.benjaminissa.issareader.core.model.Fnv1a
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.channelFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.json.JsonArray
import kotlin.math.ceil

/**
 * One question, one answer, bounded by where the reader has got to.
 *
 * The engine owns the order of operations, and the order is the feature:
 * prepare the index, search *before the boundary*, rank, pack what fits, and
 * only then call the model. Nothing here reads the book directly; retrieval is
 * a SQL clause in [AskIndexStore] that cannot be persuaded to return a passage
 * from later in the book, and this class's job is to never route around it.
 *
 * Serialising the model is *not* one of its jobs and never could be: the app
 * builds a fresh engine per question, so the turnstile is [AskTurnstile] — one
 * per process, passed in.
 *
 * @param store held publicly because the app also deletes indexes from it when
 *   a download goes, and there must be exactly one per process: two would open
 *   the same SQLite file twice.
 * @param tools nothing, in the app: see [usesSearchTool]. This parameter is how
 *   a test hands the engine one.
 * @param turnstile the process's one turn at the on-device model. Defaulted so
 *   a test that only cares about one question writes nothing; the app passes
 *   the same one to every engine it builds, which is the whole point of the
 *   type.
 * @param usesNucleusSampling defaulted from the kill switch, so the app passes
 *   nothing and gets the shipped behaviour. It exists so the sampled path —
 *   seed, threshold, temperature — is reachable at all; while it was a bare
 *   constant the only test of the seed compared two greedy option values and
 *   could not fail.
 * @param asksAgain defaulted from its kill switch ([asksAgainAfterNameCheck])
 *   in the same way, so a test can compare one request with two.
 * @param profile how this engine asks its model: instructions, budgets,
 *   reasoning, and whether the book's name is scrubbed from what is sent.
 *   Gemini Nano's unless the question goes to a reader's own provider.
 * @param scrubber takes the book's name off what the model is sent, for a
 *   profile that asks for it. Built from the question's book when not handed
 *   one; [forQuestion] hands over one for every volume of a series.
 * @param scope the series this conversation is asked in, in the box the search
 *   tool reads it from too; nothing inside for a question about one book.
 *   Narrowed when an earlier volume fails to index or to classify, and guarded
 *   before anything is read through it.
 * @param embedder the on-device embedding model behind [AskProfile.semantic].
 *   Without one, or without the profile's options, retrieval is the keyword
 *   search alone.
 * @param thread the conversation this engine's provider keeps while the sheet
 *   stays open, or null for a model that stays single-turn: Gemini Nano.
 */
class AskEngine(
    private val model: AnswerModel,
    val store: AskIndexStore,
    private val tools: List<AskTool> = emptyList(),
    private val turnstile: AskTurnstile = AskTurnstile(),
    private val usesNucleusSampling: Boolean = AskEngine.usesNucleusSampling,
    private val asksAgain: Boolean = AskEngine.asksAgainAfterNameCheck,
    private val profile: AskProfile = AskProfile.DEVICE,
    private val scrubber: BookIdentityScrubber? = null,
    scope: AskScopeBox = AskScopeBox(null),
    private val embedder: EmbeddingModel? = null,
    private val thread: AskThread? = null,
) {
    private val scopeBox: AskScopeBox = scope

    private val scope: AskScope? get() = scopeBox.scope

    /**
     * The scope as it stands, after any earlier volume that failed or was
     * not classified has been dropped: what the footer under an answer has to
     * describe is what was actually searched.
     */
    fun effectiveScope(): AskScope? = scope

    // The conversation
    //
    // Swift keeps this state on an actor. Here one question of a conversation
    // runs at a time: an engine with a thread holds [conversation] for the
    // whole of each question, its clean-up included, so a cancelled follow-up
    // has dropped what it proposed before the next one starts, and the fields
    // below are only ever read and written by the question holding it. An
    // engine without a thread never changes them, and takes no lock.

    private val conversation = Mutex()

    /** Every bounded excerpt already shown in this conversation, by ordinal. */
    private var shown: Map<Int, Passage> = emptyMap()

    /**
     * The last vetted exchange, used only to anchor a follow-up's retrieval
     * for a pronoun or a short continuation. Never a refused turn.
     */
    private var lastExchange: AskFollowUp.Exchange? = null

    /**
     * A first question answered from the book without the model (the kinship
     * fast path), held until the first follow-up to the model carries it
     * into the thread.
     */
    private var seededExchange: SeededExchange? = null

    /**
     * Where the first question was asked. Every follow-up uses this book and
     * boundary, and never reads a later position from the reader.
     */
    @Volatile
    private var asked: Asked? = null

    private data class SeededExchange(val question: String, val answer: String, val evidence: List<PassageRanker.Ranked>)

    private data class Asked(val source: BookSource, val boundary: ReadingBoundary)

    /** An answer, and the excerpts this turn showed the model by ordinal. */
    private data class Generated(val answer: AskAnswer, val shown: Map<Int, Passage>)

    /**
     * Whether this conversation has reached the model's context limit and
     * stopped offering follow-ups, rather than degrade its retrieval.
     */
    val isConversationFull: Boolean get() = thread?.isFull == true

    /**
     * Whether at least one vetted answer has been committed and the thread
     * still has room for a full-quality follow-up.
     */
    val canFollowUp: Boolean get() = thread?.hasHistory == true && !isConversationFull

    // Index

    /**
     * Builds this book's index if it is missing or stale.
     *
     * Separate from [ask] so the sheet can start it the moment it opens, while
     * the reader is still typing: on a long illustrated book the build is the
     * larger half of the first question's latency.
     */
    suspend fun prepareIndex(source: BookSource, progress: (suspend (AskPhase) -> Unit)? = null): Boolean {
        try {
            return store.prepare(source, progress)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (failure: Throwable) {
            // Never the title, never the question — a log is exported by the
            // reader and pasted into an email.
            IssaLog.error("ask index failed", mapOf("kind" to failure.javaClass.simpleName))
            throw AskFailure.IndexFailed
        }
    }

    /**
     * Warms the model while the reader looks at the chips.
     *
     * Skipped rather than queued when a question already holds the turn: what
     * a prewarm would load, that question has loaded already.
     */
    suspend fun prewarm() {
        turnstile.ifFree { model.prewarm() }
    }

    /**
     * The chips under the question field.
     *
     * Falls back to the generic pair when the index is not built yet, so the
     * sheet has something to draw immediately rather than empty capsules that
     * fill in eight seconds later.
     */
    suspend fun suggestions(source: BookSource, boundary: ReadingBoundary): List<String> {
        if (!store.isPrepared(source)) return AskSuggestions.chips(emptyList())
        val names = try {
            store.topNames(source.bookUuid, boundary, AskSuggestions.namesWanted)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            return AskSuggestions.chips(emptyList())
        }
        return AskSuggestions.chips(names)
    }

    // Asking

    /**
     * Everything that happens between the question and the answer.
     *
     * A stream rather than a single value because the phases and the partial
     * text are the difference between "seven seconds of spinner" and a sheet
     * that is visibly working; and because the reader may close the sheet and
     * get a notification, which needs the job to outlive the view either way.
     *
     * Cancelling the collector cancels the whole pipeline — the index build
     * between chapters, the retrieval, and the generation between snapshots —
     * and the flow then ends without [AskEvent.Answered], which the sheet reads
     * as "cancelled". Any other way it ends early is an [AskFailure].
     *
     * @param highlight text the reader highlighted on the page to ask about:
     *   searched for beside the question, and shown to the model above it.
     *   The first question's alone; a follow-up never carries one.
     */
    fun ask(question: String, source: BookSource, boundary: ReadingBoundary, highlight: AskHighlight? = null): Flow<AskEvent> =
        channelFlow {
            perform { answer(question, source, boundary, highlight) { send(it) } }
        }

    /**
     * Asks the next question of the same open sheet.
     *
     * Takes no book and no boundary: a follow-up is answered against the first
     * question's locked boundary, the same one [forQuestion] bound the search
     * tool to, so reading ahead while the sheet is open can never widen what
     * the model sees.
     */
    fun followUp(question: String): Flow<AskEvent> = channelFlow {
        perform {
            val asked = asked ?: throw AskFailure.Other(AskFailure.couldNotAnswer)
            answer(question, asked.source, asked.boundary, highlight = null) { send(it) }
        }
    }

    /**
     * One question, start to finish: inside the conversation's lock when there
     * is a conversation, with whatever the model proposed dropped if it did
     * not finish.
     */
    private suspend fun perform(body: suspend () -> Unit) {
        try {
            inConversation {
                try {
                    body()
                } catch (stopped: Throwable) {
                    thread?.drop()
                    throw stopped
                }
            }
        } catch (cancelled: CancellationException) {
            // A cancellation from below — a model that stopped — rather than of
            // this flow: not a failure the reader is told about. The flow ends
            // without an answer, which is what the sheet reads as "cancelled".
            if (currentCoroutineContext().isActive) return
            throw cancelled
        } catch (failure: Throwable) {
            throw failure(failure)
        }
    }

    private suspend fun inConversation(body: suspend () -> Unit) {
        if (thread == null) body() else conversation.withLock { body() }
    }

    private suspend fun answer(
        question: String,
        source: BookSource,
        boundary: ReadingBoundary,
        highlight: AskHighlight?,
        emit: suspend (AskEvent) -> Unit,
    ) {
        currentCoroutineContext().ensureActive()
        // Before anything expensive: a book the model has no language for will
        // fail at the last step otherwise, after a full index build.
        if (!model.supportsLanguage(source.language)) throw AskFailure.UnsupportedLanguage

        prepareIndex(source) { phase -> emit(AskEvent.Phase(phase)) }
        val asking = scope
        if (asking != null && asking.isSeries) {
            // Each earlier volume is indexed like the open book. One that
            // will not index, or that has no classification to hide its
            // front and back matter by, is left out and said to have been:
            // one unreadable book does not cost the reader their answer.
            val failedUuids = HashSet<String>()
            for (volume in asking.earlier) {
                currentCoroutineContext().ensureActive()
                try {
                    prepareIndex(volume.source) { phase -> emit(AskEvent.Phase(phase)) }
                    if (!store.isParatextClassified(volume.bookUuid)) failedUuids.add(volume.bookUuid)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (failure: Throwable) {
                    IssaLog.info("ask earlier volume skipped", mapOf("kind" to failure.javaClass.simpleName))
                    failedUuids.add(volume.bookUuid)
                }
            }
            val narrowed = asking.dropping(failedUuids)
            scopeBox.scope = narrowed
            if (narrowed.isSeries) store.reserveSpanCache(narrowed.volumes.size)
        }

        if (asked == null) asked = Asked(source, boundary)
        if (thread?.isFull == true) throw AskFailure.TooMuchContext
        thread?.drop()
        val followsUp = thread?.hasHistory == true
        val sanitised = QueryTerms.sanitise(question)
        // The highlight as far as this question's boundary reaches — never a
        // word past it, whoever handed it over (the 11 Dec review of PR #27,
        // finding 7) — and fitted to a quarter of the window, counted as the
        // prompt is.
        val highlightText = highlight?.clamped(boundary)?.text?.trim()?.takeIf { it.isNotEmpty() }?.let {
            AskPromptBuilder.fittedHighlight(it, contextSize = (model.contextSize / model.tokenScale).toInt())
        }
        val isContinuation = followsUp && lastExchange != null && AskFollowUp.isContinuation(sanitised)
        val followUpLimit = AskFollowUp.retrievalLimit(isContinuation, shown.size)
        val followUpCeiling = AskFollowUp.passageCeiling(isContinuation)

        currentCoroutineContext().ensureActive()
        emit(AskEvent.Phase(AskPhase.Retrieving))
        // Fifteen on the window the number was measured against, more on a
        // larger one: the builder packs to the ceiling, and the ceiling grows.
        // A profile can set its own, as a reader's provider does. A follow-up
        // already has the first turn's excerpts and recent pages in front of
        // the model, so it takes bounded hits with the span either side.
        val followUpSemantic = profile.semantic?.let { AskProfile.SemanticOptions.followUp(followUpLimit, followUpCeiling) }
        val retrievalLimit = if (followsUp) followUpLimit else profile.excerptLimit ?: AskRetriever.Limits.excerpts(model.contextSize)
        val activeSemantic = if (followsUp) followUpSemantic else profile.semantic
        // Where a book stands in the series, read once: the scope does not
        // change again within a question.
        val series = scope
        val volumeOrder: (String) -> Int = { uuid -> series?.volumeOrder(uuid) ?: 0 }
        // The question's own retrieval. Its kind, whether its excerpts are
        // semantic spans and what it found decide how the model is asked,
        // below, whatever the highlight's search adds.
        val (ownRetrieval, usedSemantic) = retrieve(
            question = question,
            source = source,
            boundary = boundary,
            limit = retrievalLimit,
            // Not with a highlight: the book's own sentence answers the
            // question's words, and the reader asked about the passage.
            allowsFastPath = usesKinshipFastPath && !followsUp && highlightText == null,
            recencyPassages = if (followsUp) 0 else profile.recencyPassages,
            semanticOptions = activeSemantic,
        )
        // A highlighted passage runs a plain search of its own, blended into
        // the question's results: never glued onto the question, never
        // changing what kind of question it is, and not run at all when the
        // question named somebody the book has not reached.
        val retrieval = if (highlightText != null && !(ownRetrieval is AskRetriever.Retrieval.NotYet && ownRetrieval.unmet.isNotEmpty())) {
            val about = retrieve(
                question = highlightText,
                source = source,
                boundary = boundary,
                limit = retrievalLimit,
                allowsFastPath = false,
                recencyPassages = profile.recencyPassages,
                semanticOptions = activeSemantic,
                isBookText = true,
            )
            AskRetriever.adding(about.retrieval, ownRetrieval, volumeOrder)
        } else {
            ownRetrieval
        }

        // Two ways the answer is "not yet", and both are settled here rather
        // than by the model. Nothing retrieved at all is the obvious one.
        // The other is a question naming somebody the book has not
        // introduced: retrieval happily returns passages about the *other*
        // words in the question, and the model — asked "Who is the Cheshire
        // Cat?" from the end of Chapter I, handed excerpts containing no cat
        // but Dinah — answered from memory, ten chapters ahead of the reader.
        // Instructions that forbade it twice did not stop it; this does.
        //
        // A follow-up that names nobody new and simply matched nothing goes to
        // the model, which has the conversation's earlier excerpts in front of
        // it (Swift's `.notYet(unmet) where !(followsUp && unmet.isEmpty)`).
        if (retrieval is AskRetriever.Retrieval.NotYet && !(followsUp && retrieval.unmet.isEmpty())) {
            IssaLog.info("ask answered as not yet revealed", mapOf("unmet" to retrieval.unmet.size.toString()))
            // No sources, and never any: excerpts under "the story hasn't
            // revealed that yet" would be showing the reader proof of an
            // absence.
            emit(AskEvent.Answered(withheld()))
            return
        }

        // The book states the answer in so many words, so there is nothing
        // to think about and no `Thinking` phase to show. It is still vetted:
        // the guard is cheap and an unvetted path is a path somebody will
        // later route around.
        //
        // The evidence is bound rather than dropped, and this is the best
        // citation the feature has: `KinshipExtractor` cites
        // `evidenceIndex + 1` into the very list `EvidenceFinder.ranked`
        // preserved one for one, so the excerpt shown is provably the
        // sentence the answer was lifted from.
        if (retrieval is AskRetriever.Retrieval.Answered) {
            val numberedEvidence = numbered(retrieval.evidence.map { it.passage })
            val final = vetted(
                AskAnswerParser.resolving(retrieval.answer, numberedEvidence, priorities(retrieval.evidence)),
                source.bookUuid, boundary,
            )
            if (!final.notYetRevealed && thread != null) {
                thread.markSeeded()
                shown = shown + numberedEvidence
                lastExchange = AskFollowUp.Exchange(sanitised, final.text)
                seededExchange = SeededExchange(sanitised, final.text, retrieval.evidence)
            }
            emit(AskEvent.Answered(final))
            return
        }

        val rawRanked = (retrieval as? AskRetriever.Retrieval.Found)?.ranked ?: emptyList()
        var ranked = rawRanked
        val prior = lastExchange
        if (isContinuation && prior != null) {
            val contextual = AskFollowUp.contextualQuery(sanitised, prior)
            if (contextual != sanitised) {
                // Not the kinship fast path and not the recent pages: this
                // pass only looks for what "she" or "that" refers to, beside
                // the question's own retrieval.
                val contextualRetrieval = retrieve(
                    question = contextual,
                    source = source,
                    boundary = boundary,
                    limit = followUpLimit,
                    allowsFastPath = false,
                    recencyPassages = 0,
                    semanticOptions = followUpSemantic,
                ).retrieval
                if (contextualRetrieval is AskRetriever.Retrieval.Found && contextualRetrieval.ranked.isNotEmpty()) {
                    ranked = AskFollowUp.mergingRanked(
                        primary = contextualRetrieval.ranked, secondary = rawRanked,
                        interleaving = true, volumeOrder = volumeOrder,
                    )
                }
            }
        }
        val seeded = seededExchange
        val activeScrubber = if (profile.scrubsBookIdentity) scrubber ?: BookIdentityScrubber.of(source.epubPackage) else null
        // Above the question: where in the series the reader is, on a first
        // question, and the highlighted passage, scrubbed as the excerpts are.
        val scrubbedHighlight = highlightText?.let { (activeScrubber?.scrub(it) ?: it).trim() }?.takeIf { it.isNotEmpty() }
        val turnContextNote = listOfNotNull(
            if (followsUp) null else seriesContextNote,
            scrubbedHighlight?.let(AskPromptBuilder::highlightNote),
        ).takeIf { it.isNotEmpty() }?.joinToString("\n\n")
        val matchingPrior = if (followsUp && seeded == null) AskFollowUp.matchingPriorOrdinals(ranked, shown, limit = 4) else emptyList()
        val priorMatchNote = when {
            seeded != null ->
                "Earlier in this conversation:\nQuestion: ${seeded.question}\nAnswer: ${activeScrubber?.scrub(seeded.answer) ?: seeded.answer}"
            matchingPrior.isEmpty() -> null
            else -> "Earlier excerpts that also match this question: ${matchingPrior.joinToString(", ")}."
        }
        val candidates = if (followsUp) {
            val fresh = AskFollowUp.unseen(ranked, shown)
            val cap = if (isContinuation) (if (matchingPrior.isEmpty()) 8 else 6) else 16
            val pickedFresh = PassageRanker.best(fresh, cap)
            if (seeded != null) {
                AskFollowUp.mergingRanked(
                    primary = PassageRanker.best(seeded.evidence, 4), secondary = pickedFresh, volumeOrder = volumeOrder,
                )
            } else {
                pickedFresh
            }
        } else {
            ranked
        }
        currentCoroutineContext().ensureActive()
        emit(AskEvent.Phase(AskPhase.Thinking))
        val options = generationOptions(sanitised, source.bookUuid, boundary).copy(thread = thread)
        // The passage text as this engine's model is shown it: as stored, or —
        // for a profile that asks — with the book's title page, chapter
        // headings and authors' names taken out.
        val render = activeScrubber?.let { found -> AskPromptBuilder.Render { found.scrub(it.displayText) } } ?: AskPromptBuilder.asStored
        var generated: Generated? = null
        // Everything read so far, for a profile that sends it, on the first
        // question. Only the prompt changes: the question guard and the fast
        // path above have already decided, and the answer is vetted below the
        // same way. Not when the excerpts are semantic spans, which are sent
        // instead of the whole book; with the spans off or still catching up,
        // this is the profile exactly as it was. On a follow-up the read text
        // is already in the conversation. Nor for a recap of the previous
        // book, whose evidence is all in that book.
        //
        // All three read from the question's own retrieval, not from what a
        // highlight's search added to it. Swift took the highlight's spans,
        // or its hits in an earlier volume, as the question's, and moved a
        // recap with a highlight off everything read onto the passages, which
        // `AskProfile` measured as far less accurate (the 11 Dec review of PR
        // #27, finding 5).
        val isEarlierBookRecap = ownRetrieval is AskRetriever.Retrieval.Found && ownRetrieval.kind == QuestionKind.Recap &&
            ownRetrieval.ranked.any { it.passage.bookUuid.isNotEmpty() && it.passage.bookUuid != source.bookUuid }
        if (!followsUp && !usedSemantic && !isEarlierBookRecap && profile.shape == AskProfile.ContextShape.EVERYTHING_READ) {
            try {
                generated = generateEverythingRead(sanitised, candidates, options, source, boundary, render, turnContextNote, emit)
            } catch (_: AskFailure.TooMuchContext) {
                // The window was smaller than the estimate said. The
                // passages shape fits where this did not.
                IssaLog.info("ask everything read did not fit; asking with passages")
            }
        }
        val restartsNumbering = !followsUp || seeded != null
        val answer = generated ?: generate(
            question = sanitised,
            ranked = candidates,
            options = options,
            bookUuid = source.bookUuid,
            boundary = boundary,
            render = render,
            // A follow-up's excerpts are packed to its own ceiling; semantic
            // spans to theirs, where the options set one.
            passageCeilingOverride = if (followsUp) followUpCeiling else if (usedSemantic) profile.semantic?.passageCeiling else null,
            numberingFrom = if (restartsNumbering) 1 else (shown.keys.maxOrNull() ?: 0) + 1,
            priorShown = if (restartsNumbering) emptyMap() else shown,
            followsUp = followsUp,
            priorMatchNote = priorMatchNote,
            contextNote = turnContextNote,
            emit = emit,
        )
        currentCoroutineContext().ensureActive()
        val final = vetted(answer.answer, source.bookUuid, boundary)
        currentCoroutineContext().ensureActive()
        if (final.notYetRevealed) {
            thread?.drop()
        } else if (thread != null) {
            thread.keep()
            if (seeded != null) {
                shown = answer.shown
                seededExchange = null
            } else {
                shown = shown + answer.shown
            }
            lastExchange = AskFollowUp.Exchange(sanitised, final.text, highlightText)
            // Only against a window the model reported: a reader's own
            // server that said nothing of its window is not stopped by a
            // guess, and says so itself when it runs out.
            if (model.hasFixedContextLimit) {
                val committed = thread.committedTokens ?: estimatedThreadTokens()
                if (!AskFollowUp.canContinue(committed, model.contextSize, profile.responseTokens, model.tokenScale)) {
                    thread.markFull()
                }
            }
        }
        emit(AskEvent.Answered(final))
    }

    /** One question's retrieval: over the series when there is one, over the open book otherwise. */
    private suspend fun retrieve(
        question: String,
        source: BookSource,
        boundary: ReadingBoundary,
        limit: Int,
        allowsFastPath: Boolean,
        recencyPassages: Int,
        semanticOptions: AskProfile.SemanticOptions?,
        isBookText: Boolean = false,
    ): AskRetriever.SemanticRetrieval = AskRetriever.retrieve(
        question = question,
        store = store, bookUuid = source.bookUuid, boundary = boundary, scope = scope,
        limit = limit,
        allowsFastPath = allowsFastPath,
        recencyPassages = recencyPassages,
        embedder = embedder,
        semanticOptions = semanticOptions,
        isBookText = isBookText,
    )

    /** The profile's instructions, with the series' paragraph after them when earlier books are read too. */
    private val activeInstructions: String
        get() = if (scope?.isSeries == true) profile.instructions + AskPromptBuilder.seriesInstructionsAddendum else profile.instructions

    /** Where in the series the reader is, said above the question; nothing for one book, or a book with no number. */
    private val seriesContextNote: String?
        get() {
            val scope = scope ?: return null
            if (!scope.isSeries) return null
            val currentNumber = scope.current.bookNumber ?: return null
            val earlierNumbers = scope.earlier.mapNotNull { it.bookNumber }
            if (earlierNumbers.isEmpty()) return null
            return AskPromptBuilder.seriesContextLine(currentNumber, earlierNumbers, scope.missingNumbers)
        }

    private val hasSeriesSearchTool: Boolean get() = scope?.isSeries == true && tools.isNotEmpty()

    /** The reminder after the question, with the series' nudge to search behind it when the search is offered. */
    private fun seriesReminder(base: String?): String? {
        if (!hasSeriesSearchTool) return base
        if (base == null) return AskPromptBuilder.seriesSearchNote
        return base + " " + AskPromptBuilder.seriesSearchNote
    }

    /** The number each excerpt's book is labelled with, in a series; no label for one book. */
    private val bookLabeler: AskPromptBuilder.BookLabel
        get() {
            val scope = scope
            if (scope == null || !scope.isSeries) return AskPromptBuilder.noBookLabel
            return AskPromptBuilder.BookLabel { scope.bookLabel(it) }
        }

    /** The spoiler probe over what this question may read: the series, or the one book. */
    private suspend fun unmetInScope(words: List<String>, bookUuid: String, boundary: ReadingBoundary): List<String> {
        val scope = scope
        if (scope != null && scope.isSeries) return store.unmetWords(words, scope)
        return store.unmetWords(words, bookUuid, boundary)
    }

    /**
     * What the model is asked to do with its sampler, for this one question.
     *
     * An instance method reading this engine's own flag: as a static it read
     * the constant directly, so nothing could construct an engine that samples
     * and the branch below had no caller in any test.
     */
    internal fun generationOptions(question: String, bookUuid: String, boundary: ReadingBoundary): AskGenerationOptions {
        if (!usesNucleusSampling) {
            return AskGenerationOptions(
                maximumResponseTokens = profile.responseTokens,
                reasoning = profile.reasoning,
                reasoningEffort = profile.reasoningEffort,
            )
        }
        return AskGenerationOptions(
            maximumResponseTokens = profile.responseTokens,
            reasoning = profile.reasoning,
            reasoningEffort = profile.reasoningEffort,
            temperature = nucleusTemperature,
            sampling = AskGenerationOptions.Sampling.Nucleus(
                probabilityThreshold = nucleusThreshold,
                seed = seed(question, bookUuid, boundary),
            ),
        )
    }


    /**
     * Asks with everything before the reader's place, from the first chapter
     * on — [BookIdentityScrubber.storyStart] — oldest dropped to fit.
     *
     * Through the same bounded read every other retrieval uses
     * ([AskIndexStore.recapPassages], with no limit worth the name), so the
     * boundary is the same SQL clause and the straddling passage is cut the
     * same way.
     */
    private suspend fun generateEverythingRead(
        question: String,
        ranked: List<PassageRanker.Ranked>,
        options: AskGenerationOptions,
        source: BookSource,
        boundary: ReadingBoundary,
        render: AskPromptBuilder.Render,
        contextNote: String?,
        emit: suspend (AskEvent) -> Unit,
    ): Generated {
        val start = BookIdentityScrubber.storyStart(source.epubPackage)
        val read = store.recapPassages(source.bookUuid, boundary, EVERYTHING_READ_LIMIT)
            .map { it.passage }
            .filter { it.spineIndex >= start }
        val series = scope
        val earlierRanked = if (series != null && series.isSeries) ranked.filter { series.isEarlierBook(it.passage) } else emptyList()
        val instructions = activeInstructions
        val seriesNote = if (hasSeriesSearchTool) AskPromptBuilder.seriesSearchNote else null
        val bookLabel = bookLabeler
        return turnstile.withTurn {
            currentCoroutineContext().ensureActive()
            // The budget is the model's whole window, in the model's own
            // tokens, less room for the answer and its thinking; a profile may
            // ask for less. The builder packs from the cheap estimate, scaled
            // to the provider's tokeniser; a large prompt is then counted by
            // the provider itself and, only if it would not fit, cut further.
            // Room for the searches the model may make when the book does not
            // fit — each result, and the thinking sent back with each turn —
            // or the turn after a search overflows the window it was asked to
            // search because of.
            val searches = tools.maxOfOrNull { it.callLimit } ?: 0
            val searchRoom = searches * ((BookSearchTool.PROVIDER_TOKENS * model.tokenScale).toInt() + THINKING_PER_TURN)
            val window = model.contextSize - profile.responseTokens - AskPromptBuilder.Budget.margin * 8 - searchRoom
            val ceiling = minOf(profile.everythingReadCeiling, window)
            var scale = model.tokenScale
            fun build(tokens: Int) = AskPromptBuilder.buildEverythingRead(
                question = question,
                passages = read,
                ceiling = (tokens / scale).toInt(),
                contextSize = (model.contextSize / scale).toInt(),
                instructions = instructions,
                responseTokens = profile.responseTokens,
                finishedBefore = boundary.spineIndex,
                style = profile.promptStyle,
                reminder = profile.reminder,
                cutNote = if (tools.isEmpty()) null else AskPromptBuilder.cutNote,
                render = render,
                earlierRanked = earlierRanked,
                seriesSearchNote = seriesNote,
                contextNote = contextNote,
                bookLabel = bookLabel,
            )
            var built = build(ceiling)
            if (built.promptTokens * scale > COUNT_ABOVE) {
                for (round in 0 until 2) {
                    val counted = model.exactTokenCount(instructions, built.prompt, tools) ?: break
                    if (counted <= ceiling) break
                    // Over by the provider's count. Its count is the truth
                    // about this book's tokens, so the ratio it shows replaces
                    // the assumed one, and the book is packed again a little
                    // under the window.
                    scale = counted.toDouble() / maxOf(built.promptTokens, 1)
                    built = build((ceiling * 0.97).toInt())
                }
            }
            IssaLog.info(
                "ask everything read",
                mapOf(
                    "passages" to built.passages.size.toString(), "dropped" to built.dropped.toString(),
                    "tokens" to (built.promptTokens * scale).toInt().toString(),
                ),
            )
            val arm: suspend () -> Unit = { for (tool in tools) tool.beginGeneration(built.passages.size + 1) }
            arm()
            val answer = streamAskingAgain(
                built, options.copy(cacheablePrefix = built.cacheablePrefix), source.bookUuid, boundary, rearming = arm, emit,
            )
            val shown = numbered(built.passages).toMutableMap()
            for (tool in tools) shown.putAll(tool.passagesShown())
            Generated(AskAnswerParser.resolving(answer, shown, priorities(ranked)), shown)
        }
    }

    // Vetting the answer

    /**
     * The output side of the question-side guard.
     *
     * The question-side guard catches "Who is the Cheshire Cat?" because the
     * name is in the question. It cannot catch the other half of the same
     * defect: a question whose own words are all met — "What does Alice meet
     * in the wood?" — retrieves perfectly bounded passages, and the model
     * answers with a character from ten chapters ahead anyway, because it has
     * read the book. Retrieval was never the leak; the model's memory is. So
     * the answer is held to the same test the question is: every name in it
     * must be a name the book has already used.
     *
     * **Nothing is exempt for being in the question** (R-04): a word the
     * question side did probe and found met is met here too, and a word it did
     * not probe is exactly the hole.
     *
     * The sources are deliberately **not** filtered. Every one of them is book
     * text the reader has already passed: an excerpt exists only because
     * [AskIndexStore] returned it from a query bounded by the boundary.
     */
    private suspend fun vetted(answer: AskAnswer, bookUuid: String, boundary: ReadingBoundary): AskAnswer {
        if (answer.notYetRevealed) return answer
        val candidates = unvettedNames(answer.text)
        if (candidates.isEmpty()) return answer
        val unmet = unmetInScope(candidates, bookUuid, boundary)
        if (unmet.isEmpty()) return answer
        // Never the words themselves: an unmet name is a spoiler, and the log is
        // exported by the reader and pasted into an email.
        IssaLog.info("ask answered as not yet revealed", mapOf("unmetInAnswer" to unmet.size.toString()))
        // A fresh answer, so the refused one's sources go with its prose.
        return withheld()
    }

    // Generation

    /**
     * Streams an answer, shrinking the prompt if the window says no.
     *
     * The retries are the plan's: all the passages, then half, then two. The
     * builder estimates first and counts with the model second, so the
     * overflow that does happen is the estimate being wrong, and halving is the
     * cheapest way to be certainly right.
     *
     * The turn is taken here rather than around the whole question, and it
     * covers all three attempts. Around the question it queued work that never
     * reaches the model at all: the not-yet answer and the kinship fast path
     * answer from SQL in milliseconds and still waited behind another book's
     * twenty-second generation. The second request an answer refused by the
     * name check gets ([streamAskingAgain]) is inside it too, so no other
     * question can take the turn between the two.
     */
    private suspend fun generate(
        question: String,
        ranked: List<PassageRanker.Ranked>,
        options: AskGenerationOptions,
        bookUuid: String,
        boundary: ReadingBoundary,
        render: AskPromptBuilder.Render,
        passageCeilingOverride: Int? = null,
        numberingFrom: Int = 1,
        priorShown: Map<Int, Passage> = emptyMap(),
        followsUp: Boolean = false,
        priorMatchNote: String? = null,
        contextNote: String? = null,
        emit: suspend (AskEvent) -> Unit,
    ): Generated {
        val reminder = seriesReminder(if (followsUp) AskPromptBuilder.followUpReminder else profile.reminder)
        val instructions = activeInstructions
        val bookLabel = bookLabeler
        return turnstile.withTurn {
            var lastFailure: AskFailure = AskFailure.TooMuchContext
            // A server of the reader's own that reported a window too small
            // for a full prompt (4K–16K on vLLM, llama-server, OpenRouter)
            // would otherwise be packed down to a passage or two: it is told
            // plainly instead.
            if (model.hasFixedContextLimit && !model.retriesSmallerOnOverflow && model.contextSize < SMALLEST_SERVER_WINDOW) {
                thread?.markFull()
                throw AskFailure.TooMuchContext
            }
            // A single question keeps its shrinking retries when the first
            // estimate overshoots. A follow-up, and a reader's own server,
            // never quietly degrade retrieval: they run at full quality, or
            // stop as too much context.
            val plans = if (followsUp || !model.retriesSmallerOnOverflow) listOf(ranked) else attempts(ranked)
            // The builder counts in estimated tokens, the window is the
            // model's own; an unreported window is packed as a large one,
            // since the passage ceiling bounds the prompt first.
            val builderContextSize = if (model.hasFixedContextLimit) (model.contextSize / model.tokenScale).toInt() else UNREPORTED_WINDOW
            val builderResponseTokens = (profile.responseTokens / model.tokenScale).toInt()
            for (attempt in plans) {
                currentCoroutineContext().ensureActive()
                val built = AskPromptBuilder.build(
                    question = question,
                    ranked = attempt,
                    contextSize = builderContextSize,
                    hasTool = tools.isNotEmpty(),
                    tokenCount = { text -> model.tokenCount(text) },
                    instructions = instructions,
                    passageCeiling = passageCeilingOverride ?: profile.passageCeiling,
                    responseTokens = builderResponseTokens,
                    render = render,
                    style = profile.promptStyle,
                    reminder = reminder,
                    numberingFrom = numberingFrom,
                    priorMatchNote = priorMatchNote,
                    contextNote = contextNote,
                    bookLabel = bookLabel,
                )
                if (followsUp && model.hasFixedContextLimit) {
                    val priorTokens = thread?.committedTokens ?: estimatedThreadTokens()
                    val addedTokens = ceil(built.promptTokens * model.tokenScale).toInt()
                    if (!AskFollowUp.fitsPreflight(priorTokens, addedTokens, model.contextSize, profile.responseTokens)) {
                        thread?.markFull()
                        IssaLog.info(
                            "ask follow-up reached context limit preflight",
                            mapOf(
                                "priorTokens" to priorTokens.toString(),
                                "addedTokens" to addedTokens.toString(),
                                "contextSize" to model.contextSize.toString(),
                            ),
                        )
                        throw AskFailure.TooMuchContext
                    }
                }
                val nextOrdinal = numberingFrom + built.passages.size
                val arm: suspend () -> Unit = {
                    for (tool in tools) {
                        if (followsUp) {
                            tool.beginGeneration(nextOrdinal, excluding = priorShown.values.toList() + built.passages)
                        } else {
                            tool.beginGeneration(nextOrdinal)
                        }
                    }
                }
                arm()

                try {
                    val answer = streamAskingAgain(built, options, bookUuid, boundary, rearming = arm, emit)
                    // Resolved here, inside the attempt that survived: the prompt
                    // whose numbering the citations refer to is whichever one did
                    // not fail for size.
                    val turnShown = numbered(built.passages, numberingFrom).toMutableMap()
                    // A tool's excerpts continue the prompt's numbering, so they
                    // never collide; merged last regardless, because a collision
                    // would mean the tool numbered over the prompt and the tool's
                    // copy is what the model saw last.
                    for (tool in tools) turnShown.putAll(tool.passagesShown())
                    // A follow-up may cite an excerpt of an earlier turn.
                    val allShown = priorShown + turnShown
                    // From this attempt's ranking, not the whole retrieval.
                    return@withTurn Generated(AskAnswerParser.resolving(answer, allShown, priorities(attempt)), turnShown)
                } catch (failure: AskFailure.TooMuchContext) {
                    lastFailure = failure
                    IssaLog.info("ask prompt too large", mapOf("passages" to built.passages.size.toString()))
                    if (followsUp) {
                        thread?.markFull()
                        throw failure
                    }
                }
            }
            throw lastFailure
        }
    }

    /**
     * The kept conversation's size in bytes, as Swift reads its serialised
     * items, for a provider that reported no tokens.
     */
    private fun threadBytes(): Int = thread?.items?.let { JsonArray(it).toString().toByteArray(Charsets.UTF_8).size } ?: 0

    /** The kept conversation in the model's own tokens, estimated from its bytes, for a provider that reported none. */
    private fun estimatedThreadTokens(): Int = ceil(threadBytes() / AskPromptBuilder.Budget.charactersPerToken * model.tokenScale).toInt()

    /**
     * [stream], and once more when the name check is going to refuse what came
     * back.
     *
     * The check over-catches on purpose: one word the book had not used throws
     * away an answer that was otherwise the book's own, and the reader is told
     * the story hasn't revealed something it has. So the same prompt goes to
     * the same place a second time, with [AskPromptBuilder.askAgainNote] after
     * it. The prompt has to change: Gemini Nano answers greedily, and an
     * identical request would get the identical answer.
     *
     * This decides only whether to ask again. **It passes nothing.** Whatever
     * it returns goes to [vetted], which judges the second answer by the same
     * test as the first.
     *
     * Here, around [stream] and inside the caller's turn, rather than around
     * the whole question. The excerpts and their numbering stay what the first
     * answer was given, a provider is not asked to count the book again, no
     * other question can take the turn in between, and an overflow on the
     * second request cannot reach the loop that asks again with fewer
     * passages — which is what makes this one more request and never three.
     *
     * An answer that says "not yet" is not asked again: it is an answer, and
     * the right one to a question about what is still to come.
     *
     * If the second request fails, for any reason but the reader cancelling,
     * the first answer comes back and is refused, as it would have been.
     * Whatever went wrong the second time — a rate limit, a server that
     * declined, an app no longer on screen — the reader asked one question and
     * it has an outcome already.
     *
     * @param rearming gives the model's tools their searches and their
     *   numbering back. The second request is a fresh exchange that has
     *   searched for nothing.
     */
    private suspend fun streamAskingAgain(
        built: AskPromptBuilder.Built,
        options: AskGenerationOptions,
        bookUuid: String,
        boundary: ReadingBoundary,
        rearming: suspend () -> Unit,
        emit: suspend (AskEvent) -> Unit,
    ): AskAnswer {
        val first = stream(built, options, bookUuid, boundary, emit)
        if (!asksAgain || first.notYetRevealed) return first
        // The probe [vetted] puts the finished answer to, word for word.
        val candidates = unvettedNames(first.text)
        if (candidates.isEmpty()) return first
        val unmet = unmetInScope(candidates, bookUuid, boundary)
        if (unmet.isEmpty()) return first

        // A follow-up shares the window with the turns before it, which the
        // builder does not count. The check made before the first request kept
        // [AskPromptBuilder.Budget.margin] clear beside them, and the note is
        // well inside that.
        val note = AskPromptBuilder.askAgainNote
        val noteTokens = try {
            model.tokenCount(note)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            AskPromptBuilder.conservativeTokens(note)
        }
        val again = AskPromptBuilder.askingAgain(built, noteTokens, profile.promptStyle)
        if (again == null) {
            IssaLog.info("ask not asked again: no room for the note", mapOf("provider" to profile.name))
            return first
        }
        // Counts and the place, never the words: they are past the reader's
        // place, and the log is exported by the reader and pasted into an email.
        IssaLog.info(
            "ask asked again after the name check",
            mapOf("attempt" to "2", "unmet" to unmet.size.toString(), "provider" to profile.name),
        )
        // The refused turn never becomes part of the conversation.
        thread?.drop()
        // What was drawn of the first answer goes, and the sheet is back to
        // waiting: one question, one wait.
        emit(AskEvent.Partial(""))
        emit(AskEvent.Phase(AskPhase.Thinking))
        rearming()
        currentCoroutineContext().ensureActive()
        return try {
            stream(again, options, bookUuid, boundary, emit)
        } catch (_: Throwable) {
            // The reader's own cancellation ends the question. A model that
            // gave up by itself is one more way for the second try to fail.
            currentCoroutineContext().ensureActive()
            IssaLog.info("ask second attempt failed", mapOf("attempt" to "2", "provider" to profile.name))
            // A wire that found the second request too large for the window has
            // closed the conversation, which had room for the first.
            thread?.reopen()
            first
        }
    }

    /**
     * Streams one attempt, drawing only what has been vetted.
     *
     * A partial is the answer so far cut back to its last whole word, put
     * through the same test the finished answer gets: every name in it must be
     * one the book has used before the boundary. The first partial that names
     * one it has not stops the drawing for the rest of the attempt — the sheet
     * keeps the last vetted words until the attempt ends, and the finished
     * answer is then asked for once more ([streamAskingAgain]) or refused whole
     * by [vetted] (R-16).
     *
     * Streaming survives: a safe answer still arrives a word at a time, one
     * token behind the model, and each name costs one indexed lookup the first
     * time it appears and nothing after. Whole words only, because a name is
     * not a name until it is finished.
     */
    private suspend fun stream(
        built: AskPromptBuilder.Built,
        options: AskGenerationOptions,
        bookUuid: String,
        boundary: ReadingBoundary,
        emit: suspend (AskEvent) -> Unit,
    ): AskAnswer {
        var raw = ""
        var shown = ""
        var hasAnswered = false
        // Names already probed and met, so a name repeated in every snapshot
        // is looked up once; and whether an unmet one has stopped the drawing.
        val met = HashSet<String>()
        var isHeld = false
        model.answer(activeInstructions, built.prompt, tools, options).collect { snapshot ->
            // Per snapshot: the reader who taps Cancel expects the words to
            // stop arriving, not to finish and then be thrown away.
            currentCoroutineContext().ensureActive()
            // Each snapshot is the answer so far, so it replaces what came
            // before. One that does not carry the text before it is logged, by
            // length and never by text, so the next one is evidence rather
            // than a theory.
            if (!snapshot.startsWith(raw)) {
                IssaLog.info(
                    "ask snapshot was not cumulative",
                    mapOf("previousLength" to raw.length.toString(), "snapshotLength" to snapshot.length.toString()),
                )
                // The wire took its text back — what a model wrote before it
                // searched — and starts again. A hold the discarded text
                // earned goes with it; what replaces it is vetted afresh.
                // `shown` stays what the sheet has, so the empty snapshot
                // below is drawn and the old words do not linger through the
                // next request (Swift cleared `shown` too, and they did: the
                // review's finding 4).
                isHeld = false
            }
            raw = snapshot
            if (isHeld) return@collect
            val visible = AskAnswerParser.visible(wholeWords(raw))
            if (visible == shown) return@collect
            val unprobed = unvettedNames(visible).filter { it !in met }
            if (unprobed.isNotEmpty()) {
                val unmet = unmetInScope(unprobed, bookUuid, boundary)
                if (unmet.isNotEmpty()) {
                    // Never the words: an unmet name is a spoiler.
                    IssaLog.info("ask held a streamed answer back", mapOf("unmet" to unmet.size.toString()))
                    isHeld = true
                    return@collect
                }
                met.addAll(unprobed)
            }
            shown = visible
            if (!hasAnswered && visible.isNotEmpty()) {
                hasAnswered = true
                emit(AskEvent.Phase(AskPhase.Answering))
            }
            emit(AskEvent.Partial(visible))
        }
        currentCoroutineContext().ensureActive()
        val answer = AskAnswerParser.parse(raw)
        // A generation that produced tokens but no prose is a failure, not an
        // answer. Without this the sheet drew the sources under nothing at
        // all, which is how 1.2.0 (41) shipped on the iPhone.
        //
        // The shape is logged and never the text: PRIVACY-ANDROID.md promises a
        // question and its answer are never written down.
        if (answer.text.isEmpty()) {
            IssaLog.error(
                "ask answer had no prose",
                mapOf("rawLength" to raw.graphemeCount().toString(), "citations" to answer.citations.size.toString()),
            )
            throw AskFailure.Other(model.couldNotAnswer)
        }
        // Returned rather than emitted: the answer still has to be vetted
        // against the boundary before the reader sees it as final.
        return answer
    }

    companion object {
        /**
         * The smallest reported window a reader's own server is asked with:
         * below it a full prompt cannot fit, and the reader is told to raise
         * the server's context length rather than given a starved answer.
         */
        internal const val SMALLEST_SERVER_WINDOW = 32_000

        /** The window the builder packs to for a server that reported none. */
        internal const val UNREPORTED_WINDOW = 128_000

        /**
         * Whether Gemini Nano is offered the `searchBook` tool — the device
         * profile's default. (A reader's own provider is offered it through
         * its profile, [AskProfile.provider].)
         *
         * Off on Android, and not by choice: ML Kit's Prompt API has no tool
         * calling. The Swift client registers it, and the 1.4.0 Ask review
         * measured Apple's model calling it 0 times in 180 asks once the
         * prompt carried the excerpts — so the excerpts are the retrieval on
         * both clients, and the no-tool passage ceiling is what a reader meets
         * here.
         */
        const val usesSearchTool = false

        /**
         * The engine a reader's question is answered by — the one place it is
         * built, so the app and the regression run cannot drift apart. Per
         * question, because the search tool captures the book and the
         * boundary, which is what makes it unable to reach past the reader
         * whatever the model asks for.
         *
         * Gemini Nano is never offered the tool ([usesSearchTool]); a reader's
         * own provider, which runs its own tool loop, is.
         *
         * @param profile Gemini Nano's, or [AskProfile.provider] for a
         *   question sent to a reader's own key.
         * @param epubPackage the book, for a profile that scrubs its name from
         *   what is sent — the search's results are scrubbed the same way.
         * @param embedder the embedding model for a profile with
         *   [AskProfile.semantic]; null asks with the keyword retrieval alone.
         */
        fun forQuestion(
            model: AnswerModel,
            store: AskIndexStore,
            bookUuid: String,
            boundary: ReadingBoundary,
            turnstile: AskTurnstile = AskTurnstile(),
            profile: AskProfile = AskProfile.DEVICE,
            epubPackage: com.benjaminissa.issareader.epub.EpubPackage? = null,
            embedder: EmbeddingModel? = null,
            threadCacheKey: String? = null,
        ): AskEngine {
            val scrubber = if (profile.scrubsBookIdentity) epubPackage?.let(BookIdentityScrubber::of) else null
            return makeEngine(model, store, bookUuid, boundary, turnstile, profile, scrubber, scope = null, embedder, threadCacheKey)
        }

        /**
         * The engine for a question that may read the earlier books of a
         * series: one scrubber for every volume's title, authors and
         * headings, and a search bound to [scope]. With no earlier volume in
         * the scope this is the single-book engine exactly, so a question
         * about one book is asked byte for byte as it always was.
         */
        fun forQuestion(
            model: AnswerModel,
            store: AskIndexStore,
            scope: AskScope,
            turnstile: AskTurnstile = AskTurnstile(),
            profile: AskProfile = AskProfile.DEVICE,
            embedder: EmbeddingModel? = null,
            threadCacheKey: String? = null,
        ): AskEngine {
            if (!scope.isSeries) {
                return forQuestion(
                    model, store, scope.current.bookUuid, scope.current.boundary, turnstile, profile,
                    epubPackage = scope.current.source.epubPackage, embedder = embedder, threadCacheKey = threadCacheKey,
                )
            }
            val scrubber = if (profile.scrubsBookIdentity) {
                BookIdentityScrubber.of(scope.current.source.epubPackage, scope.earlier.map { it.source.epubPackage })
            } else {
                null
            }
            return makeEngine(
                model, store, scope.current.bookUuid, scope.current.boundary, turnstile, profile, scrubber, scope, embedder,
                threadCacheKey,
            )
        }

        private fun makeEngine(
            model: AnswerModel,
            store: AskIndexStore,
            bookUuid: String,
            boundary: ReadingBoundary,
            turnstile: AskTurnstile,
            profile: AskProfile,
            scrubber: BookIdentityScrubber?,
            scope: AskScope?,
            embedder: EmbeddingModel?,
            threadCacheKey: String?,
        ): AskEngine {
            // One box for the engine and its tool, so the scope the engine
            // narrows is the scope the tool searches.
            val scopeBox = AskScopeBox(scope)
            val tools = if (profile.usesSearchTool && model.runsItsOwnToolLoop) {
                val render = scrubber?.let { found -> AskPromptBuilder.Render { found.scrub(it.displayText) } } ?: AskPromptBuilder.asStored
                listOf(
                    BookSearchTool(
                        store, bookUuid, boundary, render,
                        callLimit = BookSearchTool.PROVIDER_CALLS,
                        passageLimit = BookSearchTool.PROVIDER_PASSAGES,
                        tokenCap = BookSearchTool.PROVIDER_TOKENS,
                        embedder = embedder, semanticOptions = profile.semantic, scope = scopeBox,
                    ),
                )
            } else {
                emptyList()
            }
            return AskEngine(
                model = model, store = store, tools = tools, turnstile = turnstile, profile = profile,
                scrubber = scrubber, scope = scopeBox, embedder = embedder,
                // A provider keeps a conversation, named by the coordinator's
                // key for this book so its cache is reused; Gemini Nano does not.
                thread = if (model.runsItsOwnToolLoop) threadCacheKey?.let(::AskThread) ?: AskThread() else null,
            )
        }

        /**
         * Whether "Who is X's brother?" may be answered from the book's own
         * sentence without a model call. A kill switch, not a choice: if the
         * table ever answers something it should have declined, this is the
         * one line that turns it off.
         */
        internal const val usesKinshipFastPath = true

        /**
         * Every passage of a book, as far as a bounded read is concerned. A
         * million passages is a hundred million words.
         */
        internal const val EVERYTHING_READ_LIMIT = 1_000_000

        /**
         * Above this many of the model's tokens, the prompt is counted by the
         * provider itself before it is sent: below it the estimate's error
         * cannot reach a million-token window.
         */
        internal const val COUNT_ABOVE = 200_000

        /** What a provider's thinking in one tool turn is allowed for, when it is sent back with the next. */
        internal const val THINKING_PER_TURN = 4_000

        /**
         * Whether the model may sample rather than take the likeliest token. A
         * kill switch in the same spirit, false until a measurement says
         * otherwise: greedy is what makes two identical asks identical.
         */
        const val usesNucleusSampling = false
        internal const val nucleusThreshold = 0.9
        internal const val nucleusTemperature = 0.3

        /**
         * Whether an answer the name check refuses is asked for once more
         * ([streamAskingAgain]).
         *
         * A kill switch like the two above, and on. The check over-catches on
         * purpose, so a good answer is sometimes refused for one word the book
         * had not used; a second request that asks for the book's own words can
         * come back without it. Nothing on screen offers this: it is here to be
         * turned off, and to be measured against one request.
         */
        internal const val asksAgainAfterNameCheck = true

        /**
         * The seed that makes a sampled answer repeatable: the question, the
         * book, and the place in it — exactly the three things that make two
         * asks "the same ask" to a reader. Separated by a byte that appears in
         * no question and no uuid, or ("ab", "c") and ("a", "bc") would seed
         * the same. FNV-1a, as the Swift client hashes it.
         */
        internal fun seed(question: String, bookUuid: String, boundary: ReadingBoundary): ULong =
            Fnv1a.hash("$question\u0001$bookUuid\u0001${boundary.spineIndex}\u0001${boundary.charOffset}")

        /**
         * Excerpts by the ordinal they were numbered with, from [startingAt]
         * (one-based by default) — the one place the numbering convention is
         * written down. The prompt builder numbers its passages from the same
         * place, `KinshipExtractor` cites into its evidence from 1, and a
         * citation resolves only because both count alike.
         */
        internal fun numbered(passages: List<Passage>, startingAt: Int = 1): Map<Int, Passage> =
            passages.withIndex().associate { (index, passage) -> index + startingAt to passage }

        /**
         * Each excerpt's place in the ranker's sort, for the sources row to
         * pick the strongest three with. Keyed by passage rather than by
         * ordinal; the better of two priorities wins when one passage was
         * ranked twice.
         */
        internal fun priorities(ranked: List<PassageRanker.Ranked>): Map<Passage, Int> {
            val priorities = HashMap<Passage, Int>()
            for (piece in ranked) priorities.merge(piece.passage, piece.priority, ::minOf)
            return priorities
        }

        /**
         * Capitalised words in an answer that a sentence did not have to
         * capitalise.
         *
         * Deliberately the same crude test as [QueryTerms.nameCandidates], and
         * for the same reason: the names readers get spoiled by are invented
         * ones no general-purpose tagger knows. Over-catching costs a "the
         * story hasn't revealed that yet" for an answer that was fine;
         * under-catching costs the one promise the feature makes.
         *
         * Every sentence starts with a capital, so exempting them all exempted
         * the spoiler: "Aldric dies. Ryn escapes." would have returned nothing.
         * A word that opens a sentence is exempt only when it is a closed-class
         * function word ([QueryTerms.sentenceOpeners]).
         *
         * **Not a name finder.** The only safe use of one here would be as a
         * positive exemption — "this is a place" — which opens a hole precisely
         * where place names are the spoiler: "Mordor lies to the east."
         *
         * Public, unlike the rest of the engine's arithmetic, because the
         * real-model suites in `:ask-android` run on a device in another module
         * and check the model's answers with exactly this test.
         */
        fun unvettedNames(answer: String): List<String> {
            val candidates = HashSet<String>()
            // The first word of the answer opens a sentence like any other.
            var opensSentence = true
            // Each word split again on unspaced word-joining punctuation (`—`,
            // `–`, `―`, `/`) without opening a sentence, so "friend—Aldric"
            // and "judge/Aldric" are vetted while "The note said: Aldric is
            // alive." still vets Aldric.
            val words = answer.splitOnWhitespace().flatMap { chunk ->
                chunk.split(*ANSWER_WORD_JOINERS).filter { it.isNotEmpty() }
            }
            for (word in words) {
                // Closing marks first: `said "Hello."` ends a sentence, and its
                // last character is a quotation mark.
                val closed = word.trimmingCharacters(CLOSING_MARKS)
                val bare = word.trimmingNonLetters()
                val endsSentence = endsSentence(closed, bare)
                val opening = opensSentence
                opensSentence = endsSentence

                val initial = bare.firstCodePoint ?: continue
                if (isSwiftUppercase(initial)) {
                    if (bare.graphemeCount() <= 2) continue
                    if (bare.lowercasedSwift() in QueryTerms.capitalisedNonNames) continue
                    // The exemption is conditional: only a closed-class function
                    // word is capitalised for grammar rather than for a person.
                    // No special case for the first word of the answer:
                    // "Aldric dies." puts the spoiler there. Read through
                    // [QueryTerms.tokens] too, so a curly-apostrophe contraction
                    // ("It’s", "There’s") matches as the straight one does.
                    val parts = QueryTerms.tokens(bare)
                    if (opening &&
                        (bare.lowercasedSwift() in QueryTerms.sentenceOpeners || (parts.size == 1 && parts[0] in QueryTerms.sentenceOpeners))
                    ) {
                        continue
                    }
                    // Possessive-stripped, so "Dask's" is checked against the index
                    // as `dask` — the word the book actually contains.
                    for (token in parts.map(QueryTerms::strippingPossessive)) {
                        if (token.graphemeCount() > 2) candidates.add(token)
                    }
                } else {
                    // A lower-case prefix on a capitalised name ("half-Aldric",
                    // "anti-Voldemort"): the capitalised tail is vetted.
                    for (token in QueryTerms.lowerCapHyphenCandidates(bare)) {
                        if (token.graphemeCount() > 2) candidates.add(token)
                    }
                }
            }
            return candidates.sorted()
        }

        /** Em dash, en dash, horizontal bar and slash: they join two words without opening a sentence. */
        private val ANSWER_WORD_JOINERS = arrayOf("\u2014", "\u2013", "\u2015", "/")

        /**
         * Whether this word closes a sentence, so the next one opens one.
         *
         * An honorific does not, even though it ends in a full stop. "She met
         * Mr. Darcy at the ball." exempted Darcy outright while `Mr.` looked
         * like the end of a sentence. A sentence that genuinely ends on an
         * honorific loses the exemption for the word after it, which is the
         * conservative direction.
         */
        internal fun endsSentence(closed: String, bare: String): Boolean {
            val last = closed.lastOrNull() ?: return false
            if (last !in SENTENCE_ENDERS) return false
            return bare.lowercasedSwift() !in NameFinder.honorifics
        }

        /**
         * No colon and no semicolon: both introduce a continuation rather than
         * close a sentence, and while they were here `The note said: Aldric is
         * alive.` exempted the name the note was about.
         */
        internal val SENTENCE_ENDERS: Set<Char> = setOf('.', '!', '?')

        /** Quotation marks and brackets, which sit outside the full stop. */
        internal const val CLOSING_MARKS = "\"'”’)]}»›"

        /**
         * All of them, then the best half, then the best two — strictly
         * decreasing, and each attempt a subset of the one before it.
         *
         * A step that is not smaller than the one before it would fail in
         * exactly the same way and cost the reader another five seconds to be
         * told so. The best rather than the first: a `prefix` of a book-ordered
         * list threw away the end of what the reader had read.
         */
        internal fun attempts(ranked: List<PassageRanker.Ranked>): List<List<PassageRanker.Ranked>> {
            if (ranked.isEmpty()) return listOf(ranked)
            val sizes = ArrayList<Int>()
            for (size in listOf(ranked.size, ranked.size / 2, 2)) {
                if (size < 1) continue
                val last = sizes.lastOrNull()
                if (last != null && size >= last) continue
                sizes.add(size)
            }
            return sizes.map { PassageRanker.best(ranked, it) }
        }

        /**
         * The answer so far, up to its last whole word.
         *
         * A snapshot ends wherever the model's last token did, which is as
         * often the middle of a word as the end of one; the whitespace after a
         * word arrives with the next token. Nothing before the first whitespace
         * is whole, so nothing is shown until there is.
         */
        internal fun wholeWords(raw: String): String {
            val last = raw.indexOfLast { isSwiftWhitespace(it.code) }
            return if (last < 0) "" else raw.substring(0, last)
        }

        /**
         * The catch-all. Everything the model can say about why it did not
         * answer has already been turned into an [AskFailure] by whichever
         * model said it — this never leaks a framework error string into the
         * sheet.
         */
        internal fun failure(error: Throwable): AskFailure {
            if (error is AskFailure) return error
            IssaLog.error("ask failed", mapOf("kind" to error.javaClass.simpleName))
            return AskFailure.Other("Something went wrong answering that. Try again.")
        }

        /** The sentinel answer, with no sources: nothing was composed, so nothing is shown in proof. */
        private fun withheld(): AskAnswer = AskAnswer(
            text = AskAnswerParser.notYetSentinel,
            citations = emptyList(),
            notYetRevealed = true,
            origin = AskAnswer.Origin.WITHHELD,
        )
    }
}
