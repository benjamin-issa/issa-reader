package com.benjaminissa.issareader.ask

import com.benjaminissa.issareader.core.IssaJson
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.put
import mockwebserver3.MockResponse
import mockwebserver3.MockWebServer
import mockwebserver3.RecordedRequest
import okhttp3.HttpUrl
import okhttp3.OkHttpClient
import java.io.Closeable
import java.util.concurrent.TimeUnit

/**
 * A local server that answers as a provider does, one scripted reply per
 * request: Swift's `StubProvider`, over `mockwebserver3`.
 */
internal class StubProvider : Closeable {
    private val server = MockWebServer().apply { start() }

    val client: OkHttpClient = OkHttpClient.Builder().retryOnConnectionFailure(false).build()

    val baseUrl: HttpUrl get() = server.url("/v1/")

    /** One request as the provider received it. */
    class Sent(val headers: okhttp3.Headers, val body: JsonObject, val path: String = "")

    /** Queues a streamed reply, or an error response with [status]. */
    fun reply(body: String, status: Int = 200, contentType: String = if (status == 200) "text/event-stream" else "application/json") {
        server.enqueue(
            MockResponse.Builder()
                .code(status)
                .setHeader("Content-Type", contentType)
                .body(body)
                // In uneven pieces, so an event split across two reads is parsed whole.
                .throttleBody(7, 0, TimeUnit.MILLISECONDS)
                .build(),
        )
    }

    /** Every request so far, in order. */
    fun requests(): List<Sent> = (0 until server.requestCount - taken).map { take() }.also { sent += it }.let { sent.toList() }

    private var taken = 0
    private val sent = ArrayList<Sent>()

    private fun take(): Sent {
        val recorded: RecordedRequest = server.takeRequest()
        taken += 1
        // A GET (a model list) has no body.
        val body = recorded.body?.utf8()?.takeIf { it.isNotEmpty() }?.let { IssaJson.parseToJsonElement(it).jsonObject } ?: JsonObject(emptyMap())
        return Sent(recorded.headers, body, recorded.url.encodedPath)
    }

    override fun close() {
        server.close()
    }
}

/** Server-sent events, written the way each provider writes them. */
internal object Sse {
    fun anthropic(events: List<JsonObject>): String =
        events.joinToString("") { "event: ${(it["type"] as JsonPrimitive).content}\ndata: $it\n\n" }

    fun openAi(events: List<JsonObject>): String =
        events.joinToString("") { "event: ${(it["type"] as JsonPrimitive).content}\r\ndata: $it\r\n\r\n" }

    fun anthropicText(pieces: List<String>, stop: String = "end_turn"): String = anthropic(
        listOf(
            buildJsonObject {
                put("type", "message_start")
                put("message", buildJsonObject { put("model", "claude-test"); put("usage", buildJsonObject { put("input_tokens", 10) }) })
            },
            buildJsonObject {
                put("type", "content_block_start"); put("index", 0)
                put("content_block", buildJsonObject { put("type", "text"); put("text", "") })
            },
        ) + pieces.map { piece ->
            buildJsonObject {
                put("type", "content_block_delta"); put("index", 0)
                put("delta", buildJsonObject { put("type", "text_delta"); put("text", piece) })
            }
        } + listOf(
            buildJsonObject { put("type", "content_block_stop"); put("index", 0) },
            buildJsonObject {
                put("type", "message_delta")
                put("delta", buildJsonObject { put("stop_reason", stop) })
                put("usage", buildJsonObject { put("output_tokens", 5) })
            },
            buildJsonObject { put("type", "message_stop") },
        ),
    )

    fun openAiText(pieces: List<String>): String = openAi(
        listOf(buildJsonObject { put("type", "response.created"); put("response", buildJsonObject { put("id", "resp_1") }) }) +
            pieces.map { piece -> buildJsonObject { put("type", "response.output_text.delta"); put("delta", piece) } } +
            listOf(
                buildJsonObject {
                    put("type", "response.output_item.done")
                    put(
                        "item",
                        buildJsonObject {
                            put("type", "message"); put("role", "assistant"); put("id", "msg_1")
                            put(
                                "content",
                                buildJsonArray { add(buildJsonObject { put("type", "output_text"); put("text", pieces.joinToString("")) }) },
                            )
                        },
                    )
                },
                buildJsonObject {
                    put("type", "response.completed")
                    put(
                        "response",
                        buildJsonObject {
                            put("id", "resp_1")
                            put("usage", buildJsonObject { put("input_tokens", 9); put("output_tokens", 4) })
                        },
                    )
                },
            ),
    )

    /**
     * Chat Completions' stream, as an OpenAI-compatible server writes it:
     * `data:` lines only, each payload as given ("[DONE]" among them).
     */
    fun chat(vararg payloads: String): String = payloads.joinToString("") { "data: $it\n\n" }

    /** One Chat Completions chunk whose delta adds [text] to the answer, finishing with [finish] if given. */
    fun chatContent(text: String, finish: String? = null): String = chatDelta(buildJsonObject { put("content", text) }, finish)

    /** One Chat Completions chunk with [delta] as its first choice's delta. */
    fun chatDelta(delta: JsonObject, finish: String? = null): String = buildJsonObject {
        put(
            "choices",
            buildJsonArray {
                add(
                    buildJsonObject {
                        put("index", 0)
                        put("delta", delta)
                        if (finish != null) put("finish_reason", finish)
                    },
                )
            },
        )
    }.toString()

    /** A usage-only chunk, as `stream_options.include_usage` brings at the end. */
    fun chatUsage(prompt: Int, completion: Int, reasoning: Int? = null, cached: Int? = null): String = buildJsonObject {
        put("choices", buildJsonArray {})
        put(
            "usage",
            buildJsonObject {
                put("prompt_tokens", prompt)
                put("completion_tokens", completion)
                if (cached != null) put("prompt_tokens_details", buildJsonObject { put("cached_tokens", cached) })
                if (reasoning != null) put("completion_tokens_details", buildJsonObject { put("reasoning_tokens", reasoning) })
            },
        )
    }.toString()

    /** Anthropic's error body. */
    fun error(type: String, message: String): String =
        buildJsonObject {
            put("type", "error")
            put("error", buildJsonObject { put("type", type); put("message", message) })
        }.toString()

    /** OpenAI's error body. */
    fun openAiError(type: String, code: String? = null, param: String? = null, message: String = "m"): String =
        buildJsonObject {
            put(
                "error",
                buildJsonObject {
                    put("type", type)
                    put("message", message)
                    if (code != null) put("code", code)
                    if (param != null) put("param", param)
                },
            )
        }.toString()
}
