package com.benjaminissa.issareader.ask

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * The engine as the reader's own providers meet it, the Swift PR #25 halves:
 * the stream's reset when a wire takes its text back, the window a server
 * reported or did not, and the conversation's token count. Each through a
 * real wire against a local server.
 */
class ProviderEngineTest {
    private val stub = StubProvider()

    @Before
    fun forget() {
        ChatCompletionsWire.forgetLearnedShapes()
    }

    @After
    fun tearDown() {
        stub.close()
    }

    private fun prepared(block: suspend CoroutineScope.(Prepared) -> Unit): Unit = runBlocking(Dispatchers.Default) {
        val prepared = AskFixture.preparedStore()
        try {
            block(prepared)
        } finally {
            AskFixture.remove(prepared.directory)
        }
    }

    private val claude = ProviderModel(id = "claude-test", displayName = "Claude Test", contextSize = 200_000, supportsEffort = true)

    private fun obj(vararg pairs: Pair<String, Any>): JsonObject = buildJsonObject {
        for ((key, value) in pairs) {
            when (value) {
                is String -> put(key, value)
                is Int -> put(key, value)
                is JsonObject -> put(key, value)
                else -> error("unsupported $value")
            }
        }
    }

    /** Anthropic's turn that writes [text] and then searches for [query]. */
    private fun anthropicTextThenSearch(text: List<String>, query: String): String = Sse.anthropic(
        listOf(
            obj("type" to "message_start", "message" to obj("model" to "claude-test")),
            obj("type" to "content_block_start", "index" to 0, "content_block" to obj("type" to "text", "text" to "")),
        ) + text.map { piece ->
            obj("type" to "content_block_delta", "index" to 0, "delta" to obj("type" to "text_delta", "text" to piece))
        } + listOf(
            obj("type" to "content_block_stop", "index" to 0),
            obj(
                "type" to "content_block_start", "index" to 1,
                "content_block" to obj("type" to "tool_use", "id" to "toolu_1", "name" to "searchBook", "input" to obj()),
            ),
            obj("type" to "content_block_delta", "index" to 1, "delta" to obj("type" to "input_json_delta", "partial_json" to "{\"query\":\"$query\"}")),
            obj("type" to "content_block_stop", "index" to 1),
            obj("type" to "message_delta", "delta" to obj("stop_reason" to "tool_use")),
            obj("type" to "message_stop"),
        ),
    )

    private fun anthropicEngine(store: AskIndexStore, source: BookSource, boundary: ReadingBoundary): AskEngine {
        val model = ProviderAnswerModel(ProviderKind.ANTHROPIC, claude, "sk-ant-test-1", stub.client, stub.baseUrl)
        return AskEngine.forQuestion(
            model, store, source.bookUuid, boundary,
            profile = AskProfile.provider(ProviderKind.ANTHROPIC, shape = AskProfile.ContextShape.PASSAGES),
            epubPackage = source.epubPackage,
        )
    }

    /**
     * Finding 4, on a provider that is not the new one: what Claude writes
     * before it searches is taken back with an empty snapshot, and the sheet
     * must be sent that empty answer so the words do not stay through the
     * next request. Swift's new reset set `shown` to "" first, and the empty
     * snapshot was never sent — on Anthropic and OpenAI as on a server.
     */
    @Test
    fun `text written before a search is taken back off the sheet before the search's answer`() = prepared { (store, source) ->
        val boundary = AskFixture.endOf(AskFixture.Spine.chapterII)
        stub.reply(anthropicTextThenSearch(listOf("Let me search ", "further back. "), "rabbit"))
        stub.reply(Sse.anthropicText(listOf("Alice followed ", "the White Rabbit.\nSources: 1")))
        val (events, failure) = drain(anthropicEngine(store, source, boundary).ask("Who did Alice follow?", source, boundary))
        assertNull(failure)
        val drawn = partials(events)
        val before = drawn.indexOfFirst { it.startsWith("Let me search") }
        val cleared = drawn.indexOf("")
        val after = drawn.indexOfFirst { it.startsWith("Alice") }
        assertTrue("the words before the search were drawn: $drawn", before >= 0)
        assertTrue("then taken back: $drawn", cleared > before)
        assertTrue("before the answer: $drawn", after > cleared)
        assertEquals("Alice followed the White Rabbit.", answer(events)!!.text)
    }

    /**
     * The other half of the reset: words before a search that named someone
     * the reader has not met held the drawing, and the hold went on through
     * the search's answer. Taken back, the hold goes with them: the answer
     * streams, vetted afresh, and the held words leave the sheet.
     */
    @Test
    fun `a hold earned by words taken back does not hold the search's answer`() = prepared { (store, source) ->
        val boundary = AskFixture.endOf(AskFixture.Spine.chapterI)
        stub.reply(anthropicTextThenSearch(listOf("I should check whether ", "the Cheshire Cat ", "appears. "), "rabbit"))
        stub.reply(Sse.anthropicText(listOf("Alice followed ", "the White Rabbit.\nSources: 1")))
        val (events, failure) = drain(anthropicEngine(store, source, boundary).ask("Who did Alice follow?", source, boundary))
        assertNull(failure)
        val drawn = partials(events)
        assertTrue("the unmet name was never drawn: $drawn", drawn.none { "Cheshire" in it })
        val cleared = drawn.indexOf("")
        assertTrue("the held words left the sheet: $drawn", cleared >= 0)
        assertTrue("and the answer streamed after them: $drawn", drawn.drop(cleared + 1).any { it.startsWith("Alice") })
        assertEquals("Alice followed the White Rabbit.", answer(events)!!.text)
    }

    private fun serverEngine(store: AskIndexStore, source: BookSource, boundary: ReadingBoundary, model: ProviderModel): AskEngine {
        val answerer = ProviderAnswerModel(ProviderKind.OPENAI_COMPATIBLE, model, "", stub.client, stub.baseUrl)
        return AskEngine.forQuestion(
            answerer, store, source.bookUuid, boundary,
            profile = AskProfile.provider(model, ProviderKind.OPENAI_COMPATIBLE),
            epubPackage = source.epubPackage,
        )
    }

    @Test
    fun `a server that reported a window too small for a full prompt is told so before anything is sent`() = prepared { (store, source) ->
        val boundary = AskFixture.endOf(AskFixture.Spine.chapterII)
        val small = ProviderModel(id = "tiny", displayName = "tiny", contextSize = 8_192)
        val engine = serverEngine(store, source, boundary, small)
        val (_, failure) = drain(engine.ask("Who did Alice follow?", source, boundary))
        assertEquals(AskFailure.TooMuchContext, failure)
        assertTrue(engine.isConversationFull)
        assertEquals("nothing reached the server", 0, stub.requests().size)
    }

    /**
     * Only a window the server reported stops a conversation: one it never
     * said is not latched full by a guess, and the server says itself when
     * it runs out.
     */
    @Test
    fun `a conversation is stopped by a reported window, never by an assumed one`() = prepared { (store, source) ->
        val boundary = AskFixture.endOf(AskFixture.Spine.chapterII)
        fun answered(prompt: Int) = Sse.chat(
            Sse.chatContent("Alice followed the White Rabbit.\nSources: 1", finish = "stop"),
            Sse.chatUsage(prompt = prompt, completion = 12),
            "[DONE]",
        )
        val assumed = ProviderModel(
            id = "llama", displayName = "llama", contextSize = ProviderCatalog.DEFAULT_OPENAI_COMPATIBLE_CONTEXT_SIZE, hasReportedContextSize = false,
        )
        stub.reply(answered(prompt = 30_000))
        val open = serverEngine(store, source, boundary, assumed)
        assertNull(drain(open.ask("Who did Alice follow?", source, boundary)).failure)
        assertTrue("an assumed 32K is no reason to stop", open.canFollowUp)

        stub.reply(answered(prompt = 30_000))
        val reported = serverEngine(store, source, boundary, assumed.copy(id = "llama-reported", hasReportedContextSize = true))
        assertNull(drain(reported.ask("Who did Alice follow?", source, boundary)).failure)
        assertTrue("a reported 32K with 30K in it has no room for another", reported.isConversationFull)
    }

    @Test
    fun `the headroom a follow-up needs is counted in the model's own tokens`() {
        val context = 20_000
        val response = 8_000
        val margin = AskPromptBuilder.Budget.margin
        val committed = context - response - margin - AskFollowUp.MINIMUM_HEADROOM
        assertTrue(AskFollowUp.canContinue(committed, context, response))
        assertFalse("a tokeniser that counts more needs more room", AskFollowUp.canContinue(committed, context, response, tokenScale = 1.5))
    }

    /**
     * Android's own: the token count goes with the items it counts. A turn
     * proposed with no count leaves none, so the engine estimates from what
     * is kept; Swift kept the previous count, which was for a shorter
     * conversation.
     */
    @Test
    fun `a kept turn's count is the count of what it kept`() {
        val thread = AskThread()
        val one = listOf(obj("role" to "user", "content" to "one"))
        thread.propose(one, totalTokens = 100)
        thread.keep()
        assertEquals(100, thread.committedTokens)
        thread.propose(one + obj("role" to "user", "content" to "two"), totalTokens = null)
        thread.keep()
        assertNull("no count for the longer conversation, not the shorter one's", thread.committedTokens)
        thread.propose(one, totalTokens = 50)
        thread.keep()
        // Nothing proposed (an answer from the book): the items and their count stay together.
        thread.keep()
        assertEquals(50, thread.committedTokens)
        assertEquals(one, thread.items)
    }
}
