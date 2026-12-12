package com.benjaminissa.issareader.app.ask

import com.benjaminissa.issareader.app.TestTokens
import com.benjaminissa.issareader.app.ask.AskHarness.Companion.boundary
import com.benjaminissa.issareader.app.ask.AskHarness.Companion.source
import com.benjaminissa.issareader.app.ui.ask.AskHighlightState
import com.benjaminissa.issareader.ask.AskAnswer
import com.benjaminissa.issareader.ask.AskAnswerer
import com.benjaminissa.issareader.ask.AskFailure
import com.benjaminissa.issareader.ask.AskHighlight
import com.benjaminissa.issareader.ask.AskPhase
import com.benjaminissa.issareader.ask.ProviderKind
import com.benjaminissa.issareader.ask.ProviderModel
import com.benjaminissa.issareader.ask.ReadingBoundary
import com.benjaminissa.issareader.ask.ScriptedAnswerModel
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNotSame
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Highlight-to-Ask as the coordinator and the jobs hold it: Swift's
 * `AskHighlightCoordinatorTests`, with Android's own for the held question's
 * re-asking (a path Swift does not have) and for the findings of the 11 Dec
 * review of PR #27 the port does not copy.
 */
class AskHighlightCoordinatorTest {
    private val gpt = ProviderModel(id = "gpt-6.2-sol", displayName = "GPT-6.2 Sol", contextSize = 1_050_000, supportsEffort = true)

    /** A provider that keeps a conversation, answering [turns] in order. */
    private fun conversing(vararg turns: ScriptedAnswerModel.Turn) =
        ScriptedAnswerModel(turns.toList(), contextSize = 200_000, runsItsOwnToolLoop = true)

    private fun harness(openAi: ScriptedAnswerModel): AskHarness {
        val device = ScriptedAnswerModel()
        return AskHarness(
            model = device,
            platform = CountingPlatform(model = device),
            keyStore = TestTokens(),
            providers = mapOf(ProviderKind.OPENAI to openAi, ProviderKind.ANTHROPIC to conversing()),
        )
    }

    private fun AskHarness.registerOpenAi() {
        assertTrue(coordinator.registerKey(ProviderKind.OPENAI, "sk-test-1", gpt))
    }

    /** "White Rabbit", where Chapter I prints it. */
    private val rabbit = AskHighlight("White Rabbit", spineIndex = 2, end = 1_200)

    // Swift's suite

    @Test
    fun `the highlight stays on turn 1, moves into the earlier turns on turn 2, and comes back on cancel`() {
        val scripted = conversing(
            ScriptedAnswerModel.Turn.answer("The White Rabbit rushed past Alice.\nSources: 1"),
            ScriptedAnswerModel.Turn(partials = listOf("Thinking…"), holdsAfterPartials = 1),
        )
        harness(scripted).use { harness ->
            harness.run {
                registerOpenAi()
                val first = assertNotNull(coordinator.ask("Who is this?", source(), boundary(), AskAnswerer.OPENAI, highlight = rabbit))
                first.task?.join()
                assertEquals(rabbit, first.highlight)
                assertTrue("${first.state}", first.canFollowUp)

                val second = assertNotNull(coordinator.followUp("Wait, who is Dinah?", "alice-uuid"))
                assertNull(second.highlight)
                assertEquals(1, second.earlier.size)
                assertEquals(rabbit, second.earlier[0].highlight)

                scripted.waitUntilHolding()
                coordinator.cancel("alice-uuid")
                second.task?.join()

                val restored = assertNotNull(coordinator.job("alice-uuid"))
                assertEquals(rabbit, restored.highlight)
                assertTrue(restored.earlier.isEmpty())
                assertTrue(restored.state.isAnswered)

                val received = scripted.received
                assertTrue(received[0].prompt.contains("<highlight>\nWhite Rabbit\n</highlight>"))
                assertFalse(received[1].prompt.contains("<highlight>"))
            }
        }
    }

    // Android's own: the held question

    /**
     * Gemini Nano refuses a generation for an app that is not on screen, and
     * the coordinator asks the held question again on return — with the
     * passage it was asked about, as well as its boundary.
     */
    @Test
    fun `a held question is asked again with its highlight`() = AskHarness(
        turns = listOf(
            ScriptedAnswerModel.Turn(failure = AskFailure.BackgroundBlocked),
            ScriptedAnswerModel.Turn.answer("A white rabbit with pink eyes.\nSources: 1"),
        ),
    ).use { harness ->
        harness.run {
            val held = assertNotNull(coordinator.ask("Who is this?", source(), boundary(), highlight = rabbit))
            coordinator.appDidEnterBackground()
            held.task?.join()
            assertTrue(held.isHeld)

            coordinator.appDidBecomeActive()
            val resumed = assertNotNull(coordinator.job("alice-uuid"))
            assertNotSame(held, resumed)
            assertEquals(rabbit, resumed.highlight)
            resumed.task?.join()
            assertTrue("${resumed.state}", resumed.state.isAnswered)
            assertEquals(2, model.received.size)
            assertTrue(model.received[1].prompt.contains("<highlight>\nWhite Rabbit\n</highlight>"))
        }
    }

    // Swift's bugs, not copied

    /**
     * Finding 7: "Try again" after going back to an earlier chapter resent
     * the later chapter's highlight, and the prompt carried text past the
     * reader's boundary. The coordinator keeps, and sends, only what the
     * boundary reaches.
     */
    @Test
    fun `a highlight past the boundary it is asked at is cut there, or dropped`() {
        val scripted = conversing(
            ScriptedAnswerModel.Turn.answer("Alice followed a white rabbit.\nSources: 1"),
            ScriptedAnswerModel.Turn.answer("Alice followed a white rabbit.\nSources: 1"),
        )
        harness(scripted).use { harness ->
            harness.run {
                registerOpenAi()
                // Asked from the end of Chapter I about a passage in Chapter V.
                val later = AskHighlight("Who are you?", spineIndex = 6, end = 900)
                val dropped = assertNotNull(coordinator.ask("Who is this?", source(), boundary(), AskAnswerer.OPENAI, highlight = later))
                dropped.task?.join()
                assertNull(dropped.highlight)
                assertFalse(scripted.received.last().prompt.contains("Who are you?"))

                // Its own chapter, running past the page the reader is back on.
                val atPage = ReadingBoundary(spineIndex = 2, charOffset = 1_000)
                val running = AskHighlight("The Rabbit ran", spineIndex = 2, end = 1_004)
                val cut = assertNotNull(coordinator.ask("Who is this?", source(), atPage, AskAnswerer.OPENAI, highlight = running))
                cut.task?.join()
                assertEquals(AskHighlight("The Rabbit", spineIndex = 2, end = 1_000), cut.highlight)
                assertTrue(scripted.received.last().prompt.contains("<highlight>\nThe Rabbit\n</highlight>"))
                assertFalse(scripted.received.last().prompt.contains("The Rabbit ran"))
            }
        }
    }

    /**
     * Finding 11: the sparkle, the voice launch and the keyboard take the
     * reader's selection over a question that failed out of sight, and leave
     * it only over an answer being worked out, held, or waiting.
     */
    @Test
    fun `the sparkle takes the selection over nothing and over a failure, and not over an answer`() {
        fun job(state: AskJob.State) = AskJob("alice-uuid", "Who is this?", boundary()).also { it.state = state }
        assertTrue(opensWithSelection(null))
        assertTrue(opensWithSelection(job(AskJob.State.Failed(AskFailure.Other("Couldn't reach OpenAI.")))))
        assertFalse(opensWithSelection(job(AskJob.State.Working(AskPhase.Thinking))))
        assertFalse(opensWithSelection(job(AskJob.State.Answered(AskAnswer("Alice.", citations = emptyList(), notYetRevealed = false)))))
        val held = job(AskJob.State.Failed(AskFailure.BackgroundBlocked)).also { it.isHeld = true }
        assertFalse("a held question is being prepared", opensWithSelection(held))
    }

    /**
     * Finding 10: cancelling a slow first question gives its passage back to
     * the field — not a follow-up's, which has none, and not over a passage
     * attached since.
     */
    @Test
    fun `a cancelled first question gives its highlight back`() {
        val working = AskJob("alice-uuid", "Who is this?", boundary(), highlight = rabbit)
        assertEquals(rabbit, AskHighlightState.restoredOnCancel(working, attached = null))
        val other = AskHighlight("Dinah", spineIndex = 2, end = 3_000)
        assertNull(AskHighlightState.restoredOnCancel(working, attached = other))
        val answered = AskJob("alice-uuid", "Who is this?", boundary(), highlight = rabbit).also {
            it.state = AskJob.State.Answered(AskAnswer("Alice.", citations = emptyList(), notYetRevealed = false))
        }
        assertNull("nothing is cancelled", AskHighlightState.restoredOnCancel(answered, attached = null))
        val followUp = AskJob(
            "alice-uuid", "And then?", boundary(),
            earlier = listOf(AskJob.Exchange("Who is this?", AskAnswer("Alice.", citations = emptyList(), notYetRevealed = false), rabbit)),
        )
        assertNull(AskHighlightState.restoredOnCancel(followUp, attached = null))
        assertNull(AskHighlightState.restoredOnCancel(null, attached = null))
    }
}
