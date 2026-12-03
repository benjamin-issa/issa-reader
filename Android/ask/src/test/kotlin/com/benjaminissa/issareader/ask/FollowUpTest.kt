package com.benjaminissa.issareader.ask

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
        assertEquals(
            QueryTerms.questionImperatives - setOf("connect", "distinguish", "reconsider"),
            HeuristicNameTagger.INDEX_QUESTION_IMPERATIVES,
        )
    }
}
