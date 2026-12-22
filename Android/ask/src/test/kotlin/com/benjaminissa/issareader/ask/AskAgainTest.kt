package com.benjaminissa.issareader.ask

import com.benjaminissa.issareader.core.diagnostics.IssaLog
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.IOException

/** [prompt] as [AskPromptBuilder.askingAgain] should have left it. */
internal fun withAskAgainNote(prompt: String, plain: Boolean): String {
    val note = "\n\n" + AskPromptBuilder.askAgainNote
    val cue = "\n\nAnswer:"
    return if (plain && prompt.endsWith(cue)) prompt.removeSuffix(cue) + note + cue else prompt + note
}

/**
 * The one more request an answer gets when the name check refuses it.
 *
 * Two promises, and every test here is about one of them. The second answer is
 * held to exactly the test the first was, so nothing unmet reaches the reader
 * by being said twice. And the reader is never worse off for it: whatever goes
 * wrong with the second request, they are told what they would have been told
 * after the first.
 *
 * The same cases as Swift's `AskAgainTests`.
 */
class AskAgainTest {
    private companion object {
        const val QUESTION = "What did Alice follow down the hole?"

        /** The Cheshire Cat is in Chapter VI; every boundary here is Chapter I unless a test says otherwise. */
        const val SPOILER = "Alice followed a white rabbit down the hole. She was later guided by the Cheshire Cat.\nSources: 1"
        const val SAFE = "Alice followed a white rabbit into a large hole under the hedge.\nSources: 1"
        const val SAFE_PROSE = "Alice followed a white rabbit into a large hole under the hedge."
    }

    private fun says(text: String) = ScriptedAnswerModel.Turn.answer(text)

    private fun fails(failure: Throwable, vararg partials: String) =
        ScriptedAnswerModel.Turn(partials = partials.toList(), failure = failure)

    private fun prepared(block: suspend CoroutineScope.(Prepared) -> Unit): Unit = runBlocking(Dispatchers.Default) {
        val prepared = AskFixture.preparedStore()
        try {
            // Every wait in here is for something the engine does; a minute
            // without it is a failure and not a slow machine.
            withTimeout(60_000) { block(prepared) }
        } finally {
            AskFixture.remove(prepared.directory)
        }
    }

    /** One question, the turns the model was scripted with, and everything that came of it. */
    private data class Run(val events: List<AskEvent>, val failure: Throwable?, val calls: List<ScriptedAnswerModel.Received>) {
        val answered: AskAnswer? get() = answer(events)
    }

    private fun run(
        vararg turns: ScriptedAnswerModel.Turn,
        question: String = QUESTION,
        profile: AskProfile = AskProfile.DEVICE,
        asksAgain: Boolean = AskEngine.asksAgainAfterNameCheck,
        contextSize: Int = 4_096,
    ): Run {
        lateinit var ran: Run
        prepared { (store, source) ->
            val model = ScriptedAnswerModel(turns.toList(), contextSize = contextSize)
            val engine = AskEngine(model, store, asksAgain = asksAgain, profile = profile)
            val (events, failure) = drain(engine.ask(question, source, AskFixture.endOf(AskFixture.Spine.chapterI)))
            ran = Run(events, failure, model.received)
        }
        return ran
    }

    /** The ordinary refusal, whole: the sentence, nothing cited, nothing shown. */
    private fun assertRefused(events: List<AskEvent>, failure: Throwable?, about: String = "") {
        assertNull(about, failure)
        val answer = answer(events) ?: error("no answer $about")
        assertTrue(about, answer.notYetRevealed)
        assertEquals(about, AskAnswerParser.notYetSentinel, answer.text)
        assertTrue(about, answer.citations.isEmpty())
        assertTrue(about, answer.sources.isEmpty())
        assertEquals(about, AskAnswer.Origin.WITHHELD, answer.origin)
    }

    private fun assertRefused(run: Run, about: String = "") = assertRefused(run.events, run.failure, about)

    // What the second answer decides

    @Test
    fun `a refused answer is asked for once more, and a good second one is the answer`() {
        val run = run(says(SPOILER), says(SAFE))
        assertNull(run.failure)
        assertEquals(2, run.calls.size)
        val answer = run.answered!!
        assertFalse(answer.notYetRevealed)
        assertEquals(SAFE_PROSE, answer.text)
        assertEquals(AskAnswer.Origin.MODEL, answer.origin)
        assertEquals("with the excerpt the second answer cited", listOf(1), answer.sources.map { it.ordinal })
        assertEquals(1, run.events.count { it is AskEvent.Answered })
    }

    @Test
    fun `a second refusal stands, and there is no third request`() {
        val run = run(
            says(SPOILER),
            says("Alice followed the rabbit, and will play croquet with the Duchess.\nSources: 1"),
            says(SAFE),
        )
        assertEquals(2, run.calls.size)
        assertRefused(run)
    }

    @Test
    fun `a second answer that says not yet is the answer`() {
        val run = run(says(SPOILER), says("The story hasn't revealed that yet.\nSources: 1"))
        assertEquals(2, run.calls.size)
        assertRefused(run)
    }

    @Test
    fun `neither attempt ever draws a name the reader has not met`() {
        fun everyPrefix(text: String) =
            ScriptedAnswerModel.Turn(partials = (1..text.graphemeCount()).map { text.graphemePrefix(it) })
        val run = run(
            everyPrefix(SPOILER),
            everyPrefix("Alice followed the rabbit, and will play croquet with the Duchess.\nSources: 1"),
        )
        assertEquals(2, run.calls.size)
        val drawn = partials(run.events)
        assertTrue("the first was drawn as it came", drawn.any { it.startsWith("Alice followed a white") })
        assertTrue("and so was the second", drawn.any { it.startsWith("Alice followed the rabbit") })
        for (unmet in listOf("Ch", "Du")) {
            assertFalse(unmet, drawn.any { partial -> partial.split(" ").any { it.startsWith(unmet) } })
        }
        assertRefused(run)
    }

    // What the reader sees meanwhile

    @Test
    fun `the words of the first answer are taken back, and the sheet is thinking again`() {
        val events = run(says(SPOILER), says(SAFE)).events
        val cleared = events.indexOf(AskEvent.Partial(""))
        assertTrue("nothing was taken back", cleared >= 0)
        assertEquals(thinking, events[cleared + 1])
        assertEquals(1, events.count { it == AskEvent.Partial("") })
        assertEquals(2, events.count { it == thinking })

        val before = events.take(cleared)
        val after = events.drop(cleared + 1)
        assertTrue("or there was nothing to take back", partials(before).isNotEmpty())
        assertFalse(before.any { it is AskEvent.Answered })
        // Then the second answer, drawn like any other.
        assertTrue(answering in after)
        assertTrue(partials(after).isNotEmpty())
        assertTrue(partials(after).all { it.isNotEmpty() && SAFE_PROSE.startsWith(it) })
    }

    // Only the name check asks again

    @Test
    fun `an answer the check passes, and one that says not yet, are asked for once`() {
        for ((scripted, isNotYet) in listOf(
            SAFE to false,
            "The story hasn't revealed that yet." to true,
            "The story hasn't revealed that yet.\nSources: 1, 2" to true,
        )) {
            val run = run(says(scripted), says("Never asked for."))
            assertNull(scripted, run.failure)
            assertEquals(scripted, 1, run.calls.size)
            assertEquals(scripted, isNotYet, run.answered!!.notYetRevealed)
            assertFalse(scripted, AskEvent.Partial("") in run.events)
            assertEquals(scripted, 1, run.events.count { it == thinking })
        }
    }

    @Test
    fun `a first request that fails is a failure, asked once`() {
        val declined = run(fails(AskFailure.Declined), says(SAFE))
        assertEquals(AskFailure.Declined, declined.failure)
        assertNull(declined.answered)
        assertEquals(1, declined.calls.size)

        // Nothing but a footer: a failure too, and not the check's doing.
        val blank = run(ScriptedAnswerModel.Turn(partials = listOf("Sources: 1")), says(SAFE))
        assertEquals(AskFailure.Other(AskFailure.couldNotAnswer), blank.failure)
        assertEquals(1, blank.calls.size)
    }

    @Test
    fun `a question refused before the model is not asked at all`() {
        val run = run(says(SAFE), question = "Who is the Cheshire Cat?")
        assertTrue(run.calls.isEmpty())
        assertRefused(run)
    }

    @Test
    fun `with the switch off, a refused answer is refused at once`() {
        assertTrue("what ships", AskEngine.asksAgainAfterNameCheck)
        val run = run(says(SPOILER), says(SAFE), asksAgain = false)
        assertEquals(1, run.calls.size)
        assertFalse(AskEvent.Partial("") in run.events)
        assertRefused(run)
    }

    // What is sent the second time

    @Test
    fun `the second request is the first with the note, whatever shape the prompt is`() {
        for ((profile, window, plain) in listOf(
            Triple(AskProfile.DEVICE, 4_096, true),
            Triple(AskProfile(name = "plain-reminder", reminder = "Two sentences at most."), 4_096, true),
            Triple(AskProfile.provider(ProviderKind.ANTHROPIC, AskProfile.ContextShape.PASSAGES), 200_000, false),
            Triple(AskProfile.provider(ProviderKind.OPENAI, AskProfile.ContextShape.PASSAGES), 200_000, false),
            Triple(AskProfile.provider(ProviderKind.OPENAI_COMPATIBLE, AskProfile.ContextShape.PASSAGES), 200_000, false),
        )) {
            val run = run(says(SPOILER), says(SAFE), profile = profile, contextSize = window)
            assertEquals(profile.name, 2, run.calls.size)
            val (first, second) = run.calls
            assertEquals(profile.name, withAskAgainNote(first.prompt, plain), second.prompt)
            assertNotEquals(profile.name, first.prompt, second.prompt)
            assertFalse(profile.name, first.prompt.contains(AskPromptBuilder.askAgainNote))
            assertEquals(profile.name, first.instructions, second.instructions)
            assertEquals(profile.name, first.options, second.options)
            assertEquals(profile.name, first.toolNames, second.toolNames)
            // Never told which word it was.
            assertFalse(profile.name, second.prompt.contains("cheshire", ignoreCase = true))
            assertEquals(profile.name, SAFE_PROSE, run.answered!!.text)
        }
    }

    @Test
    fun `a prompt that had to shrink is asked again at the size that fitted`() {
        val run = run(fails(AskFailure.TooMuchContext), says(SPOILER), says(SAFE))
        assertEquals(3, run.calls.size)
        assertTrue(run.calls[1].prompt.length < run.calls[0].prompt.length)
        assertEquals(withAskAgainNote(run.calls[1].prompt, plain = true), run.calls[2].prompt)
        assertEquals(SAFE_PROSE, run.answered!!.text)
    }

    /**
     * A window the instructions and the answer fill by themselves, so even one
     * excerpt was over it. The note would only push the prompt further past
     * the end, and an excerpt dropped to make room would be a different
     * question.
     */
    @Test
    fun `with no room for the note, nothing is trimmed and nothing is asked again`() {
        val run = run(says(SPOILER), says(SAFE), contextSize = 600)
        assertEquals(1, run.calls.size)
        assertTrue("one excerpt is sent whatever the window", run.calls.single().prompt.contains("[1] (Section"))
        assertFalse(AskEvent.Partial("") in run.events)
        assertRefused(run)
    }

    // When the second request fails

    /**
     * Every way a model says it did not answer, and a few it never says. The
     * reader asked one question, and the first answer already settled it.
     */
    @Test
    fun `a second request that fails, however it fails, leaves the refusal`() = prepared { (store, source) ->
        val boundary = AskFixture.endOf(AskFixture.Spine.chapterI)
        for (failure in listOf(
            AskFailure.Declined, AskFailure.Busy, AskFailure.ModelDownloading, AskFailure.UnsupportedLanguage,
            AskFailure.TooMuchContext, AskFailure.TimedOut, AskFailure.Unavailable, AskFailure.IndexFailed,
            AskFailure.BackgroundExpired, AskFailure.QuotaExceeded, AskFailure.BackgroundBlocked,
            AskFailure.NeedsSystemUpdate, AskFailure.KeyRefused, AskFailure.OutOfCredit, AskFailure.RateLimited,
            AskFailure.ModelUnavailable, AskFailure.ProviderUnreachable, AskFailure.SignInExpired,
            AskFailure.PlanLimitReached, AskFailure.PlanRateLimited, AskFailure.PlanModelUnavailable,
            AskFailure.Other("Something else."), ScriptedAnswerModel.ScriptedError.Scripted, IOException("reset"),
            // From the model, with nobody having cancelled anything: not the
            // reader's, so not a question that quietly disappears.
            CancellationException("the model's own"),
        )) {
            // Some words first: a connection that drops mid-answer.
            val model = ScriptedAnswerModel(listOf(says(SPOILER), fails(failure, "Alice followed a white rabbit "), says(SAFE)))
            val turnstile = AskTurnstile()
            val engine = AskEngine(model, store, turnstile = turnstile)
            val (events, thrown) = drain(engine.ask(QUESTION, source, boundary))
            // Two, for `TooMuchContext` as well: the second request's overflow
            // is not the shrinking loop's to act on.
            assertEquals("$failure", 2, model.received.size)
            assertRefused(events, thrown, "$failure")
            assertTrue("$failure kept the turn", turnstile.ifFree {})
        }
    }

    @Test
    fun `a second answer with no prose in it leaves the refusal`() {
        val run = run(says(SPOILER), ScriptedAnswerModel.Turn(partials = listOf("Sources: 1")), says(SAFE))
        assertEquals(2, run.calls.size)
        assertRefused(run)
    }

    // Cancelling

    @Test
    fun `cancelling during the second request ends without an answer, and gives the turn back`() = prepared { (store, source) ->
        val model = ScriptedAnswerModel(
            listOf(says(SPOILER), ScriptedAnswerModel.Turn(partials = listOf("Alice fell down "), holdsAfterPartials = 1)),
        )
        val turnstile = AskTurnstile()
        val engine = AskEngine(model, store, turnstile = turnstile)
        val flow = engine.ask(QUESTION, source, AskFixture.endOf(AskFixture.Spine.chapterI))
        val seen = Collected()
        val consumer = launch { flow.collect { seen.append(it) } }
        model.waitUntilHolding()
        consumer.cancelAndJoin()

        // Waits for the turn, so this returns only once it has been given back.
        turnstile.withTurn {}
        assertNull(answer(seen.events))
        assertEquals(2, model.received.size)
    }

    /** A tool that stops the engine the second time it is made ready. */
    private class HoldingTool : AskTool {
        override val name = "searchBook"
        override val toolDescription = "Search the part of the book the reader has already read."
        override val callLimit = 2
        val held = CompletableDeferred<Unit>()
        private val opened = CompletableDeferred<Unit>()
        private var times = 0

        override suspend fun beginGeneration(numberingFrom: Int) {
            times += 1
            if (times == 2) {
                held.complete(Unit)
                opened.await()
            }
        }
    }

    @Test
    fun `cancelling between the two requests never sends the second`() = prepared { (store, source) ->
        val model = ScriptedAnswerModel(listOf(says(SPOILER), says(SAFE)))
        val turnstile = AskTurnstile()
        val tool = HoldingTool()
        val engine = AskEngine(model, store, tools = listOf(tool), turnstile = turnstile)
        val flow = engine.ask(QUESTION, source, AskFixture.endOf(AskFixture.Spine.chapterI))
        val seen = Collected()
        val consumer = launch { flow.collect { seen.append(it) } }
        // The first answer has been refused, and its tools are being given
        // their searches back: exactly between the two.
        tool.held.await()
        consumer.cancelAndJoin()

        turnstile.withTurn {}
        assertNull(answer(seen.events))
        assertEquals(1, model.received.size)
    }

    // One turn for both requests

    @Test
    fun `a question that is waiting does not get in between the two requests`() = prepared { (store, source) ->
        val model = ScriptedAnswerModel(
            listOf(
                ScriptedAnswerModel.Turn(partials = listOf(SPOILER), holdsAfterPartials = 1),
                says(SAFE),
                says("Alice landed on a heap of sticks.\nSources: 1"),
            ),
        )
        val turnstile = AskTurnstile()
        val first = AskEngine(model, store, turnstile = turnstile)
        val second = AskEngine(model, store, turnstile = turnstile)
        val boundary = AskFixture.endOf(AskFixture.Spine.chapterI)

        val firstTask = async { drain(first.ask(QUESTION, source, boundary)) }
        model.waitUntilHolding()
        val secondTask = async { drain(second.ask("Where did Alice land at the bottom?", source, boundary)) }
        while (turnstile.waiting == 0) delay(5)
        assertEquals("and has not reached the model", 1, model.received.size)
        model.release()

        assertEquals(SAFE_PROSE, answer(firstTask.await().events)!!.text)
        assertEquals("Alice landed on a heap of sticks.", answer(secondTask.await().events)!!.text)
        val calls = model.received
        assertEquals(3, calls.size)
        assertEquals(withAskAgainNote(calls[0].prompt, plain = true), calls[1].prompt)
        assertTrue(calls[2].prompt.contains("Where did Alice land at the bottom?"))
        assertEquals(1, model.peakConcurrency)
    }

    // The search

    /**
     * Searches until it is told there are no more, then gives its next answer,
     * citing the first excerpt it found.
     */
    private class SearchingModel(private val answers: List<String>) : AnswerModel {
        val searches = ArrayList<List<String>>()
        override val contextSize = 200_000
        override val runsItsOwnToolLoop = true
        override suspend fun tokenCount(text: String): Int = AskPromptBuilder.conservativeTokens(text)
        override suspend fun prewarm() {}

        override fun answer(instructions: String, prompt: String, tools: List<AskTool>, options: AskGenerationOptions): Flow<String> = flow {
            val found = ArrayList<String>()
            while (found.size < 10 && found.lastOrNull() != BookSearchTool.EXHAUSTED) found.add(tools.single().call("rabbit"))
            searches.add(found)
            val cited = found.first().substringAfter("[").substringBefore("]")
            emit(answers[minOf(searches.size, answers.size) - 1] + "\nSources: $cited")
        }
    }

    @Test
    fun `the second request has its searches back, numbered as the first's were`() = prepared { (store, source) ->
        val boundary = AskFixture.endOf(AskFixture.Spine.chapterI)
        for (shape in AskProfile.ContextShape.entries) {
            val model = SearchingModel(listOf("Alice followed a white rabbit and met the Cheshire Cat.", SAFE_PROSE))
            val engine = AskEngine.forQuestion(
                model, store, source.bookUuid, boundary,
                profile = AskProfile.provider(ProviderKind.OPENAI, shape = shape), epubPackage = source.epubPackage,
            )
            val (events, failure) = drain(engine.ask(QUESTION, source, boundary))
            assertNull("$shape", failure)
            assertEquals("$shape", 2, model.searches.size)
            val (first, second) = model.searches
            assertEquals("$shape: all of them, then the refusal", BookSearchTool.PROVIDER_CALLS + 1, first.size)
            assertTrue("$shape: ${first.first().take(12)}", first.first().startsWith("["))
            assertEquals("$shape", first, second)

            val answer = answer(events)!!
            assertEquals("$shape", SAFE_PROSE, answer.text)
            assertEquals("$shape", answer.citations, answer.sources.map { it.ordinal })
            assertEquals("$shape: an excerpt the second request's search found", 1, answer.sources.size)
        }
    }

    // Everything read

    /** A provider's window, and its own count of a long prompt. */
    private class CountingModel(vararg turns: ScriptedAnswerModel.Turn) : AnswerModel {
        val base = ScriptedAnswerModel(turns.toList(), contextSize = 5_000_000)
        var countsAsked = 0
        override val contextSize = 5_000_000

        /** High enough that Chapter I is over [AskEngine.COUNT_ABOVE]. */
        override val tokenScale = 100.0
        override val runsItsOwnToolLoop = true
        override suspend fun tokenCount(text: String): Int = AskPromptBuilder.conservativeTokens(text)
        override suspend fun prewarm() {}
        override suspend fun exactTokenCount(instructions: String, prompt: String, tools: List<AskTool>): Int {
            countsAsked += 1
            return AskPromptBuilder.conservativeTokens(prompt) * 100
        }

        override fun answer(instructions: String, prompt: String, tools: List<AskTool>, options: AskGenerationOptions): Flow<String> =
            base.answer(instructions, prompt, tools, options)
    }

    @Test
    fun `everything read is sent again as it was, without counting the book twice`() = prepared { (store, source) ->
        val boundary = AskFixture.endOf(AskFixture.Spine.chapterII)
        for ((last, isAnswered) in listOf(
            says(SAFE) to true,
            // An overflow the second time does not start the passages over.
            fails(AskFailure.TooMuchContext) to false,
        )) {
            val model = CountingModel(says(SPOILER), last)
            val engine = AskEngine.forQuestion(
                model, store, source.bookUuid, boundary,
                profile = AskProfile.provider(ProviderKind.ANTHROPIC, AskProfile.ContextShape.EVERYTHING_READ, ceiling = 5_000_000),
                epubPackage = source.epubPackage,
            )
            val (events, failure) = drain(engine.ask(QUESTION, source, boundary))
            assertNull(failure)
            assertEquals(!isAnswered, answer(events)!!.notYetRevealed)
            val calls = model.base.received
            assertEquals(2, calls.size)
            assertEquals(withAskAgainNote(calls[0].prompt, plain = false), calls[1].prompt)
            assertEquals(calls[0].options, calls[1].options)
            val prefix = calls[1].options.cacheablePrefix!!
            assertTrue(prefix > 0)
            assertEquals(calls[0].prompt.take(prefix), calls[1].prompt.take(prefix))
            assertEquals(1, model.countsAsked)
        }
    }

    // Follow-ups

    private fun providerEngine(model: AnswerModel, store: AskIndexStore, thread: AskThread) =
        AskEngine(model, store, profile = AskProfile.provider(ProviderKind.OPENAI, AskProfile.ContextShape.PASSAGES), thread = thread)

    @Test
    fun `a follow-up asked twice adds one turn to the conversation, the one the reader was shown`() = prepared { (store, source) ->
        val boundary = AskFixture.endOf(AskFixture.Spine.chapterI)
        val model = ScriptedAnswerModel(
            listOf(
                says("Alice followed the White Rabbit.\nSources: 1"),
                says("Later she meets the Cheshire Cat in the wood.\nSources: 1"),
                says("She found a little bottle marked for drinking.\nSources: 1"),
            ),
            contextSize = 200_000, runsItsOwnToolLoop = true,
        )
        val thread = AskThread()
        val engine = providerEngine(model, store, thread)
        drain(engine.ask("Who did Alice follow?", source, boundary))
        val (events, failure) = drain(engine.followUp("What happens to Alice next?"))
        assertNull(failure)
        assertEquals("She found a little bottle marked for drinking.", answer(events)!!.text)

        val calls = model.received
        assertEquals(3, calls.size)
        assertEquals(withAskAgainNote(calls[1].prompt, plain = false), calls[2].prompt)
        assertTrue(calls[2].options.thread === thread)
        // Question, answer, question, answer: the refused one is in neither.
        assertEquals(
            listOf(
                calls[0].prompt, "Alice followed the White Rabbit.\nSources: 1",
                calls[2].prompt, "She found a little bottle marked for drinking.\nSources: 1",
            ),
            thread.items!!.map { it.jsonObject.getValue("content").jsonPrimitive.content },
        )
        assertTrue(engine.canFollowUp)
    }

    /**
     * [ChatCompletionsWire] closes the conversation itself when a server says
     * the prompt did not fit, or reports fewer tokens than were sent — which
     * one that counts only what it had not cached does on a second, almost
     * identical request.
     */
    private class LatchingModel(turns: List<ScriptedAnswerModel.Turn>, private val latchingCall: Int) : AnswerModel {
        val base = ScriptedAnswerModel(turns, contextSize = 200_000, runsItsOwnToolLoop = true)
        private var calls = 0
        override val contextSize = 200_000
        override val runsItsOwnToolLoop = true
        override suspend fun tokenCount(text: String): Int = AskPromptBuilder.conservativeTokens(text)
        override suspend fun prewarm() {}
        override fun answer(instructions: String, prompt: String, tools: List<AskTool>, options: AskGenerationOptions): Flow<String> {
            calls += 1
            if (calls == latchingCall) options.thread?.markFull()
            return base.answer(instructions, prompt, tools, options)
        }
    }

    @Test
    fun `a second request that did not fit does not end the conversation`() = prepared { (store, source) ->
        val boundary = AskFixture.endOf(AskFixture.Spine.chapterI)
        val model = LatchingModel(
            listOf(
                says("Alice followed the White Rabbit.\nSources: 1"),
                says("Later she meets the Cheshire Cat in the wood.\nSources: 1"),
                fails(AskFailure.TooMuchContext),
                says("She drank from a little bottle.\nSources: 1"),
            ),
            latchingCall = 3,
        )
        val thread = AskThread()
        val engine = providerEngine(model, store, thread)
        drain(engine.ask("Who did Alice follow?", source, boundary))
        val kept = thread.items!!

        val (events, failure) = drain(engine.followUp("What happens to Alice next?"))
        assertRefused(events, failure)
        assertEquals(kept, thread.items)
        assertFalse(engine.isConversationFull)
        assertTrue(engine.canFollowUp)

        val next = drain(engine.followUp("What did Alice drink?")).events
        assertEquals("She drank from a little bottle.", answer(next)!!.text)
        assertEquals(4, model.base.received.size)
    }

    // The word itself

    /**
     * The words are invented here and written nowhere else, so finding one in
     * the log at all, from any test, is this answer's leak.
     */
    @Test
    fun `the refused word reaches no log line, no second prompt and no event`() {
        val name = "asked-again-log-check"
        fun mine() = IssaLog.export().lines().filter { it.contains("provider=$name") }
        val logged = mine().size
        val run = run(
            says("Alice followed a white rabbit, and Quillomere waits below with Vantrisk.\nSources: 1"),
            fails(AskFailure.ProviderUnreachable, "Alice followed Quillomere and"),
            profile = AskProfile(name = name),
        )
        assertRefused(run)
        assertEquals(2, run.calls.size)

        val lines = mine().drop(logged)
        assertEquals(2, lines.size)
        assertTrue(lines[0], lines[0].contains("ask asked again after the name check"))
        assertTrue(lines[0], lines[0].contains("attempt=2"))
        assertTrue("how many, and nothing about which: ${lines[0]}", lines[0].contains("unmet=2"))
        assertTrue(lines[1], lines[1].contains("ask second attempt failed"))
        for (word in listOf("quillomere", "vantrisk")) {
            assertFalse(IssaLog.export().contains(word, ignoreCase = true))
            assertFalse(run.calls[1].prompt.contains(word, ignoreCase = true))
            assertFalse(run.events.toString().contains(word, ignoreCase = true))
        }
    }

    // The note

    @Test
    fun `the note is the sentence both platforms send, and ends on the exact not-yet reply`() {
        assertEquals(
            "Answer only from the book text above, in its own words where you can. Leave out anything it does not state, and use a " +
                "name only if it is written there. If that leaves no answer, reply with exactly: The story hasn't revealed that yet.",
            AskPromptBuilder.askAgainNote,
        )
        assertTrue(AskPromptBuilder.askAgainNote.endsWith(AskAnswerParser.notYetSentinel))
    }

    @Test
    fun `the note goes before the plain style's cue, after everything else, and only where it fits`() {
        val note = AskPromptBuilder.askAgainNote
        fun built(prompt: String, spare: Int = 70) = AskPromptBuilder.Built(
            prompt = prompt, passages = emptyList(), promptTokens = 100, dropped = 0, cacheablePrefix = 12, spareTokens = spare,
        )
        val plain = "Excerpts:\n[1] (Section 1) One.\n\nQuestion: Who?\n\nAnswer:"
        val again = AskPromptBuilder.askingAgain(built(plain), 70, AskPromptBuilder.PromptStyle.PLAIN)!!
        assertEquals("Excerpts:\n[1] (Section 1) One.\n\nQuestion: Who?\n\n$note\n\nAnswer:", again.prompt)
        assertEquals(170, again.promptTokens)
        assertEquals(0, again.spareTokens)
        assertEquals(12, again.cacheablePrefix)

        val reminded = "Question: Who?\n\nTwo sentences."
        assertEquals("$reminded\n\n$note", AskPromptBuilder.askingAgain(built(reminded), 70, AskPromptBuilder.PromptStyle.PLAIN)!!.prompt)
        // A question that happens to end on the cue is still a question.
        val tagged = "<question>\nWhat did she\n\nAnswer:"
        for (style in listOf(AskPromptBuilder.PromptStyle.TAGGED, AskPromptBuilder.PromptStyle.SANDWICH)) {
            assertEquals("$tagged\n\n$note", AskPromptBuilder.askingAgain(built(tagged), 70, style)!!.prompt)
        }

        assertNull(AskPromptBuilder.askingAgain(built(plain, spare = 69), 70, AskPromptBuilder.PromptStyle.PLAIN))
    }

    @Test
    fun `a packed prompt knows what the window has left, and the note fits what the builder keeps back`() = runBlocking {
        val passages = (0 until 40).map { ordinal ->
            val text = (0 until 60).joinToString(" ") { "word${ordinal}x$it" }
            Passage(spineIndex = 2, ordinal = ordinal, start = ordinal * 1_000, end = ordinal * 1_000 + text.length, words = 60, text = text)
        }
        val ranked = passages.mapIndexed { index, passage ->
            PassageRanker.Ranked(RetrievedPassage(passage, bm25 = -1.0, isTruncated = false), index)
        }
        val counter = AskPromptBuilder.TokenCounter { AskPromptBuilder.estimatedTokens(it) }
        val built = AskPromptBuilder.build("Who?", ranked, contextSize = 3_000, hasTool = false, tokenCount = counter)
        assertTrue("or the window was never the limit", built.dropped > 0)
        assertEquals(
            3_000 - counter.count(AskPromptBuilder.instructions) - AskPromptBuilder.Budget.responseTokens - built.promptTokens,
            built.spareTokens,
        )
        assertTrue(built.spareTokens >= AskPromptBuilder.Budget.margin)

        val everything = AskPromptBuilder.buildEverythingRead(
            question = "Who?", passages = passages, ceiling = 1_000_000, contextSize = 3_000,
            instructions = AskPromptBuilder.instructions, responseTokens = 250, finishedBefore = 3, render = AskPromptBuilder.asStored,
        )
        assertTrue(everything.dropped > 0)
        assertEquals(
            3_000 - AskPromptBuilder.conservativeTokens(AskPromptBuilder.instructions) - 250 - everything.promptTokens,
            everything.spareTokens,
        )
        assertTrue(everything.spareTokens >= AskPromptBuilder.Budget.margin)
        // Whatever the tokeniser, up to Claude's one and a half to the estimate.
        assertTrue(AskPromptBuilder.conservativeTokens(AskPromptBuilder.askAgainNote) * 1.5 < AskPromptBuilder.Budget.margin)
    }
}
