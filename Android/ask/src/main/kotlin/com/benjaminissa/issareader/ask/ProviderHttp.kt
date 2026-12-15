package com.benjaminissa.issareader.ask

import com.benjaminissa.issareader.core.IssaJson
import com.benjaminissa.issareader.core.diagnostics.IssaLog
import com.benjaminissa.issareader.core.networking.ApiClient
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import okhttp3.HttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import java.io.IOException
import java.io.InterruptedIOException
import java.net.SocketTimeoutException
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Where a request's bearer token comes from. Asked with null before every
 * request, and once more with the token a provider has just refused (HTTP
 * 401), which a reader signed in with ChatGPT answers by refreshing —
 * [OpenAiTokenProvider.accessToken]. A reader's own key is the same key
 * whatever it is asked.
 */
typealias ProviderToken = suspend (rejected: String?) -> String

/**
 * What the two provider clients share: the client, the request, the exchange,
 * and what an error response means to a reader.
 *
 * Hand-written over OkHttp, as the Swift client is over `URLSession`: one
 * design on both platforms (the official Java SDKs added 16.6 MB to the APK).
 * The key travels in a header and nowhere else — never a URL, never a log
 * line, never an error message — and nothing here logs a request or response
 * body, because both carry the reader's question and their book.
 */
internal object ProviderHttp {
    /**
     * How long a request may sit with nothing arriving — before the headers,
     * or between two events of a stream — before it is given up as timed out.
     *
     * One figure for both, deliberately generous: a model that thinks before
     * it writes sends nothing while it thinks, and a long prompt takes a while
     * to read. A minute of silence is not a model at work.
     */
    const val SILENCE_TIMEOUT_SECONDS = 120L

    /** The longest a whole answer may take, as `timeoutIntervalForResource`. */
    private const val RESOURCE_TIMEOUT_SECONDS = 600L

    /**
     * The silence a reader's own server may keep: Swift's
     * `localSilenceTimeout`. A local model reading a long prompt sends no
     * byte until its first token, and on a laptop that takes minutes.
     */
    const val LOCAL_SILENCE_TIMEOUT_SECONDS = 300L

    /**
     * The client every provider request goes through: the app's own transport
     * — its connection pool and threads — with no redirects followed, so the
     * key in its header is never carried to another host, and no cookies or
     * cache, which the shared client has none of either.
     */
    val client: OkHttpClient by lazy {
        ApiClient.sharedHttpClient.newBuilder()
            .readTimeout(SILENCE_TIMEOUT_SECONDS, TimeUnit.SECONDS)
            .callTimeout(RESOURCE_TIMEOUT_SECONDS, TimeUnit.SECONDS)
            .followRedirects(false)
            .followSslRedirects(false)
            .build()
    }

    /**
     * The client a reader's own server is asked through: [client]'s pool,
     * threads and refused redirects, with a longer silence allowed and no cap
     * on the whole answer — Swift's `localSession`. Slow local hardware can
     * take longer than ten minutes over a long answer; a reader's Cancel and
     * the silence timeout still stop a request that has stalled.
     */
    val localClient: OkHttpClient by lazy {
        client.newBuilder()
            .readTimeout(LOCAL_SILENCE_TIMEOUT_SECONDS, TimeUnit.SECONDS)
            .callTimeout(0, TimeUnit.SECONDS)
            .build()
    }

    private val JSON = "application/json".toMediaType()

    fun request(
        kind: ProviderKind,
        baseUrl: HttpUrl,
        path: String,
        key: String,
        body: String? = null,
        query: List<Pair<String, String>> = emptyList(),
    ): Request {
        val url = baseUrl.newBuilder().addPathSegments(path).apply {
            for ((name, value) in query) addQueryParameter(name, value)
        }.build()
        val builder = Request.Builder().url(url)
        if (body != null) builder.post(body.toRequestBody(JSON))
        when (kind) {
            ProviderKind.ANTHROPIC -> {
                builder.header("x-api-key", key)
                builder.header("anthropic-version", AnthropicWire.API_VERSION)
            }
            ProviderKind.OPENAI -> builder.header("Authorization", "Bearer $key")
            // A server that needs no key is sent no Authorization header at
            // all, not an empty one.
            ProviderKind.OPENAI_COMPATIBLE -> if (key.isNotEmpty()) builder.header("Authorization", "Bearer $key")
        }
        return builder.build()
    }

    /**
     * Sends [request] and hands its response to [read], everything on
     * `Dispatchers.IO`: the call, every read of the body, and the close.
     *
     * A reader's Cancel stops the exchange at once. A blocked read cannot see
     * a cancellation by itself, so a coroutine of its own — on IO, never the
     * canceller's thread — cancels the call the moment this one is cancelled,
     * and the read fails straight away. Closing a response whose body is
     * unread reads the socket, which on the main thread takes the app down;
     * here it is closed by `use`, on the thread that read it.
     */
    suspend fun <T> exchange(client: OkHttpClient, request: Request, read: suspend (Response) -> T): T =
        withContext(Dispatchers.IO) {
            val call = client.newCall(request)
            val finished = AtomicBoolean(false)
            val canceller = launch(start = CoroutineStart.UNDISPATCHED) {
                try {
                    awaitCancellation()
                } finally {
                    if (!finished.get()) call.cancel()
                }
            }
            try {
                call.execute().use { response -> read(response) }
            } finally {
                finished.set(true)
                canceller.cancel()
            }
        }

    /** The body of an error response, read whole up to 64 KB. Never logged. */
    fun errorBody(response: Response): String {
        val source = response.body.source()
        source.request(64L * 1024)
        return source.buffer.readUtf8(minOf(source.buffer.size, 64L * 1024))
    }

    // Errors

    /**
     * An error response, as providers shape it: Anthropic's
     * `{"type":"error","error":{"type","message"}}`, OpenAI's
     * `{"error":{"message","type","code","param"}}` (a server's code may be a
     * number, as llama-server's and OpenRouter's are), LM Studio's
     * `{"error":"…"}`, FastAPI and vLLM's `{"detail":"…"}`, or a bare
     * `{"message":"…"}`.
     */
    data class ApiError(
        val status: Int,
        val type: String? = null,
        val code: String? = null,
        val param: String? = null,
        val message: String? = null,
    ) {
        /**
         * The message, lowercased, for the few cases only it distinguishes.
         * Read here and never logged: a provider's message can quote the
         * request back.
         */
        val lowered: String get() = (message ?: "").lowercasedSwift()

        companion object {
            fun parse(status: Int, body: String): ApiError {
                val root = runCatching { IssaJson.parseToJsonElement(body) as? JsonObject }.getOrNull() ?: return ApiError(status)
                val error = root["error"] as? JsonObject
                if (error != null) {
                    return ApiError(
                        status = status,
                        type = error.string("type"),
                        code = error.string("code") ?: error.int("code")?.toString(),
                        param = error.string("param"),
                        message = error.string("message"),
                    )
                }
                val message = root.string("error") ?: root.string("detail") ?: validationDetail(root["detail"]) ?: root.string("message")
                return ApiError(status, message = message)
            }

            /**
             * FastAPI's 422, `{"detail": [{"loc": ["body", "max_tokens"], "msg": "…"}]}`,
             * as one line per refusal, `body.max_tokens: …`, so the parameter
             * it names can be asked again without (the Android review's
             * finding 5; Swift's reads `detail` only as a string).
             */
            private fun validationDetail(detail: JsonElement?): String? {
                val entries = (detail as? JsonArray)?.mapNotNull { it as? JsonObject }?.takeIf { it.isNotEmpty() } ?: return null
                val lines = entries.mapNotNull { entry ->
                    val location = (entry["loc"] as? JsonArray)
                        ?.mapNotNull { (it as? JsonPrimitive)?.content }
                        ?.joinToString(".")
                        ?.takeIf { it.isNotEmpty() }
                    val said = entry.string("msg")
                    listOfNotNull(location, said).takeIf { it.isNotEmpty() }?.joinToString(": ")
                }
                return lines.takeIf { it.isNotEmpty() }?.joinToString("\n")
            }
        }
    }

    /**
     * OpenAI's codes for an account that cannot pay for another question. All
     * arrive as 429, which is why the code is read before the status.
     */
    val openAiOutOfCreditCodes: Set<String> = setOf(
        "insufficient_quota", "credit_balance_exhausted", "organization_spend_limit_exceeded",
        "project_spend_limit_exceeded", "organization_usage_limit_exceeded", "billing_hard_limit_reached",
    )

    /** OpenAI's code for a ChatGPT plan whose shared usage is spent for now. Not an account out of credit. */
    const val CHATGPT_USAGE_LIMIT_CODE = "subscription_sharing_usage_limit_exceeded"

    /** What a reader whose ChatGPT plan has reached that limit is told. */
    const val CHATGPT_USAGE_LIMIT =
        "Your ChatGPT plan has reached its shared usage limit for now. Manage your usage at chatgpt.com or try again later."

    /** What an error response means to a reader. */
    fun failure(kind: ProviderKind, error: ApiError): AskFailure {
        // The status, the type, the code and the parameter's name — never the message.
        IssaLog.info(
            "ask provider refused",
            buildMap {
                put("provider", kind.rawValue)
                put("status", error.status.toString())
                put("type", error.type ?: "none")
                put("code", error.code ?: "none")
                if (!error.param.isNullOrEmpty()) put("param", error.param)
            },
        )
        val lowered = error.lowered
        return when (kind) {
            ProviderKind.ANTHROPIC -> when {
                error.type == "billing_error" || error.status == 402 || "credit balance" in lowered -> AskFailure.OutOfCredit
                // A rate limit before the context check: its message can speak
                // of tokens ("input tokens exceed your organization's rate
                // limit") without the prompt being too long.
                error.status == 429 || error.type == "rate_limit_error" -> AskFailure.RateLimited
                error.status == 413 || (error.status == 400 && isContextOverflow(error.type, error.message)) ->
                    AskFailure.TooMuchContext
                error.status == 401 || error.status == 403 -> AskFailure.KeyRefused
                error.status == 404 -> AskFailure.ModelUnavailable
                error.status == 529 -> AskFailure.Busy
                error.status >= 500 -> AskFailure.ProviderUnreachable
                else -> AskFailure.Other(couldNotAsk(kind))
            }
            ProviderKind.OPENAI -> when {
                error.code == CHATGPT_USAGE_LIMIT_CODE -> AskFailure.Other(CHATGPT_USAGE_LIMIT)
                error.code != null && error.code in openAiOutOfCreditCodes -> AskFailure.OutOfCredit
                error.type == "insufficient_quota" -> AskFailure.OutOfCredit
                error.status == 429 || error.code == "rate_limit_exceeded" -> AskFailure.RateLimited
                error.status == 413 || (error.status == 400 && isContextOverflow(error.code, error.message)) ->
                    AskFailure.TooMuchContext
                error.code == "model_not_found" -> AskFailure.ModelUnavailable
                error.status == 401 || error.status == 403 -> AskFailure.KeyRefused
                error.status == 404 -> AskFailure.ModelUnavailable
                error.status == 503 -> AskFailure.Busy
                error.status >= 500 -> AskFailure.ProviderUnreachable
                else -> AskFailure.Other(couldNotAsk(kind))
            }
            ProviderKind.OPENAI_COMPATIBLE -> when {
                error.status == 402 || error.type == "insufficient_quota" || (error.code != null && error.code in openAiOutOfCreditCodes) ->
                    AskFailure.OutOfCredit
                // A rate limit before the context check, as on the other two:
                // "too many tokens per minute" is not a prompt too long, and a
                // follow-up told so would latch its conversation full. Swift
                // read the context first (the review's finding 3).
                error.status == 429 || error.code == "rate_limit_exceeded" || error.code == "429" || "rate limit" in lowered ->
                    AskFailure.RateLimited
                // Read from the message whatever the status, as Swift does: an
                // error inside the stream comes with none (500 here), and LM
                // Studio says its window ran out as a bare string. A rate
                // limit has been said above (the Android review's finding 11).
                error.status == 413 || isContextOverflow(error.code, error.message, error.type) ->
                    AskFailure.TooMuchContext
                error.code == "model_not_found" || (error.status in setOf(400, 422) && isModelNotFound(lowered)) ->
                    AskFailure.ModelUnavailable
                error.status == 401 || error.status == 403 -> AskFailure.KeyRefused
                error.status == 404 -> AskFailure.ModelUnavailable
                error.status == 503 || error.status == 529 -> AskFailure.Busy
                error.status >= 500 -> AskFailure.ProviderUnreachable
                else -> AskFailure.Other(couldNotAsk(kind))
            }
        }
    }

    /**
     * Single source of truth for context-window overflow signals, across HTTP
     * errors and mid-stream errors, on Anthropic, OpenAI and the
     * OpenAI-compatible servers (llama.cpp, Ollama, LM Studio, vLLM, oMLX).
     * The message is read here and never logged.
     *
     * @param type the error's type, which llama-server uses for its own code
     *   (`exceed_context_size_error`). Last, so the two-argument calls read as
     *   they did.
     */
    fun isContextOverflow(code: String? = null, message: String? = null, type: String? = null): Boolean {
        val codes = listOfNotNull(code, type)
        if (codes.any { it == "context_length_exceeded" || it == "request_too_large" || it == "exceed_context_size_error" }) return true
        val lowered = message?.lowercasedSwift()?.takeIf { it.isNotEmpty() } ?: return false
        return OVERFLOW_PHRASES.any { it in lowered }
    }

    private val OVERFLOW_PHRASES = listOf(
        "prompt is too long", "context length", "context window", "context limit", "context size", "context overflow",
        "n_ctx", "exceed_context_size", "exceeds the available context", "maximum context", "too many tokens", "token limit",
        "input tokens exceed",
    )

    /** A server's way of saying the model asked for is not there, from its message. */
    private fun isModelNotFound(lowered: String): Boolean {
        if ("no models loaded" in lowered || "not a valid model" in lowered) return true
        return "model" in lowered && ("not found" in lowered || "does not exist" in lowered || "unknown model" in lowered)
    }

    /**
     * What a failure is for a reader signed in with ChatGPT rather than asking
     * with a key. The responses are the same ones — a 401, a 429 with a code —
     * but the sentences for a key talk about a key, credit and a spending
     * limit, none of which this reader has: they have a sign-in and a plan.
     */
    fun signedIn(failure: AskFailure): AskFailure = when (failure) {
        AskFailure.KeyRefused -> AskFailure.SignInExpired
        AskFailure.OutOfCredit -> AskFailure.PlanLimitReached
        AskFailure.RateLimited -> AskFailure.PlanRateLimited
        AskFailure.ModelUnavailable -> AskFailure.PlanModelUnavailable
        else -> failure
    }

    fun couldNotAsk(kind: ProviderKind): String =
        "${kind.displayName} couldn't take that question. Try again, or choose another model in Settings › Ask AI."

    /** A generation that produced nothing usable: cut off, or never finished. */
    fun couldNotAnswer(kind: ProviderKind): String = "${kind.displayName} couldn't answer that one. Try again."

    /**
     * What a transport error means: a cancel is a cancel, silence is a
     * timeout, and anything else on the way is "couldn't reach".
     */
    fun failure(kind: ProviderKind, transport: Throwable): Throwable {
        if (transport is CancellationException) return transport
        if (transport is AskFailure) return transport
        if (transport is SocketTimeoutException ||
            (transport is InterruptedIOException && transport.message == "timeout")
        ) {
            return AskFailure.TimedOut
        }
        if (transport is IOException) {
            IssaLog.info(
                "ask provider unreachable",
                mapOf("provider" to kind.rawValue, "kind" to transport.javaClass.simpleName),
            )
            return AskFailure.ProviderUnreachable
        }
        IssaLog.error("ask provider failed", mapOf("provider" to kind.rawValue, "kind" to transport.javaClass.simpleName))
        return AskFailure.ProviderUnreachable
    }
}

/**
 * Where to split a prompt for a cacheable prefix: inside it, and not between
 * the halves of a character — or null, and the prompt goes whole.
 */
internal fun splitPoint(prompt: String, cacheablePrefix: Int?): Int? {
    val cut = cacheablePrefix ?: return null
    if (cut <= 0 || cut >= prompt.length) return null
    if (Character.isHighSurrogate(prompt[cut - 1]) && Character.isLowSurrogate(prompt[cut])) return null
    return cut
}

/** A JSON field as a string, or null when it is absent, null or not a string. */
internal fun JsonObject.string(name: String): String? = (get(name) as? JsonPrimitive)?.takeIf { it.isString }?.content

/** A JSON field as an integer, or null. */
internal fun JsonObject.int(name: String): Int? = (get(name) as? JsonPrimitive)?.takeIf { !it.isString }?.content?.toIntOrNull()

/** A JSON field as a boolean, or null. */
internal fun JsonObject.boolean(name: String): Boolean? =
    (get(name) as? JsonPrimitive)?.takeIf { !it.isString }?.content?.toBooleanStrictOrNull()

// Server-sent events

/** One event of a `text/event-stream`. */
internal data class ServerSentEvent(val event: String?, val data: String) {
    /** The event's data as a JSON object, or null. */
    val json: JsonObject? get() = runCatching { IssaJson.parseToJsonElement(data) as? JsonObject }.getOrNull()
}

/**
 * Splits a byte stream into server-sent events.
 *
 * Its own line splitter rather than `readUtf8Line`, which does not end a line
 * at a bare `\r`. Accepts `\n`, `\r\n` and `\r` line ends; joins a multi-line
 * `data:` with newlines, as the specification says; skips comments
 * (`: keep-alive`).
 */
internal class ServerSentEventParser {
    private var event: String? = null
    private val data = ArrayList<String>()
    private val line = java.io.ByteArrayOutputStream()
    private var lastWasCR = false

    /** Feeds one byte, returning an event when this byte finished one. */
    fun feed(byte: Byte): ServerSentEvent? = when (byte) {
        LF -> if (lastWasCR) {
            lastWasCR = false
            null
        } else {
            endLine()
        }
        CR -> {
            lastWasCR = true
            endLine()
        }
        else -> {
            lastWasCR = false
            line.write(byte.toInt())
            null
        }
    }

    /** What is left when the stream ends without a final blank line. */
    fun finish(): ServerSentEvent? {
        if (line.size() > 0) endLine()?.let { return it }
        return dispatch()
    }

    private fun endLine(): ServerSentEvent? {
        if (line.size() == 0) return dispatch()
        val text = line.toString(Charsets.UTF_8.name())
        line.reset()
        if (text.startsWith(":")) return null
        val colon = text.indexOf(':')
        val field: String
        var value: String
        if (colon >= 0) {
            field = text.substring(0, colon)
            value = text.substring(colon + 1)
            if (value.startsWith(" ")) value = value.substring(1)
        } else {
            field = text
            value = ""
        }
        when (field) {
            "event" -> event = value
            "data" -> data.add(value)
        }
        return null
    }

    private fun dispatch(): ServerSentEvent? {
        val ready = if (data.isEmpty()) null else ServerSentEvent(event, data.joinToString("\n"))
        event = null
        data.clear()
        return ready
    }

    private companion object {
        const val LF: Byte = 0x0A
        const val CR: Byte = 0x0D
    }
}

/** An error response, before it is turned into what it means: a wire may want to retry once without a parameter. */
internal class ProviderStreamError(val error: ProviderHttp.ApiError) : Exception("provider error ${error.status}")

/** Streams a request's events, throwing [ProviderStreamError] for an error response. */
internal object ProviderStream {
    suspend fun events(client: OkHttpClient, request: Request, onEvent: suspend (ServerSentEvent) -> Unit) {
        ProviderHttp.exchange(client, request) { response ->
            if (!response.isSuccessful) {
                throw ProviderStreamError(ProviderHttp.ApiError.parse(response.code, ProviderHttp.errorBody(response)))
            }
            val source = response.body.source()
            val parser = ServerSentEventParser()
            while (!source.exhausted()) {
                val event = parser.feed(source.readByte()) ?: continue
                currentCoroutineContext().ensureActive()
                onEvent(event)
            }
            parser.finish()?.let { onEvent(it) }
        }
    }
}
