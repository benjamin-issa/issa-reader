package com.benjaminissa.issareader.app.ask

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.benjaminissa.issareader.ask.AskAnswer
import com.benjaminissa.issareader.ask.AskAnswerer
import com.benjaminissa.issareader.ask.AskEngine
import com.benjaminissa.issareader.ask.AskFailure
import com.benjaminissa.issareader.ask.AskHighlight
import com.benjaminissa.issareader.ask.AskPhase
import com.benjaminissa.issareader.ask.AskScope
import com.benjaminissa.issareader.ask.BookSource
import com.benjaminissa.issareader.ask.ReadingBoundary
import kotlinx.coroutines.Job
import java.util.UUID

/**
 * One question about one book, and everything the sheet draws from it.
 *
 * It outlives the sheet on purpose. A first question about a long book on a
 * phone can take half a minute, and a reader who closes the sheet to carry on
 * reading — or leaves the app altogether — should come back to an answer
 * rather than to a blank field. So the job belongs to [AskCoordinator], which
 * lives above the reader, and the sheet is only a view of it.
 *
 * Observable (Compose snapshot state) and main-thread only, as the Swift class
 * is `@Observable @MainActor`.
 */
class AskJob(
    val bookUuid: String,
    val question: String,
    /**
     * The boundary the answer was actually bounded by, captured when the
     * question was asked. The footer names this and not wherever the reader
     * has turned to since.
     */
    val boundary: ReadingBoundary,
    /**
     * What the notification calls the book, when the answer finishes with
     * nobody looking at it.
     *
     * Carried by value beside the boundary and for the same reason: the job
     * outlives the reader screen, and `AppModel.readerDidClose` evicts the
     * `ReaderModel` this came from the moment the screen goes away.
     */
    val bookTitle: String? = null,
    /**
     * Where the question was sent: Gemini Nano, or a reader's own provider.
     * Never changed behind the reader's back — a provider that fails says why,
     * and the phone is asked only if the reader asks it.
     */
    val answerer: AskAnswerer = AskAnswerer.DEVICE,
    /** The exchanges already answered in this sheet, oldest first. */
    val earlier: List<Exchange> = emptyList(),
    /**
     * The engine that answered, kept only for a provider's conversation, so a
     * follow-up continues the same thread at the same locked boundary. Gone
     * the moment the job is discarded.
     */
    engine: AskEngine? = null,
    seriesScope: AskScope? = null,
    /**
     * The text the reader highlighted on the page and asked this about, as
     * far as the boundary reached: the first turn's alone. A follow-up has
     * none, and keeps the first turn's in [earlier].
     */
    val highlight: AskHighlight? = null,
) {
    /**
     * The series scope this conversation was asked in: captured by value with
     * the first question, then replaced by what the engine actually searched
     * once it has dropped any earlier volume it could not read — which may
     * leave no earlier volume at all, only the books to say were not
     * searched. Null for a question about one book, and for one Gemini Nano
     * answered.
     */
    var seriesScope: AskScope? by mutableStateOf(seriesScope)
        internal set

    /**
     * The footer under this job's answer: the earlier books searched (and any
     * that were not) for a series question, or [ReadingBoundary.footer] for a
     * question about one book. Derived, so it cannot say something the scope
     * does not.
     */
    val scopeFooter: String get() = seriesScope?.footer ?: boundary.footer

    /**
     * One earlier question and answer in this open sheet, kept in memory so
     * the sheet can draw the conversation above the turn in progress.
     */
    class Exchange(val question: String, val answer: AskAnswer, val highlight: AskHighlight? = null) {
        val id: String = UUID.randomUUID().toString()
    }

    /**
     * The next question of an open conversation, after [following]: its
     * locked boundary, series scope, answerer, provider details and engine,
     * with the previous exchange added to [earlier] when it was answered.
     */
    constructor(following: AskJob, question: String) : this(
        bookUuid = following.bookUuid,
        question = question,
        boundary = following.boundary,
        bookTitle = following.bookTitle,
        answerer = following.answerer,
        earlier = earlierThrough(following),
        engine = following.engine,
        seriesScope = following.seriesScope,
        highlight = null,
    ) {
        copyProviderMetadata(following)
    }

    /** See the constructor's `engine`. */
    var engine: AskEngine? = engine
        internal set

    /** The model a reader's own provider was asked with, for the pill to name. */
    var providerModelName: String? = null
        internal set

    /**
     * Whether the provider was asked through the reader's ChatGPT sign-in, not
     * with a key, for the pill to say so. As it was when the question was
     * sent: an answer on screen does not change its account when Settings does.
     */
    var providerUsesChatGptPlan: Boolean = false
        internal set

    /**
     * Where the job has got to. `Working` carries the phase so the sheet can
     * say "Reading what you've read…" rather than showing a bare spinner for
     * eight seconds.
     */
    sealed interface State {
        data class Working(val phase: AskPhase) : State
        data class Answered(val answer: AskAnswer) : State
        data class Failed(val failure: AskFailure) : State

        val isWorking: Boolean get() = this is Working
        val isAnswered: Boolean get() = this is Answered
    }

    var state: State by mutableStateOf(State.Working(AskPhase.Thinking))

    /** The answer so far, already stripped of a half-typed `Sources:` line. */
    var partial: String by mutableStateOf("")

    /**
     * Whether the reader has been promised a notification about this answer.
     *
     * Named for what it means rather than for the one thing that used to set
     * it. Closing the sheet on a running question is one way to stop watching
     * it; leaving the app altogether is the other.
     */
    var owesNotification: Boolean by mutableStateOf(false)

    /**
     * Whether this question is waiting for the app to come back to the
     * foreground — Android's own case, with no Swift counterpart.
     *
     * Gemini Nano answers only for the app on screen: AICore refuses a
     * generation from the background (`BACKGROUND_USE_BLOCKED`), even from a
     * foreground service. The index is the app's own and goes on building
     * behind the reader's back; the generation cannot. So a question that
     * reaches the model with the app away fails with
     * [AskFailure.BackgroundBlocked], whose sentence promises "Your question
     * will be answered when you come back" — and this is the flag that keeps
     * the promise: the coordinator asks it again when the app returns.
     */
    var isHeld: Boolean by mutableStateOf(false)
        internal set

    /**
     * Whether the job is still going to produce something without the reader
     * doing anything: working, or held for the foreground. What decides that
     * a closed sheet keeps the job, and that the sparkle pulses.
     */
    val isPending: Boolean get() = state.isWorking || isHeld

    /** The pipeline, so `cancel` has something to cancel. */
    var task: Job? = null
        internal set

    /** The file the question was asked of, kept so a held question can be asked again with no reader open. */
    internal var source: BookSource? = null

    /**
     * Whether this job is the automatic re-asking of a held one. A re-asked
     * question that is blocked again while the app is in front is held for
     * the next return rather than re-asked at once, so the two can never
     * chase each other.
     */
    internal var isResumption: Boolean = false

    /**
     * Whether this conversation can take another question right now: the
     * place it was asked is still offered, its engine takes follow-ups, and
     * the conversation has room and turns left. A failed follow-up can be
     * asked past — the failed question is simply not part of the
     * conversation — but not a full one.
     */
    fun canContinue(offered: List<AskAnswerer>): Boolean {
        if (answerer !in offered || engine?.canFollowUp != true) return false
        return when (val state = state) {
            is State.Working -> false
            is State.Answered -> canFollowUp
            is State.Failed ->
                !isConversationFull && state.failure != AskFailure.TooMuchContext && earlier.size <= FOLLOW_UP_LIMIT
        }
    }

    /**
     * The previous answered exchange, as a job again, for a working follow-up
     * that is cancelled: the conversation's locked boundary and provider kept,
     * so cancelling a slow second turn never wipes the first.
     */
    fun restoringLastExchange(): AskJob? {
        val last = earlier.lastOrNull() ?: return null
        val restored = AskJob(
            bookUuid = bookUuid,
            question = last.question,
            boundary = boundary,
            bookTitle = bookTitle,
            answerer = answerer,
            earlier = earlier.dropLast(1),
            engine = engine,
            seriesScope = seriesScope,
            highlight = last.highlight,
        )
        restored.copyProviderMetadata(this)
        restored.state = State.Answered(last.answer)
        return restored
    }

    private fun copyProviderMetadata(other: AskJob) {
        providerModelName = other.providerModelName
        providerUsesChatGptPlan = other.providerUsesChatGptPlan
        source = other.source
    }

    /** Whether the sheet should offer a follow-up under this answer. */
    val canFollowUp: Boolean
        get() = state.isAnswered && engine?.canFollowUp == true && earlier.size < FOLLOW_UP_LIMIT

    /**
     * Whether this conversation has reached the model's context limit and
     * stops cleanly rather than degrade.
     */
    val isConversationFull: Boolean
        get() {
            if (engine?.isConversationFull == true) return true
            val failed = state as? State.Failed
            return earlier.isNotEmpty() && failed?.failure == AskFailure.TooMuchContext
        }

    /** Whether this conversation has reached the sheet's follow-up limit before running out of context. */
    val reachedFollowUpLimit: Boolean
        get() = state.isAnswered && engine?.canFollowUp == true && earlier.size >= FOLLOW_UP_LIMIT

    /**
     * What the status line says while the answer is being worked out.
     *
     * Two sentences for four phases, because the reader does not care which
     * index is being built — they care whether the app is reading or thinking.
     */
    val phaseLine: String?
        get() {
            val working = state as? State.Working ?: return null
            return when (working.phase) {
                is AskPhase.PreparingIndex, AskPhase.Retrieving -> "Reading what you've read…"
                AskPhase.Thinking, AskPhase.Answering -> "Thinking…"
            }
        }

    companion object {
        /**
         * The most follow-ups in one open sheet before a fresh question is
         * offered: 20, or fewer when the model's window fills first, and never
         * a degraded answer.
         */
        const val FOLLOW_UP_LIMIT = 20

        /** [previous]'s exchanges, with its own added when it was answered. */
        private fun earlierThrough(previous: AskJob): List<Exchange> {
            val answered = previous.state as? State.Answered ?: return previous.earlier
            return previous.earlier + Exchange(previous.question, answered.answer, previous.highlight)
        }
    }
}
