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
import kotlinx.serialization.json.putJsonObject
import okhttp3.HttpUrl
import okhttp3.OkHttpClient
import java.util.concurrent.ConcurrentHashMap
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min

/**
 * OpenAI's Chat Completions (`POST {base}/chat/completions`), streamed, with
 * the book's search tool — for any server a reader runs or rents that speaks
 * it: Ollama, LM Studio, llama.cpp's llama-server, mlx_lm.server, vLLM,
 * LiteLLM, OpenRouter and the like. Swift's `ChatCompletionsWire`.
 *
 * One request shape for every server, with no server named anywhere:
 *
 * - **The rules as a `system` message**, never `developer`, which local
 *   templates do not know.
 * - **Only what every server takes.** No `temperature`, `top_p`, `strict`,
 *   `parallel_tool_calls` or `store`. `reasoning_effort` only when the reader
 *   chose a Thinking level, and asked again without it when a server refuses
 *   it — as `max_tokens`, `stream_options`, `tool_choice` and the tools
 *   themselves are.
 * - **Reasoning never reaches the answer.** `reasoning_content`, `reasoning`
 *   and `reasoning_details` are never shown, and a `<think>…</think>` in the
 *   answer's own text is cut away. A chat template that opens `<think>`
 *   itself sends only `…</think>`: until a server is known not to do that,
 *   nothing of a turn is drawn before its `</think>`, or before the turn ends
 *   ([ThinkShape]; the 11 Dec 2026 review's finding 1). Within a search, the
 *   reasoning a model must be handed back — DeepSeek's `reasoning_content`,
 *   OpenRouter's `reasoning_details`, Gemini's thought signatures — is sent
 *   back exactly as it came (finding 6), and left out of what a follow-up
 *   replays.
 * - **Always a cap on the answer** (`max_tokens`), sized for a model that
 *   thinks before it answers and larger at a higher Thinking level, and
 *   trimmed to what a reported window has left, counted from the server's own
 *   count once it has given one (finding 7). Swift sent none to a server
 *   whose window was unreported, and a server whose own default is 512 cut
 *   every thinking model off.
 * - **A prompt the server cut without saying so is caught.** A server that
 *   reports fewer prompt tokens than a strict lower bound of what was sent
 *   (Ollama and LM Studio on a small window) dropped part of the prompt; the
 *   answer is thrown away and the question fails as too much context — on
 *   every turn of a search, not only the first (finding 2). A count that fell
 *   from the turn before is taken with what the server says it served from
 *   its cache, so a server that counts only uncached tokens and says how many
 *   it cached is not taken for one that cut. The first turn to a server whose
 *   window is unreported is not drawn until that check has passed.
 * - **The search ends.** A cut-off turn's call is never run (finding 10); once
 *   the searches are spent the model is told to answer (`tool_choice: none`,
 *   and the refused call says so), and one that searches regardless is
 *   stopped rather than let burn every turn left (finding 12).
 */
internal object ChatCompletionsWire {
    /**
     * Whether a server's chat template opens `<think>` itself, so its answer
     * text arrives as `reasoning…</think>answer` with no opening tag.
     */
    enum class ThinkShape {
        /** It does: nothing of a turn is drawn before its `</think>`. */
        IMPLICIT,

        /** It does not, or keeps its reasoning out of the answer text: the answer is drawn as it arrives. */
        NONE,
    }

    /**
     * What has been learned about each server's thinking, by address, model
     * and Thinking level, for as long as the app runs. A server not in here
     * is unknown, and its first answer is held whole until its `</think>`
     * or its end. Swift learned it per model object, which every launch and
     * every edit to the account made anew, and drew the reasoning meanwhile.
     */
    private val learnedShapes = ConcurrentHashMap<String, ThinkShape>()

    internal fun shapeKey(baseUrl: HttpUrl, modelId: String, effort: String?): String = "$baseUrl|$modelId|${effort.orEmpty()}"

    /** What has been learned about [key]'s thinking, or null while it is unknown. */
    internal fun learnedShape(key: String): ThinkShape? = learnedShapes[key]

    /** For a test that must start from a server nobody has asked yet. */
    internal fun forgetLearnedShapes() = learnedShapes.clear()

    /**
     * Said after the searches' refusal, inside the tool's own result rather
     * than as a message of its own: a template that expects an assistant
     * after a tool result would refuse a user message there.
     */
    const val ANSWER_NOW = "Reply now with your answer, without calling searchBook again."

    /**
     * What a reader is told when an answer was cut off by its length limit.
     * Swift said only "couldn't answer that one" (finding 7).
     */
    const val CUT_OFF =
        "Your AI server's answer was cut off before it finished. Try again, or choose a lower Thinking level in Settings › Ask AI."

    /**
     * The cap on an answer and the thinking before it: the profile's
     * response budget, more at a higher Thinking level, since a server
     * counts the reasoning against `max_tokens`.
     */
    fun responseCap(effort: String?, base: Int): Int = when (effort) {
        "medium" -> max(base, 12_000)
        "high" -> max(base, 16_000)
        "xhigh" -> max(base, 24_000)
        else -> base
    }

    /**
     * A conservative estimate of the server's tokens for [instructions] and
     * [messages]: for the cap, whether a search's result fits, and a
     * follow-up's count when the server reported none.
     */
    fun estimatedTokens(instructions: String, messages: List<JsonObject>, tokenScale: Double): Int =
        ceil(AskPromptBuilder.conservativeTokens(instructions) * tokenScale).toInt() + messageTokens(messages, tokenScale) + 64

    private fun messageTokens(messages: List<JsonObject>, tokenScale: Double): Int {
        var total = 0
        for (message in messages) message.string("content")?.takeIf { it.isNotEmpty() }?.let { total += AskPromptBuilder.conservativeTokens(it) }
        return ceil(total * tokenScale).toInt() + messages.size * 12
    }

    /**
     * A strict lower bound on a modern tokeniser's count for what was sent:
     * English prose runs 3.8–4.4 characters a token, so 4.8; CJK 0.55–1.0
     * tokens a character, so 0.45. A healthy server never reports fewer, in
     * any script; one that silently cut the prompt does.
     */
    fun minimumExpectedPromptTokens(instructions: String, messages: List<JsonObject>): Int {
        fun lowerBound(text: String): Int {
            var dense = 0
            var other = 0
            var offset = 0
            while (offset < text.length) {
                val codePoint = text.codePointAt(offset)
                if (isDenseScript(codePoint)) dense += 1 else other += 1
                offset += Character.charCount(codePoint)
            }
            return (dense * 0.45 + other / 4.8).toInt()
        }
        var total = lowerBound(instructions)
        for (message in messages) message.string("content")?.takeIf { it.isNotEmpty() }?.let { total += lowerBound(it) }
        return total
    }

    private fun isDenseScript(codePoint: Int): Boolean {
        if (Character.isIdeographic(codePoint)) return true
        return codePoint in 0x3040..0x30FF || // hiragana and katakana
            codePoint in 0x31F0..0x31FF || // katakana extensions
            codePoint in 0xFF66..0xFF9F || // half-width katakana
            codePoint in 0x1100..0x11FF || codePoint in 0x3130..0x318F || codePoint in 0xAC00..0xD7AF // Hangul
    }

    /**
     * The answer in [raw], any thinking cut away: after the last `</think>`
     * where there is one (whether `<think>` opened it or the template did),
     * nothing while an opening `<think>` is still unclosed, and the text as
     * it is otherwise.
     */
    fun visibleContent(raw: String): String {
        if (raw.isEmpty()) return ""
        val close = raw.lastIndexOf(THINK_CLOSE, ignoreCase = true)
        if (close >= 0) return raw.substring(close + THINK_CLOSE.length).trimStart()
        val lowered = raw.trimStart().lowercase()
        if (lowered.startsWith(THINK_OPEN) || THINK_OPEN.startsWith(lowered)) return ""
        return raw
    }

    private fun hasThinkClose(raw: String): Boolean = raw.contains(THINK_CLOSE, ignoreCase = true)

    private fun hasImplicitThinkClose(raw: String): Boolean =
        hasThinkClose(raw) && !raw.trimStart().lowercase().startsWith(THINK_OPEN)

    private const val THINK_OPEN = "<think>"
    private const val THINK_CLOSE = "</think>"

    /**
     * Whether the conversation already holds a search: strict servers (vLLM,
     * Mistral, OpenRouter) refuse a request with tool history and no `tools`.
     */
    private fun hasToolHistory(messages: List<JsonObject>): Boolean =
        messages.any { it.string("role") == "tool" || it["tool_calls"] != null }

    fun body(
        model: ProviderModel,
        instructions: String,
        messages: List<JsonObject>,
        tools: List<AskTool>,
        maxTokens: Int?,
        reasoningEffort: String? = null,
        includeTools: Boolean = true,
        includeUsage: Boolean = true,
        forbidsTools: Boolean = false,
    ): String = buildJsonObject {
        put("model", model.id)
        put(
            "messages",
            JsonArray(
                listOf(
                    buildJsonObject {
                        put("role", "system")
                        put("content", instructions)
                    },
                ) + messages,
            ),
        )
        put("stream", true)
        if (maxTokens != null) put("max_tokens", maxTokens)
        if (!reasoningEffort.isNullOrEmpty()) put("reasoning_effort", reasoningEffort)
        if (includeUsage) putJsonObject("stream_options") { put("include_usage", true) }
        if (includeTools) {
            val callable = buildJsonArray {
                for (tool in tools) {
                    val schema = tool.parametersJsonSchema?.let { runCatching { IssaJson.parseToJsonElement(it) }.getOrNull() } ?: continue
                    add(
                        buildJsonObject {
                            put("type", "function")
                            putJsonObject("function") {
                                put("name", tool.name)
                                put("description", tool.toolDescription)
                                put("parameters", schema)
                            }
                        },
                    )
                }
            }
            if (callable.isNotEmpty()) {
                put("tools", callable)
                if (forbidsTools) put("tool_choice", "none")
            }
        }
    }.toString()

    private fun message(role: String, content: String): JsonObject = buildJsonObject {
        put("role", role)
        put("content", content)
    }

    /** The server's own count for what it was sent in a turn, and how much of the conversation that was. */
    private class Reported(val promptTokens: Int, val messageCount: Int)

    /**
     * Asks, runs the searches the model calls for, and streams the answer so
     * far into [emit].
     *
     * @param key the reader's key, or empty for a server that needs none.
     * @param tokenScale the server's tokens per estimated one.
     */
    suspend fun run(
        model: ProviderModel,
        baseUrl: HttpUrl,
        key: String,
        client: OkHttpClient,
        instructions: String,
        prompt: String,
        tools: List<AskTool>,
        options: AskGenerationOptions,
        tokenScale: Double = 1.25,
        emit: suspend (String) -> Unit,
    ) {
        val messages = options.thread?.decoded?.mapNotNull { it as? JsonObject }?.toMutableList() ?: mutableListOf()
        messages += message("user", prompt)
        val callable = tools.filter { it.parametersJsonSchema != null }
        val callLimit = callable.maxOfOrNull { it.callLimit } ?: 0
        val toolResultTokens = ceil(BookSearchTool.PROVIDER_TOKENS * tokenScale).toInt()
        val shapeKey = shapeKey(baseUrl, model.id, options.reasoningEffort)
        var toolsAllowed = callable.isNotEmpty()
        var includeUsage = true
        var includeMaxTokens = true
        var sendsToolChoice = true
        var reasoningEffort = options.reasoningEffort
        var retriedMinimal = false
        var retriedOverflow = false
        var toldToAnswer = false
        var calls = 0
        var exchanges = 0
        var retries = 0
        var reported: Reported? = null

        // The server's own count once it has given one — the estimate runs
        // about 1.4 times English's real count — and the estimate for what
        // has been added since.
        fun promptTokens(current: List<JsonObject>): Int {
            val last = reported ?: return estimatedTokens(instructions, current, tokenScale)
            return last.promptTokens + messageTokens(current.drop(last.messageCount), tokenScale)
        }

        fun searchResultFits(current: List<JsonObject>): Boolean =
            !model.hasReportedContextSize || promptTokens(current) + toolResultTokens + 1_536 <= model.contextSize

        // The searches, a turn to answer in and one to be told to; and,
        // apart from those, the requests asked again without a parameter.
        while (exchanges < callLimit + 3) {
            var raw = ""
            var lastEmitted = ""
            val turn = Turn()
            val canSearch = calls < callLimit && searchResultFits(messages)
            val promptEstimate = promptTokens(messages)
            val cap = responseCap(reasoningEffort, options.maximumResponseTokens)
            val requestedMaxTokens: Int? = when {
                !includeMaxTokens -> null
                model.hasReportedContextSize -> max(512, min(cap, model.contextSize - promptEstimate - 512))
                else -> cap
            }
            val hasHistory = hasToolHistory(messages)
            // Offered on a fresh turn only while a search can still be made
            // and its result fits; kept once the conversation holds one, as
            // strict servers require, with the model told not to call it.
            val sendTools = toolsAllowed && (hasHistory || canSearch)
            val forbidsTools = sendTools && sendsToolChoice && !canSearch
            // A server whose window is unreported may cut the prompt without a
            // word: its first answer is held until its count says it did not.
            val bufferUntilUsage = !model.hasReportedContextSize && reported == null
            val shape = learnedShapes[shapeKey]

            // Whether a refusal is one this wire asks again without. Changes
            // what the next request sends.
            fun retryAfter(refused: ProviderHttp.ApiError): Boolean {
                if (retries >= MAXIMUM_RETRIES) return false
                val lowered = refused.lowered
                val isRejection = refused.status == 400 || refused.status == 422
                // From the message on any status but a rate limit's, and
                // never from one that says it is a rate limit (finding 3, and
                // the Android review's finding 11).
                val isRateLimit = refused.status == 429 || "rate limit" in lowered
                val isOverflow = refused.status == 413 ||
                    ProviderHttp.isContextOverflow(refused.code, type = refused.type) ||
                    (!isRateLimit && ProviderHttp.isContextOverflow(message = refused.message))
                val asked = when {
                    // Too long with the cap, which may be what made it so: the
                    // prompt alone can fit. Asked once without it before the
                    // reader is told the server ran out (finding 11).
                    isOverflow -> if (requestedMaxTokens != null && !retriedOverflow) {
                        retriedOverflow = true
                        includeMaxTokens = false
                        true
                    } else {
                        false
                    }
                    forbidsTools && "tool_choice" in lowered && isRejection -> {
                        sendsToolChoice = false
                        true
                    }
                    toolsAllowed && sendTools && !hasHistory && ("tool" in lowered || "function" in lowered) &&
                        (isRejection || refused.status == 404) -> {
                        toolsAllowed = false
                        true
                    }
                    !isRejection -> false
                    reasoningEffort != null && ("reasoning" in lowered || "think" in lowered) -> {
                        reasoningEffort = null
                        true
                    }
                    includeMaxTokens && requestedMaxTokens != null && ("max_tokens" in lowered || "max_completion_tokens" in lowered) -> {
                        includeMaxTokens = false
                        true
                    }
                    includeUsage && "stream_options" in lowered -> {
                        includeUsage = false
                        true
                    }
                    !retriedMinimal && (sendTools || includeUsage || requestedMaxTokens != null || reasoningEffort != null) -> {
                        retriedMinimal = true
                        if (!hasHistory) toolsAllowed = false
                        includeUsage = false
                        includeMaxTokens = false
                        reasoningEffort = null
                        sendsToolChoice = false
                        true
                    }
                    else -> false
                }
                if (asked) retries += 1
                return asked
            }

            try {
                val body = body(
                    model, instructions, messages, callable, requestedMaxTokens,
                    reasoningEffort = reasoningEffort, includeTools = sendTools, includeUsage = includeUsage, forbidsTools = forbidsTools,
                )
                val request = ProviderHttp.request(ProviderKind.OPENAI_COMPATIBLE, baseUrl, "chat/completions", key, body = body)
                ProviderStream.events(client, request) { event ->
                    val delta = turn.apply(event) ?: return@events
                    raw += delta
                    if (bufferUntilUsage) return@events
                    // A server not known to keep its reasoning out of the
                    // answer is drawn from its `</think>` on.
                    if (shape != ThinkShape.NONE && !turn.sawReasoningField && !hasThinkClose(raw)) return@events
                    val visible = visibleContent(raw)
                    if (visible != lastEmitted) {
                        lastEmitted = visible
                        emit(visible)
                    }
                }
            } catch (error: ProviderStreamError) {
                if (retryAfter(error.error)) continue
                throw ProviderHttp.failure(ProviderKind.OPENAI_COMPATIBLE, error.error)
            }
            // An error inside the stream: asked again as a refused request
            // would be while nothing of the answer has come.
            val streamError = turn.streamError
            if (streamError != null) {
                if (raw.isEmpty() && retryAfter(streamError)) continue
                throw ProviderHttp.failure(ProviderKind.OPENAI_COMPATIBLE, streamError)
            }
            exchanges += 1

            turn.usage?.let { IssaLog.debug("ask provider usage", it + ("provider" to ProviderKind.OPENAI_COMPATIBLE.rawValue)) }

            // Every turn against its own floor: Swift skipped a turn that
            // reported fewer tokens than the one before, which is exactly
            // what Ollama's cut of a search's turn looks like (finding 2).
            // A count that fell is the server's own word plus what it says
            // it served from its cache: a server that counts only what it
            // had not cached reports a search's second turn as a small
            // fraction of the first, and is not taken for a cut when it says
            // how much it cached. A cut that dropped the oldest messages
            // breaks the cache just after the instructions, so its cached
            // count stays small and it is still caught. A server that counts
            // only uncached tokens and says nothing of the rest cannot be told
            // from a cut, and fails as one (PORTING.md, #25).
            val reportedInput = turn.usage?.get("input_tokens")?.toIntOrNull()
            if (reportedInput != null && reportedInput > 0) {
                val prior = reported
                val dropped = prior != null && reportedInput < prior.promptTokens
                val cached = turn.usage?.get("cached_tokens")?.toIntOrNull()?.takeIf { it > 0 } ?: 0
                val counted = if (dropped) reportedInput + cached else reportedInput
                val sentFloor = minimumExpectedPromptTokens(instructions, messages)
                if (sentFloor >= TRUNCATION_FLOOR && counted < sentFloor) {
                    IssaLog.warning(
                        "ask server truncated prompt",
                        mapOf(
                            "sentFloor" to sentFloor.toString(),
                            "reportedInput" to reportedInput.toString(),
                            "cached" to cached.toString(),
                        ),
                    )
                    options.thread?.markFull()
                    throw AskFailure.TooMuchContext
                }
                // The larger count stands: a smaller one that passed is a
                // cache's share, not the conversation's size, and the cap
                // and the room for a search are sized from it.
                if (prior == null || counted >= prior.promptTokens) reported = Reported(counted, messages.size)
            }

            val finish = turn.finishReason
            if (finish == "content_filter") throw AskFailure.Declined
            if (finish == "length") {
                // Stopped well short of the cap: the window ran out, not the
                // cap. A call cut off with the turn is never run (finding 10).
                val output = turn.usage?.get("output_tokens")?.toIntOrNull()
                if (output != null && requestedMaxTokens != null && output < requestedMaxTokens / 2) {
                    options.thread?.markFull()
                    throw AskFailure.TooMuchContext
                }
                throw AskFailure.Other(CUT_OFF)
            }
            if (finish == null && !turn.sawDone) throw AskFailure.ProviderUnreachable

            // What this turn says of the server's thinking, from a turn that
            // finished. Never unlearned: one turn that did not think does
            // not make the next one safe to draw.
            when {
                hasImplicitThinkClose(raw) -> learnedShapes[shapeKey] = ThinkShape.IMPLICIT
                (raw.isNotBlank() || turn.sawReasoningField) -> learnedShapes.putIfAbsent(shapeKey, ThinkShape.NONE)
            }

            val toolCalls = turn.completedToolCalls(exchanges)
            if (toolCalls.isNotEmpty()) {
                // A call whose arguments are not an object was not finished,
                // whatever the turn said, and is not run.
                if (toolCalls.any { it.arguments == null }) throw AskFailure.Other(ProviderHttp.couldNotAnswer(ProviderKind.OPENAI_COMPATIBLE))
                // Told to answer, and searching regardless: stopped here
                // rather than let it spend every turn left.
                if (toldToAnswer) throw AskFailure.Other(ProviderHttp.couldNotAnswer(ProviderKind.OPENAI_COMPATIBLE))
                messages += buildJsonObject {
                    put("role", "assistant")
                    // Empty rather than null: local templates fail on a null.
                    put("content", "")
                    put("tool_calls", JsonArray(toolCalls.map { it.wire() }))
                    if (turn.reasoningContent.isNotEmpty()) put("reasoning_content", turn.reasoningContent.toString())
                    if (turn.reasoningDetails.isNotEmpty()) put("reasoning_details", JsonArray(turn.reasoningDetails.map { JsonObject(it) }))
                }
                for (call in toolCalls) {
                    val output = if (calls < callLimit && searchResultFits(messages)) {
                        calls += 1
                        callable.firstOrNull { it.name == call.name }?.call(call.query) ?: BookSearchTool.EXHAUSTED
                    } else {
                        toldToAnswer = true
                        "${BookSearchTool.EXHAUSTED} $ANSWER_NOW"
                    }
                    messages += buildJsonObject {
                        put("role", "tool")
                        put("tool_call_id", call.id)
                        put("content", output)
                    }
                }
                // Anything shown from this turn is taken back: the engine takes
                // each snapshot as the whole answer so far.
                if (lastEmitted.isNotEmpty()) emit("")
                continue
            }

            val text = visibleContent(raw)
            if (text != lastEmitted) emit(text)

            options.thread?.let { thread ->
                // Reasoning goes back within a search only: a follow-up
                // replays what was said and searched, not what was thought.
                val sanitised = messages.map { message ->
                    if (message["reasoning_content"] == null && message["reasoning_details"] == null) {
                        message
                    } else {
                        JsonObject(message.filterKeys { it != "reasoning_content" && it != "reasoning_details" })
                    }
                }
                val finalMessages = sanitised + message("assistant", text)
                // The visible answer only, as it will be replayed: never the
                // reasoning a server counted as output.
                val visibleOut = ceil(AskPromptBuilder.conservativeTokens(text) * tokenScale).toInt()
                val usage = turn.usage
                // As the server counted it, the larger count standing.
                val input = usage?.get("input_tokens")?.toIntOrNull()?.takeIf { it > 0 }?.let { promptTokens(messages) }
                val totalTokens = if (input != null) {
                    val out = usage["output_tokens"]?.toIntOrNull()
                    val thinking = usage["reasoning_tokens"]?.toIntOrNull()
                    if (out != null && thinking != null) input + max(0, out - thinking) else input + visibleOut
                } else {
                    estimatedTokens(instructions, finalMessages, tokenScale)
                }
                thread.propose(finalMessages, totalTokens)
            }
            return
        }
        throw AskFailure.Other(ProviderHttp.couldNotAnswer(ProviderKind.OPENAI_COMPATIBLE))
    }

    /** The most requests asked again without a parameter, for one question. */
    private const val MAXIMUM_RETRIES = 6

    /** Below this lower bound a prompt is too short for a cut to be told from a server's own way of counting. */
    private const val TRUNCATION_FLOOR = 2_500

    /** One turn of the stream, put back together. */
    class Turn {
        /** A tool call as it finished: its arguments parsed, or null when they are not a JSON object. */
        class ToolCall(val id: String, val name: String, val rawArguments: String, val extraContent: JsonObject?) {
            val arguments: JsonObject? = runCatching { IssaJson.parseToJsonElement(rawArguments) as? JsonObject }.getOrNull()

            val query: String get() = arguments?.string("query") ?: ""

            /** As it is sent back, ahead of its result. */
            fun wire(): JsonObject = buildJsonObject {
                put("id", id)
                put("type", "function")
                putJsonObject("function") {
                    put("name", name)
                    put("arguments", rawArguments)
                }
                if (extraContent != null) put("extra_content", extraContent)
            }
        }

        private class PartialToolCall {
            var id = ""
            var name = ""
            val arguments = StringBuilder()
            var extraContent: JsonObject? = null
        }

        private val partialToolCalls = sortedMapOf<Int, PartialToolCall>()
        private var activeSlotWithoutIndex = 0

        var finishReason: String? = null
            private set
        var sawDone = false
            private set
        var usage: Map<String, String>? = null
            private set
        var streamError: ProviderHttp.ApiError? = null
            private set

        /** Whether the server sent its reasoning apart from the answer: what it puts in the answer text is the answer. */
        var sawReasoningField = false
            private set

        /** DeepSeek's reasoning, joined, for the search's next request. */
        val reasoningContent = StringBuilder()

        /** OpenRouter's reasoning details, each as it finished, for the search's next request. */
        val reasoningDetails = ArrayList<LinkedHashMap<String, JsonElement>>()

        /** The calls the turn made, in their order, each with a name. */
        fun completedToolCalls(turnNumber: Int): List<ToolCall> = partialToolCalls.mapNotNull { (index, call) ->
            if (call.name.isEmpty()) return@mapNotNull null
            ToolCall(call.id.ifEmpty { "call_${turnNumber}_$index" }, call.name, call.arguments.toString(), call.extraContent)
        }

        /** Applies one event, returning any answer text it added — never reasoning. */
        fun apply(event: ServerSentEvent): String? {
            if (event.data.trim() == "[DONE]") {
                sawDone = true
                return null
            }
            val json = event.json ?: return null
            val error = json["error"]
            if (error is JsonObject) {
                val intCode = error.number("code")
                val status = error.number("status") ?: intCode?.takeIf { it in 400..599 } ?: 500
                streamError = ProviderHttp.ApiError(
                    status = status,
                    type = error.string("type"),
                    code = error.string("code") ?: intCode?.toString(),
                    param = error.string("param"),
                    message = error.string("message"),
                )
                return null
            }
            json.string("error")?.let {
                streamError = ProviderHttp.ApiError(500, message = it)
                return null
            }
            (json["usage"] as? JsonObject)?.let(::readUsage)
            val first = (json["choices"] as? JsonArray)?.firstOrNull() as? JsonObject ?: return null
            first.string("finish_reason")?.takeIf { it.isNotEmpty() }?.let { finishReason = it }
            // A stream carries `delta`; a server that sends a whole `message`
            // in an event is read the same way.
            val delta = first["delta"] as? JsonObject ?: first["message"] as? JsonObject ?: return null

            delta.string("reasoning_content")?.takeIf { it.isNotEmpty() }?.let {
                sawReasoningField = true
                reasoningContent.append(it)
            }
            if (!delta.string("reasoning").isNullOrEmpty()) sawReasoningField = true
            (delta["reasoning_details"] as? JsonArray)?.let { details ->
                // Reasoning only where a detail carries some: an empty list,
                // which some servers send in every delta, says nothing of
                // where the model thinks (the Android review's finding 13).
                if (details.any { (it as? JsonObject)?.carriesReasoning() == true }) sawReasoningField = true
                for (detail in details) (detail as? JsonObject)?.let(::mergeReasoningDetail)
            }
            (delta["tool_calls"] as? JsonArray)?.let { calls ->
                calls.forEachIndexed { offset, element -> (element as? JsonObject)?.let { applyToolCall(it, offset, calls.size) } }
            }
            return delta.string("content")?.takeIf { it.isNotEmpty() }
        }

        /**
         * One piece of OpenRouter's reasoning, joined to the piece it
         * continues: the same type and the same numbered index, field by
         * field — text and summary joined, a later signature, id, format or
         * data taking the place of an empty one. A piece with no index is
         * never joined to anything. Swift joined text alone, so a signature
         * that arrived in its own delta became an entry of its own, and the
         * reasoning sent back was not what the model had produced (finding 6).
         */
        private fun mergeReasoningDetail(detail: JsonObject) {
            val type = detail.string("type")
            val index = detail.number("index")
            val existing = if (index == null) {
                null
            } else {
                reasoningDetails.firstOrNull { (it["type"] as? JsonPrimitive)?.contentOrNullString() == type && (it["index"] as? JsonPrimitive)?.content?.toIntOrNull() == index }
            }
            if (existing == null) {
                reasoningDetails += LinkedHashMap(detail)
                return
            }
            for ((field, value) in detail) {
                val piece = (value as? JsonPrimitive)?.takeIf { it.isString }?.content
                val before = (existing[field] as? JsonPrimitive)?.takeIf { it.isString }?.content
                when {
                    field == "type" || field == "index" -> Unit
                    piece != null && (field == "text" || field == "summary") -> existing[field] = JsonPrimitive((before ?: "") + piece)
                    piece != null -> if (piece.isNotEmpty() || before == null) existing[field] = value
                    field !in existing -> existing[field] = value
                }
            }
        }

        private fun applyToolCall(item: JsonObject, offset: Int, count: Int) {
            val explicit = item.number("index")
            val id = item.string("id")?.takeIf { it.isNotEmpty() }
            val index = when {
                explicit != null -> explicit
                id != null -> partialToolCalls.entries.firstOrNull { it.value.id == id }?.key
                    ?: ((partialToolCalls.keys.maxOrNull()?.plus(1)) ?: offset).also { activeSlotWithoutIndex = it }
                else -> if (count > 1) offset else activeSlotWithoutIndex
            }
            val entry = partialToolCalls.getOrPut(index) { PartialToolCall() }
            if (id != null) entry.id = id
            (item["extra_content"] as? JsonObject)?.let { entry.extraContent = it }
            val function = item["function"] as? JsonObject ?: return
            function.string("name")?.takeIf { it.isNotEmpty() }?.let { name ->
                // Some servers send the name whole in every delta, some a
                // piece at a time; a piece can repeat a letter ("searchBo",
                // "o", "k").
                if (entry.name.isEmpty()) entry.name = name else if (entry.name != name) entry.name += name
            }
            when (val arguments = function["arguments"]) {
                is JsonPrimitive -> if (arguments.isString) entry.arguments.append(arguments.content)
                is JsonObject -> {
                    entry.arguments.setLength(0)
                    entry.arguments.append(arguments.toString())
                }
                else -> Unit
            }
        }

        private fun readUsage(reported: JsonObject) {
            val counts = HashMap(usage ?: emptyMap())
            (reported.number("prompt_tokens") ?: reported.number("input_tokens"))?.let { counts["input_tokens"] = it.toString() }
            (reported.number("completion_tokens") ?: reported.number("output_tokens"))?.let { counts["output_tokens"] = it.toString() }
            (reported["prompt_tokens_details"] as? JsonObject)?.number("cached_tokens")?.let { counts["cached_tokens"] = it.toString() }
            (reported["completion_tokens_details"] as? JsonObject)?.number("reasoning_tokens")?.let { counts["reasoning_tokens"] = it.toString() }
            if (counts.isNotEmpty()) usage = counts
        }

        private fun JsonPrimitive.contentOrNullString(): String? = if (isString) content else null

        /** Whether a reasoning detail holds any of the model's reasoning: its text, its summary, or its encrypted data. */
        private fun JsonObject.carriesReasoning(): Boolean = listOf("text", "summary", "data").any { !string(it).isNullOrEmpty() }
    }
}

/** A JSON field as a whole number, written as an integer or as a float that is one (`131072.0`); null otherwise. */
internal fun JsonObject.number(name: String): Int? {
    val primitive = get(name) as? JsonPrimitive ?: return null
    if (primitive.isString) return null
    primitive.content.toIntOrNull()?.let { return it }
    val double = primitive.content.toDoubleOrNull() ?: return null
    return if (double == kotlin.math.floor(double) && double in Int.MIN_VALUE.toDouble()..Int.MAX_VALUE.toDouble()) double.toInt() else null
}
