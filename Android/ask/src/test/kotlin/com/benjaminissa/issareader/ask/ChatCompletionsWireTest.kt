package com.benjaminissa.issareader.ask

import com.benjaminissa.issareader.core.IssaJson
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import okhttp3.HttpUrl.Companion.toHttpUrl
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.util.Collections

/**
 * A reader's own OpenAI-compatible server, over Chat Completions, against a
 * local server that answers as Ollama, LM Studio, llama-server, vLLM and
 * OpenRouter do: Swift's `ChatCompletionsWireTests`, and a test for each bug
 * the 11 Dec 2026 review found in the Swift that Android does not copy (named
 * by its finding). Keys are fakes.
 */
class ChatCompletionsWireTest {
    private val stub = StubProvider()

    private val qwen = ProviderModel(id = "qwen4-35b", displayName = "Qwen4 35B", contextSize = 131_072)

    /** A server whose model list said nothing of its window. */
    private val unreported = ProviderModel(
        id = "ollama-llama", displayName = "ollama-llama",
        contextSize = ProviderCatalog.DEFAULT_OPENAI_COMPATIBLE_CONTEXT_SIZE, hasReportedContextSize = false,
    )

    @Before
    fun forget() {
        // Every test starts from a server nobody has asked yet.
        ChatCompletionsWire.forgetLearnedShapes()
    }

    @After
    fun tearDown() {
        stub.close()
    }

    private fun model(model: ProviderModel = qwen, key: String = "") =
        ProviderAnswerModel(ProviderKind.OPENAI_COMPATIBLE, model, key, client = stub.client, baseUrl = stub.baseUrl)

    private fun snapshots(
        model: ProviderAnswerModel,
        tools: List<AskTool> = emptyList(),
        options: AskGenerationOptions = AskGenerationOptions(maximumResponseTokens = 4_000),
        prompt: String = "Question: q",
    ): List<String> = runBlocking { model.answer("Rules.", prompt, tools, options).toList() }

    private fun failure(block: () -> Unit): Throwable? = try {
        block()
        null
    } catch (error: Throwable) {
        error
    }

    private fun obj(text: String): JsonObject = IssaJson.parseToJsonElement(text).jsonObject

    private fun toolCall(id: String?, name: String?, arguments: String?, index: Int = 0, extra: JsonObject? = null): JsonObject = buildJsonObject {
        put(
            "tool_calls",
            buildJsonArray {
                add(
                    buildJsonObject {
                        put("index", index)
                        if (id != null) {
                            put("id", id)
                            put("type", "function")
                        }
                        if (extra != null) put("extra_content", extra)
                        put(
                            "function",
                            buildJsonObject {
                                if (name != null) put("name", name)
                                if (arguments != null) put("arguments", arguments)
                            },
                        )
                    },
                )
            },
        )
    }

    private fun JsonObject.messages(): List<JsonObject> = getValue("messages").jsonArray.map { it.jsonObject }

    private fun JsonObject.text(name: String): String? = (get(name) as? JsonPrimitive)?.takeIf { it.isString }?.content

    /** A search that answers with one excerpt, once. */
    private class OneCallTool(override val callLimit: Int = 1) : AskTool {
        override val name = "searchBook"
        override val toolDescription = "Search the book."
        override val parametersJsonSchema: String get() = BookSearchTool.PARAMETERS_JSON_SCHEMA
        val asked: MutableList<String> = Collections.synchronizedList(ArrayList())

        override suspend fun call(query: String): String {
            asked += query
            return "[9] (Section 3) The rabbit hurried by."
        }
    }

    // Swift's suite

    @Test
    fun `streams delta content, ignores reasoning and empty keepalives, and sends no Authorization when keyless`() {
        stub.reply(
            Sse.chat(
                // An empty keepalive, as oMLX sends while it reads the prompt.
                Sse.chatDelta(buildJsonObject { put("role", "assistant"); put("content", "") }),
                // Reasoning never reaches the answer.
                Sse.chatDelta(buildJsonObject { put("reasoning_content", "Let me think...") }),
                Sse.chatDelta(buildJsonObject { put("reasoning", "More hidden thought") }),
                Sse.chatContent("Alice "),
                Sse.chatContent("fell.", finish = "stop"),
                Sse.chatUsage(prompt = 120, completion = 14, reasoning = 10),
                "[DONE]",
            ),
        )
        assertEquals(listOf("Alice ", "Alice fell."), snapshots(model()))
        val sent = stub.requests().single()
        assertNull("no key, no Authorization header", sent.headers["Authorization"])
        assertNull(sent.body["temperature"])
        assertNull(sent.body["top_p"])
        assertNull(sent.body["reasoning_effort"])
        assertNull(sent.body["store"])
        assertEquals(4_000, sent.body.getValue("max_tokens").jsonPrimitive.content.toInt())
        assertEquals("system", sent.body.messages().first().text("role"))
        assertEquals("true", sent.body.getValue("stream_options").jsonObject.getValue("include_usage").jsonPrimitive.content)
    }

    @Test
    fun `reads every count a server reports, under one set of names`() {
        val turn = ChatCompletionsWire.Turn()
        turn.apply(
            ServerSentEvent(
                null,
                """{"choices":[],"usage":{"prompt_tokens":120,"completion_tokens":14,"prompt_tokens_details":{"cached_tokens":80},"completion_tokens_details":{"reasoning_tokens":10}}}""",
            ),
        )
        assertEquals(mapOf("input_tokens" to "120", "output_tokens" to "14", "cached_tokens" to "80", "reasoning_tokens" to "10"), turn.usage)
        assertFalse(turn.sawDone)
        turn.apply(ServerSentEvent(null, "[DONE]"))
        assertTrue(turn.sawDone)
    }

    @Test
    fun `the request goes to the address the reader typed, chat completions under it`() {
        stub.reply(Sse.chat(Sse.chatContent("Done.", finish = "stop"), "[DONE]"))
        snapshots(model(key = "secret-key"))
        val sent = stub.requests().single()
        assertEquals("/v1/chat/completions", sent.path)
        assertEquals("Bearer secret-key", sent.headers["Authorization"])
    }

    @Test
    fun `cuts away a leading think block, and the reasoning of a template that opened it itself`() {
        stub.reply(
            Sse.chat(
                Sse.chatContent("<thi"),
                Sse.chatContent("nk>secret chain"),
                Sse.chatContent(" of thought</th"),
                Sse.chatContent("ink>\n\nThe rabbit "),
                Sse.chatContent("ran.", finish = "stop"),
                "[DONE]",
            ),
        )
        assertEquals(listOf("The rabbit ", "The rabbit ran."), snapshots(model(key = "sk-local")))
    }

    /**
     * Finding 1: a chat template that opens `<think>` itself sends the
     * reasoning as plain text before `</think>`. Swift drew it as the answer
     * until `</think>` came (`["hidden chain of thought", "The rabbit ran."]`)
     * and its test read only the last snapshot. Every snapshot here.
     */
    @Test
    fun `a template's own think is never drawn, not even on the first question to a server`() {
        stub.reply(
            Sse.chat(
                Sse.chatContent("hidden chain "),
                Sse.chatContent("of thought"),
                Sse.chatContent("</think>\nThe rabbit "),
                Sse.chatContent("ran.", finish = "stop"),
                "[DONE]",
            ),
        )
        val answerer = model(key = "sk-local")
        assertEquals(listOf("The rabbit ", "The rabbit ran."), snapshots(answerer))
        assertEquals(
            ChatCompletionsWire.ThinkShape.IMPLICIT,
            ChatCompletionsWire.learnedShape(ChatCompletionsWire.shapeKey(stub.baseUrl, qwen.id, null)),
        )

        // Learned for this server and model, the next answer is held to its </think> too.
        stub.reply(Sse.chat(Sse.chatContent("more thought "), Sse.chatContent("still"), Sse.chatContent("</think>Answer two.", finish = "stop"), "[DONE]"))
        assertEquals(listOf("Answer two."), snapshots(answerer))
        // And a model rebuilt for it — another sheet, an edited account — knows it already.
        stub.reply(Sse.chat(Sse.chatContent("thinking"), Sse.chatContent("</think>Three."), Sse.chatContent(" Done.", finish = "stop"), "[DONE]"))
        assertEquals(listOf("Three.", "Three. Done."), snapshots(model(key = "sk-local")))
    }

    /**
     * Finding 13 of the Android review: an empty `reasoning_details` list,
     * which some servers send with every delta, was taken for reasoning kept
     * out of the answer, so a template's own think was drawn as it came and
     * the server learned as one that does not think aloud.
     */
    @Test
    fun `an empty reasoning_details list is not taken for reasoning kept apart`() {
        val empty = buildJsonObject { put("reasoning_details", JsonArray(emptyList())) }
        stub.reply(
            Sse.chat(
                Sse.chatDelta(empty),
                Sse.chatContent("hidden chain "),
                Sse.chatDelta(empty),
                Sse.chatContent("of thought"),
                Sse.chatContent("</think>\nThe rabbit "),
                Sse.chatContent("ran.", finish = "stop"),
                "[DONE]",
            ),
        )
        assertEquals(listOf("The rabbit ", "The rabbit ran."), snapshots(model(key = "sk-local")))
        assertEquals(
            ChatCompletionsWire.ThinkShape.IMPLICIT,
            ChatCompletionsWire.learnedShape(ChatCompletionsWire.shapeKey(stub.baseUrl, qwen.id, null)),
        )
    }

    @Test
    fun `an unknown server's first answer is held whole, and once it is known not to think aloud it streams`() {
        stub.reply(Sse.chat(Sse.chatContent("Alpha "), Sse.chatContent("beta.", finish = "stop"), "[DONE]"))
        val answerer = model()
        assertEquals("held until the turn ended", listOf("Alpha beta."), snapshots(answerer))
        stub.reply(Sse.chat(Sse.chatContent("Gamma "), Sse.chatContent("delta.", finish = "stop"), "[DONE]"))
        assertEquals(listOf("Gamma ", "Gamma delta."), snapshots(answerer))
    }

    @Test
    fun `runs searchBook across a name sent a letter at a time, and keeps tools once the conversation holds a search`() {
        stub.reply(
            Sse.chat(
                Sse.chatDelta(toolCall("call_abc", "searchBo", "{\"query\":")),
                // The repeated letter is not dropped: "searchBook", never "searchBok".
                Sse.chatDelta(toolCall(null, "o", "\"rabbit\"}")),
                Sse.chatDelta(toolCall(null, "k", null), finish = "tool_calls"),
                "[DONE]",
            ),
        )
        stub.reply(Sse.chat(Sse.chatContent("It hurried.\nSources: 9", finish = "stop"), "[DONE]"))
        val tool = OneCallTool()
        val result = snapshots(model(key = "secret-key"), listOf(tool))
        assertEquals("It hurried.\nSources: 9", result.last())
        assertEquals(listOf("rabbit"), tool.asked)

        val requests = stub.requests()
        assertEquals(2, requests.size)
        assertEquals("Bearer secret-key", requests[0].headers["Authorization"])
        assertTrue(requests[0].body.containsKey("tools"))
        // Strict servers require `tools` whenever the conversation holds a search.
        assertTrue(requests[1].body.containsKey("tools"))
        val messages = requests[1].body.messages()
        assertEquals("assistant", messages[2].text("role"))
        assertEquals("", messages[2].text("content"))
        assertEquals("tool", messages[3].text("role"))
        assertEquals("call_abc", messages[3].text("tool_call_id"))
    }

    @Test
    fun `asks again without tools on a 400, keeping the usage report`() {
        stub.reply("{\"error\":\"This model does not support tools\"}", status = 400)
        stub.reply(Sse.chat(Sse.chatContent("Answered cleanly.", finish = "stop"), "[DONE]"))
        assertEquals(listOf("Answered cleanly."), snapshots(model(), listOf(OneCallTool(callLimit = 2))))
        val requests = stub.requests()
        assertEquals(2, requests.size)
        assertTrue(requests[0].body.containsKey("tools"))
        assertFalse(requests[1].body.containsKey("tools"))
        assertTrue(requests[1].body.containsKey("stream_options"))
    }

    @Test
    fun `a prompt the server cut without a word fails as too much context, draws nothing, and spares a CJK book`() {
        val huge = "The rabbit ran across the field. ".repeat(1_200)
        stub.reply(
            Sse.chat(
                Sse.chatContent("Half-blind answer.", finish = "stop"),
                Sse.chatUsage(prompt = 4_096, completion = 20),
                "[DONE]",
            ),
        )
        val thread = AskThread()
        val drawn = Collections.synchronizedList(ArrayList<String>())
        val error = failure {
            runBlocking {
                model(unreported).answer("R", huge, emptyList(), AskGenerationOptions(maximumResponseTokens = 8_000, thread = thread)).collect { drawn += it }
            }
        }
        assertEquals(AskFailure.TooMuchContext, error)
        assertTrue("the first turn to an unreported window is held until its count passes", drawn.isEmpty())
        assertTrue(thread.isFull)
        assertNull(thread.items)
        // Finding 7: a cap is sent even where the window is unreported.
        assertEquals(8_000, stub.requests().single().body.getValue("max_tokens").jsonPrimitive.content.toInt())

        // A healthy CJK book (about 0.55 tokens a Han character) is not taken for a cut one.
        val cjk = "兔子跑过了田野。".repeat(1_000)
        stub.reply(Sse.chat(Sse.chatContent("兔子跑了。", finish = "stop"), Sse.chatUsage(prompt = 4_400, completion = 10), "[DONE]"))
        assertEquals(listOf("兔子跑了。"), snapshots(model(unreported), prompt = cjk))
    }

    /**
     * Finding 2: Ollama keeps a search's turn inside its window by dropping
     * the oldest message — the one with the question and the excerpts — and
     * reports fewer prompt tokens than the turn before. Swift took the drop
     * for cache accounting, skipped the check, and kept an answer to a
     * question the model never saw.
     */
    @Test
    fun `a search's turn the server cut is caught too`() {
        val prompt = "The rabbit ran across the field. ".repeat(1_800)
        stub.reply(
            Sse.chat(
                Sse.chatDelta(toolCall("call_1", "searchBook", "{\"query\":\"rabbit\"}"), finish = "tool_calls"),
                Sse.chatUsage(prompt = 15_000, completion = 12),
                "[DONE]",
            ),
        )
        stub.reply(
            Sse.chat(
                Sse.chatContent("Half-blind answer.", finish = "stop"),
                Sse.chatUsage(prompt = 3_800, completion = 20),
                "[DONE]",
            ),
        )
        val thread = AskThread()
        val error = failure {
            runBlocking { model(unreported).answer("R", prompt, listOf(OneCallTool()), AskGenerationOptions(thread = thread)).toList() }
        }
        assertEquals(AskFailure.TooMuchContext, error)
        assertTrue(thread.isFull)
        thread.keep()
        assertNull("the answer to a question the model never saw is not kept", thread.items)
    }

    /** A search's two turns: the first calls searchBook and reports [first], the second answers and reports [second]. */
    private fun searchedTwice(first: String, second: String, thread: AskThread): Throwable? {
        val prompt = "The rabbit ran across the field. ".repeat(1_800)
        stub.reply(
            Sse.chat(
                Sse.chatDelta(toolCall("call_1", "searchBook", "{\"query\":\"rabbit\"}"), finish = "tool_calls"),
                first,
                "[DONE]",
            ),
        )
        stub.reply(Sse.chat(Sse.chatContent("A whole answer.", finish = "stop"), second, "[DONE]"))
        return failure {
            runBlocking { model(unreported).answer("R", prompt, listOf(OneCallTool()), AskGenerationOptions(thread = thread)).toList() }
        }
    }

    /**
     * Finding 1 of the Android review: a server that counts only what it had
     * not cached reports a search's second turn as a small part of the first,
     * and the guard of finding 2 took that for a cut. Where the server says
     * how much it served from its cache, the two together are its count, and
     * the larger count is the conversation's size from then on.
     */
    @Test
    fun `a search's turn counted apart from its cache is not taken for a cut, and the larger count stands`() {
        val thread = AskThread()
        val error = searchedTwice(
            first = Sse.chatUsage(prompt = 15_000, completion = 12),
            second = Sse.chatUsage(prompt = 600, completion = 20, cached = 14_600),
            thread = thread,
        )
        assertNull("$error", error)
        assertFalse(thread.isFull)
        thread.keep()
        assertTrue(thread.items!!.isNotEmpty())
        // The conversation is the size the two counts make, never the 600 left once the cache was taken out.
        assertTrue("${thread.committedTokens}", thread.committedTokens!! >= 15_200)
    }

    /**
     * A cut that dropped the oldest messages keeps only the instructions in
     * the server's cache, so a small cached count does not hide it.
     */
    @Test
    fun `a search's turn the server cut is caught though its cache kept the instructions`() {
        val thread = AskThread()
        val error = searchedTwice(
            first = Sse.chatUsage(prompt = 15_000, completion = 12),
            second = Sse.chatUsage(prompt = 3_800, completion = 20, cached = 300),
            thread = thread,
        )
        assertEquals(AskFailure.TooMuchContext, error)
        assertTrue(thread.isFull)
    }

    @Test
    fun `sends back reasoning and thought signatures within a search, not in what a follow-up replays`() {
        stub.reply(
            Sse.chat(
                Sse.chatDelta(buildJsonObject { put("reasoning_content", "Let me search.") }),
                Sse.chatDelta(
                    toolCall(
                        "call_sig", "searchBook", "{\"query\":\"rabbit\"}",
                        extra = buildJsonObject { put("google", buildJsonObject { put("thought_signature", "sig_xyz") }) },
                    ),
                    finish = "tool_calls",
                ),
                "[DONE]",
            ),
        )
        stub.reply(Sse.chat(Sse.chatContent("Found it.", finish = "stop"), "[DONE]"))
        val thread = AskThread()
        val result = snapshots(model(key = "k"), listOf(OneCallTool()), AskGenerationOptions(thread = thread))
        assertEquals("Found it.", result.last())
        val second = stub.requests().last().body.messages()
        assertEquals("Let me search.", second[2].text("reasoning_content"))
        val call = second[2].getValue("tool_calls").jsonArray.first().jsonObject
        assertEquals("sig_xyz", call.getValue("extra_content").jsonObject.getValue("google").jsonObject.text("thought_signature"))
        thread.keep()
        val saved = thread.items!!.map { it.jsonObject }
        assertNull("reasoning is left out of what is replayed", saved[1]["reasoning_content"])
        assertEquals(listOf("user", "assistant", "tool", "assistant"), saved.map { it.text("role") })
    }

    @Test
    fun `asks again without tools when OpenRouter has no endpoint for them`() {
        stub.reply("{\"error\":{\"code\":404,\"message\":\"No endpoints found that support tool use\"}}", status = 404)
        stub.reply(Sse.chat(Sse.chatContent("Found it.", finish = "stop"), "[DONE]"))
        assertEquals(listOf("Found it."), snapshots(model(key = "k"), listOf(OneCallTool(callLimit = 2))))
        val requests = stub.requests()
        assertEquals(2, requests.size)
        assertFalse(requests[1].body.containsKey("tools"))
    }

    @Test
    fun `a 402 in the stream is out of credit, and a stream that stops short could not be reached`() {
        stub.reply(Sse.chat("{\"error\":{\"code\":402,\"message\":\"Insufficient credits\"}}"))
        assertEquals(AskFailure.OutOfCredit, failure { snapshots(model(key = "k")) })
        stub.reply(Sse.chat(Sse.chatContent("Half a sent")))
        assertEquals(AskFailure.ProviderUnreachable, failure { snapshots(model(key = "k")) })
    }

    @Test
    fun `a Thinking level is sent as reasoning_effort, and asked again without it when refused`() {
        stub.reply("{\"error\":{\"message\":\"Unsupported parameter: reasoning_effort\"}}", status = 400)
        stub.reply(Sse.chat(Sse.chatContent("Found it.", finish = "stop"), "[DONE]"))
        val result = snapshots(model(key = "k"), listOf(OneCallTool(callLimit = 2)), AskGenerationOptions(reasoningEffort = "xhigh"))
        assertEquals(listOf("Found it."), result)
        val requests = stub.requests()
        assertEquals(2, requests.size)
        assertEquals("xhigh", requests[0].body.text("reasoning_effort"))
        assertNull(requests[1].body["reasoning_effort"])
        assertTrue(requests[1].body.containsKey("tools"))
        assertTrue(requests[1].body.containsKey("stream_options"))
    }

    @Test
    fun `an overflow in the stream is too much context, and reasoning is not counted in the conversation`() {
        val overflow = Sse.chat("{\"error\":{\"message\":\"request exceeds n_ctx\",\"code\":400,\"type\":\"exceed_context_size_error\"}}")
        // Asked once more without the cap (finding 11), and then said.
        stub.reply(overflow)
        stub.reply(overflow)
        assertEquals(AskFailure.TooMuchContext, failure { snapshots(model()) })
        val requests = stub.requests()
        assertEquals(2, requests.size)
        assertTrue(requests[0].body.containsKey("max_tokens"))
        assertFalse(requests[1].body.containsKey("max_tokens"))

        stub.reply(
            Sse.chat(
                Sse.chatDelta(buildJsonObject { put("reasoning_content", "lots of thinking") }),
                Sse.chatContent("Short answer.", finish = "stop"),
                Sse.chatUsage(prompt = 1_000, completion = 1_520, reasoning = 1_500),
                "[DONE]",
            ),
        )
        val thread = AskThread()
        snapshots(model(), options = AskGenerationOptions(thread = thread))
        thread.keep()
        assertEquals(1_020, thread.committedTokens)
    }

    @Test
    fun `a follow-up replays the conversation as plain messages`() {
        stub.reply(Sse.chat(Sse.chatContent("First answer.", finish = "stop"), "[DONE]"))
        stub.reply(Sse.chat(Sse.chatContent("Second answer.", finish = "stop"), "[DONE]"))
        val answerer = model()
        val thread = AskThread()
        runBlocking { answerer.answer("R", "Q1", emptyList(), AskGenerationOptions(thread = thread)).toList() }
        thread.keep()
        runBlocking { answerer.answer("R", "Q2", emptyList(), AskGenerationOptions(thread = thread)).toList() }
        val second = stub.requests()[1].body.messages()
        assertEquals(listOf("system", "user", "assistant", "user"), second.map { it.text("role") })
        assertEquals("Q1", second[1].text("content"))
        assertEquals("First answer.", second[2].text("content"))
        assertEquals("Q2", second[3].text("content"))
    }

    @Test
    fun `reads an address as an API root, and refuses one with credentials in it`() {
        fun normal(raw: String) = ProviderKind.normalizeOpenAiCompatibleBaseUrl(raw)?.toString()
        assertEquals("http://localhost:11434/v1/", normal("http://localhost:11434"))
        assertEquals("http://127.0.0.1:8800/v1/", normal("http://127.0.0.1:8800/v1"))
        assertEquals("https://openrouter.ai/api/v1/", normal("https://openrouter.ai/api/v1/"))
        assertEquals("http://192.168.1.5:1234/v1/", normal("http://192.168.1.5:1234/v1/chat/completions"))
        assertEquals("http://192.168.1.5:1234/v1/", normal("  http://192.168.1.5:1234/v1/models?x=1#top "))
        assertNull(normal("https://user:pass@example.com/v1"))
        assertNull(normal("ftp://example.com/v1"))
        assertNull(normal("not a url"))
        assertNull(normal("http:192.168.1.5"))
        assertNull(normal(""))
        assertTrue(ProviderKind.isLoopbackHost("http://127.0.0.1:8800/v1/".toHttpUrl()))
        assertTrue(ProviderKind.isLoopbackHost("http://localhost:11434/v1/".toHttpUrl()))
        assertTrue(ProviderKind.isLoopbackHost("http://[::1]:11434/v1/".toHttpUrl()))
        assertFalse(ProviderKind.isLoopbackHost("http://192.168.1.20:11434/v1/".toHttpUrl()))
        assertEquals("192.168.1.20:11434", ProviderKind.serverDisplayHost("http://192.168.1.20:11434/v1/".toHttpUrl()))
        assertEquals("openrouter.ai", ProviderKind.serverDisplayHost("https://openrouter.ai/api/v1/".toHttpUrl()))
        assertEquals("your AI server", ProviderKind.serverDisplayHost(null))
    }

    @Test
    fun `reads a model list as an object or a bare array, ignores n_ctx_train, and puts embeddings last`() = runBlocking {
        stub.reply(
            """
            {"data":[
                {"id":"nomic-embed-text","context_length":8192},
                {"id":"Qwen4-35B-A3B-oQ6e-mtp","max_model_len":524288},
                {"id":"llama3.2:latest"},
                {"id":"deepseek/deepseek-r1","context_length":131072.0},
                {"id":"local-gguf","meta":{"n_ctx_train":131072}},
                {"id":"served","meta":{"n_ctx":16384}}
            ]}
            """.trimIndent(),
            contentType = "application/json",
        )
        val models = ProviderCatalog.models(ProviderKind.OPENAI_COMPATIBLE, "", stub.client, stub.baseUrl)
        val byId = models.associateBy { it.id }
        assertEquals("nomic-embed-text", models.last().id)
        assertEquals(524_288, byId.getValue("Qwen4-35B-A3B-oQ6e-mtp").contextSize)
        assertTrue(byId.getValue("Qwen4-35B-A3B-oQ6e-mtp").hasReportedContextSize)
        assertEquals(ProviderCatalog.DEFAULT_OPENAI_COMPATIBLE_CONTEXT_SIZE, byId.getValue("llama3.2:latest").contextSize)
        assertFalse(byId.getValue("llama3.2:latest").hasReportedContextSize)
        assertEquals(131_072, byId.getValue("deepseek/deepseek-r1").contextSize)
        // What the model was trained to is not what the server loaded.
        assertFalse(byId.getValue("local-gguf").hasReportedContextSize)
        assertEquals(16_384, byId.getValue("served").contextSize)
        assertNull("no key, no Authorization header", stub.requests().single().headers["Authorization"])

        // Together AI's bare array.
        stub.reply("""[{"id":"meta-llama/Llama-3.3-70B-Instruct-Turbo","context_length":131072}]""", contentType = "application/json")
        val together = ProviderCatalog.models(ProviderKind.OPENAI_COMPATIBLE, "tok", stub.client, stub.baseUrl)
        assertEquals("meta-llama/Llama-3.3-70B-Instruct-Turbo", together.first().id)
        assertEquals(131_072, together.first().contextSize)
    }

    /**
     * Finding 4 of the Android review: Ollama's own list names each model by
     * `name` and `model`, with no `id`. Swift's parse wants an `id`, dropped
     * every entry, and said the server listed no models.
     */
    @Test
    fun `reads Ollama's own list, whose models have a name and no id`() = runBlocking {
        stub.reply(
            """{"models":[{"name":"llama3:latest","model":"llama3:latest","size":4661224676},{"name":"qwen3:32b"}]}""",
            contentType = "application/json",
        )
        val models = ProviderCatalog.models(ProviderKind.OPENAI_COMPATIBLE, "", stub.client, stub.baseUrl)
        assertEquals(setOf("llama3:latest", "qwen3:32b"), models.map { it.id }.toSet())
        assertEquals("llama3:latest", models.first { it.id == "llama3:latest" }.displayName)
        assertFalse(models.first().hasReportedContextSize)
    }

    /**
     * Finding 9's part Android can fix without a paid request: a redirect at
     * the address is said to be one, and not offered a model typed in, since
     * every question would fail the same way. A missing list may be the wrong
     * path, and says so beside the way to type a model in. Connect still only
     * proves the list answers, not that a question will (PORTING.md).
     */
    @Test
    fun `a redirect, a missing list and a refused key each say what they are`() = runBlocking {
        suspend fun failing(status: Int): ProviderCatalog.Failure? = try {
            stub.reply("{}", status = status)
            ProviderCatalog.models(ProviderKind.OPENAI_COMPATIBLE, "k", stub.client, stub.baseUrl)
            null
        } catch (failure: ProviderCatalog.Failure) {
            failure
        }
        val redirect = failing(301)
        assertEquals(ProviderCatalog.Failure.Redirected, redirect)
        assertFalse(redirect!!.allowsManualModel)
        assertTrue(redirect.message(ProviderKind.OPENAI_COMPATIBLE).contains("redirects"))
        val missing = failing(404)
        assertEquals(ProviderCatalog.Failure.CannotListModels, missing)
        assertTrue(missing!!.allowsManualModel)
        assertTrue(missing.message(ProviderKind.OPENAI_COMPATIBLE).contains("Check the address"))
        val refused = failing(401)
        assertEquals(ProviderCatalog.Failure.KeyRefused, refused)
        assertFalse(refused!!.allowsManualModel)
        assertEquals("Your AI server didn't accept that API key. Check it and try again.", refused.message(ProviderKind.OPENAI_COMPATIBLE))
    }

    @Test
    fun `a server's errors mean what they say`() {
        fun failure(status: Int, body: String) = ProviderHttp.failure(ProviderKind.OPENAI_COMPATIBLE, ProviderHttp.ApiError.parse(status, body))
        assertEquals(
            AskFailure.TooMuchContext,
            failure(400, "{\"error\":{\"code\":400,\"type\":\"exceed_context_size_error\",\"message\":\"request exceeds the available context size\"}}"),
        )
        assertEquals(AskFailure.TooMuchContext, failure(400, "{\"error\":\"The prompt exceeds context length\"}"))
        assertEquals(AskFailure.ModelUnavailable, failure(400, "{\"error\":\"No models loaded\"}"))
        assertEquals(AskFailure.TooMuchContext, failure(422, "{\"detail\":\"This model's maximum context length is 8192 tokens\"}"))
        assertEquals(AskFailure.KeyRefused, failure(401, "{\"message\":\"bad key\"}"))
        assertEquals(AskFailure.Busy, failure(503, "{}"))
        assertEquals("404", ProviderHttp.ApiError.parse(404, "{\"error\":{\"code\":404,\"message\":\"m\"}}").code)
        assertEquals("Not Found", ProviderHttp.ApiError.parse(404, "{\"detail\":\"Not Found\"}").message)
    }

    /**
     * Finding 5 of the Android review: a FastAPI server's 422 names what it
     * refused in a list under `detail`. Swift read `detail` only as a string,
     * found no message, could not tell which parameter was refused, and asked
     * again with everything dropped at once — the search and the cap with it.
     * Here the one it names is dropped, and the rest are sent again.
     */
    @Test
    fun `a FastAPI refusal of one parameter drops that one alone`() {
        val parsed = ProviderHttp.ApiError.parse(
            422,
            """{"detail":[{"type":"extra_forbidden","loc":["body","reasoning_effort"],"msg":"Extra inputs are not permitted","input":"high"}]}""",
        )
        assertEquals("body.reasoning_effort: Extra inputs are not permitted", parsed.message)

        stub.reply(
            """{"detail":[{"type":"extra_forbidden","loc":["body","reasoning_effort"],"msg":"Extra inputs are not permitted","input":"high"}]}""",
            status = 422,
        )
        stub.reply(Sse.chat(Sse.chatContent("Found it.", finish = "stop"), "[DONE]"))
        val result = snapshots(model(), listOf(OneCallTool(callLimit = 2)), AskGenerationOptions(maximumResponseTokens = 4_000, reasoningEffort = "high"))
        assertEquals(listOf("Found it."), result)
        val requests = stub.requests()
        assertEquals(2, requests.size)
        assertEquals("high", requests[0].body.text("reasoning_effort"))
        assertNull(requests[1].body["reasoning_effort"])
        assertTrue("the search is still offered", requests[1].body.containsKey("tools"))
        assertTrue("and the cap still sent", requests[1].body.containsKey("max_tokens"))
        assertTrue(requests[1].body.containsKey("stream_options"))
    }

    /**
     * Finding 3: a rate limit whose message speaks of tokens is a rate limit,
     * on a reader's own server as on the other two. Swift read the context
     * first and told the reader to raise the server's context length — and
     * latched a follow-up's conversation full.
     */
    @Test
    fun `a rate limit that speaks of tokens is a rate limit, not too much context`() {
        val message = "Rate limit reached: too many tokens per minute"
        for (kind in ProviderKind.entries) {
            assertEquals("$kind", AskFailure.RateLimited, ProviderHttp.failure(kind, ProviderHttp.ApiError(429, message = message)))
        }
        // Mid-stream, where no status comes with it.
        stub.reply(Sse.chat("{\"error\":{\"message\":\"$message\",\"type\":\"tokens\"}}"))
        val thread = AskThread().apply {
            propose(listOf(obj("{\"role\":\"user\",\"content\":\"Q1\"}")), totalTokens = 10)
            keep()
        }
        assertEquals(AskFailure.RateLimited, failure { snapshots(model(), options = AskGenerationOptions(thread = thread)) })
        assertFalse("a rate limit does not end the conversation", thread.isFull)
        assertEquals("not asked again without its cap either", 1, stub.requests().size)
        // A message that says it is a rate limit is one whatever its status.
        assertEquals(
            AskFailure.RateLimited,
            ProviderHttp.failure(ProviderKind.OPENAI_COMPATIBLE, ProviderHttp.ApiError(500, message = message)),
        )
    }

    /**
     * Finding 11 of the Android review: LM Studio says its window ran out as
     * a bare string, in the stream or with a 500. Only a 400 or a 422 was read
     * for it, so the reader was told the server could not be reached, the
     * question was never asked again without its cap, and a follow-up's
     * conversation was never closed. Swift read the message whatever the
     * status; so does this, but for a rate limit's (finding 3).
     */
    @Test
    fun `a window that ran out is too much context whatever the status, in the stream or not`() {
        val said = "Trying to keep the first 9000 tokens when context the overflows. However, the model is loaded with context length of only 4096 tokens, which is not enough."
        val streamed = Sse.chat("{\"error\":\"$said\"}")
        stub.reply(streamed)
        stub.reply(streamed)
        assertEquals(AskFailure.TooMuchContext, failure { snapshots(model()) })
        val requests = stub.requests()
        assertEquals("asked once more without the cap (finding 11 of the Swift review)", 2, requests.size)
        assertTrue(requests[0].body.containsKey("max_tokens"))
        assertFalse(requests[1].body.containsKey("max_tokens"))

        assertEquals(
            AskFailure.TooMuchContext,
            ProviderHttp.failure(ProviderKind.OPENAI_COMPATIBLE, ProviderHttp.ApiError.parse(500, "{\"error\":\"$said\"}")),
        )
        // A 429 that speaks of the window is still a rate limit.
        assertEquals(
            AskFailure.RateLimited,
            ProviderHttp.failure(ProviderKind.OPENAI_COMPATIBLE, ProviderHttp.ApiError.parse(429, "{\"error\":\"$said\"}")),
        )
    }

    /**
     * Finding 6: OpenRouter sends a reasoning detail's signature in a delta of
     * its own. Swift joined text alone, so the signature became an entry of
     * its own and the reasoning sent back was not what the model produced,
     * which Anthropic refuses with a 400.
     */
    @Test
    fun `OpenRouter's reasoning details are put back together field by field, and sent back as one`() {
        fun details(vararg entries: String) = Sse.chatDelta(obj("{\"reasoning_details\":[${entries.joinToString(",")}]}"))
        stub.reply(
            Sse.chat(
                details("{\"type\":\"reasoning.text\",\"text\":\"\",\"signature\":\"\",\"index\":0,\"format\":\"anthropic-claude-v1\"}"),
                details("{\"type\":\"reasoning.text\",\"text\":\"Let me \",\"index\":0}"),
                details("{\"type\":\"reasoning.text\",\"text\":\"search.\",\"index\":0}"),
                details("{\"type\":\"reasoning.text\",\"signature\":\"EqcD\",\"index\":0}"),
                // No index: never joined to anything.
                details("{\"type\":\"reasoning.encrypted\",\"data\":\"abc\"}"),
                details("{\"type\":\"reasoning.encrypted\",\"data\":\"def\"}"),
                Sse.chatDelta(toolCall("call_r", "searchBook", "{\"query\":\"rabbit\"}"), finish = "tool_calls"),
                "[DONE]",
            ),
        )
        stub.reply(Sse.chat(Sse.chatContent("Found it.", finish = "stop"), "[DONE]"))
        val thread = AskThread()
        snapshots(model(key = "or-key"), listOf(OneCallTool()), AskGenerationOptions(thread = thread))
        val sentBack = stub.requests()[1].body.messages()[2].getValue("reasoning_details") as JsonArray
        assertEquals(
            listOf(
                obj("{\"type\":\"reasoning.text\",\"text\":\"Let me search.\",\"signature\":\"EqcD\",\"index\":0,\"format\":\"anthropic-claude-v1\"}"),
                obj("{\"type\":\"reasoning.encrypted\",\"data\":\"abc\"}"),
                obj("{\"type\":\"reasoning.encrypted\",\"data\":\"def\"}"),
            ),
            sentBack.map { it.jsonObject },
        )
        thread.keep()
        assertTrue(thread.items!!.none { it.jsonObject.containsKey("reasoning_details") })
    }

    /**
     * Finding 7: a reasoning model cut off by its cap was told only "couldn't
     * answer that one". The cap is sized for thinking, larger at a higher
     * level; a turn cut at the cap says it was cut off; one that stopped far
     * short of it ran out of window.
     */
    @Test
    fun `a cap sized for thinking, and an answer cut off says so`() {
        stub.reply(Sse.chat(Sse.chatContent("Okay, so", finish = "length"), Sse.chatUsage(prompt = 900, completion = 16_000), "[DONE]"))
        val error = failure {
            snapshots(model(unreported), options = AskGenerationOptions(maximumResponseTokens = 8_000, reasoningEffort = "high"))
        }
        assertEquals(AskFailure.Other(ChatCompletionsWire.CUT_OFF), error)
        assertTrue(ChatCompletionsWire.CUT_OFF.contains("cut off"))
        assertEquals(16_000, stub.requests().single().body.getValue("max_tokens").jsonPrimitive.content.toInt())

        // Stopped far short of the cap: the server's window ran out.
        stub.reply(Sse.chat(Sse.chatContent("Okay", finish = "length"), Sse.chatUsage(prompt = 900, completion = 300), "[DONE]"))
        val thread = AskThread()
        assertEquals(
            AskFailure.TooMuchContext,
            failure { snapshots(model(unreported), options = AskGenerationOptions(maximumResponseTokens = 8_000, thread = thread)) },
        )
        assertTrue(thread.isFull)
        assertEquals(8_000, ChatCompletionsWire.responseCap(null, 8_000))
        assertEquals(24_000, ChatCompletionsWire.responseCap("xhigh", 8_000))
    }

    /** Finding 10: a call from a turn cut off by its length is never run, nor one whose arguments did not finish. */
    @Test
    fun `a search cut off with its turn is not run`() {
        stub.reply(
            Sse.chat(
                Sse.chatDelta(toolCall("call_cut", "searchBook", "{\"query\":\"the white rab"), finish = "length"),
                "[DONE]",
            ),
        )
        val tool = OneCallTool()
        assertEquals(AskFailure.Other(ChatCompletionsWire.CUT_OFF), failure { snapshots(model(), listOf(tool)) })
        assertTrue("the cut-off call was not run", tool.asked.isEmpty())

        stub.reply(Sse.chat(Sse.chatDelta(toolCall("call_bad", "searchBook", "{\"query\":"), finish = "tool_calls"), "[DONE]"))
        assertEquals(AskFailure.Other(ProviderHttp.couldNotAnswer(ProviderKind.OPENAI_COMPATIBLE)), failure { snapshots(model(), listOf(tool)) })
        assertTrue(tool.asked.isEmpty())
        assertEquals(2, stub.requests().size)
    }

    /**
     * Finding 11: vLLM refuses the prompt and the cap together as too long
     * when the prompt alone fits. Asked once more without the cap; Swift told
     * the reader the server had run out of context.
     */
    @Test
    fun `a prompt too long only with its cap is asked again without it`() {
        stub.reply(
            "{\"error\":{\"message\":\"'max_tokens' is too large: 7700. This model's maximum context length is 32768 tokens and your request has 30000 input tokens\"}}",
            status = 400,
        )
        stub.reply(Sse.chat(Sse.chatContent("It fit.", finish = "stop"), "[DONE]"))
        assertEquals(listOf("It fit."), snapshots(model()))
        val requests = stub.requests()
        assertTrue(requests[0].body.containsKey("max_tokens"))
        assertFalse(requests[1].body.containsKey("max_tokens"))
    }

    /**
     * Finding 12: once the searches are spent the model is told to answer —
     * `tool_choice: none`, and the refused call says so — and one that
     * searches regardless (Ollama ignores `tool_choice`) is stopped, not let
     * spend every turn left as Swift's did.
     */
    @Test
    fun `once the searches are spent the model is told to answer, and stopped if it will not`() {
        val call = { id: String -> Sse.chat(Sse.chatDelta(toolCall(id, "searchBook", "{\"query\":\"$id\"}"), finish = "tool_calls"), "[DONE]") }
        stub.reply(call("first"))
        stub.reply(call("again"))
        stub.reply(Sse.chat(Sse.chatContent("It hurried.\nSources: 9", finish = "stop"), "[DONE]"))
        val tool = OneCallTool()
        assertEquals("It hurried.\nSources: 9", snapshots(model(), listOf(tool)).last())
        assertEquals(listOf("first"), tool.asked)
        var requests = stub.requests()
        assertEquals(3, requests.size)
        assertNull(requests[0].body["tool_choice"])
        assertEquals("none", requests[1].body.text("tool_choice"))
        assertEquals("none", requests[2].body.text("tool_choice"))
        val refusal = requests[2].body.messages().last()
        assertEquals("tool", refusal.text("role"))
        assertTrue(refusal.text("content")!!.contains(ChatCompletionsWire.ANSWER_NOW))

        // Searching after it was told not to: stopped at once.
        stub.reply(call("a"))
        stub.reply(call("b"))
        stub.reply(call("c"))
        assertEquals(
            AskFailure.Other(ProviderHttp.couldNotAnswer(ProviderKind.OPENAI_COMPATIBLE)),
            failure { snapshots(model(), listOf(OneCallTool())) },
        )
        requests = stub.requests()
        assertEquals("three requests, not every turn left", 6, requests.size)
    }

    @Test
    fun `a server that refuses tool_choice is asked again without it`() {
        stub.reply(Sse.chat(Sse.chatDelta(toolCall("call_1", "searchBook", "{\"query\":\"rabbit\"}"), finish = "tool_calls"), "[DONE]"))
        stub.reply("{\"error\":{\"message\":\"tool_choice is not supported\"}}", status = 400)
        stub.reply(Sse.chat(Sse.chatContent("Answered.", finish = "stop"), "[DONE]"))
        assertEquals("Answered.", snapshots(model(), listOf(OneCallTool())).last())
        val requests = stub.requests()
        assertEquals("none", requests[1].body.text("tool_choice"))
        assertNull(requests[2].body["tool_choice"])
        assertTrue("tools stay, the conversation holds a search", requests[2].body.containsKey("tools"))
    }

    @Test
    fun `every server model is asked with passages at the provider sizes, and a Thinking level`() {
        val small = AskProfile.provider(ProviderModel(id = "llama-8b", displayName = "Llama 8B", contextSize = 32_768), ProviderKind.OPENAI_COMPATIBLE)
        assertEquals(AskProfile.ContextShape.PASSAGES, small.shape)
        assertTrue(small.usesSearchTool)
        assertEquals(60, small.excerptLimit)
        assertEquals(40, small.recencyPassages)
        assertEquals(20_000, small.passageCeiling)
        assertEquals(8_000, small.responseTokens)
        assertEquals(AskPromptBuilder.openAiCompatibleReminder, small.reminder)
        assertNull(small.reasoningEffort)
        val large = AskProfile.provider(ProviderModel(id = "qwen4", displayName = "Qwen4", contextSize = 524_288), ProviderKind.OPENAI_COMPATIBLE, reasoningEffort = "high")
        assertEquals(AskProfile.ContextShape.PASSAGES, large.shape)
        assertEquals(60, large.excerptLimit)
        assertEquals("high", large.reasoningEffort)
        val gpt = ProviderModel(id = "gpt-6.2-sol", displayName = "GPT-6.2 Sol", contextSize = 1_050_000)
        assertEquals(AskProfile.ContextShape.EVERYTHING_READ, AskProfile.provider(gpt, ProviderKind.OPENAI).shape)
        assertEquals(OpenAiCompatibleThinking.HIGH, OpenAiCompatibleThinking.fromRawValue("high"))
        assertEquals("a later build's level reads as the default", OpenAiCompatibleThinking.SERVER_DEFAULT, OpenAiCompatibleThinking.fromRawValue("ultra"))
        assertNull(OpenAiCompatibleThinking.SERVER_DEFAULT.wireValue)
        assertEquals("xhigh", OpenAiCompatibleThinking.XHIGH.wireValue)
    }

    @Test
    fun `a server's window is a fixed limit only when it reported one, and it is never asked again smaller`() {
        val reported = model()
        assertTrue(reported.hasFixedContextLimit)
        assertFalse(reported.retriesSmallerOnOverflow)
        assertEquals(1.25, reported.tokenScale, 0.0)
        assertFalse(model(unreported).hasFixedContextLimit)
        assertNull("no counting endpoint", runBlocking { reported.exactTokenCount("R", "P", emptyList()) })
        val claude = ProviderAnswerModel(ProviderKind.ANTHROPIC, qwen.copy(id = "claude"), "sk-ant-test-1", stub.client, stub.baseUrl)
        assertTrue(claude.hasFixedContextLimit)
        assertTrue(claude.retriesSmallerOnOverflow)
    }

    @Test
    fun `a server's failures are worded for a server`() {
        val server = AskAnswerer.OPENAI_COMPATIBLE
        assertEquals(
            "Your AI server ran out of context for that question. Start a new question, or raise its context length (at least 32K).",
            AskFailure.TooMuchContext.message("phone", server),
        )
        assertEquals("Couldn't reach your AI server. Check the address and your connection, then try again.", AskFailure.ProviderUnreachable.message("phone", server))
        assertEquals("Your AI server refused the API key. Check it in Settings › Ask AI.", AskFailure.KeyRefused.message("phone", server))
        assertEquals("Your AI server couldn't answer that one. Try again.", ProviderHttp.couldNotAnswer(ProviderKind.OPENAI_COMPATIBLE))
        // The other two are worded as they were.
        assertEquals("That question needed more of the book than fits. Try asking something narrower.", AskFailure.TooMuchContext.message("phone", AskAnswerer.OPENAI))
        assertEquals("Couldn't reach Anthropic. Check your connection and try again.", AskFailure.ProviderUnreachable.message("phone", AskAnswerer.ANTHROPIC))
    }
}
