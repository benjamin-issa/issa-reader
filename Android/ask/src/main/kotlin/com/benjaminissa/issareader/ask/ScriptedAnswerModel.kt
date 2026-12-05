package com.benjaminissa.issareader.ask

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.flow
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import kotlin.math.ceil

/**
 * A model that answers whatever it was told to answer.
 *
 * It ships in the library rather than living in the tests on purpose. The
 * spoiler defence — the boundary, the trimming, the short-circuit, the context
 * retry, the serialising — is the part of this feature that has to be
 * *proved*, and none of it can be proved against a real model whose output is
 * not a function of its input. Everything the engine does is therefore
 * asserted against this, and the real model is checked separately for the one
 * thing only it can show: that a sensible question gets a sensible answer.
 *
 * Thread-safe, because the tests read back what the engine sent it from a
 * coroutine that is not the engine's.
 *
 * @param turns consumed in order; the last one repeats once they run out, so a
 *   test that only cares about one answer writes one turn.
 * @param contextSize the window the engine budgets against. 4,096 is Apple's;
 *   a test that wants to force trimming passes something small.
 * @param charactersPerToken the fake tokeniser's rate, so a test can do the
 *   arithmetic in its head.
 * @param supportedLanguages null means every language, which is what a test
 *   about anything else wants.
 */
class ScriptedAnswerModel(
    turns: List<Turn> = listOf(Turn.answer("Alice followed a white rabbit down the hole.\nSources: 1")),
    override val contextSize: Int = 4_096,
    private val charactersPerToken: Int = 4,
    private val supportedLanguages: Set<String>? = null,
    /**
     * Whether this model stands for a reader's own provider, which keeps a
     * conversation and calls the book's search itself: what makes an engine
     * offer follow-ups. Off, it stands for Gemini Nano.
     */
    override val runsItsOwnToolLoop: Boolean = false,
) : AnswerModel {
    /** One scripted reply, consumed in order. */
    data class Turn(
        /** Snapshots, each the answer *so far*, not deltas. */
        val partials: List<String> = emptyList(),
        /** Thrown instead of finishing. [AskFailure.TooMuchContext] is how a context-window retry is driven. */
        val failure: Throwable? = null,
        /**
         * Suspends after this many partials until [release] is called — what
         * makes "cancelled halfway" and "two questions at once" deterministic
         * tests rather than races against a sleep.
         */
        val holdsAfterPartials: Int? = null,
        /**
         * The wire's total tokens to report to [AskThread.propose], so a test
         * can drive the context limit deterministically.
         */
        val reportedTokens: Int? = null,
        /**
         * A search to run before answering, as a provider's model would: the
         * first tool the engine offered is called with this query, and the
         * call and its result join the conversation's history. Only for a
         * model that [runsItsOwnToolLoop].
         */
        val toolQuery: String? = null,
    ) {
        companion object {
            /** A turn that streams one answer, in the two snapshots a real stream would produce. */
            fun answer(text: String, reportedTokens: Int? = null): Turn =
                Turn(partials = listOf(text.graphemePrefix(text.graphemeCount() / 2), text), reportedTokens = reportedTokens)

            /** A turn that searches the book with [query], then answers [text]. */
            fun searching(query: String, text: String): Turn = answer(text).copy(toolQuery = query)
        }
    }

    /**
     * Exactly what the engine asked for, so a test can assert on what the
     * model was *told* — which is where every spoiler leak would show up.
     */
    data class Received(
        val instructions: String,
        val prompt: String,
        val toolNames: List<String>,
        val options: AskGenerationOptions,
    )

    /** What each tool call returned, in order: the scripted turn's searches. */
    val toolResults: List<String> get() = synchronized(lock) { toolOutputs.toList() }

    /** For driving the engine's catch-all branch. */
    sealed class ScriptedError(message: String) : Exception(message) {
        data object Scripted : ScriptedError("scripted")
    }

    private val lock = Any()
    private val turns = turns.toList()
    private var index = 0
    private val receivedCalls = ArrayList<Received>()
    private val toolOutputs = ArrayList<String>()
    private var prewarms = 0
    private var inFlight = 0
    private var peak = 0

    /** Everything the engine sent, in order. */
    val received: List<Received> get() = synchronized(lock) { receivedCalls.toList() }

    val prewarmCount: Int get() = synchronized(lock) { prewarms }

    /**
     * The most generations that were ever in flight at once, so a turnstile
     * test can assert the thing it means: this cannot be one when the
     * serialising is broken.
     */
    val peakConcurrency: Int get() = synchronized(lock) { peak }

    // AnswerModel

    override fun answer(
        instructions: String,
        prompt: String,
        tools: List<AskTool>,
        options: AskGenerationOptions,
    ): Flow<String> = flow {
        val call = Received(instructions, prompt, tools.map { it.name }, options)
        val turn = synchronized(lock) {
            inFlight += 1
            peak = maxOf(peak, inFlight)
            receivedCalls.add(call)
            val turn = if (turns.isEmpty()) Turn.answer(AskAnswerParser.notYetSentinel) else turns[minOf(index, turns.size - 1)]
            index += 1
            turn
        }
        try {
            // A provider's search, before the answer, as a provider's wire runs it.
            val search = turn.toolQuery?.takeIf { runsItsOwnToolLoop }?.let { query ->
                val tool = tools.firstOrNull { it.parametersJsonSchema != null }
                val output = tool?.call(query) ?: BookSearchTool.EXHAUSTED
                synchronized(lock) { toolOutputs.add(output) }
                query to output
            }
            for ((emitted, partial) in turn.partials.withIndex()) {
                currentCoroutineContext().ensureActive()
                emit(partial)
                if (turn.holdsAfterPartials == emitted + 1) hold()
            }
            if (turn.partials.isEmpty() && turn.holdsAfterPartials != null) hold()
            turn.failure?.let { throw it }
            // A finished turn is proposed to the conversation, as a wire does;
            // the engine keeps it or drops it.
            options.thread?.let { thread ->
                val history = thread.decoded.toMutableList()
                history += message("user", prompt)
                if (search != null) {
                    history += message("assistant", "searchBook: ${search.first}")
                    history += message("tool", search.second)
                }
                history += message("assistant", turn.partials.lastOrNull() ?: "")
                thread.propose(history, turn.reportedTokens)
            }
        } finally {
            synchronized(lock) { inFlight -= 1 }
        }
    }

    private fun message(role: String, content: String): JsonObject = buildJsonObject {
        put("role", role)
        put("content", content)
    }

    override suspend fun tokenCount(text: String): Int = ceil(text.graphemeCount().toDouble() / charactersPerToken).toInt()

    override suspend fun prewarm() {
        synchronized(lock) { prewarms += 1 }
    }

    override fun supportsLanguage(bcp47: String?): Boolean {
        val supported = supportedLanguages ?: return true
        if (bcp47.isNullOrEmpty()) return true
        return bcp47.graphemePrefix(2).lowercasedSwift() in supported
    }

    // The gate

    private val holders = ArrayList<CompletableDeferred<Unit>>()
    private var holdingStarted = CompletableDeferred<Unit>()
    private var isHolding = false

    private suspend fun hold() {
        val gate = CompletableDeferred<Unit>()
        synchronized(lock) {
            isHolding = true
            holders.add(gate)
            holdingStarted.complete(Unit)
        }
        try {
            gate.await()
        } finally {
            synchronized(lock) {
                holders.remove(gate)
                if (holders.isEmpty()) isHolding = false
            }
        }
    }

    /**
     * Suspends the caller until the scripted stream has actually stopped at
     * its hold — the point at which a test knows the engine is mid-answer and
     * can cancel it, or ask a second question, without racing anything.
     */
    suspend fun waitUntilHolding() {
        val signal = synchronized(lock) { if (isHolding) null else holdingStarted } ?: return
        signal.await()
    }

    /** Lets a held stream finish. */
    fun release() {
        synchronized(lock) {
            isHolding = false
            for (holder in holders) holder.complete(Unit)
            holders.clear()
            holdingStarted = CompletableDeferred()
        }
    }
}
