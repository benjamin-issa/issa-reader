package com.benjaminissa.issareader.app.ask

import com.benjaminissa.issareader.app.TestTokens
import com.benjaminissa.issareader.app.ask.AskHarness.Companion.boundary
import com.benjaminissa.issareader.app.ask.AskHarness.Companion.source
import com.benjaminissa.issareader.ask.AskAnswerer
import com.benjaminissa.issareader.ask.AskFailure
import com.benjaminissa.issareader.ask.ProviderKind
import com.benjaminissa.issareader.ask.ProviderModel
import com.benjaminissa.issareader.ask.ScriptedAnswerModel
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Follow-up questions, as the coordinator holds them: Swift's
 * `AskFollowUpCoordinatorTests`, with Android's own on the cancel and discard
 * split and on the per-book cache keys (the R8 purge: Swift's sign-out did not
 * clear them).
 *
 * Each test makes its provider a provider's wire (`runsItsOwnToolLoop`) itself,
 * rather than [AskHarness] doing it for every suite: a harness provider that
 * ran its own tool loop would be offered the book's search, and every other
 * suite's expectations would change.
 */
class AskFollowUpCoordinatorTest {
    private val gpt = ProviderModel(id = "gpt-6.2-sol", displayName = "GPT-6.2 Sol", contextSize = 1_050_000, supportsEffort = true)
    private val claude = ProviderModel(id = "claude-test", displayName = "Claude Test", contextSize = 200_000, supportsEffort = true)

    /** A provider that keeps a conversation, answering [turns] in order. */
    private fun conversing(vararg turns: ScriptedAnswerModel.Turn) =
        ScriptedAnswerModel(turns.toList(), contextSize = 200_000, runsItsOwnToolLoop = true)

    private fun harness(
        openAi: ScriptedAnswerModel = conversing(ScriptedAnswerModel.Turn.answer("Alice followed a white rabbit.\nSources: 1")),
        anthropic: ScriptedAnswerModel = conversing(ScriptedAnswerModel.Turn.answer("Alice followed a white rabbit.\nSources: 1")),
    ): AskHarness {
        val device = ScriptedAnswerModel()
        return AskHarness(
            model = device,
            platform = CountingPlatform(model = device),
            keyStore = TestTokens(),
            providers = mapOf(ProviderKind.OPENAI to openAi, ProviderKind.ANTHROPIC to anthropic),
        )
    }

    private fun AskHarness.register(kind: ProviderKind) {
        val (key, model) = if (kind == ProviderKind.OPENAI) "sk-test-1" to gpt else "sk-ant-test-1" to claude
        assertTrue(coordinator.registerKey(kind, key, model))
    }

    private suspend fun AskHarness.ask(answerer: AskAnswerer, uuid: String = "alice-uuid", question: String = "What did Alice follow?"): AskJob {
        val job = coordinator.ask(question, source(uuid), boundary(), answerer)!!
        job.task?.join()
        return job
    }

    private suspend fun AskHarness.followUp(question: String, uuid: String = "alice-uuid"): AskJob? {
        val job = coordinator.followUp(question, uuid) ?: return null
        job.task?.join()
        return job
    }

    /** The conversation key the provider was last sent, as its thread's id. */
    private fun AskHarness.lastThreadId(kind: ProviderKind = ProviderKind.OPENAI): String =
        providers.getValue(kind).received.last().options.thread!!.id

    // Swift's suite

    @Test
    fun `a provider follow-up keeps the locked boundary and gathers the earlier exchanges`() = harness(
        openAi = conversing(
            ScriptedAnswerModel.Turn.answer("Alice followed a white rabbit.\nSources: 1"),
            ScriptedAnswerModel.Turn.answer("She fell down the rabbit-hole.\nSources: 1"),
        ),
    ).use { harness ->
        harness.run {
            register(ProviderKind.OPENAI)
            val first = ask(AskAnswerer.OPENAI)
            assertTrue("${first.state}", first.canFollowUp)
            assertTrue(first.earlier.isEmpty())

            val second = followUp("What happened next?")!!
            assertEquals(first.boundary, second.boundary)
            assertEquals(1, second.earlier.size)
            assertEquals("What did Alice follow?", second.earlier[0].question)
            assertTrue(second.canFollowUp)
            assertEquals(1, built.size)
            // The same engine, so the same conversation: not rebuilt by the follow-up.
            assertSame(first.engine, second.engine)
            val received = providers.getValue(ProviderKind.OPENAI).received
            assertEquals(2, received.size)
            assertSame(received[0].options.thread, received[1].options.thread)
        }
    }

    @Test
    fun `cancelling a working follow-up brings back the answered exchange before it`() {
        val scripted = conversing(
            ScriptedAnswerModel.Turn.answer("Alice followed a white rabbit.\nSources: 1"),
            ScriptedAnswerModel.Turn(partials = listOf("Partial answer…"), holdsAfterPartials = 1),
        )
        harness(openAi = scripted).use { harness ->
            harness.run {
                register(ProviderKind.OPENAI)
                ask(AskAnswerer.OPENAI)
                val second = coordinator.followUp("Why?", "alice-uuid")!!
                scripted.waitUntilHolding()
                coordinator.cancel("alice-uuid")
                second.task?.join()

                val restored = coordinator.job("alice-uuid")!!
                assertEquals("What did Alice follow?", restored.question)
                assertTrue(restored.earlier.isEmpty())
                assertTrue(restored.state.isAnswered)
                assertTrue(restored.canFollowUp)
                assertEquals("GPT-6.2 Sol", restored.providerModelName)
            }
        }
    }

    @Test
    fun `Gemini Nano's answers stay single-turn, and closing the sheet clears a provider's conversation`() = harness().use { harness ->
        harness.run {
            register(ProviderKind.OPENAI)
            val deviceJob = ask(AskAnswerer.DEVICE)
            assertTrue(deviceJob.state.isAnswered)
            assertFalse(deviceJob.canFollowUp)
            assertNull(deviceJob.engine)
            assertNull(coordinator.followUp("Why?", "alice-uuid"))

            val providerJob = ask(AskAnswerer.OPENAI)
            assertTrue(providerJob.canFollowUp)

            coordinator.sheetDismissed("alice-uuid")
            assertNull(coordinator.job("alice-uuid"))
            assertNull(coordinator.followUp("Why?", "alice-uuid"))
        }
    }

    @Test
    fun `a provider conversation takes up to 20 follow-ups and stops cleanly at the limit`() = harness().use { harness ->
        harness.run {
            register(ProviderKind.OPENAI)
            var current = ask(AskAnswerer.OPENAI)
            assertTrue(current.canFollowUp)
            for (step in 1..AskJob.FOLLOW_UP_LIMIT) {
                current = followUp("Follow-up number $step?")!!
                if (step < AskJob.FOLLOW_UP_LIMIT) {
                    assertTrue("step $step", current.canFollowUp)
                    assertFalse(current.reachedFollowUpLimit)
                }
            }
            assertEquals(20, AskJob.FOLLOW_UP_LIMIT)
            assertEquals(20, current.earlier.size)
            assertFalse(current.canFollowUp)
            assertTrue(current.reachedFollowUpLimit)
            assertFalse(current.isConversationFull)
            assertNull(coordinator.followUp("Turn 22?", "alice-uuid"))
            assertEquals(1, built.size)
        }
    }

    @Test
    fun `a follow-up that fills the window keeps the earlier turns, and a fresh chat can start`() = harness(
        openAi = conversing(
            ScriptedAnswerModel.Turn.answer("Alice followed a white rabbit.\nSources: 1"),
            ScriptedAnswerModel.Turn(failure = AskFailure.TooMuchContext),
            ScriptedAnswerModel.Turn.answer("In a fresh chat, she fell down the rabbit-hole.\nSources: 1"),
        ),
    ).use { harness ->
        harness.run {
            register(ProviderKind.OPENAI)
            ask(AskAnswerer.OPENAI)
            val full = followUp("What happened next?")!!
            assertTrue(full.isConversationFull)
            assertFalse(full.canFollowUp)
            assertEquals(1, full.earlier.size)
            assertEquals("What did Alice follow?", full.earlier[0].question)
            assertEquals("What happened next?", full.question)
            assertNull(coordinator.followUp("Still trying?", "alice-uuid"))

            // "Ask in a new chat": a clean conversation with the same question.
            val fresh = ask(full.answerer, question = full.question)
            assertTrue(fresh.earlier.isEmpty())
            assertTrue("${fresh.state}", fresh.state.isAnswered)
            assertFalse(fresh.isConversationFull)
            assertTrue(fresh.canFollowUp)
            assertNotEquals(fresh.engine, full.engine)
        }
    }

    // Android's own: cancel and discard

    @Test
    fun `cancelling a first question forgets it, and discarding a conversation forgets all of it`() {
        val scripted = conversing(
            ScriptedAnswerModel.Turn(partials = listOf("Partial…"), holdsAfterPartials = 1),
            ScriptedAnswerModel.Turn.answer("Alice followed a white rabbit.\nSources: 1"),
            ScriptedAnswerModel.Turn.answer("She fell down the rabbit-hole.\nSources: 1"),
        )
        harness(openAi = scripted).use { harness ->
            harness.run {
                register(ProviderKind.OPENAI)
                val first = coordinator.ask("What did Alice follow?", source(), boundary(), AskAnswerer.OPENAI)!!
                scripted.waitUntilHolding()
                coordinator.cancel("alice-uuid")
                first.task?.join()
                assertNull("a first question has nothing before it to restore", coordinator.job("alice-uuid"))

                ask(AskAnswerer.OPENAI)
                assertNotNull(followUp("What happened next?"))
                coordinator.discard("alice-uuid")
                assertNull(coordinator.job("alice-uuid"))
                assertNull(coordinator.followUp("And then?", "alice-uuid"))
            }
        }
    }

    // The per-book cache keys (R8)

    @Test
    fun `one book's sheets share a cache key, and another book has its own`() = harness().use { harness ->
        harness.run {
            register(ProviderKind.OPENAI)
            ask(AskAnswerer.OPENAI)
            val first = lastThreadId()
            coordinator.discard("alice-uuid")
            ask(AskAnswerer.OPENAI)
            assertEquals("a second sheet on the same book reuses the cache", first, lastThreadId())
            ask(AskAnswerer.OPENAI, uuid = "other-uuid")
            assertNotEquals(first, lastThreadId())
        }
    }

    @Test
    fun `removing a key discards its conversations and every book's cache key`() = harness().use { harness ->
        harness.run {
            register(ProviderKind.OPENAI)
            register(ProviderKind.ANTHROPIC)
            ask(AskAnswerer.OPENAI)
            ask(AskAnswerer.ANTHROPIC, uuid = "other-uuid")
            val before = lastThreadId()
            val anthropicBefore = lastThreadId(ProviderKind.ANTHROPIC)

            coordinator.removeKey(ProviderKind.OPENAI)
            assertNull("the removed key's conversation is gone", coordinator.job("alice-uuid"))
            assertNotNull("another provider's is not", coordinator.job("other-uuid"))

            register(ProviderKind.OPENAI)
            ask(AskAnswerer.OPENAI)
            assertNotEquals(before, lastThreadId())
            coordinator.discard("other-uuid")
            ask(AskAnswerer.ANTHROPIC, uuid = "other-uuid")
            assertNotEquals(anthropicBefore, lastThreadId(ProviderKind.ANTHROPIC))
        }
    }

    @Test
    fun `a book whose download goes loses its conversation and its cache key`() = harness().use { harness ->
        harness.run {
            register(ProviderKind.OPENAI)
            ask(AskAnswerer.OPENAI, uuid = "other-uuid")
            val other = lastThreadId()
            ask(AskAnswerer.OPENAI)
            val alice = lastThreadId()

            coordinator.remove("alice-uuid")
            assertNull(coordinator.job("alice-uuid"))
            ask(AskAnswerer.OPENAI)
            assertNotEquals(alice, lastThreadId())
            coordinator.discard("other-uuid")
            ask(AskAnswerer.OPENAI, uuid = "other-uuid")
            assertEquals("another book's key is untouched", other, lastThreadId())
        }
    }

    /** A kept book's answer stays, but its conversation ends: the next question carries no old key. */
    @Test
    fun `signing out ends a kept book's conversation and keeps its answer on screen`() = harness().use { harness ->
        harness.run {
            register(ProviderKind.OPENAI)
            val kept = ask(AskAnswerer.OPENAI, uuid = "device-book")
            assertTrue(kept.canFollowUp)

            coordinator.purgeAll(keeping = setOf("device-book"))
            val after = coordinator.job("device-book")!!
            assertSame(kept, after)
            assertTrue("the answer stays", after.state.isAnswered)
            assertNull("its conversation is over", after.engine)
            assertFalse(after.canFollowUp)
            assertNull(coordinator.followUp("And then?", "device-book"))
        }
    }

    @Test
    fun `signing out discards the account's conversations and clears every cache key`() = harness().use { harness ->
        harness.run {
            register(ProviderKind.OPENAI)
            ask(AskAnswerer.OPENAI)
            val alice = lastThreadId()
            ask(AskAnswerer.OPENAI, uuid = "device-book")
            val kept = lastThreadId()

            centre.post(setOf("device-book"))
            assertNull("the account's conversation is gone", coordinator.job("alice-uuid"))
            assertNotNull("a book of the device's own keeps its job", coordinator.job("device-book"))

            ask(AskAnswerer.OPENAI)
            assertNotEquals("the next question after a sign-out gets a new key", alice, lastThreadId())
            coordinator.discard("device-book")
            ask(AskAnswerer.OPENAI, uuid = "device-book")
            assertNotEquals("a kept book's next new question gets a new key too", kept, lastThreadId())
        }
    }
}
