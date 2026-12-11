package com.benjaminissa.issareader.ask

import com.benjaminissa.issareader.core.IssaJson
import com.benjaminissa.issareader.core.diagnostics.IssaLog
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.channelFlow
import kotlinx.coroutines.flow.flowOn
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import okhttp3.HttpUrl
import okhttp3.OkHttpClient
import java.time.OffsetDateTime

/**
 * A reader's own Anthropic or OpenAI key — or their ChatGPT sign-in — behind
 * the engine's narrow interface.
 *
 * Every spoiler defence is the engine's, not this type's: what reaches
 * [answer] has already been bounded by the reading boundary, cleared by the
 * question guard, and is vetted again as it streams back. This type only
 * carries the prompt to the provider and the answer home.
 *
 * - **Nothing is sent before the reader asks.** [prewarm] does nothing: a
 *   warm-up request would send the instructions to a third party the moment
 *   the sheet opened.
 * - **The provider's own count.** [AskPromptBuilder.conservativeTokens] scaled
 *   by [tokenScale] packs the prompt; a large one is then counted by the
 *   provider itself ([exactTokenCount]), so the whole window can be used
 *   without overrunning it.
 * - **It runs its own tool loop** ([runsItsOwnToolLoop]), calling the book's
 *   search by name.
 * - **Every exchange runs on `Dispatchers.IO`**, the close included, and a
 *   cancelled collector cancels the HTTP call at once
 *   ([ProviderHttp.exchange]).
 * - **A ChatGPT sign-in is told apart from a key** (`isOAuth`): its requests
 *   leave out what plan usage refuses, its prompts are not counted by the
 *   provider, and its failures are worded for a sign-in and a plan
 *   ([ProviderHttp.signedIn]).
 */
class ProviderAnswerModel private constructor(
    val kind: ProviderKind,
    val model: ProviderModel,
    private val tokenProvider: ProviderToken,
    private val isOAuth: Boolean,
    private val client: OkHttpClient,
    private val baseUrl: HttpUrl,
) : AnswerModel {
    /**
     * A reader's own key.
     *
     * @param client and [baseUrl] are a test's to replace, with a local server.
     */
    constructor(
        kind: ProviderKind,
        model: ProviderModel,
        key: String,
        client: OkHttpClient = ProviderHttp.client,
        baseUrl: HttpUrl = kind.baseUrl,
    ) : this(kind, model, { key }, isOAuth = false, client, baseUrl)

    /**
     * A reader signed in with ChatGPT, asking through their plan.
     *
     * @param tokenProvider the sign-in's [OpenAiTokenProvider.accessToken]:
     *   the one provider every question shares.
     * @param client and [baseUrl] are a test's to replace, with a local server.
     */
    constructor(
        kind: ProviderKind,
        model: ProviderModel,
        tokenProvider: ProviderToken,
        client: OkHttpClient = ProviderHttp.client,
        baseUrl: HttpUrl = kind.baseUrl,
    ) : this(kind, model, tokenProvider, isOAuth = true, client, baseUrl)

    /**
     * The model's whole window, as its provider reported it. Nothing is cut
     * below it: what fits is decided by the provider's own count.
     */
    override val contextSize: Int get() = model.contextSize

    /**
     * Measured on the reader's own books: Claude counted 1.48 tokens for every
     * estimated one; GPT about 1.1. Rounded up, because the estimate only
     * decides how much to try — the provider's count decides what fits.
     */
    override val tokenScale: Double get() = if (kind == ProviderKind.ANTHROPIC) 1.5 else 1.15

    override val runsItsOwnToolLoop: Boolean get() = true

    /**
     * Anthropic's `messages/count_tokens`, OpenAI's `responses/input_tokens`:
     * the same rules, prompt and tools the answer would be sent with. Any
     * failure is no count, and the estimate stands; the log gets the status,
     * never the body.
     *
     * A ChatGPT plan has no `responses/input_tokens`, so a reader signed in
     * with ChatGPT is never counted for, and the estimate stands.
     */
    override suspend fun exactTokenCount(instructions: String, prompt: String, tools: List<AskTool>): Int? {
        if (kind == ProviderKind.OPENAI && isOAuth) return null
        val callable = tools.filter { it.parametersJsonSchema != null }
        val (status, count) = try {
            val key = tokenProvider(null)
            val request = when (kind) {
                ProviderKind.ANTHROPIC -> ProviderHttp.request(
                    kind, baseUrl, "messages/count_tokens", key, body = AnthropicWire.countBody(model, instructions, prompt, callable),
                )
                ProviderKind.OPENAI -> ProviderHttp.request(
                    kind, baseUrl, "responses/input_tokens", key, body = OpenAiWire.countBody(model, instructions, prompt, callable),
                )
            }
            ProviderHttp.exchange(client, request) { response ->
                if (response.code != 200) return@exchange response.code to null
                val listing = runCatching { IssaJson.parseToJsonElement(response.body.string()) as? JsonObject }.getOrNull()
                response.code to listing?.int("input_tokens")
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            IssaLog.info("ask provider count unavailable", mapOf("provider" to kind.rawValue, "kind" to error.javaClass.simpleName))
            return null
        }
        if (count == null) IssaLog.info("ask provider count unavailable", mapOf("provider" to kind.rawValue, "status" to status.toString()))
        return count
    }

    override val modelDescription: String get() = "${kind.displayName} ${model.id}"

    override val couldNotAnswer: String get() = ProviderHttp.couldNotAnswer(kind)

    override suspend fun tokenCount(text: String): Int = AskPromptBuilder.conservativeTokens(text)

    override suspend fun prewarm() {}

    /**
     * The answer so far, each element the whole of it: what the engine vets
     * as it streams. A channel rather than a plain flow, because the text
     * arrives from inside the exchange's own IO scope.
     */
    override fun answer(
        instructions: String,
        prompt: String,
        tools: List<AskTool>,
        options: AskGenerationOptions,
    ): Flow<String> = channelFlow {
        IssaLog.info("ask sent to own provider", mapOf("provider" to kind.rawValue, "model" to model.id))
        try {
            when (kind) {
                ProviderKind.ANTHROPIC -> AnthropicWire.run(
                    model, tokenProvider(null), client, baseUrl, instructions, prompt, tools, options, emit = { send(it) },
                )
                ProviderKind.OPENAI -> OpenAiWire.run(
                    model, tokenProvider, isOAuth, client, baseUrl, instructions, prompt, tools, options, emit = { send(it) },
                )
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Throwable) {
            // A failure that is the reader's Cancel arriving is a cancellation.
            currentCoroutineContext().ensureActive()
            val failure = ProviderHttp.failure(kind, transport = error)
            throw if (isOAuth && failure is AskFailure) ProviderHttp.signedIn(failure) else failure
        }
    }.flowOn(Dispatchers.IO)
}

// Catalog

/**
 * The models a reader's key can use, read from the provider when the key is
 * registered and again whenever the reader changes model.
 *
 * The same call checks the key: a provider that lists its models has
 * accepted it, and one that refuses with 401 has not.
 *
 * A reader signed in with ChatGPT has no key, and is asked for none: their
 * list is read with the sign-in's token, and what can go wrong reading it is
 * said in terms of a sign-in and a plan.
 */
object ProviderCatalog {
    /** What went wrong reading the list, in the reader's words. */
    sealed class Failure(name: String) : Exception(name) {
        data object KeyRefused : Failure("key refused")

        /**
         * The key works but may not list models: an OpenAI key restricted to
         * fewer permissions, or an Anthropic key without access.
         */
        data object CannotListModels : Failure("cannot list models")
        data object Unreachable : Failure("unreachable")
        data object NoModels : Failure("no models")

        /** [KeyRefused], for a reader signed in with ChatGPT: the sign-in's token was refused and would not renew. */
        data object SignInExpired : Failure("sign-in expired")

        /** [CannotListModels], for a reader signed in with ChatGPT. */
        data object PlanCannotListModels : Failure("plan cannot list models")

        /** [NoModels], for a reader signed in with ChatGPT. */
        data object PlanHasNoModels : Failure("plan has no models")
        data class Other(val sentence: String) : Failure(sentence)

        fun message(kind: ProviderKind): String = when (this) {
            KeyRefused -> "${kind.displayName} didn't accept that key. Check it was copied whole."
            CannotListModels ->
                "That key isn't allowed to list ${kind.displayName}'s models, so the app can't show which ones it can use. " +
                    "Give it permission to read models, or use a key without restrictions."
            Unreachable -> "Couldn't reach ${kind.displayName}. Check your connection and try again."
            NoModels -> "That key can't use any model the app can ask with."
            SignInExpired -> AskFailure.SignInExpired.message(deviceNoun = "device", answerer = AskAnswerer.of(kind))
            PlanCannotListModels ->
                "ChatGPT wouldn't list the models your plan can use, so the app can't show which ones it can ask. Try signing in again."
            PlanHasNoModels -> "Your ChatGPT plan doesn't include a model the app can ask with."
            is Other -> sentence
        }
    }

    /** How long reading the list may take before the reader is told the provider could not be reached. */
    private const val TIMEOUT_SECONDS = 20L

    /** The most pages read, so a provider that kept saying "more" cannot keep the screen spinning. */
    private const val PAGE_LIMIT = 20

    /** @throws Failure for anything but a list with a model in it. */
    suspend fun models(
        kind: ProviderKind,
        key: String,
        client: OkHttpClient = ProviderHttp.client,
        baseUrl: HttpUrl = kind.baseUrl,
    ): List<ProviderModel> = models(kind, { key }, isOAuth = false, client, baseUrl)

    /**
     * The models a reader signed in with ChatGPT can ask through their plan.
     *
     * @param tokenProvider the sign-in's [OpenAiTokenProvider.accessToken].
     * @throws Failure for anything but a list with a model in it — never one
     *   of the cases that speak of a key.
     */
    suspend fun models(
        tokenProvider: ProviderToken,
        client: OkHttpClient = ProviderHttp.client,
        baseUrl: HttpUrl = ProviderKind.OPENAI.baseUrl,
    ): List<ProviderModel> = models(ProviderKind.OPENAI, tokenProvider, isOAuth = true, client, baseUrl)

    private suspend fun models(
        kind: ProviderKind,
        tokenProvider: ProviderToken,
        isOAuth: Boolean,
        client: OkHttpClient,
        baseUrl: HttpUrl,
    ): List<ProviderModel> {
        val quick = client.newBuilder().callTimeout(TIMEOUT_SECONDS, java.util.concurrent.TimeUnit.SECONDS).build()
        val models = ArrayList<ProviderModel>()
        var after: String? = null
        var key = token(tokenProvider, rejected = null)
        var retriedAuth = false
        // Anthropic pages; OpenAI answers in one.
        for (page in 1..PAGE_LIMIT) {
            val query = if (kind == ProviderKind.ANTHROPIC) {
                listOf("limit" to "1000") + (after?.let { listOf("after_id" to it) } ?: emptyList())
            } else {
                emptyList()
            }
            val request = ProviderHttp.request(kind, baseUrl, "models", key, query = query)
            val (status, body) = try {
                ProviderHttp.exchange(quick, request) { response ->
                    response.code to if (response.isSuccessful) response.body.string() else ProviderHttp.errorBody(response)
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                currentCoroutineContext().ensureActive()
                throw Failure.Unreachable
            }
            when {
                status in 200..299 -> Unit
                status == 401 -> {
                    if (!isOAuth) throw Failure.KeyRefused
                    // A sign-in's token can be withdrawn ahead of its expiry:
                    // refreshed once, and the list asked for again only if
                    // that produced a different token (as `OpenAiWire.run`).
                    if (!retriedAuth) {
                        retriedAuth = true
                        val fresh = token(tokenProvider, rejected = key)
                        if (fresh != key) {
                            key = fresh
                            continue
                        }
                    }
                    throw Failure.SignInExpired
                }
                status == 403 -> throw if (isOAuth) Failure.PlanCannotListModels else Failure.CannotListModels
                else -> {
                    val failure = ProviderHttp.failure(kind, ProviderHttp.ApiError.parse(status, body))
                        .let { if (isOAuth) ProviderHttp.signedIn(it) else it }
                    throw Failure.Other(failure.message(deviceNoun = "device", answerer = AskAnswerer.of(kind)))
                }
            }
            val listing = runCatching { IssaJson.parseToJsonElement(body) as? JsonObject }.getOrNull()
                ?: throw Failure.Unreachable
            val entries = listing["data"] as? JsonArray
            if (entries == null) {
                // A ChatGPT sign-in's token is answered with
                // `{"models": [{"slug", "display_name", "visibility"}]}`, in
                // the server's own order, where a key gets `{"data": [{"id"}]}`.
                val planEntries = (listing["models"] as? JsonArray)?.takeIf { kind == ProviderKind.OPENAI } ?: throw Failure.Unreachable
                val parsed = planEntries.mapNotNull { (it as? JsonObject)?.let(::parseOpenAiOAuthModel) }
                if (parsed.isEmpty()) throw if (isOAuth) Failure.PlanHasNoModels else Failure.NoModels
                return prioritised(parsed, kind)
            }
            models += entries.mapNotNull { (it as? JsonObject)?.let { entry -> parse(entry, kind) } }
            if (kind != ProviderKind.ANTHROPIC || listing.boolean("has_more") != true) break
            after = listing.string("last_id") ?: break
        }
        if (models.isEmpty()) throw if (isOAuth) Failure.PlanHasNoModels else Failure.NoModels
        return sorted(models, kind)
    }

    /**
     * The token to list with. A sign-in that will not renew, or could not be
     * asked, is said as this list's own failure; a key is just the key.
     */
    private suspend fun token(tokenProvider: ProviderToken, rejected: String?): String = try {
        tokenProvider(rejected)
    } catch (cancelled: CancellationException) {
        throw cancelled
    } catch (failure: AskFailure) {
        throw when (failure) {
            AskFailure.SignInExpired -> Failure.SignInExpired
            AskFailure.ProviderUnreachable -> Failure.Unreachable
            else -> Failure.Other(failure.message(deviceNoun = "device", answerer = AskAnswerer.OPENAI))
        }
    } catch (_: Exception) {
        currentCoroutineContext().ensureActive()
        throw Failure.Unreachable
    }

    /**
     * The server's own order, each model once, with the preferred model
     * ([ProviderKind.preferredModel]) moved to the top.
     */
    internal fun prioritised(models: List<ProviderModel>, kind: ProviderKind): List<ProviderModel> {
        val unique = models.distinctBy { it.id }
        return leading(kind.preferredModel(unique), unique)
    }

    /** The list with one of its models moved to the front, the rest as they were. */
    private fun leading(preferred: ProviderModel?, models: List<ProviderModel>): List<ProviderModel> {
        val index = models.indexOfFirst { it.id == preferred?.id }
        if (index <= 0) return models
        return listOf(models[index]) + models.subList(0, index) + models.subList(index + 1, models.size)
    }

    /**
     * One entry of the list a ChatGPT sign-in is answered with. An entry that
     * says how visible it is, and says anything but `list`, is not offered.
     */
    internal fun parseOpenAiOAuthModel(entry: JsonObject): ProviderModel? {
        val visibility = entry.string("visibility")
        if (visibility != null && visibility != "list") return null
        val slug = entry.string("slug") ?: entry.string("id") ?: return null
        if (!isOpenAiTextModel(slug)) return null
        val reasoningLevels = entry["supported_reasoning_levels"] as? JsonArray
        return ProviderModel(
            id = slug,
            displayName = entry.string("display_name")?.takeIf { it.isNotEmpty() } ?: openAiDisplayName(slug),
            contextSize = entry.int("context_window") ?: entry.int("max_input_tokens") ?: openAiContextSize(slug),
            created = null,
            supportsEffort = reasoningLevels?.isNotEmpty() ?: isOpenAiReasoningModel(slug),
        )
    }

    /**
     * Newest first, with the preferred model leading.
     *
     * Ordered before the preference is asked for, because its last resort is
     * "the first listed": of a list in the provider's order that is nobody's
     * choice, and of this one it is the newest.
     */
    internal fun sorted(models: List<ProviderModel>, kind: ProviderKind): List<ProviderModel> {
        val unique = models.distinctBy { it.id }
        val newestFirst = unique.sortedWith { lhs, rhs ->
            when {
                lhs.created != null && rhs.created != null && lhs.created != rhs.created -> rhs.created.compareTo(lhs.created)
                lhs.created != null && rhs.created == null -> -1
                lhs.created == null && rhs.created != null -> 1
                else -> lhs.id.compareTo(rhs.id)
            }
        }
        return leading(kind.preferredModel(newestFirst), newestFirst)
    }

    internal fun parse(entry: JsonObject, kind: ProviderKind): ProviderModel? {
        val id = entry.string("id") ?: return null
        return when (kind) {
            ProviderKind.ANTHROPIC -> {
                if (!id.startsWith("claude")) return null
                val effort = (entry["capabilities"] as? JsonObject)?.get("effort") as? JsonObject
                val low = effort?.get("low") as? JsonObject
                ProviderModel(
                    id = id,
                    displayName = entry.string("display_name") ?: id,
                    contextSize = entry.int("max_input_tokens") ?: 200_000,
                    created = entry.string("created_at")?.let { runCatching { OffsetDateTime.parse(it).toEpochSecond() }.getOrNull() },
                    supportsEffort = effort?.boolean("supported") == true && low?.boolean("supported") == true,
                )
            }
            ProviderKind.OPENAI -> {
                if (!isOpenAiTextModel(id)) return null
                ProviderModel(
                    id = id,
                    displayName = openAiDisplayName(id),
                    contextSize = openAiContextSize(id),
                    created = entry.int("created")?.toLong(),
                    supportsEffort = isOpenAiReasoningModel(id),
                )
            }
        }
    }

    /**
     * OpenAI lists every model it serves — speech, images, embeddings — with
     * nothing to tell them apart but the name.
     */
    internal fun isOpenAiTextModel(id: String): Boolean {
        val lower = id.lowercasedSwift()
        val family = listOf("gpt-", "o1", "o3", "o4", "ft:gpt-").any { lower.startsWith(it) }
        if (!family) return false
        // Older than Ask can use: GPT-3.5's 16K and GPT-4's 8K windows cannot
        // hold the passages a question needs. (`chatgpt-` aliases take no
        // tools, so they are not in the family at all.)
        val base = lower.removePrefix("ft:")
        if (base.startsWith("gpt-3") || base == "gpt-4" || base.startsWith("gpt-4-0") || base.startsWith("gpt-4-32k")) return false
        val excluded = listOf(
            "embedding", "tts", "whisper", "dall-e", "image", "realtime", "audio", "transcribe",
            "moderation", "search", "instruct", "codex", "computer-use", "deep-research",
        )
        return excluded.none { it in lower }
    }

    internal fun isOpenAiReasoningModel(id: String): Boolean {
        val lower = id.lowercasedSwift().replace("ft:", "")
        if ("chat" in lower) return false
        return listOf("gpt-5", "gpt-6", "gpt-7", "o1", "o3", "o4").any { lower.startsWith(it) }
    }

    internal fun openAiContextSize(id: String): Int {
        val lower = id.lowercasedSwift()
        return when {
            lower.startsWith("gpt-6") || lower.startsWith("gpt-7") -> 1_050_000
            lower.startsWith("gpt-4.1") -> 1_047_576
            lower.startsWith("gpt-5") -> 400_000
            lower.startsWith("o3") || lower.startsWith("o4") || lower.startsWith("o1") -> 200_000
            else -> 128_000
        }
    }

    /** "gpt-6.2-sol" → "GPT-6.2 Sol". */
    internal fun openAiDisplayName(id: String): String {
        if (!id.lowercasedSwift().startsWith("gpt-")) return id
        val parts = id.substring(4).split("-").filter { it.isNotEmpty() }
        val version = parts.firstOrNull() ?: return id
        val rest = parts.drop(1).map { it.substring(0, 1).uppercase() + it.substring(1) }
        return (listOf("GPT-$version") + rest).joinToString(" ")
    }
}
