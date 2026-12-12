package com.benjaminissa.issareader.ask

import kotlinx.serialization.Serializable
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull

/**
 * An AI provider a reader can register their own key for, in Settings ›
 * Advanced — or, since 1.12.0, a server of their own that speaks OpenAI's
 * Chat Completions ([OPENAI_COMPATIBLE]: Ollama, LM Studio, llama.cpp,
 * OpenRouter and the like), at an address they type.
 *
 * Never a default and never the mainstream path: a reader who adds a key has
 * chosen to send their questions, and the passages of the book needed to
 * answer them, to that company under their own account. Everything the app
 * says about it — the consent screen, the caption under the Ask field, the
 * origin pill — names the company, because that is who receives the text.
 * A reader's own server is named by its address wherever one is known.
 */
enum class ProviderKind(val rawValue: String) {
    ANTHROPIC("anthropic"),
    OPENAI("openai"),
    OPENAI_COMPATIBLE("openai-compatible"),
    ;

    /** The company or server, as a reader knows it, at the start of a sentence. */
    val displayName: String
        get() = when (this) {
            ANTHROPIC -> "Anthropic"
            OPENAI -> "OpenAI"
            OPENAI_COMPATIBLE -> "Your AI server"
        }

    /**
     * The same name inside a sentence: a company keeps its capital, a
     * reader's own server does not ("Answered by your AI server"). Android's
     * own; Swift writes "Your AI server" mid-sentence in a few places (the
     * 11 Dec 2026 review's finding 15).
     */
    val nameInSentence: String
        get() = when (this) {
            ANTHROPIC, OPENAI -> displayName
            OPENAI_COMPATIBLE -> "your AI server"
        }

    /**
     * Where the key is made, in words rather than a link: a key needs credit
     * bought from the provider, and the app does not point at a purchase.
     */
    val keyInstructions: String
        get() = when (this) {
            ANTHROPIC -> "Create a key in the Claude Console, under API keys. Questions you ask are billed to that account."
            OPENAI -> "Create a key on the OpenAI platform, under API keys. Questions you ask are billed to that account."
            OPENAI_COMPATIBLE ->
                "Enter the address of an OpenAI-compatible server, such as Ollama, LM Studio, llama.cpp, or OpenRouter. Add an API key if your server requires one."
        }

    /**
     * The provider's privacy policy, linked from the consent screen. What the
     * provider does with what it is sent is its own to say, so the app links
     * to the policy rather than restating it. Null for a reader's own server,
     * whose operator sets its terms.
     */
    val privacyPolicyUrl: String?
        get() = when (this) {
            ANTHROPIC -> "https://www.anthropic.com/legal/privacy"
            OPENAI -> "https://openai.com/policies/privacy-policy/"
            OPENAI_COMPATIBLE -> null
        }

    /** The API's fixed root, or null where the reader enters their own server's address. */
    val baseUrl: HttpUrl?
        get() = when (this) {
            ANTHROPIC -> "https://api.anthropic.com/v1/".toHttpUrl()
            OPENAI -> "https://api.openai.com/v1/".toHttpUrl()
            OPENAI_COMPATIBLE -> null
        }

    /**
     * The model a new connection starts on, out of those the account lists.
     *
     * Anthropic's is its best in the 1.8.0 study (Claude Opus 5.5, 94% on 144
     * questions from the reader's library), when the key can use it.
     *
     * OpenAI's was that study's best too (GPT-6.2 Sol, 97%), and is now the
     * newest Terra the account lists. Testers found Terra answers nearly as
     * well as Sol at a fraction of the cost, and the cost is the reader's:
     * questions are billed to their own account or counted against their
     * plan. "The newest" rather than one id, so the default moves with the
     * family instead of waiting for a release of the app; an account with no
     * Terra keeps the old preference, Sol.
     *
     * The first model listed when none of those is there. One rule for a
     * ChatGPT plan and an API key, and one place for it: the list is ordered
     * by this ([ProviderCatalog]) and the screen preselects by it, and the
     * two disagreeing is a row at the top that is not the one ticked.
     *
     * Only for a connection being made. A reader already connected keeps the
     * model stored with their account ([modelToTick]).
     *
     * @return null only when [among] is empty.
     */
    fun preferredModel(among: List<ProviderModel>): ProviderModel? = when (this) {
        ANTHROPIC -> among.firstOrNull { it.id == "claude-opus-5-5" } ?: among.firstOrNull()
        OPENAI -> newestTerra(among) ?: among.firstOrNull { it.id == "gpt-6.2-sol" } ?: among.firstOrNull()
        // The catalogue's order, chat models first (`ProviderCatalog.sorted`).
        OPENAI_COMPATIBLE -> among.firstOrNull()
    }

    /**
     * The model ticked as the page that connects an account opens, out of
     * the list just fetched.
     *
     * Readers who are already connected keep the model they chose: a key
     * replaced or entered again, a ChatGPT sign-in made again, or a key in
     * place of one, starts on the model stored with the account, as long as
     * the new list has it. Ticking [preferredModel] there moved a reader onto
     * the newest default without a word, because the page's button stores
     * whatever is ticked.
     *
     * @param stored the model stored with this provider's account, readable
     *   or not; null when there is no account to keep.
     * @return the list's own entry for the stored model, or [preferredModel]
     *   for a new connection and for a stored model no longer listed.
     */
    fun modelToTick(among: List<ProviderModel>, stored: ProviderModel?): ProviderModel? =
        stored?.let { kept -> among.firstOrNull { it.id == kept.id } } ?: preferredModel(among)

    /**
     * Models the provider study measured with the app's prompts, marked
     * "Tested with Issa Reader" in the list a reader chooses from.
     */
    val testedModelIds: Set<String>
        get() = when (this) {
            ANTHROPIC -> setOf("claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5")
            OPENAI -> setOf("gpt-6.2-sol", "gpt-6.2-astra", "gpt-6.1-terra", "gpt-6-luna")
            // Whatever the reader's server has loaded: nothing the study ran.
            OPENAI_COMPATIBLE -> emptySet()
        }

    /** The version a Terra's id names, and whether the id is the family's own or a variant of it. */
    internal data class TerraVersion(val version: List<Long>, val isVariant: Boolean)

    companion object {
        /** The provider a stored name stands for, or null for one this build does not know. */
        fun fromRawValue(raw: String?): ProviderKind? = entries.firstOrNull { it.rawValue == raw }

        /**
         * A reader-typed OpenAI-compatible address as an API root ending in
         * `/`: Swift's `normalizeOpenAICompatibleBaseURL`.
         *
         * A bare host gains `/v1/` (`http://192.168.1.20:11434` →
         * `http://192.168.1.20:11434/v1/`); a versioned prefix is kept
         * (`https://openrouter.ai/api/v1`); a pasted endpoint ending in
         * `/chat/completions` or `/models` is cut back to its root. Anything
         * but `http` and `https`, an empty host, and an address with a user
         * name or password in it are refused, as are a query and a fragment,
         * which are dropped.
         */
        fun normalizeOpenAiCompatibleBaseUrl(raw: String): HttpUrl? {
            val trimmed = raw.trim()
            if (trimmed.isEmpty()) return null
            val parsed = trimmed.toHttpUrlOrNull() ?: return null
            if (parsed.host.isEmpty()) return null
            if (parsed.username.isNotEmpty() || parsed.password.isNotEmpty()) return null
            // Only what was typed: OkHttp reads "http:host" as "http://host",
            // which nobody means by a server address.
            if (!trimmed.substringAfter(':', "").startsWith("//")) return null
            var path = parsed.encodedPath.trimEnd('/')
            for (suffix in listOf("/chat/completions", "/models")) {
                if (path.lowercase().endsWith(suffix)) path = path.dropLast(suffix.length).trimEnd('/')
            }
            val root = if (path.isEmpty()) "/v1/" else "$path/"
            return parsed.newBuilder().encodedPath(root).query(null).fragment(null).build()
        }

        /**
         * Whether [url] names this phone itself (`localhost`, `127.0.0.1` or
         * `::1`), where a plain `http://` request never crosses a network. On
         * a phone that is a server running on the phone, not the reader's
         * computer: the address field's example is a LAN address for that
         * reason.
         */
        fun isLoopbackHost(url: HttpUrl): Boolean {
            val host = url.host.lowercase().trim('[', ']')
            return host == "localhost" || host == "127.0.0.1" || host == "::1"
        }

        /**
         * A reader's server as the app names it: its host, with the port
         * where it is not the scheme's own. Swift's `serverDisplayHost`.
         * With no address it is "your AI server", lower-case, because every
         * place that says it says it inside a sentence ("Sent to …").
         */
        fun serverDisplayHost(url: HttpUrl?): String {
            if (url == null || url.host.isEmpty()) return OPENAI_COMPATIBLE.nameInSentence
            val host = url.host
            val shown = if (':' in host) "[$host]" else host
            return if (url.port == HttpUrl.defaultPort(url.scheme)) shown else "$shown:${url.port}"
        }

        /**
         * The newest of OpenAI's Terra models in a list, or null when it has
         * none.
         *
         * By the version in the id first, compared as numbers: 6.10 is newer
         * than 6.9, and as text it is older. Then the family's own id before
         * a variant of it (a dated snapshot, a preview), since that id is the
         * one the study ran. Then the release date where the list gives one,
         * which a ChatGPT plan's does not. Then the order listed, so the same
         * list always gives the same answer.
         */
        internal fun newestTerra(among: List<ProviderModel>): ProviderModel? {
            class Candidate(val offset: Int, val model: ProviderModel, val terra: TerraVersion)

            fun precedes(lhs: Candidate, rhs: Candidate): Boolean {
                if (isNewer(lhs.terra.version, rhs.terra.version)) return true
                if (isNewer(rhs.terra.version, lhs.terra.version)) return false
                if (lhs.terra.isVariant != rhs.terra.isVariant) return rhs.terra.isVariant
                val left = lhs.model.created
                val right = rhs.model.created
                return if (left != null && right != null && left != right) left > right else lhs.offset < rhs.offset
            }

            var newest: Candidate? = null
            among.forEachIndexed { offset, model ->
                val terra = terraVersion(model.id) ?: return@forEachIndexed
                val candidate = Candidate(offset, model, terra)
                val best = newest
                if (best == null || precedes(candidate, best)) newest = candidate
            }
            return newest?.model
        }

        /**
         * The version a Terra's id names, or null when the id is not a
         * Terra's.
         *
         * `gpt-6.1-terra` is 6.1; `gpt-7-terra` is 7;
         * `gpt-6.1-terra-2026-08-07` is 6.1 and a variant. Strict about the
         * shape: a reader's fine-tune (`ft:gpt-6.1-terra:…`) names the family
         * and is not a model to choose for them, and an id with the word
         * somewhere else in it is some other model.
         */
        internal fun terraVersion(id: String): TerraVersion? {
            val lower = id.lowercase()
            if (!lower.startsWith("gpt-")) return null
            val parts = lower.removePrefix("gpt-").split("-")
            if (parts.size < 2 || parts[1] != "terra") return null
            val version = parts[0].split(".").map { number ->
                if (number.isEmpty() || !number.all { it in '0'..'9' }) return null
                number.toLongOrNull() ?: return null
            }
            return TerraVersion(version, isVariant = parts.size > 2)
        }

        /**
         * Major, then minor, then whatever follows, each as a number; a part
         * one id leaves out counts as zero, so 7 and 7.0 are the same version.
         */
        private fun isNewer(lhs: List<Long>, rhs: List<Long>): Boolean {
            for (index in 0 until maxOf(lhs.size, rhs.size)) {
                val left = lhs.getOrElse(index) { 0 }
                val right = rhs.getOrElse(index) { 0 }
                if (left != right) return left > right
            }
            return false
        }
    }
}

/**
 * The list a reader chooses a model from, laid out for this provider: see
 * [ProviderModelGroups].
 *
 * @param models what the account lists, in the catalogue's order.
 * @param chosen the model ticked as the page opens: the one preselected for
 *   a new connection, or the one stored with an account.
 */
fun ProviderKind.modelGroups(models: List<ProviderModel>, chosen: ProviderModel?): ProviderModelGroups = ProviderModelGroups(
    models = models,
    tested = testedModelIds,
    preselectedId = preferredModel(models)?.id,
    chosenId = chosen?.id,
)

/**
 * How the list a reader chooses a model from is laid out.
 *
 * An account lists every model it may use, and for OpenAI that is dozens. The
 * list filled the page and read as the whole of it: testers ticked a model
 * and left, never reaching the button below that connects. So the models the
 * app was tested with are the list, and the rest are one row, "Other models",
 * that opens.
 *
 * A value rather than a screen's `filter`, because the three rules below are
 * each a way for a reader to lose sight of their own choice.
 */
data class ProviderModelGroups(
    /**
     * The rows always in view: the tested models in the catalogue's order,
     * the preselected one leading. Every model, when none is a tested one.
     */
    val shown: List<ProviderModel>,
    /**
     * The rows under "Other models", in the catalogue's order. Empty when
     * there is nothing to fold, and then the row is not drawn.
     */
    val others: List<ProviderModel>,
    /**
     * Whether "Other models" opens already unfolded: only when the ticked
     * model is inside it, which a closed row would hide.
     */
    val othersStartOpen: Boolean,
) {
    /**
     * Whether this model is one of the folded ones, for the closed row to
     * name it: a reader who folds the list over their choice still sees it.
     */
    fun isAmongOthers(model: ProviderModel?): Boolean = model != null && others.any { it.id == model.id }

    companion object {
        /**
         * @param models what the account lists, in the catalogue's order.
         * @param tested the ids the provider study ran ([ProviderKind.testedModelIds]).
         * @param preselectedId the model a new connection starts on.
         * @param chosenId the model ticked as the page opens.
         */
        operator fun invoke(models: List<ProviderModel>, tested: Set<String>, preselectedId: String?, chosenId: String?): ProviderModelGroups {
            val shown = models.filter { it.id in tested }
            // An account with none of the tested models has no short list to
            // offer: everything it has, as before, and no row that opens.
            if (shown.isEmpty()) return ProviderModelGroups(shown = models, others = emptyList(), othersStartOpen = false)
            val index = shown.indexOfFirst { it.id == preselectedId }
            val others = models.filter { it.id !in tested }
            return ProviderModelGroups(
                shown = if (index > 0) listOf(shown[index]) + shown.subList(0, index) + shown.subList(index + 1, shown.size) else shown,
                others = others,
                othersStartOpen = others.any { it.id == chosenId },
            )
        }
    }
}

/**
 * How hard a reader's own server is asked to think: Chat Completions'
 * `reasoning_effort`, from Manage › Thinking. Swift's
 * `OpenAICompatibleThinking`.
 *
 * [SERVER_DEFAULT] sends no `reasoning_effort` at all, so the server uses its
 * own default; a server that refuses the field is asked again without it.
 */
enum class OpenAiCompatibleThinking(val rawValue: String) {
    SERVER_DEFAULT("default"),
    LOW("low"),
    MEDIUM("medium"),
    HIGH("high"),
    XHIGH("xhigh"),
    ;

    /** What is sent as `reasoning_effort`, or null to send nothing. */
    val wireValue: String? get() = if (this == SERVER_DEFAULT) null else rawValue

    companion object {
        /**
         * The level a stored name stands for. A name this build does not know
         * — a later build's — is the server's default rather than a failure,
         * so the registration it is stored with still reads (finding 14's
         * second half).
         */
        fun fromRawValue(raw: String?): OpenAiCompatibleThinking = entries.firstOrNull { it.rawValue == raw } ?: SERVER_DEFAULT
    }
}

/**
 * One model a reader's key can use, as the provider listed it.
 *
 * Stored with the key's registration (not the key itself — that is in the
 * Keystore-sealed file), so the app can say which model answered without
 * asking the provider again.
 */
@Serializable
data class ProviderModel(
    val id: String,
    /** What the provider calls it, or a readable form of the id. */
    val displayName: String,
    /** The whole window, as the provider reported it or as the app knows it. */
    val contextSize: Int,
    /** When the provider released it, in seconds since 1970, for newest-first ordering. */
    val created: Long? = null,
    /**
     * Whether the model takes an effort (Anthropic) or reasoning effort
     * (OpenAI) setting. Sending one to a model that does not is a 400.
     */
    val supportsEffort: Boolean = false,
    /**
     * Whether [contextSize] is the window the provider reported (always, for
     * Anthropic and OpenAI, and for servers such as vLLM, llama-server and
     * OpenRouter), rather than an assumed one for a server whose model list
     * says nothing of it. Absent in a registration saved before 1.12.0: true.
     */
    val hasReportedContextSize: Boolean = true,
)
