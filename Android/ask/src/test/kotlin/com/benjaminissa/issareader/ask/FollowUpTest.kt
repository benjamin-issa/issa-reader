package com.benjaminissa.issareader.ask

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/**
 * Swift's `FollowUpTests` (1.10.0, PR #20): follow-up questions, the wires'
 * replay of a conversation, and the spoiler check's fixes that came with
 * them.
 */
class FollowUpTest {
    private val stub = StubProvider()

    @After
    fun tearDown() {
        stub.close()
    }

    private val gpt = ProviderModel(id = "gpt-test", displayName = "GPT Test", contextSize = 200_000, supportsEffort = true)
    private val claude = ProviderModel(id = "claude-test", displayName = "Claude Test", contextSize = 200_000, supportsEffort = true)

    private fun openAi(prompt: String, options: AskGenerationOptions, isOAuth: Boolean = false) = runBlocking {
        OpenAiWire.run(
            gpt, { if (isOAuth) "oauth-tok" else "sk-test" }, isOAuth, stub.client, stub.baseUrl, "Rules", prompt, emptyList(), options,
            emit = {},
        )
    }

    private fun anthropic(prompt: String, options: AskGenerationOptions) = runBlocking {
        AnthropicWire.run(claude, "sk-ant-test", stub.client, stub.baseUrl, "Rules", prompt, emptyList(), options, emit = {})
    }

    private fun failureOf(block: () -> Unit): Throwable? = try {
        block()
        null
    } catch (error: Throwable) {
        error
    }

    private fun obj(vararg pairs: Pair<String, Any>): JsonObject = buildJsonObject {
        for ((key, value) in pairs) {
            when (value) {
                is String -> put(key, value)
                is Int -> put(key, value)
                is JsonObject -> put(key, value)
                is kotlinx.serialization.json.JsonArray -> put(key, value)
                else -> error("unsupported $value")
            }
        }
    }

    private fun openAiMessage(id: String, text: String) = obj(
        "type" to "response.output_item.done",
        "item" to obj(
            "type" to "message", "id" to id, "role" to "assistant", "status" to "completed",
            "content" to buildJsonArray { add(obj("type" to "output_text", "text" to text)) },
        ),
    )

    // The engine, and the spoiler check on a follow-up

    private fun prepared(block: suspend CoroutineScope.(Prepared) -> Unit): Unit = runBlocking(Dispatchers.Default) {
        val prepared = AskFixture.preparedStore()
        try {
            block(prepared)
        } finally {
            AskFixture.remove(prepared.directory)
        }
    }

    private fun synthetic(chapters: List<List<String>>, block: suspend CoroutineScope.(AskFixture.Synthetic) -> Unit): Unit =
        runBlocking(Dispatchers.Default) {
            val synthetic = AskFixture.syntheticStore(chapters)
            try {
                block(synthetic)
            } finally {
                AskFixture.remove(synthetic.directory)
            }
        }

    /** A provider's model: a 200,000-token window, its own tool loop. */
    private fun providerModel(vararg turns: ScriptedAnswerModel.Turn) =
        ScriptedAnswerModel(turns = turns.toList(), contextSize = 200_000, runsItsOwnToolLoop = true)

    private fun conversation(model: ScriptedAnswerModel, store: AskIndexStore, thread: AskThread = AskThread()) =
        AskEngine(model, store, profile = AskProfile.provider(ProviderKind.OPENAI, shape = AskProfile.ContextShape.PASSAGES), thread = thread)

    @Test
    fun `a follow-up sends only unseen excerpts, numbered on from the last, and turn 1's citations still resolve`() = prepared { (store, source) ->
        val boundary = AskFixture.endOf(AskFixture.Spine.chapterII)
        val model = providerModel(
            ScriptedAnswerModel.Turn.answer("Alice fell down the rabbit-hole after the White Rabbit.\nSources: 1"),
            ScriptedAnswerModel.Turn.answer("The Mouse swam beside her in the pool of tears.\nSources: 1"),
        )
        val thread = AskThread()
        val engine = conversation(model, store, thread)

        val (events1, failure1) = drain(engine.ask("Why did Alice fall down the rabbit hole?", source, boundary))
        assertNull(failure1)
        assertFalse(answer(events1)!!.notYetRevealed)
        assertTrue(engine.canFollowUp)
        assertTrue(thread.hasHistory)

        val (events2, failure2) = drain(engine.followUp("Who swam with Alice in the pool of tears?"))
        assertNull(failure2)
        val answer2 = answer(events2)!!
        assertFalse(answer2.notYetRevealed)
        // Citation [1] from turn 1 still resolves on turn 2.
        assertEquals(listOf(1), answer2.citations)
        assertEquals(1, answer2.sources.size)

        val calls = model.received
        assertEquals(2, calls.size)
        // Turn 2 must not restart its numbering at 1.
        assertFalse(calls[1].prompt.contains("<doc id='1'"))
        assertTrue(calls[1].options.thread === thread)
    }

    @Test
    fun `an unmet name in a follow-up never reaches the model, and the thread's history stays as it was`() = prepared { (store, source) ->
        val boundary = AskFixture.endOf(AskFixture.Spine.chapterI)
        val model = providerModel(
            ScriptedAnswerModel.Turn.answer("Alice followed the White Rabbit.\nSources: 1"),
            ScriptedAnswerModel.Turn.answer("The Cheshire Cat grins.\nSources: 1"),
        )
        val thread = AskThread()
        val engine = conversation(model, store, thread)
        assertNull(drain(engine.ask("Who did Alice follow?", source, boundary)).failure)
        val afterTurn1 = thread.items
        assertNotNull(afterTurn1)

        val (events2, failure2) = drain(engine.followUp("who is the cheshire cat?"))
        assertNull(failure2)
        val answer2 = answer(events2)!!
        assertTrue(answer2.notYetRevealed)
        assertEquals(AskAnswer.Origin.WITHHELD, answer2.origin)
        assertEquals(1, model.received.size)
        assertEquals(afterTurn1, thread.items)
    }

    @Test
    fun `a follow-up answer withheld by vetting never enters the thread's history`() = prepared { (store, source) ->
        val boundary = AskFixture.endOf(AskFixture.Spine.chapterI)
        val model = providerModel(
            ScriptedAnswerModel.Turn.answer("Alice followed the White Rabbit.\nSources: 1"),
            // Names a character not yet met, on a follow-up whose own words are all met.
            ScriptedAnswerModel.Turn.answer("Later she meets the Cheshire Cat in the wood.\nSources: 1"),
        )
        val thread = AskThread()
        val engine = conversation(model, store, thread)
        assertNull(drain(engine.ask("Who did Alice follow?", source, boundary)).failure)
        val afterTurn1 = thread.items
        assertNotNull(afterTurn1)

        val (events2, failure2) = drain(engine.followUp("What happens to Alice next?"))
        assertNull(failure2)
        val answer2 = answer(events2)!!
        assertTrue(answer2.notYetRevealed)
        assertEquals(AskAnswer.Origin.WITHHELD, answer2.origin)
        // Vetting caught it; the history is turn 1's, unchanged.
        assertEquals(afterTurn1, thread.items)
    }

    /** H2, kept as the owner accepted it: a follow-up that matched nothing and names nobody goes to the model. */
    @Test
    fun `a follow-up with no matches and no unmet names goes ahead without an empty excerpts block`() = prepared { (store, source) ->
        val boundary = AskFixture.endOf(AskFixture.Spine.chapterI)
        val model = providerModel(
            ScriptedAnswerModel.Turn.answer("Alice followed the White Rabbit down the hole.\nSources: 1"),
            ScriptedAnswerModel.Turn.answer("She was curious about its pocket watch.\nSources: 1"),
        )
        val engine = conversation(model, store)
        assertNull(drain(engine.ask("What did Alice follow?", source, boundary)).failure)

        // Stop words only: no matches, nothing unmet.
        val (events2, failure2) = drain(engine.followUp("Why did she do that?"))
        assertNull(failure2)
        assertFalse(answer(events2)!!.notYetRevealed)
        val calls = model.received
        assertEquals(2, calls.size)
        assertFalse(calls[1].prompt.contains("<excerpts>"))
        assertTrue(calls[1].prompt.contains("Question: Why did she do that?"))
    }

    // Context-full handling: no quiet degradation

    @Test
    fun `a follow-up never shrinks its excerpts on too much context, and latches the thread full`() = prepared { (store, source) ->
        val boundary = AskFixture.endOf(AskFixture.Spine.chapterII)
        val model = providerModel(
            ScriptedAnswerModel.Turn.answer("Alice followed the White Rabbit down the hole.\nSources: 1"),
            ScriptedAnswerModel.Turn(failure = AskFailure.TooMuchContext),
            ScriptedAnswerModel.Turn.answer("Should never be reached."),
        )
        val thread = AskThread()
        val engine = conversation(model, store, thread)
        assertNull(drain(engine.ask("Why did Alice fall down the rabbit hole?", source, boundary)).failure)
        val afterTurn1 = thread.items
        assertNotNull(afterTurn1)
        assertTrue(engine.canFollowUp)
        assertFalse(engine.isConversationFull)

        assertEquals(AskFailure.TooMuchContext, drain(engine.followUp("Who swam with Alice in the pool of tears?")).failure)
        // One attempt on turn 2: no halving retries.
        assertEquals(2, model.received.size)
        assertTrue(engine.isConversationFull)
        assertFalse(engine.canFollowUp)
        assertEquals(afterTurn1, thread.items)

        // Any further follow-up stops before the model.
        assertEquals(AskFailure.TooMuchContext, drain(engine.followUp("What else happened?")).failure)
        assertEquals(2, model.received.size)
    }

    @Test
    fun `the preflight stops a follow-up before the model when its full excerpts do not fit`() {
        val filler = "The harbour bells rang softly across the fog-covered stone pier as sailors hauled ropes. ".repeat(18)
        val harbourChapter = (1..16).map { "Harbour log entry $it: the sailors noted the fog and tide. $filler" }
        val recentChapter = listOf("Mira met the watchmaker on the eastern hill at dawn.")
        synthetic(listOf(harbourChapter, recentChapter)) { (store, source, boundary) ->
            // The profile's 8,000 response tokens, the 256 margin, the 2,048
            // headroom: at 189,500 committed, turn 1 still leaves 2,244, so the
            // latch does not fire, but turn 2's unseen passages (up to the
            // 6,500-token ceiling of a change of topic) cannot fit, and the
            // preflight stops it with no call.
            val model = providerModel(
                ScriptedAnswerModel.Turn.answer("Mira met the watchmaker on the eastern hill.\nSources: 1", reportedTokens = 189_500),
                ScriptedAnswerModel.Turn.answer("Should never be called."),
            )
            val engine = conversation(model, store)
            assertNull(drain(engine.ask("Who did Mira meet on the hill?", source, boundary)).failure)
            assertFalse(engine.isConversationFull)
            assertTrue(engine.canFollowUp)

            val failure = drain(engine.followUp("Unrelated: what did the harbour log entries record about the tide and pier?")).failure
            assertEquals(AskFailure.TooMuchContext, failure)
            assertEquals(1, model.received.size)
            assertTrue(engine.isConversationFull)
            assertFalse(engine.canFollowUp)
        }
    }

    @Test
    fun `the thread latches full right after the last turn that fits`() = prepared { (store, source) ->
        val boundary = AskFixture.endOf(AskFixture.Spine.chapterI)
        // 190,000 + 8,000 + 256 + 2,048 = 200,304 > 200,000.
        val model = providerModel(ScriptedAnswerModel.Turn.answer("Alice followed the White Rabbit.\nSources: 1", reportedTokens = 190_000))
        val thread = AskThread()
        val engine = conversation(model, store, thread)
        val (events, failure) = drain(engine.ask("Who did Alice follow?", source, boundary))
        assertNull(failure)
        assertFalse(answer(events)!!.notYetRevealed)
        assertTrue(engine.isConversationFull)
        assertFalse(engine.canFollowUp)
        assertEquals(190_000, thread.committedTokens)
    }

    @Test
    fun `refused follow-ups near full roll back cleanly without locking the thread`() = prepared { (store, source) ->
        val boundary = AskFixture.endOf(AskFixture.Spine.chapterI)
        // 185,000 committed leaves room for another full turn.
        val model = providerModel(
            ScriptedAnswerModel.Turn.answer("Alice followed the White Rabbit.\nSources: 1", reportedTokens = 185_000),
            // The model's refusal: its proposal is dropped, and the thread does
            // not latch full even though its tokens would have.
            ScriptedAnswerModel.Turn.answer("The story hasn't revealed that yet.", reportedTokens = 199_000),
        )
        val thread = AskThread()
        val engine = conversation(model, store, thread)
        assertNull(drain(engine.ask("Who did Alice follow?", source, boundary)).failure)
        val afterTurn1 = thread.items
        assertNotNull(afterTurn1)
        assertFalse(engine.isConversationFull)
        assertEquals(185_000, thread.committedTokens)

        // 1. The question gate's refusal, near full, does not lock the thread.
        val (events2, failure2) = drain(engine.followUp("who is the cheshire cat?"))
        assertNull(failure2)
        assertTrue(answer(events2)!!.notYetRevealed)
        assertEquals(1, model.received.size)
        assertFalse(engine.isConversationFull)
        assertTrue(engine.canFollowUp)
        assertEquals(185_000, thread.committedTokens)

        // 2. The model's refusal drops what it proposed, and the thread stays open.
        val (events3, failure3) = drain(engine.followUp("Why did she do that?"))
        assertNull(failure3)
        assertTrue(answer(events3)!!.notYetRevealed)
        assertEquals(2, model.received.size)
        assertFalse(engine.isConversationFull)
        assertTrue(engine.canFollowUp)
        assertEquals(afterTurn1, thread.items)
        assertEquals(185_000, thread.committedTokens)
    }

    // Kinship seeding

    @Test
    fun `a kinship answer from the book seeds the conversation and carries into turn 2`() =
        synthetic(listOf(AskEngineTest.kinshipChapter)) { (store, source, boundary) ->
            val model = providerModel(
                ScriptedAnswerModel.Turn.answer("Dask trained Ryn to trust nobody and then left her alone.\nSources: 1"),
                ScriptedAnswerModel.Turn.answer("She had been raised on the streets of Ardmoor.\nSources: 1"),
            )
            val thread = AskThread()
            val engine = conversation(model, store, thread)

            val (events1, failure1) = drain(engine.ask("What is the name of Ryn's brother?", source, boundary))
            assertNull(failure1)
            val answer1 = answer(events1)!!
            assertEquals(AskAnswer.Origin.BOOK, answer1.origin)
            assertEquals("Ryn's brother is Dask.", answer1.text)
            assertTrue(model.received.isEmpty())
            assertTrue(engine.canFollowUp)
            assertTrue(thread.hasHistory)

            val (events2, failure2) = drain(engine.followUp("What did he teach her?"))
            assertNull(failure2)
            val answer2 = answer(events2)!!
            assertFalse(answer2.notYetRevealed)
            assertEquals(AskAnswer.Origin.MODEL, answer2.origin)
            assertEquals(listOf(1), answer2.citations)
            assertEquals(1, answer2.sources.size)
            val afterTurn2 = model.received
            assertEquals(1, afterTurn2.size)
            assertTrue(afterTurn2[0].prompt.contains("Earlier in this conversation:"))
            assertTrue(afterTurn2[0].prompt.contains("Ryn's brother is Dask."))
            assertTrue(afterTurn2[0].prompt.contains("<doc id='1'"))

            val (events3, failure3) = drain(engine.followUp("Where was she raised?"))
            assertNull(failure3)
            assertFalse(answer(events3)!!.notYetRevealed)
            val afterTurn3 = model.received
            assertEquals(2, afterTurn3.size)
            // Turn 3 continues from the wire's history, not the seeded preamble.
            assertFalse(afterTurn3[1].prompt.contains("Earlier in this conversation:"))
        }

    @Test
    fun `a single-turn engine without a thread stays stateless across asks`() = prepared { (store, source) ->
        val boundary = AskFixture.endOf(AskFixture.Spine.chapterII)
        val model = ScriptedAnswerModel(
            turns = listOf(
                ScriptedAnswerModel.Turn.answer("Alice followed the White Rabbit.\nSources: 1"),
                ScriptedAnswerModel.Turn.answer("The Mouse swam beside her.\nSources: 1"),
            ),
            contextSize = 32_000,
        )
        val engine = AskEngine(model, store, profile = AskProfile.DEVICE)
        assertNull(drain(engine.ask("Who did Alice follow?", source, boundary)).failure)
        assertNull(drain(engine.ask("Who swam with Alice?", source, boundary)).failure)
        assertFalse(engine.canFollowUp)
        val calls = model.received
        assertEquals(2, calls.size)
        // Both start afresh at excerpt 1.
        for (call in calls) assertTrue(call.prompt.contains("[1] ") || call.prompt.contains("index=\"1\"") || call.prompt.contains("id='1'"))
        assertNull(calls[1].options.thread)
    }

    @Test
    fun `a seeded kinship turn survives a refused turn 2 and carries into turn 3`() =
        synthetic(listOf(AskEngineTest.kinshipChapter)) { (store, source, boundary) ->
            val model = providerModel(ScriptedAnswerModel.Turn.answer("Dask trained Ryn to trust nobody.\nSources: 1"))
            val engine = conversation(model, store)
            val (events1, failure1) = drain(engine.ask("What is the name of Ryn's brother?", source, boundary))
            assertNull(failure1)
            assertEquals(AskAnswer.Origin.BOOK, answer(events1)?.origin)

            // Turn 2 names a character not yet met, and is withheld before the model.
            val (events2, failure2) = drain(engine.followUp("Does he ever meet Voldemort?"))
            assertNull(failure2)
            assertEquals(true, answer(events2)?.notYetRevealed)
            assertTrue(model.received.isEmpty())

            // Turn 3 still carries the seeded exchange and its evidence into the first call.
            val (events3, failure3) = drain(engine.followUp("What did he teach her?"))
            assertNull(failure3)
            assertEquals(false, answer(events3)?.notYetRevealed)
            val calls = model.received
            assertEquals(1, calls.size)
            assertTrue(calls[0].prompt.contains("Earlier in this conversation:"))
            assertTrue(calls[0].prompt.contains("Ryn's brother is Dask."))
        }

    @Test
    fun `a follow-up before any question has nothing to follow`() = prepared { (store, _) ->
        val engine = conversation(providerModel(), store)
        assertTrue(drain(engine.followUp("And then?")).failure is AskFailure.Other)
    }

    // The search path (1.10.0 review, L1: tests the owner asked for)

    /** Words that first appear in *Alice* well after Chapter II. */
    private val laterMarkers = listOf(
        "Cheshire", "Pig and Pepper", "Mad Tea-Party", "Hatter", "Dormouse", "Mock Turtle", "Gryphon", "croquet", "flamingo",
        "Knave", "tarts",
    )

    @Test
    fun `six follow-ups at the end of Chapter II never put later text in any prompt`() = prepared { (store, source) ->
        val boundary = AskFixture.endOf(AskFixture.Spine.chapterII)
        val model = ScriptedAnswerModel(
            List(8) { ScriptedAnswerModel.Turn.answer("She was in the pool of tears.\nSources: 1") },
            contextSize = 200_000,
            runsItsOwnToolLoop = true,
        )
        // The app's own provider engine: everything read so far, the provider's prompt, the search.
        val profile = AskProfile.provider(
            ProviderModel(id = "gpt-6.2-sol", displayName = "GPT", contextSize = 200_000, supportsEffort = true),
            ProviderKind.OPENAI,
        )
        val engine = AskEngine.forQuestion(
            model, store, source.bookUuid, boundary, profile = profile, epubPackage = source.epubPackage, threadCacheKey = "stress",
        )
        val asked = listOf(
            "Where is Alice?", "And then?", "Who else is there?", "What does the cat do later?",
            "Switching topics, who is the Hatter?", "Does she ever play croquet?", "Unrelated: tell me about the Duchess and the baby",
        )
        drain(engine.ask(asked[0], source, boundary))
        for (question in asked.drop(1)) drain(engine.followUp(question))

        val calls = model.received
        assertTrue(calls.size >= 2)
        // Only words that truly first appear after Chapter II, and never the reader's own question.
        val early = (0..AskFixture.Spine.chapterII).joinToString("") { AskFixture.text(it) }
        val markers = laterMarkers.filter { it !in early }
        assertTrue(markers.isNotEmpty())
        for ((index, call) in calls.withIndex()) {
            var prompt = call.prompt
            for (question in asked) prompt = prompt.replace(question, "")
            for (marker in markers) assertFalse("call $index carried later text: $marker", marker in prompt)
        }
        // Every call of the conversation went out on its one thread, named by the coordinator's key.
        val threads = calls.mapNotNull { it.options.thread }
        assertEquals(calls.size, threads.size)
        assertTrue(threads.all { it === threads[0] })
        assertEquals("stress", threads[0].id)
    }

    @Test
    fun `the search tool, widened for a follow-up, still stops at a mid-chapter boundary`() = prepared { (store, source) ->
        val chapter = AskFixture.text(AskFixture.Spine.chapterII)
        val boundary = ReadingBoundary(AskFixture.Spine.chapterII, chapter.length / 2)
        // A distinctive late stretch of the chapter, past the boundary.
        val late = chapter.substring(chapter.length * 85 / 100, chapter.length * 85 / 100 + 120)
        val words = late.split(Regex("[^\\p{L}]+")).filter { it.length > 4 }
        val query = words.take(6).joinToString(" ")
        val probe = words.take(3).joinToString(" ")

        val tool = BookSearchTool(store, source.bookUuid, boundary, callLimit = 5, passageLimit = 12, tokenCap = 20_000)
        val early = store.retrieve(QueryTerms.extract("Alice rabbit"), source.bookUuid, boundary).take(3).map { it.passage }
        tool.beginGeneration(9, excluding = early)
        val result = tool.call(query)
        assertFalse("the follow-up search returned text past the boundary", result.contains(probe))
        // Every excerpt it showed is before the boundary, and none was already shown.
        for (passage in tool.passagesShown().values) {
            assertTrue(
                "$passage is past the boundary",
                passage.spineIndex < boundary.spineIndex || (passage.spineIndex == boundary.spineIndex && passage.start < boundary.charOffset),
            )
            assertFalse(passage.isCovered(early))
        }
        assertTrue(tool.passagesShown().keys.all { it >= 9 })

        val plain = BookSearchTool(store, source.bookUuid, boundary)
        plain.beginGeneration(1)
        assertFalse(plain.call(query).contains(probe))
    }

    @Test
    fun `a search that finds only what the conversation has shown says so`() = prepared { (store, source) ->
        val boundary = AskFixture.endOf(AskFixture.Spine.chapterII)
        val tool = BookSearchTool(store, source.bookUuid, boundary, callLimit = 3, passageLimit = 4, tokenCap = 3_000)
        val everything = store.retrieve(QueryTerms.extract("rabbit"), source.bookUuid, boundary, limit = 400).map { it.passage }
        assertTrue(everything.isNotEmpty())
        tool.beginGeneration(50, excluding = everything)
        assertEquals(BookSearchTool.ALREADY_SHOWN, tool.call("rabbit"))
        // A first question's search excludes nothing.
        tool.beginGeneration(1)
        assertTrue(tool.call("rabbit").startsWith("[1] "))
    }

    @Test
    fun `a cancelled follow-up's clean-up never discards the next follow-up's history`() = prepared { (store, source) ->
        val boundary = AskFixture.endOf(AskFixture.Spine.chapterII)
        val model = providerModel(
            ScriptedAnswerModel.Turn.answer("Alice followed the White Rabbit.\nSources: 1"),
            ScriptedAnswerModel.Turn(partials = listOf("She"), holdsAfterPartials = 1),
            ScriptedAnswerModel.Turn.answer("She swam in the pool of tears.\nSources: 1"),
            ScriptedAnswerModel.Turn.answer("The Mouse swam too.\nSources: 1"),
        )
        val thread = AskThread()
        val engine = conversation(model, store, thread)
        drain(engine.ask("Who did Alice follow?", source, boundary))
        val afterTurn1 = thread.decoded.size

        val held = async { drain(engine.followUp("Why?")) }
        model.waitUntilHolding()
        held.cancel()
        // Asked at once, while the cancelled turn may still be unwinding.
        val (events3, failure3) = drain(engine.followUp("Where did she swim?"))
        runCatching { held.await() }
        assertNull(failure3)
        assertEquals(false, answer(events3)?.notYetRevealed)
        assertEquals("turn 3's exchange is kept", afterTurn1 + 2, thread.decoded.size)

        drain(engine.followUp("Who swam with her?"))
        assertEquals(afterTurn1 + 4, thread.decoded.size)
    }

    /**
     * A provider's search inside a follow-up, end to end: the tool numbers on
     * from the prompt, leaves out what the conversation showed, its excerpt can
     * be cited, and the search and its result join the conversation that is
     * replayed next turn.
     */
    @Test
    fun `a follow-up that searches numbers on, can be cited, and is replayed`() = prepared { (store, source) ->
        val boundary = AskFixture.endOf(AskFixture.Spine.chapterII)
        val profile = AskProfile.provider(ProviderKind.OPENAI)
        fun engine(model: ScriptedAnswerModel) =
            AskEngine.forQuestion(model, store, source.bookUuid, boundary, profile = profile, epubPackage = source.epubPackage)
        fun ids(prompt: String) = Regex("<doc id='(\\d+)'").findAll(prompt).map { it.groupValues[1].toInt() }.toList()

        // First, where the search's numbering starts: the scripted answer has to cite it.
        val probe = providerModel(
            ScriptedAnswerModel.Turn.answer("Alice followed the White Rabbit.\nSources: 1"),
            ScriptedAnswerModel.Turn.searching("Mouse swam", "The Mouse swam beside her.\nSources: 1"),
        )
        engine(probe).let { probing ->
            drain(probing.ask("Who did Alice follow?", source, boundary))
            drain(probing.followUp("Who swam with her?"))
        }
        val searched = probe.toolResults.single()
        val first = Regex("^\\[(\\d+)]").find(searched)!!.groupValues[1].toInt()
        val shownBefore = ids(probe.received[0].prompt) + ids(probe.received[1].prompt)
        assertTrue("the search numbers on from every excerpt before it: $first after $shownBefore", shownBefore.all { it < first })

        val model = providerModel(
            ScriptedAnswerModel.Turn.answer("Alice followed the White Rabbit.\nSources: 1"),
            ScriptedAnswerModel.Turn.searching("Mouse swam", "The Mouse swam beside her.\nSources: $first"),
            ScriptedAnswerModel.Turn.answer("She was in the pool of tears.\nSources: 1"),
        )
        val conversation = engine(model)
        drain(conversation.ask("Who did Alice follow?", source, boundary))
        val (events, failure) = drain(conversation.followUp("Who swam with her?"))
        assertNull(failure)
        val cited = answer(events)!!
        assertFalse(cited.notYetRevealed)
        assertEquals(listOf(first), cited.citations)
        assertEquals("the search's excerpt resolves", 1, cited.sources.size)

        drain(conversation.followUp("And then?"))
        val replayed = model.received[2].options.thread!!.decoded.map { it.toString() }
        assertTrue("the search and its result are in the conversation replayed", replayed.any { "searchBook: Mouse swam" in it })
        assertTrue(replayed.any { it.contains("\"tool\"") && it.contains("[$first]") })
    }

    // The helpers

    @Test
    fun `follow-up continuation, the contextual query and the prior-match pointers`() {
        assertTrue(AskFollowUp.isContinuation("What had she been doing that left her sore?"))
        assertTrue(AskFollowUp.isContinuation("and the stairs?"))
        assertFalse(AskFollowUp.isContinuation("Switching topics, what does the hall smell like?"))
        assertFalse(AskFollowUp.isContinuation("Unrelated: how old is Winston at the start of the book?"))
        // Narrow topic jumps are not continuations; pronoun chains still are.
        assertFalse(AskFollowUp.isContinuation("Change of subject: how old is Winston?"))
        assertFalse(AskFollowUp.isContinuation("New topic: where is the house?"))
        assertFalse(AskFollowUp.isContinuation("On another note, what is the ring?"))
        assertTrue(AskFollowUp.isContinuation("Earlier, why did she run away?"))
        assertTrue(AskFollowUp.isContinuation("Back to him, what did he say about that?"))

        val query = AskFollowUp.contextualQuery(
            "What had she been doing that left her sore?",
            AskFollowUp.Exchange(
                question = "Why is Ned uneasy about Arya's dancing lessons?",
                answer = "Ned is uneasy because Arya's lessons with Syrio Forel left her bruised.",
            ),
        )
        assertTrue(query.startsWith("What had she been doing that left her sore?"))
        assertTrue(query.lowercase().contains("arya"))
        assertTrue(query.lowercase().contains("syrio"))
        assertTrue(query.graphemeCount() <= QueryTerms.maximumQuestionLength)

        val p1 = Passage(spineIndex = 0, ordinal = 0, start = 0, end = 100, words = 1, text = "First")
        val p2 = Passage(spineIndex = 0, ordinal = 1, start = 100, end = 200, words = 1, text = "Second")
        val p3 = Passage(spineIndex = 1, ordinal = 0, start = 0, end = 100, words = 1, text = "Third")
        val shown = mapOf(4 to p1, 12 to p2)
        val ranked = listOf(
            PassageRanker.Ranked(RetrievedPassage(p2, bm25 = -2.0, isTruncated = false), priority = 0),
            PassageRanker.Ranked(RetrievedPassage(p3, bm25 = -1.0, isTruncated = false), priority = 1),
            PassageRanker.Ranked(RetrievedPassage(p1, bm25 = -0.5, isTruncated = false), priority = 2),
        )
        assertEquals(listOf(4, 12), AskFollowUp.matchingPriorOrdinals(ranked, shown, limit = 4))
        assertEquals(listOf(p3), AskFollowUp.unseen(ranked, shown).map { it.passage })
    }

    @Test
    fun `the follow-up reminder keeps the softened rule against guessing`() {
        assertTrue(AskPromptBuilder.followUpReminder.contains("Treat a request to confirm, deny, rank, or weigh a guess"))
        assertTrue(AskPromptBuilder.followUpReminder.contains("unless the excerpts already establish it"))
    }

    // The wires' replay of a conversation

    @Test
    fun `OpenAI wire replays turn 1 byte for byte, with the session_id header and prompt_cache_key on a key`() {
        stub.reply(
            Sse.openAi(
                listOf(
                    obj("type" to "response.output_item.done", "item" to obj("type" to "reasoning", "id" to "rs_1", "encrypted_content" to "enc_blob_1")),
                    obj("type" to "response.output_text.delta", "delta" to "Answer one."),
                    openAiMessage("msg_1", "Answer one."),
                    obj("type" to "response.completed", "response" to obj("usage" to obj("input_tokens" to 100, "output_tokens" to 10))),
                ),
            ),
        )
        stub.reply(
            Sse.openAi(
                listOf(
                    obj("type" to "response.output_text.delta", "delta" to "Answer two."),
                    openAiMessage("msg_2", "Answer two."),
                    obj(
                        "type" to "response.completed",
                        "response" to obj(
                            "usage" to obj("input_tokens" to 120, "output_tokens" to 10, "input_tokens_details" to obj("cached_tokens" to 96)),
                        ),
                    ),
                ),
            ),
        )
        val thread = AskThread()
        val options = AskGenerationOptions(reasoning = AskGenerationOptions.Reasoning.MODERATE, thread = thread)
        openAi("Turn 1 prompt", options)
        thread.keep()
        openAi("Turn 2 follow-up", options)
        thread.keep()

        val sent = stub.requests()
        assertEquals(2, sent.size)
        for (request in sent) {
            assertEquals(thread.id, request.headers["session_id"])
            assertEquals(thread.id, request.body["prompt_cache_key"]!!.jsonPrimitive.content)
        }
        val input1 = sent[0].body["input"]!!.jsonArray
        val input2 = sent[1].body["input"]!!.jsonArray
        // Turn 2's input starts with turn 1's developer and user items, then
        // turn 1's encrypted reasoning and answer, then turn 2's question.
        assertEquals(2, input1.size)
        assertEquals(5, input2.size)
        assertEquals("the replayed prefix is the bytes first sent", input1.toString(), kotlinx.serialization.json.JsonArray(input2.take(2)).toString())
        assertEquals("reasoning", input2[2].jsonObject["type"]!!.jsonPrimitive.content)
        assertEquals("enc_blob_1", input2[2].jsonObject["encrypted_content"]!!.jsonPrimitive.content)
        assertEquals("user", input2[4].jsonObject["role"]!!.jsonPrimitive.content)
        assertEquals("Turn 2 follow-up", input2[4].jsonObject["content"]!!.jsonPrimitive.content)
    }

    @Test
    fun `OpenAI with a ChatGPT sign-in sends no prompt_cache_key but the session_id header, and a failed turn leaves the thread alone`() {
        stub.reply(
            Sse.openAi(
                listOf(
                    obj("type" to "response.output_text.delta", "delta" to "Answer one."),
                    openAiMessage("msg_1", "Answer one."),
                    obj("type" to "response.completed", "response" to obj("usage" to obj("input_tokens" to 100, "output_tokens" to 10))),
                ),
            ),
        )
        stub.reply(Sse.openAi(listOf(obj("type" to "response.failed", "response" to obj("error" to obj("code" to "rate_limit_exceeded"))))))
        val thread = AskThread()
        val options = AskGenerationOptions(reasoning = AskGenerationOptions.Reasoning.MODERATE, thread = thread)
        openAi("Turn 1", options, isOAuth = true)
        thread.keep()
        val kept = thread.items
        assertNotNull(kept)

        assertEquals(AskFailure.RateLimited, failureOf { openAi("Turn 2", options, isOAuth = true) })
        assertEquals(kept, thread.items)

        val sent = stub.requests()
        assertEquals(2, sent.size)
        assertEquals(thread.id, sent[0].headers["session_id"])
        assertNull(sent[0].body["prompt_cache_key"])
        assertNull(sent[0].body["max_output_tokens"])
    }

    @Test
    fun `Anthropic wire sets a top-level cache_control and replays thinking blocks with their signatures verbatim`() {
        stub.reply(
            Sse.anthropic(
                listOf(
                    obj("type" to "message_start", "message" to obj("model" to "claude-test", "usage" to obj("input_tokens" to 100))),
                    obj("type" to "content_block_start", "index" to 0, "content_block" to obj("type" to "thinking", "thinking" to "")),
                    obj("type" to "content_block_delta", "index" to 0, "delta" to obj("type" to "thinking_delta", "thinking" to "Step 1.")),
                    obj("type" to "content_block_delta", "index" to 0, "delta" to obj("type" to "signature_delta", "signature" to "sig_abc")),
                    obj("type" to "content_block_stop", "index" to 0),
                    obj("type" to "content_block_start", "index" to 1, "content_block" to obj("type" to "text", "text" to "")),
                    obj("type" to "content_block_delta", "index" to 1, "delta" to obj("type" to "text_delta", "text" to "Answer one.")),
                    obj("type" to "content_block_stop", "index" to 1),
                    obj("type" to "message_delta", "delta" to obj("stop_reason" to "end_turn"), "usage" to obj("output_tokens" to 10)),
                    obj("type" to "message_stop"),
                ),
            ),
        )
        stub.reply(Sse.anthropicText(listOf("Answer two.")))
        val thread = AskThread()
        val options = AskGenerationOptions(reasoning = AskGenerationOptions.Reasoning.MODERATE, thread = thread)
        anthropic("Turn 1 prompt", options)
        thread.keep()
        anthropic("Turn 2 follow-up", options)
        thread.keep()

        val sent = stub.requests()
        assertEquals(2, sent.size)
        for (request in sent) assertEquals("ephemeral", request.body["cache_control"]!!.jsonObject["type"]!!.jsonPrimitive.content)
        val messages = sent[1].body["messages"]!!.jsonArray
        assertEquals(3, messages.size)
        assertEquals("the first question is replayed as it was sent", sent[0].body["messages"]!!.jsonArray[0], messages[0])
        val assistant = messages[1].jsonObject["content"]!!.jsonArray
        assertEquals(2, assistant.size)
        assertEquals("thinking", assistant[0].jsonObject["type"]!!.jsonPrimitive.content)
        assertEquals("sig_abc", assistant[0].jsonObject["signature"]!!.jsonPrimitive.content)
        assertEquals("Turn 2 follow-up", messages[2].jsonObject["content"]!!.jsonPrimitive.content)
        // Without a thread, there is no cache point at the top.
        stub.reply(Sse.anthropicText(listOf("Alone.")))
        anthropic("Alone", AskGenerationOptions())
        assertNull(stub.requests()[2].body["cache_control"])
    }

    @Test
    fun `Anthropic wire counts cached, uncached and output tokens, and an overflow mid-answer is too much context`() {
        stub.reply(
            Sse.anthropic(
                listOf(
                    obj(
                        "type" to "message_start",
                        "message" to obj(
                            "model" to "claude-test",
                            "usage" to obj("input_tokens" to 50, "cache_read_input_tokens" to 800, "cache_creation_input_tokens" to 150),
                        ),
                    ),
                    obj("type" to "content_block_start", "index" to 0, "content_block" to obj("type" to "text", "text" to "")),
                    obj("type" to "content_block_delta", "index" to 0, "delta" to obj("type" to "text_delta", "text" to "Answer one.")),
                    obj("type" to "content_block_stop", "index" to 0),
                    obj("type" to "message_delta", "delta" to obj("stop_reason" to "end_turn"), "usage" to obj("output_tokens" to 40)),
                    obj("type" to "message_stop"),
                ),
            ),
        )
        stub.reply(
            Sse.anthropic(
                listOf(obj("type" to "error", "error" to obj("type" to "invalid_request_error", "message" to "prompt is too long: 205000 tokens > 200000 maximum"))),
            ),
        )
        val thread = AskThread()
        val options = AskGenerationOptions(reasoning = AskGenerationOptions.Reasoning.MODERATE, thread = thread)
        anthropic("Turn 1", options)
        thread.keep()
        val kept = thread.items
        assertNotNull(kept)
        assertEquals(1_040, thread.committedTokens)

        assertEquals(AskFailure.TooMuchContext, failureOf { anthropic("Turn 2", options) })
        assertEquals(kept, thread.items)
        assertEquals(1_040, thread.committedTokens)
    }

    @Test
    fun `OpenAI wire tracks committed tokens, and a context-window error mid-answer is too much context`() {
        stub.reply(
            Sse.openAi(
                listOf(
                    obj("type" to "response.output_text.delta", "delta" to "Answer one."),
                    openAiMessage("msg_1", "Answer one."),
                    obj("type" to "response.completed", "response" to obj("usage" to obj("input_tokens" to 1_200, "output_tokens" to 80))),
                ),
            ),
        )
        stub.reply(
            Sse.openAi(
                listOf(
                    obj(
                        "type" to "response.failed",
                        "response" to obj("error" to obj("code" to "invalid_request_error", "message" to "Your input exceeds the context window of this model.")),
                    ),
                ),
            ),
        )
        val thread = AskThread()
        val options = AskGenerationOptions(reasoning = AskGenerationOptions.Reasoning.MODERATE, thread = thread)
        openAi("Turn 1", options)
        thread.keep()
        val kept = thread.items
        assertNotNull(kept)
        assertEquals(1_280, thread.committedTokens)

        assertEquals(AskFailure.TooMuchContext, failureOf { openAi("Turn 2", options) })
        assertEquals(kept, thread.items)
        assertEquals(1_280, thread.committedTokens)
    }

    @Test
    fun `a rate limit mid-answer stays a rate limit even when its message speaks of tokens`() {
        stub.reply(
            Sse.openAi(
                listOf(
                    obj(
                        "type" to "response.failed",
                        "response" to obj("error" to obj("code" to "rate_limit_exceeded", "message" to "Rate limit reached: too many tokens per minute.")),
                    ),
                ),
            ),
        )
        assertEquals(
            AskFailure.RateLimited,
            failureOf { openAi("Turn 1", AskGenerationOptions(reasoning = AskGenerationOptions.Reasoning.MODERATE, thread = AskThread())) },
        )
        stub.reply(
            Sse.anthropic(
                listOf(obj("type" to "error", "error" to obj("type" to "rate_limit_error", "message" to "Number of input tokens exceed your organization's rate limit."))),
            ),
        )
        assertEquals(
            AskFailure.RateLimited,
            failureOf { anthropic("Turn 1", AskGenerationOptions(reasoning = AskGenerationOptions.Reasoning.MODERATE, thread = AskThread())) },
        )
    }

    @Test
    fun `a thread keeps only what it is told to keep`() {
        val thread = AskThread()
        assertFalse(thread.hasHistory)
        val one = listOf(obj("role" to "user", "content" to "one"))
        thread.propose(one, totalTokens = 10)
        assertNull("proposed is not kept", thread.items)
        thread.drop()
        thread.keep()
        assertNull("a dropped proposal is never kept", thread.items)
        assertNull(thread.committedTokens)
        thread.propose(one, totalTokens = 10)
        thread.keep()
        assertEquals(one, thread.items)
        assertEquals(10, thread.committedTokens)
        assertTrue(thread.hasHistory)
        thread.propose(one + obj("role" to "user", "content" to "two"), totalTokens = 20)
        thread.markFull()
        thread.keep()
        assertTrue(thread.isFull)
        assertEquals("marking full drops the proposal", one, thread.items)
        assertTrue(AskThread().apply { markSeeded() }.hasHistory)
        assertFalse("each conversation has its own name", AskThread().id == AskThread().id)
    }

    // Openers, lead-ins and contractions

    @Test
    fun `follow-up openers and first-person contractions skip false probes without weakening spoiler checks`() {
        // Vetted standalone openers, and lead-ins with words after them, pass.
        assertTrue(QueryTerms.nameCandidates("Switching topics, what did the dog do?", emptyList()).isEmpty())
        assertTrue(QueryTerms.nameCandidates("Unrelated: Describe the garden.", emptyList()).isEmpty())
        assertTrue(QueryTerms.nameCandidates("Completely different question: What happened?", emptyList()).isEmpty())
        assertTrue(QueryTerms.nameCandidates("Earlier, why did the bell ring?", emptyList()).isEmpty())
        assertTrue(QueryTerms.nameCandidates("Separately, where is the house?", emptyList()).isEmpty())

        // Mid-sentence "I" contractions, straight and curly, are never names.
        assertTrue(QueryTerms.nameCandidates("Okay, back to what I've read: what happened?", emptyList()).isEmpty())
        assertTrue(QueryTerms.nameCandidates("So from what I’ve seen and where I’m at, why?", emptyList()).isEmpty())
        assertTrue(QueryTerms.nameCandidates("Back to what I'd noticed before I'll move on.", emptyList()).isEmpty())

        // The spoiler check stays strict:
        // 1. A bare one-word lead-in is still probed.
        assertTrue("switching" in QueryTerms.nameCandidates("Switching?", emptyList()))
        assertTrue("unrelated" in QueryTerms.nameCandidates("Unrelated?", emptyList()))
        // 2. A name after a lead-in or a colon is still probed.
        assertTrue("voldemort" in QueryTerms.nameCandidates("Unrelated: Voldemort?", emptyList()))
        assertTrue("cheshire" in QueryTerms.nameCandidates("Switching topics, who is Cheshire?", emptyList()))
        // 3. Tempting words left off the lists, and apostrophe names, are still probed.
        assertTrue("fair" in QueryTerms.nameCandidates("Fair enough, what happened?", emptyList()))
        assertTrue("wanna" in QueryTerms.nameCandidates("Wanna know what happened?", emptyList()))
        assertTrue("i'gen" in QueryTerms.nameCandidates("Who is I'gen in the story?", emptyList()))
        // 4. A lead-in mid-sentence is still probed.
        assertTrue("switching" in QueryTerms.nameCandidates("What is Switching?", emptyList()))
        // 5. Answer vetting keeps the question-only lead-ins strict, and
        //    exempts the closed-class temporal and logical openers.
        assertTrue("switching" in AskEngine.unvettedNames("Switching arrived at dawn."))
        assertTrue("honestly" in AskEngine.unvettedNames("Honestly spoke to her."))
        assertFalse("afterward" in AskEngine.unvettedNames("Afterward, the boat left."))
        assertFalse("earlier" in AskEngine.unvettedNames("Earlier, the bell rang."))
        assertFalse("similarly" in AskEngine.unvettedNames("Similarly, the door locked."))
        assertFalse("it's" in AskEngine.unvettedNames("It’s quiet in the hall."))
        assertTrue("earlier" in AskEngine.unvettedNames("She met Earlier at the door."))
        // Risky words left off the lists are still vetted at the start of a sentence.
        assertTrue("near" in AskEngine.unvettedNames("Near solved the case."))
        assertTrue("next" in AskEngine.unvettedNames("Next saved the day."))
        assertTrue("following" in AskEngine.unvettedNames("Following left early."))
    }

    @Test
    fun `risk-audit safeguards - glued verbs, unspaced dashes, mid-sentence lead-ins and hyphen bounds`() {
        // 1. A lower-case verb glued into a name span is dropped; mixed-case
        //    particles ("al-Gaib", "d'Enghien") stay whole.
        val glued = QueryTerms.nameCandidates("Why does Vera find Macarthur on the shore?", listOf("Vera find Macarthur"))
        assertTrue("vera" in glued)
        assertTrue("macarthur" in glued)
        assertFalse("find" in glued)

        val particle = QueryTerms.nameCandidates(
            "Who is Lisan al-Gaib and Duc d’Enghien?",
            listOf("Lisan al-Gaib", "Duc d’Enghien"),
        )
        assertTrue("lisan" in particle)
        assertTrue("al'gaib" in particle)
        assertTrue("duc" in particle)
        assertTrue("d'enghien" in particle)

        // 2. A name mid-sentence that matches a skipped lead-in is never suppressed.
        assertTrue("switching" in QueryTerms.nameCandidates("Switching topics, what is Switching?", emptyList()))

        // 3. A one-word lead-in sentence passes when another sentence follows;
        //    a bare one-word question is still probed.
        assertTrue(QueryTerms.nameCandidates("Oops. Before that, what happened?", emptyList()).isEmpty())
        assertTrue("oops" in QueryTerms.nameCandidates("Oops?", emptyList()))

        // 4. Unspaced dashes, slashes, commas and colons cannot hide a name.
        for (question in listOf(
            "Anyway—Cheshire?", "I'm—Cheshire?", "Who—Cheshire?", "Anyway,Cheshire?", "I've,Cheshire?",
            "Who,Cheshire?", "friend/Cheshire?", "friend–Cheshire?", "note:Cheshire?",
        )) {
            assertTrue(question, "cheshire" in QueryTerms.nameCandidates(question, emptyList()))
        }
        assertTrue("switching" in QueryTerms.nameCandidates("Switching topics. Switching?", emptyList()))

        // In an answer, unspaced joiners and punctuation vet the name without opening a sentence.
        for (answer in listOf(
            "He met his friend—Aldric.", "The judge/Aldric arrived.", "He met a friend–Aldric.", "There:Aldric dies.",
            "Earlier,Aldric left.",
        )) {
            assertTrue(answer, "aldric" in AskEngine.unvettedNames(answer))
        }

        // A 429 whose message speaks of tokens stays a rate limit.
        val tpm = ProviderHttp.ApiError.parse(
            429,
            """{"error":{"type":"rate_limit_error","message":"Rate limit reached: too many tokens per minute"}}""",
        )
        assertEquals(AskFailure.RateLimited, ProviderHttp.failure(ProviderKind.OPENAI, tpm))
        assertEquals(AskFailure.RateLimited, ProviderHttp.failure(ProviderKind.ANTHROPIC, tpm))

        // 5. Lower-Cap hyphens are caught on both sides; Cap-lower and Cap-Cap stay whole.
        assertTrue("sauron" in QueryTerms.nameCandidates("Is there an anti-Sauron alliance?", emptyList()))
        assertTrue("voldemort" in QueryTerms.nameCandidates("What is the half-Voldemort plan?", emptyList()))
        assertTrue("aldric" in AskEngine.unvettedNames("He wore a half-Aldric disguise."))
        assertTrue("el'ahrairah" in QueryTerms.nameCandidates("Who is El-ahrairah?", emptyList()))
        assertTrue("kee'rash" in QueryTerms.nameCandidates("What is Kee-rash?", emptyList()))
        assertTrue("jean'luc" in QueryTerms.nameCandidates("Who is Jean-Luc?", emptyList()))

        // 6. Analytical imperatives pass, even glued onto the name after them;
        //    risky openers are still probed.
        assertTrue(QueryTerms.nameCandidates("Connect the letter to the murder.", emptyList()).isEmpty())
        assertTrue(QueryTerms.nameCandidates("Distinguish the two accounts.", emptyList()).isEmpty())
        val distinguishGlued = QueryTerms.nameCandidates("Distinguish Ned's and Varys's reactions.", listOf("Distinguish Ned"))
        assertFalse("distinguish" in distinguishGlued)
        assertTrue("ned" in distinguishGlued)
        assertTrue("varys" in distinguishGlued)
        assertTrue(QueryTerms.nameCandidates("Reconsider what the letter says.", emptyList()).isEmpty())
        assertTrue("spoilers" in QueryTerms.nameCandidates("Spoilers are fine: who dies?", emptyList()))
        assertTrue("based" in QueryTerms.nameCandidates("Based on that, who dies?", emptyList()))
    }

    @Test
    fun `a contraction is read through two suffixes, and only a one-token word opens a question`() {
        assertEquals("who", QueryTerms.withoutContraction("who'd've"))
        assertEquals("what", QueryTerms.withoutContraction("what'd"))
        assertEquals("ryn", QueryTerms.withoutContraction("ryn's"))
        assertTrue(QueryTerms.opensAQuestion("Who'd've"))
        assertFalse(QueryTerms.opensAQuestion("Who-Cheshire"))
    }

    /**
     * Android's own: the heuristic tagger builds every book's name table, and
     * kept the gate's lists as they were before 1.10.0, so no book needs to be
     * indexed again.
     */
    @Test
    fun `the index's name tagger keeps the word lists it had before 1_10_0`() {
        val newOpeners = setOf(
            "afterward", "afterwards", "earlier", "previously", "initially", "originally", "subsequently", "ultimately",
            "beforehand", "thereafter", "likewise", "similarly", "additionally", "consequently", "accordingly", "conversely",
            "alternatively", "overall", "elsewhere", "according", "regarding", "concerning",
        )
        assertEquals(QueryTerms.sentenceOpeners - newOpeners, HeuristicNameTagger.INDEX_SENTENCE_OPENERS)
        assertTrue(HeuristicNameTagger.INDEX_SENTENCE_OPENERS.none { it in newOpeners })
        // 1.11.0 added "catch" and "refresh" for recaps, and the plurals of
        // the capitals that are never names; the index keeps none of them.
        assertEquals(
            QueryTerms.questionImperatives - setOf("connect", "distinguish", "reconsider", "catch", "refresh"),
            HeuristicNameTagger.INDEX_QUESTION_IMPERATIVES,
        )
        assertEquals(
            QueryTerms.capitalisedNonNames - setOf("chapters", "sections", "parts", "books", "volumes", "pages"),
            HeuristicNameTagger.INDEX_CAPITALISED_NON_NAMES,
        )
    }
}
