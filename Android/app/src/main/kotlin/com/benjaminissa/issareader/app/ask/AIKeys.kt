package com.benjaminissa.issareader.app.ask

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.ask.AskAnswerer
import com.benjaminissa.issareader.ask.AskAvailability
import com.benjaminissa.issareader.ask.OpenAiOAuth
import com.benjaminissa.issareader.ask.OpenAiOAuthSession
import com.benjaminissa.issareader.ask.ProviderKind
import com.benjaminissa.issareader.ask.ProviderModel
import com.benjaminissa.issareader.core.IssaJson
import com.benjaminissa.issareader.core.KeyValueStore
import com.benjaminissa.issareader.core.auth.TokenPersisting
import com.benjaminissa.issareader.core.diagnostics.IssaLog
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import java.util.UUID

/**
 * The reader's own AI keys: which providers they registered, with which model.
 *
 * Opt-in. Nothing here exists until a reader adds a key in Settings › Ask AI
 * and agrees to the screen that says what will be sent, and to whom.
 *
 * - **The key is sealed on this phone only**: a file in `noBackupFilesDir`,
 *   encrypted with an Android Keystore key under its own alias. It is never
 *   in a backup or a device transfer, never in the preferences, never logged.
 * - **The registration — provider, model, when — is in the preferences**,
 *   which do travel in a backup. So a provider counts as registered only while
 *   its key reads back: a backup restored to another phone brings the
 *   registration and not the key, and that phone has no key.
 * - **Removed only by the reader**, or with the app. Signing out of the server
 *   does not touch it: the key is the reader's account with the provider, not
 *   with the server.
 * - **A ChatGPT sign-in is kept as a key is.** OpenAI can be registered with a
 *   key or with a sign-in, never both: saving either removes the other. The
 *   session — its tokens, and the account's email address — is one sealed
 *   string beside the keys, under a name of its own. The preferences hold
 *   which of the two a registration is and nothing of the session: the email
 *   address is read from the sealed session when Settings shows it, because
 *   the preferences travel in a backup.
 * - **A session is revoked only when none is kept.** It is not known whether
 *   OpenAI's revocation ends the one token it is sent or everything the
 *   reader granted this client, so a session is never revoked while another
 *   sign-in for the provider is being kept: that could sign the reader out of
 *   the one they still have. Signing out revokes, and so does a key saved
 *   over a sign-in — here, where it happens ([revoker]). A sign-in saved over
 *   another does not, and a session that was never kept is revoked only when
 *   no sign-in is ([discardSession]).
 *
 * Main-thread only, and observable through Compose snapshot state.
 */
class AIKeys(
    private val keyStore: TokenPersisting,
    private val defaults: KeyValueStore,
    private val now: () -> Long = System::currentTimeMillis,
    /**
     * Tells OpenAI a ChatGPT session is over, without keeping the reader
     * waiting for the answer: the app's is [revoking]. A store built without
     * one — a test's — tells nobody.
     */
    private val revoker: (OpenAiOAuthSession) -> Unit = {},
) {
    /** How a registered provider is asked: with the reader's key, or through their ChatGPT plan. */
    enum class AuthMethod(val rawValue: String) {
        API_KEY("apiKey"),
        CHATGPT_SIGN_IN("chatGPTOAuth"),
        ;

        companion object {
            /** The method a stored name stands for. None is a registration from before there were two: a key. */
            fun fromRawValue(raw: String?): AuthMethod? = if (raw == null) API_KEY else entries.firstOrNull { it.rawValue == raw }
        }
    }

    /** One registered provider: the model chosen for it, when it was added, and how it is asked. */
    data class Registration(
        val kind: ProviderKind,
        val model: ProviderModel,
        val added: Long,
        val authMethod: AuthMethod = AuthMethod.API_KEY,
    ) {
        val isChatGptSignIn: Boolean get() = authMethod == AuthMethod.CHATGPT_SIGN_IN
    }

    /**
     * A registration as the preferences hold it: the provider and the method
     * by their names, as Swift's `Codable` writes them. No method is a
     * registration saved before sign-ins existed.
     */
    @Serializable
    private data class Stored(val kind: String, val model: ProviderModel, val added: Long, val authMethod: String? = null)

    /** Registered providers whose key or sign-in reads back, oldest first. */
    var registrations: List<Registration> by mutableStateOf(emptyList())
        private set

    /**
     * Providers registered here whose key or sign-in no longer reads back: the
     * Keystore lost the key it was sealed with, or a backup brought the
     * registration without it. Kept, never deleted; Settings asks for the key,
     * or the sign-in, again. Declared before `init`, which reads it.
     */
    var unreadable: List<ProviderKind> by mutableStateOf(emptyList())
        private set

    /**
     * Every registration in the preferences, readable key or not. What is
     * saved: a key that would not read back this once is not a registration
     * to forget for good.
     */
    private var stored: List<Registration> = load()

    init {
        refresh()
    }

    /**
     * Reads again which keys read back. Called when Ask or Settings opens, so
     * a key unreadable at launch counts once it can be read.
     *
     * A key that does not read back is left where it is, registration and
     * file: a Keystore fault that passes must not cost the reader their keys.
     */
    fun refresh() {
        val (readable, lost) = stored.partition(::hasCredential)
        if (readable != registrations) registrations = readable
        val lostKinds = lost.map { it.kind }
        if (lostKinds != unreadable) {
            unreadable = lostKinds
            for (kind in lostKinds) IssaLog.warning("ask key doesn't read back; asking for it again", mapOf("provider" to kind.rawValue))
        }
    }

    private fun hasCredential(registration: Registration): Boolean = when (registration.authMethod) {
        AuthMethod.API_KEY -> keyStore.read(registration.kind.rawValue) != null
        AuthMethod.CHATGPT_SIGN_IN -> readSession(registration.kind) != null
    }

    /** Whether the reader registered [kind] here with a key, and the key has to be entered again. */
    fun needsKeyAgain(kind: ProviderKind): Boolean = kind in unreadable && stored.none { it.kind == kind && it.isChatGptSignIn }

    /** Whether the reader signed in with ChatGPT here, and has to sign in again. */
    fun needsSignInAgain(kind: ProviderKind): Boolean = kind in unreadable && stored.any { it.kind == kind && it.isChatGptSignIn }

    /** The providers a question can be sent to, in the order they were added. */
    val registered: List<ProviderKind> get() = registrations.map { it.kind }

    val hasAny: Boolean get() = registrations.isNotEmpty()

    fun registration(kind: ProviderKind): Registration? = registrations.firstOrNull { it.kind == kind }

    /**
     * The model saved with [kind]'s account, whether or not its key or
     * sign-in still reads back: the one a reader entering it again chose.
     */
    fun storedModel(kind: ProviderKind): ProviderModel? = stored.firstOrNull { it.kind == kind }?.model

    /**
     * The key, read when a question is sent, and when Manage shows its first
     * and last few characters (`AskCoordinator.maskedKey`) — at no other time.
     * Null for a provider the reader signed in to.
     */
    fun key(kind: ProviderKind): String? {
        if (registration(kind)?.authMethod != AuthMethod.API_KEY) return null
        return keyStore.read(kind.rawValue)
    }

    /**
     * The sealed key for [kind] as stored, unsealed on the thread that calls
     * it, as the app's other token reads are, so it can be kept off the main
     * thread. For Manage's masked key alone, after the caller has checked on
     * the main thread that [kind] is registered with a key.
     */
    fun sealedKey(kind: ProviderKind): String? = keyStore.read(kind.rawValue)

    /**
     * The reader's ChatGPT sign-in as it was last saved. Null for a provider
     * registered with a key, or with nothing.
     *
     * Read when the one token provider for the sign-in is made
     * (`AskCoordinator`), which holds the session from then on: a refresh
     * token is spent by its use, so nothing else may refresh from this copy.
     */
    fun signInSession(kind: ProviderKind): OpenAiOAuthSession? {
        if (registration(kind)?.isChatGptSignIn != true) return null
        return readSession(kind)
    }

    /**
     * The address of the ChatGPT account signed in, for Settings to show.
     * Read from the sealed session and kept nowhere else.
     */
    fun accountEmail(kind: ProviderKind): String? = signInSession(kind)?.accountEmail?.takeIf { it.isNotEmpty() }

    private fun readSession(kind: ProviderKind): OpenAiOAuthSession? =
        keyStore.read(sessionAccount(kind))?.let(OpenAiOAuthSession::fromJson)

    /**
     * A stable name for this device (`urn:uuid:…`), which OpenAI is given with
     * every sign-in. Made once, the first time a reader signs in.
     */
    fun openAiHostId(): String {
        defaults.getString(OPENAI_HOST_ID_KEY)?.takeIf { it.isNotEmpty() }?.let { return it }
        return "urn:uuid:${UUID.randomUUID().toString().lowercase()}".also { defaults.putString(OPENAI_HOST_ID_KEY, it) }
    }

    /**
     * The client id OpenAI issued an earlier sign-in here, sent again with the
     * next. It outlives a sign-out: OpenAI asks for one client per account
     * and device, not one per sign-in.
     */
    fun openAiClientId(): String? = defaults.getString(OPENAI_CLIENT_ID_KEY)?.takeIf { it.isNotEmpty() }

    /** Forgets the client id, when OpenAI no longer knows it: the next sign-in registers afresh. */
    fun forgetOpenAiClientId() {
        defaults.putString(OPENAI_CLIENT_ID_KEY, null)
        defaults.remove(OPENAI_CLIENT_UNANSWERED_KEY)
    }

    /**
     * A sign-in that sent the saved client id ended with nothing coming back
     * from OpenAI: the reader cancelled, or the wait ran out.
     *
     * A client id OpenAI no longer knows is refused on OpenAI's own page,
     * which redirects nowhere, so the app is never told: all it sees is a
     * tab the reader closed. One such sign-in is a reader who changed their
     * mind. The second in a row forgets the id ([UNANSWERED_LIMIT]), so the
     * next attempt registers afresh instead of meeting the same page for ever.
     */
    fun signInWentUnanswered() {
        if (openAiClientId() == null) return
        val unanswered = defaults.getInt(OPENAI_CLIENT_UNANSWERED_KEY) + 1
        if (unanswered >= UNANSWERED_LIMIT) {
            IssaLog.info("ask sign-in client id forgotten after unanswered sign-ins")
            forgetOpenAiClientId()
        } else {
            defaults.putInt(OPENAI_CLIENT_UNANSWERED_KEY, unanswered)
        }
    }

    /** OpenAI answered a sign-in — with a code or with a refusal — so it knows the client id: the count starts again. */
    fun signInWasAnswered() {
        defaults.remove(OPENAI_CLIENT_UNANSWERED_KEY)
    }

    /**
     * Saves a key the reader has agreed to use, with the model they chose.
     * False when the key could not be stored, and nothing is registered then.
     *
     * A ChatGPT sign-in for the same provider goes, and is revoked.
     */
    fun register(kind: ProviderKind, key: String, model: ProviderModel): Boolean {
        val trimmed = key.trim()
        if (trimmed.isEmpty()) {
            IssaLog.error("ask key could not be saved", mapOf("provider" to kind.rawValue))
            return false
        }
        val displaced = readSession(kind)
        if (!keyStore.write(trimmed, kind.rawValue)) {
            IssaLog.error("ask key could not be saved", mapOf("provider" to kind.rawValue))
            return false
        }
        keyStore.delete(sessionAccount(kind))
        displaced?.let(revoker)
        replace(Registration(kind, model, addedFirst(kind), AuthMethod.API_KEY))
        IssaLog.info("ask key registered", mapOf("provider" to kind.rawValue, "model" to model.id))
        return true
    }

    /**
     * Saves a ChatGPT sign-in the reader has agreed to use, with the model
     * they chose. False when it could not be stored, and nothing is
     * registered then — whatever was registered before stays as it was.
     *
     * A key for the same provider goes, and so does an earlier sign-in —
     * which is **not** revoked. Revoking it might end the session being saved
     * in its place, if OpenAI revokes by what the reader granted and not by
     * token; until that is known, an old session replaced by a new one is
     * left to expire.
     */
    fun registerSignIn(kind: ProviderKind, session: OpenAiOAuthSession, model: ProviderModel): Boolean {
        if (kind != ProviderKind.OPENAI) {
            IssaLog.error("ask sign-in could not be saved", mapOf("provider" to kind.rawValue))
            return false
        }
        if (!keyStore.write(session.toJson(), sessionAccount(kind))) {
            IssaLog.error("ask sign-in could not be saved", mapOf("provider" to kind.rawValue))
            return false
        }
        keyStore.delete(kind.rawValue)
        if (session.clientId.isNotEmpty() && session.clientId != OpenAiOAuth.DYNAMIC_CLIENT_ID) {
            defaults.putString(OPENAI_CLIENT_ID_KEY, session.clientId)
            defaults.remove(OPENAI_CLIENT_UNANSWERED_KEY)
        }
        replace(Registration(kind, model, addedFirst(kind), AuthMethod.CHATGPT_SIGN_IN))
        IssaLog.info("ask sign-in registered", mapOf("provider" to kind.rawValue, "model" to model.id))
        return true
    }

    /**
     * Lets go of a session this store does not hold: one the reader signed in
     * for and did not agree to keep, or one renewed after it was displaced
     * from here.
     *
     * Revoked only when no sign-in for [kind] is being kept — readable just
     * now or not. While one is, the session is only dropped: revoking it
     * might end the one kept, and a reader who backed out of reconnecting
     * must not find themselves signed out. Whether one was revoked.
     */
    fun discardSession(kind: ProviderKind, session: OpenAiOAuthSession): Boolean {
        if (keepsSignIn(kind)) return false
        revoker(session)
        return true
    }

    /** Whether a ChatGPT sign-in is registered for [kind], whether or not its sealed session reads back just now. */
    private fun keepsSignIn(kind: ProviderKind): Boolean = stored.any { it.kind == kind && it.isChatGptSignIn }

    /**
     * Saves a sign-in's renewed tokens. False when they could not be stored,
     * or when [kind] is no longer signed in — the reader signed out while the
     * renewal was in flight, and nothing is written back.
     *
     * Whether the session sealed before reads back is not asked: a Keystore
     * fault that keeps the old one from being read is no reason to throw the
     * new one away, and the write is tried all the same.
     */
    fun updateSignIn(kind: ProviderKind, session: OpenAiOAuthSession): Boolean {
        if (!keepsSignIn(kind)) return false
        return keyStore.write(session.toJson(), sessionAccount(kind))
    }

    private fun addedFirst(kind: ProviderKind): Long = stored.firstOrNull { it.kind == kind }?.added ?: now()

    private fun replace(registration: Registration) {
        stored = (stored.filter { it.kind != registration.kind } + registration).sortedBy { it.added }
        save()
        refresh()
    }

    /** Another model for a key or a sign-in already registered. */
    fun choose(model: ProviderModel, kind: ProviderKind) {
        if (stored.none { it.kind == kind }) return
        stored = stored.map { if (it.kind == kind) it.copy(model = model) else it }
        save()
        refresh()
        IssaLog.info("ask key model changed", mapOf("provider" to kind.rawValue, "model" to model.id))
    }

    /**
     * Deletes the key, or the sign-in — which is revoked — and forgets the
     * registration. The client id OpenAI issued stays ([openAiClientId]).
     */
    fun remove(kind: ProviderKind) {
        val displaced = readSession(kind)
        keyStore.delete(kind.rawValue)
        keyStore.delete(sessionAccount(kind))
        displaced?.let(revoker)
        stored = stored.filter { it.kind != kind }
        save()
        refresh()
        IssaLog.info("ask key removed", mapOf("provider" to kind.rawValue))
    }

    private fun load(): List<Registration> {
        val text = defaults.getString(REGISTRATIONS_KEY) ?: return emptyList()
        val decoded = runCatching { IssaJson.decodeFromString(ListSerializer(Stored.serializer()), text) }.getOrNull()
            ?: return emptyList()
        return decoded.mapNotNull { entry ->
            val kind = ProviderKind.fromRawValue(entry.kind) ?: return@mapNotNull null
            val method = AuthMethod.fromRawValue(entry.authMethod) ?: return@mapNotNull null
            Registration(kind, entry.model, entry.added, method)
        }.sortedBy { it.added }
    }

    private fun save() {
        val entries = stored.map { Stored(it.kind.rawValue, it.model, it.added, it.authMethod.rawValue) }
        defaults.putString(REGISTRATIONS_KEY, IssaJson.encodeToString(ListSerializer(Stored.serializer()), entries))
    }

    companion object {
        /** Where the registrations are kept: the backed-up preferences, never the keys. */
        const val REGISTRATIONS_KEY = "issa.ask.providerKeys"

        /** Where this device's name for OpenAI's sign-in is kept, beside the registrations. */
        const val OPENAI_HOST_ID_KEY = "issa.ask.openaiHostID"

        /** Where the client id OpenAI issued is kept, beside the registrations. */
        const val OPENAI_CLIENT_ID_KEY = "issa.ask.openaiClientID"

        /** Where the count of sign-ins in a row that sent the client id and heard nothing back is kept, beside it. */
        const val OPENAI_CLIENT_UNANSWERED_KEY = "issa.ask.openaiClientIDUnanswered"

        /** How many unanswered sign-ins in a row it takes to give a client id up. */
        const val UNANSWERED_LIMIT = 2

        /** The name a provider's sign-in is sealed under, apart from its key's. */
        fun sessionAccount(kind: ProviderKind): String = "${kind.rawValue}.oauth"

        /**
         * The app's [revoker]: asks OpenAI on [scope] and does not wait.
         * Best effort — the session is gone from this device whatever OpenAI
         * answers — and nothing of it is logged but that it could not be asked.
         *
         * @param revoke a test's to replace, with a local server.
         */
        fun revoking(
            scope: CoroutineScope,
            revoke: suspend (OpenAiOAuthSession) -> Unit = { session -> OpenAiOAuth.revoke(session) },
        ): (OpenAiOAuthSession) -> Unit = { session ->
            scope.launch {
                try {
                    revoke(session)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (error: Exception) {
                    IssaLog.info("ask sign-in not revoked", mapOf("kind" to error.javaClass.simpleName))
                }
            }
        }

        /** The Keystore alias the keys are sealed under, apart from the sign-in token's. */
        const val KEYSTORE_ALIAS = "issa.askkeys"

        /** The folder in `noBackupFilesDir` the sealed keys are written to. */
        const val DIRECTORY = "AskKeys"
    }
}

/**
 * A key store that holds nothing and keeps nothing: what a coordinator built
 * for a test gets unless the test hands it keys of its own.
 */
object NoKeys : TokenPersisting {
    override fun read(account: String): String? = null

    override fun write(token: String, account: String): Boolean = false

    override fun delete(account: String): Boolean = true
}

/**
 * Which places a question can go, and where a new one starts.
 *
 * Several places can be on at once and one of them is the default:
 *
 * - **This phone** wherever it could ever answer — ready, downloading, or not
 *   asked yet. It has no switch: it is what the default falls back to.
 * - **The reader's own providers** that are connected and not switched off.
 *
 * There are no Apple's servers here, so Swift's second place is not.
 *
 * The default is the place the reader chose, while it is on; otherwise the
 * phone where it can answer, and on a phone that can **never** run Gemini
 * Nano the provider the reader added first, because there it is the only
 * thing that can — the one builds up to 1.9.0 (13) started on, so nobody is
 * moved to another bill by the lists' order. A phone whose Gemini Nano is
 * merely still downloading keeps the phone as its default: a question goes
 * elsewhere only because the reader chose it, and the sheet says why the
 * phone cannot answer yet rather than quietly sending it on.
 */
object AskDefaults {
    /**
     * The order the reader's own providers are listed in, everywhere a list
     * shows them: OpenAI, which can be reached with a ChatGPT plan, first.
     */
    val providerOrder: List<ProviderKind> = listOf(ProviderKind.OPENAI, ProviderKind.ANTHROPIC)

    /** How a place is written in [PlaybackSettings.askDefaultAnswerer]. */
    fun settingsValue(answerer: AskAnswerer): String = when (answerer) {
        AskAnswerer.DEVICE -> "device"
        AskAnswerer.ANTHROPIC -> ProviderKind.ANTHROPIC.rawValue
        AskAnswerer.OPENAI -> ProviderKind.OPENAI.rawValue
    }

    /** The place a stored value names, if it names one. */
    fun answerer(settingsValue: String?): AskAnswerer? = when (settingsValue) {
        null -> null
        "device" -> AskAnswerer.DEVICE
        else -> ProviderKind.fromRawValue(settingsValue)?.let(AskAnswerer::of)
    }

    /**
     * Every place a question can go from here, in the order lists show them:
     * the phone, then the reader's providers.
     *
     * @param deviceSupported whether this phone can run Gemini Nano at all —
     *   ready, downloading, or not asked yet.
     */
    fun offered(registered: List<ProviderKind>, providersOff: List<String>, deviceSupported: Boolean): List<AskAnswerer> {
        val places = mutableListOf<AskAnswerer>()
        if (deviceSupported) places += AskAnswerer.DEVICE
        for (kind in providerOrder) if (kind in registered && kind.rawValue !in providersOff) places += AskAnswerer.of(kind)
        return places
    }

    fun offered(settings: PlaybackSettings, registered: List<ProviderKind>, deviceSupported: Boolean): List<AskAnswerer> =
        offered(registered, settings.askProvidersOff, deviceSupported)

    /**
     * Where a new question starts: the reader's choice while it is on;
     * otherwise the phone, where it is offered; otherwise the provider the
     * reader added first of those that are on. Null when nothing is offered —
     * a phone that cannot run Gemini Nano, with no provider on.
     *
     * @param registered the reader's providers in the order they were added
     *   (`AIKeys.registered`), not the order lists show them in.
     */
    fun defaultAnswerer(stored: String?, offered: List<AskAnswerer>, registered: List<ProviderKind>): AskAnswerer? {
        val chosen = answerer(stored)
        if (chosen != null && chosen in offered) return chosen
        if (AskAnswerer.DEVICE in offered) return AskAnswerer.DEVICE
        return registered.map(AskAnswerer::of).firstOrNull { it in offered }
    }

    /**
     * The places as the Default picker and the Ask sheet's menu list them:
     * the default first, then the rest in their usual order.
     */
    fun defaultFirst(offered: List<AskAnswerer>, default: AskAnswerer?): List<AskAnswerer> {
        if (default == null || default !in offered) return offered
        return listOf(default) + offered.filter { it != default }
    }

    /**
     * The reader's providers that are connected but switched off, in their
     * usual order: the Default picker's "Off" section.
     */
    fun switchedOff(registered: List<ProviderKind>, providersOff: List<String>): List<ProviderKind> =
        providerOrder.filter { it in registered && it.rawValue in providersOff }

    /**
     * Whether any of the reader's providers is connected and on: what brings
     * Ask to a phone that cannot run Gemini Nano.
     */
    fun hasProviderOn(registered: List<ProviderKind>, providersOff: List<String>): Boolean =
        registered.any { it.rawValue !in providersOff }

    /** Makes a place the default. */
    fun setDefault(answerer: AskAnswerer, settings: PlaybackSettings) {
        settings.askDefaultAnswerer = settingsValue(answerer)
    }

    /**
     * Switches one of the reader's providers on or off. Off, it stays
     * connected and is only left out of the places a question can go; if it
     * was the default, the default falls back to the next place on the list
     * until it is on again.
     */
    fun setProvider(kind: ProviderKind, on: Boolean, settings: PlaybackSettings) {
        val off = settings.askProvidersOff.filter { it != kind.rawValue } + if (on) emptyList() else listOf(kind.rawValue)
        if (off != settings.askProvidersOff) settings.askProvidersOff = off
    }

    /** A provider has just been connected: it is on, and the default if the reader asked for that. */
    fun providerConnected(kind: ProviderKind, makeDefault: Boolean, settings: PlaybackSettings) {
        setProvider(kind, on = true, settings = settings)
        if (makeDefault) setDefault(AskAnswerer.of(kind), settings)
    }

    /**
     * A provider's key or sign-in has been replaced — a new key, a key
     * entered again, a key in place of a sign-in. Its switch is the reader's
     * and is left as it was; it is made the default, or stops being it, as
     * the reader said. Null leaves the default alone.
     */
    fun providerReplaced(kind: ProviderKind, makeDefault: Boolean?, settings: PlaybackSettings) {
        when (makeDefault) {
            null -> Unit
            true -> setDefault(AskAnswerer.of(kind), settings)
            false -> if (settings.askDefaultAnswerer == kind.rawValue) settings.askDefaultAnswerer = null
        }
    }

    /**
     * A provider's key or sign-in has gone: it is no longer anyone's default,
     * and nothing is remembered about its switch.
     */
    fun providerRemoved(kind: ProviderKind, settings: PlaybackSettings) {
        if (settings.askDefaultAnswerer == kind.rawValue) settings.askDefaultAnswerer = null
        val off = settings.askProvidersOff.filter { it != kind.rawValue }
        if (off != settings.askProvidersOff) settings.askProvidersOff = off
    }

    /**
     * Whether ML Kit's answer is a phone that could answer at all. Not yet
     * asked counts as one: the switch is what asks.
     */
    fun supported(availability: AskAvailability?): Boolean = when (availability) {
        null, AskAvailability.AVAILABLE, AskAvailability.MODEL_DOWNLOADING, AskAvailability.MODEL_DOWNLOADABLE,
        AskAvailability.NEEDS_SYSTEM_UPDATE,
        -> true
        AskAvailability.UNSUPPORTED_DEVICE, AskAvailability.APPLE_INTELLIGENCE_OFF,
        AskAvailability.UNSUPPORTED_ON_THIS_PLATFORM,
        -> false
    }

    /**
     * A place as the Default picker and the Ask sheet's menu list it: "This
     * phone", or a provider with its model, "OpenAI · GPT-6.2 Sol".
     */
    fun choiceTitle(answerer: AskAnswerer, model: String? = null, noun: String = AskDevice.noun): String = when (answerer) {
        AskAnswerer.DEVICE -> "This $noun"
        AskAnswerer.ANTHROPIC, AskAnswerer.OPENAI -> model?.let { "${answerer.placeName} · $it" } ?: answerer.placeName
    }
}
