package com.benjaminissa.issareader.ask

import com.benjaminissa.issareader.core.IssaJson
import com.benjaminissa.issareader.core.diagnostics.IssaLog
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray
import kotlinx.serialization.json.putJsonObject
import okhttp3.HttpUrl
import okhttp3.OkHttpClient

/**
 * The OpenAI Responses API, streamed, with the book's search tool.
 *
 * - **`store: false`.** OpenAI keeps nothing of the conversation as
 *   application state — only its own abuse-monitoring log, which no request
 *   can turn off. The price is that a search cannot continue a stored
 *   response: each turn sends the whole conversation again, the model's own
 *   output items (reasoning included, encrypted) exactly as they came.
 * - **The rules in a developer message** first in the input, where they
 *   outrank the reader's text and are cached with the prefix — OpenAI's
 *   guidance from GPT-6.2, under which the top-level `instructions` field is
 *   appended after the input and never cached.
 * - **No sampling parameters**, for parity with the Anthropic wire and because
 *   reasoning models refuse them.
 * - **`reasoning.effort` only on a reasoning model**, with its encrypted
 *   content asked for, and once more without either if the model turns it
 *   down.
 * - **One tool call per turn** (`parallel_tool_calls: false`).
 * - **A reader signed in with ChatGPT** (`isOAuth`) is sent neither
 *   `max_output_tokens` nor a cache breakpoint: plan usage refuses both with
 *   a 400. A token refused with a 401 is refreshed and the turn asked again,
 *   once a question.
 */
internal object OpenAiWire {
    /** Room for the answer and the reasoning before it (OpenAI counts both). */
    const val MAXIMUM_OUTPUT_TOKENS = 8_000

    fun effort(reasoning: AskGenerationOptions.Reasoning?): String = when (reasoning) {
        AskGenerationOptions.Reasoning.MODERATE -> "medium"
        AskGenerationOptions.Reasoning.DEEP -> "high"
        AskGenerationOptions.Reasoning.LIGHT, null -> "low"
    }

    /** The tools as OpenAI describes them: flat function tools, strict. */
    private fun toolList(tools: List<AskTool>): JsonArray = buildJsonArray {
        for (tool in tools) {
            val schema = tool.parametersJsonSchema?.let { runCatching { IssaJson.parseToJsonElement(it) }.getOrNull() } ?: continue
            add(
                buildJsonObject {
                    put("type", "function")
                    put("name", tool.name)
                    put("description", tool.toolDescription)
                    put("parameters", schema)
                    put("strict", true)
                },
            )
        }
    }

    /** The rules, as the developer message that opens the input. */
    private fun developer(instructions: String): JsonObject = buildJsonObject {
        put("role", "developer")
        put("content", instructions)
    }

    fun body(
        model: ProviderModel,
        instructions: String,
        input: List<JsonElement>,
        tools: List<AskTool>,
        options: AskGenerationOptions,
        sendsReasoning: Boolean,
        searchesLeft: Boolean = true,
        isOAuth: Boolean = false,
    ): String = buildJsonObject {
        put("model", model.id)
        put("input", JsonArray(listOf(developer(instructions)) + input))
        put("stream", true)
        put("store", false)
        // Sign in with ChatGPT (plan usage) refuses `max_output_tokens` outright
        // (HTTP 400 `invalid_parameter`); a key's request keeps it, and names
        // its conversation to OpenAI's cache.
        if (!isOAuth) {
            put("max_output_tokens", MAXIMUM_OUTPUT_TOKENS)
            options.thread?.let { put("prompt_cache_key", it.id) }
        }
        if (sendsReasoning) {
            putJsonObject("reasoning") { put("effort", effort(options.reasoning)) }
            // With nothing stored, a search's follow-up can only send the
            // model's reasoning back if it came with its encrypted content.
            putJsonArray("include") { add(JsonPrimitive("reasoning.encrypted_content")) }
        }
        val callable = toolList(tools)
        if (callable.isNotEmpty()) {
            put("tools", callable)
            put("parallel_tool_calls", false)
            if (!searchesLeft) put("tool_choice", "none")
        }
    }.toString()

    /** What `responses/input_tokens` is asked: the same developer message, input and tools the answer will be sent with. */
    fun countBody(model: ProviderModel, instructions: String, prompt: String, tools: List<AskTool>): String = buildJsonObject {
        put("model", model.id)
        putJsonArray("input") {
            add(developer(instructions))
            add(
                buildJsonObject {
                    put("role", "user")
                    put("content", prompt)
                },
            )
        }
        val callable = toolList(tools)
        if (callable.isNotEmpty()) put("tools", callable)
    }.toString()

    /**
     * The reader's message. With a cacheable prefix — everything read before
     * the chapter the reader is in — that part is its own block with an
     * explicit cache breakpoint at its end. GPT-6.2 caches only at
     * breakpoints, and by default sets one at the end of the last message,
     * after the question, so without this no two questions ever share a cache
     * entry and every one pays for the whole book again.
     *
     * An explicit `prompt_cache_breakpoint` is a key's feature: on a ChatGPT
     * plan it is refused with a 400 `invalid_parameter`, so there the prompt
     * goes whole.
     */
    fun firstMessage(prompt: String, cacheablePrefix: Int?, isOAuth: Boolean = false): JsonObject = buildJsonObject {
        put("role", "user")
        val cut = if (isOAuth) null else splitPoint(prompt, cacheablePrefix)
        if (cut == null) {
            put("content", prompt)
        } else {
            putJsonArray("content") {
                add(
                    buildJsonObject {
                        put("type", "input_text")
                        put("text", prompt.substring(0, cut))
                        putJsonObject("prompt_cache_breakpoint") { put("mode", "explicit") }
                    },
                )
                add(
                    buildJsonObject {
                        put("type", "input_text")
                        put("text", prompt.substring(cut))
                    },
                )
            }
        }
    }

    /**
     * @param token the reader's key, or their ChatGPT sign-in's token. Asked
     *   afresh for every turn, so a search that outlasts a token is not sent
     *   with a stale one.
     * @param isOAuth whether [token] is a ChatGPT sign-in's.
     */
    suspend fun run(
        model: ProviderModel,
        token: ProviderToken,
        isOAuth: Boolean,
        client: OkHttpClient,
        baseUrl: HttpUrl,
        instructions: String,
        prompt: String,
        tools: List<AskTool>,
        options: AskGenerationOptions,
        emit: suspend (String) -> Unit,
    ) {
        // A follow-up appends to the conversation the sheet has kept, exactly
        // as it was sent and received; only a first question is split for
        // the cache.
        val input = options.thread?.decoded?.toMutableList() ?: mutableListOf()
        input += if (input.isEmpty()) {
            firstMessage(prompt, options.cacheablePrefix, isOAuth)
        } else {
            buildJsonObject {
                put("role", "user")
                put("content", prompt)
            }
        }
        val callable = tools.filter { it.parametersJsonSchema != null }
        val callLimit = callable.maxOfOrNull { it.callLimit } ?: 0
        var sendsReasoning = model.supportsEffort
        var retriedAuth = false
        // Whether any of the answer has reached the reader, in this turn or
        // an earlier one.
        var streamed = false
        var calls = 0
        // The searches, one turn to answer in, one retry without reasoning,
        // and one with a refreshed token.
        repeat(callLimit + 4) {
            // This turn's text only: what a model writes before it searches is
            // not the answer (see `AnthropicWire.run`).
            var text = ""
            val turn = Turn()
            val key = token(null)
            try {
                var request = ProviderHttp.request(
                    ProviderKind.OPENAI, baseUrl, "responses", key,
                    body = body(model, instructions, input, callable, options, sendsReasoning, searchesLeft = calls < callLimit, isOAuth = isOAuth),
                )
                // The conversation's name, on a key's request and a sign-in's
                // alike, so OpenAI routes its turns to the same cache.
                options.thread?.let { request = request.newBuilder().header("session_id", it.id).build() }
                ProviderStream.events(client, request) { event ->
                    val delta = turn.apply(event) ?: return@events
                    text += delta
                    if (text.isNotEmpty()) streamed = true
                    emit(text)
                }
            } catch (error: ProviderStreamError) {
                val refused = error.error
                // A sign-in's token can be withdrawn ahead of its expiry.
                // Refreshed once a question, quietly, and only before the
                // reader has been shown anything; the turn is asked again only
                // if the refresh produced a different token — a key never
                // does. A refresh that fails is the failure the reader is
                // told of: it says more than the 401 did.
                if (refused.status == 401 && !retriedAuth && !streamed) {
                    retriedAuth = true
                    if (token(key) != key) return@repeat
                }
                // A model that takes no reasoning setting says so in a 400
                // naming the parameter. Asked once more without it.
                if (sendsReasoning && refused.status == 400 &&
                    (refused.param?.startsWith("reasoning") == true || "reasoning" in refused.lowered)
                ) {
                    sendsReasoning = false
                    return@repeat
                }
                throw ProviderHttp.failure(ProviderKind.OPENAI, refused)
            }
            turn.usage?.let { IssaLog.debug("ask provider usage", it + ("provider" to "openai")) }
            when (val ending = turn.ending) {
                Turn.Ending.Completed -> {
                    val call = turn.functionCall()
                    if (call != null) {
                        calls += 1
                        // A call past the budget is answered, not failed.
                        val output = callable.firstOrNull { it.name == call.name }?.call(call.query) ?: BookSearchTool.EXHAUSTED
                        input += turn.outputItems
                        input += buildJsonObject {
                            put("type", "function_call_output")
                            put("call_id", call.callId)
                            put("output", output)
                        }
                        // Anything shown from this turn is taken back: the
                        // engine takes each snapshot as the whole answer so far.
                        if (text.isNotEmpty()) emit("")
                        return@repeat
                    }
                    if (turn.refused && text.isEmpty()) throw AskFailure.Declined
                    options.thread?.let { thread ->
                        val usage = turn.usage
                        val totalTokens = usage?.get("input_tokens")?.toIntOrNull()?.let { input ->
                            input + (usage["output_tokens"]?.toIntOrNull() ?: 0)
                        }
                        thread.propose(input + turn.outputItems, totalTokens)
                    }
                    return
                }
                is Turn.Ending.Incomplete -> {
                    if (ending.reason == "content_filter") throw AskFailure.Declined
                    // Cut off by the length cap: a truncated answer is worse than none.
                    throw AskFailure.Other(ProviderHttp.couldNotAnswer(ProviderKind.OPENAI))
                }
                is Turn.Ending.Failed -> {
                    IssaLog.info("ask provider failed mid-answer", mapOf("provider" to "openai", "code" to (ending.code ?: "none")))
                    throw when {
                        // Read before the context check: a rate limit's message
                        // can speak of tokens ("too many tokens per minute").
                        ending.code == "rate_limit_exceeded" -> AskFailure.RateLimited
                        // A plan that runs out part-way through an answer is told what one that had run out before it is.
                        ending.code == ProviderHttp.CHATGPT_USAGE_LIMIT_CODE -> AskFailure.Other(ProviderHttp.CHATGPT_USAGE_LIMIT)
                        ending.code != null && ending.code in ProviderHttp.openAiOutOfCreditCodes -> AskFailure.OutOfCredit
                        ProviderHttp.isContextOverflow(ending.code, ending.message) -> AskFailure.TooMuchContext
                        else -> AskFailure.ProviderUnreachable
                    }
                }
                null -> throw AskFailure.ProviderUnreachable
            }
        }
        throw AskFailure.Other(ProviderHttp.couldNotAnswer(ProviderKind.OPENAI))
    }

    class Turn {
        sealed interface Ending {
            data object Completed : Ending
            data class Incomplete(val reason: String?) : Ending
            /** The error's code and message; the message is read for a context overflow and never logged. */
            data class Failed(val code: String?, val message: String? = null) : Ending
        }

        data class FunctionCall(val callId: String, val name: String, val query: String)

        /** Every output item, in order, as it finished — sent back unchanged before a search's result. */
        val outputItems = ArrayList<JsonObject>()

        var ending: Ending? = null
            private set
        var refused = false
            private set
        var usage: Map<String, String>? = null
            private set

        /** The search the model asked for, if it asked for one. */
        fun functionCall(): FunctionCall? {
            for (item in outputItems.asReversed()) {
                if (item.string("type") != "function_call") continue
                val callId = item.string("call_id") ?: continue
                val name = item.string("name") ?: continue
                val arguments = item.string("arguments")?.let { runCatching { IssaJson.parseToJsonElement(it) as? JsonObject }.getOrNull() }
                return FunctionCall(callId, name, arguments?.string("query") ?: "")
            }
            return null
        }

        /** Applies one event, by its data's `type` (or the event's name), returning any text it added. */
        fun apply(event: ServerSentEvent): String? {
            val json = event.json ?: return null
            when (json.string("type") ?: event.event) {
                "response.output_text.delta" -> return json.string("delta")
                "response.refusal.delta", "response.refusal.done" -> refused = true
                "response.output_item.done" -> {
                    val item = json["item"] as? JsonObject
                    if (item != null) {
                        outputItems += item
                        val content = item["content"] as? JsonArray
                        if (item.string("type") == "message" && content?.any { (it as? JsonObject)?.string("type") == "refusal" } == true) {
                            refused = true
                        }
                    }
                }
                "response.completed" -> {
                    ending = Ending.Completed
                    readUsage(json)
                }
                "response.incomplete" -> {
                    val details = (json["response"] as? JsonObject)?.get("incomplete_details") as? JsonObject
                    ending = Ending.Incomplete(details?.string("reason"))
                    readUsage(json)
                }
                "response.failed" -> {
                    val error = (json["response"] as? JsonObject)?.get("error") as? JsonObject
                    ending = Ending.Failed(error?.string("code"), error?.string("message"))
                }
                "error" -> {
                    // The code and message at the top level, or inside an `error` object.
                    val error = json["error"] as? JsonObject
                    ending = Ending.Failed(
                        json.string("code") ?: error?.string("code"),
                        json.string("message") ?: error?.string("message"),
                    )
                }
            }
            return null
        }

        private fun readUsage(json: JsonObject) {
            val reported = (json["response"] as? JsonObject)?.get("usage") as? JsonObject ?: return
            usage = buildMap {
                reported.int("input_tokens")?.let { put("input_tokens", it.toString()) }
                reported.int("output_tokens")?.let { put("output_tokens", it.toString()) }
                (reported["input_tokens_details"] as? JsonObject)?.let { details ->
                    details.int("cached_tokens")?.let { put("cached_tokens", it.toString()) }
                    details.int("cache_write_tokens")?.let { put("cache_write_tokens", it.toString()) }
                }
                ((reported["output_tokens_details"] as? JsonObject)?.int("reasoning_tokens"))?.let { put("reasoning_tokens", it.toString()) }
            }
        }
    }
}
