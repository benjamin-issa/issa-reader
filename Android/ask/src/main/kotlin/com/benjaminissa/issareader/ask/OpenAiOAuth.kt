package com.benjaminissa.issareader.ask

import com.benjaminissa.issareader.core.IssaJson
import com.benjaminissa.issareader.core.SwiftDateSerializer
import com.benjaminissa.issareader.core.diagnostics.IssaLog
import com.benjaminissa.issareader.core.model.removingPercentEncoding
import com.benjaminissa.issareader.core.swiftNow
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.security.MessageDigest
import java.security.SecureRandom
import java.time.Duration
import java.time.Instant
import java.util.Base64
import java.util.concurrent.TimeUnit

/**
 * A reader's Sign in with ChatGPT session, kept on this device only: the app
 * seals it, as one JSON string ([toJson]), beside the reader's own keys.
 *
 * The JSON has the shape Swift's encoder gives the same type — the same names,
 * the expiry as a Swift date, an absent value left out.
 */
@Serializable
data class OpenAiOAuthSession(
    val accessToken: String,
    val refreshToken: String?,
    @Serializable(with = SwiftDateSerializer::class) val expiresAt: Instant,
    /**
     * OpenAI's dynamically issued client id (`oaiapp_…`), returned by the
     * first-time `dynamic_agent_client` sign-in and reused on every refresh
     * and re-authorisation.
     */
    @SerialName("clientID") val clientId: String,
    /** A stable identifier for this device (`urn:uuid:…`), sent as `ext_agent_host_id`. */
    @SerialName("hostID") val hostId: String,
    /**
     * The `email` claim of the OIDC `id_token`, for Settings to say which
     * ChatGPT account is linked. Shown, and used for nothing else.
     */
    val accountEmail: String? = null,
) {
    /**
     * Whether the access token has expired, or is close enough to expiry that
     * a request should refresh first.
     *
     * @param leeway in seconds.
     */
    fun isExpiringSoon(now: Instant = Instant.now(), leeway: Double = 120.0): Boolean =
        Duration.between(now, expiresAt).toMillis() / 1000.0 <= leeway

    /** The session as the one string the app stores. */
    fun toJson(): String = IssaJson.encodeToString(serializer(), this)

    /** Every field but the expiry is a secret or names the reader, so none of them is ever printed. */
    override fun toString(): String = "OpenAiOAuthSession(expiresAt=$expiresAt)"

    companion object {
        /** The session a stored string holds, or null for one that cannot be read: the reader signs in again. */
        fun fromJson(json: String): OpenAiOAuthSession? = runCatching { IssaJson.decodeFromString(serializer(), json) }.getOrNull()
    }
}

/**
 * Sign in with ChatGPT: OAuth 2.0 with PKCE and user-mediated dynamic client
 * registration, so a reader can ask through their ChatGPT plan at
 * `https://api.openai.com/v1/responses` without making an API key.
 *
 * Only the protocol is here. The browser, the loopback listener the redirect
 * lands on and the sealed storage are the app's.
 *
 * Nothing in this file logs a token, a code, a verifier, an email address or a
 * callback URL — only a status.
 */
object OpenAiOAuth {
    val authorizeEndpoint: HttpUrl = "https://auth.openai.com/api/accounts/authorize".toHttpUrl()
    val tokenEndpoint: HttpUrl = "https://auth.openai.com/api/accounts/oauth/token".toHttpUrl()
    val revocationEndpoint: HttpUrl = "https://auth.openai.com/api/accounts/oauth/revoke".toHttpUrl()

    const val DYNAMIC_CLIENT_ID = "dynamic_agent_client"
    const val CALLBACK_PATH = "/auth/callback"
    const val SCOPES = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"
    const val RESOURCE = "https://api.openai.com/v1"
    const val DEFAULT_AGENT_NAME = "Issa Reader"

    /** How long the token endpoint may take to answer an exchange or a refresh. */
    private const val TOKEN_TIMEOUT_SECONDS = 30L

    /** How long a revocation may take: the reader is signing out and is not kept waiting for it. */
    private const val REVOCATION_TIMEOUT_SECONDS = 15L

    /** The lifetime assumed for a token whose response does not say, in seconds. */
    private const val DEFAULT_LIFETIME_SECONDS = 3600.0

    /** The shortest lifetime believed, so a response claiming less cannot make every request refresh first. */
    private const val MINIMUM_LIFETIME_SECONDS = 60.0

    /** The longest lifetime believed: an `Instant` cannot hold everything a JSON number can say. */
    private const val MAXIMUM_LIFETIME_SECONDS = 10.0 * 365 * 24 * 3600

    private val FORM = "application/x-www-form-urlencoded".toMediaType()

    class Pkce(val verifier: String, val challenge: String) {
        override fun equals(other: Any?): Boolean = other is Pkce && other.verifier == verifier && other.challenge == challenge

        override fun hashCode(): Int = 31 * verifier.hashCode() + challenge.hashCode()

        /** The verifier is the secret half, so neither half is printed. */
        override fun toString(): String = "Pkce"

        companion object {
            fun generate(): Pkce {
                val verifier = randomBase64Url(byteCount = 48)
                return Pkce(verifier, challenge(verifier))
            }

            /** RFC 7636's S256: the SHA-256 of the verifier's ASCII, base64url without padding. */
            fun challenge(verifier: String): String =
                base64UrlEncode(MessageDigest.getInstance("SHA-256").digest(verifier.toByteArray(Charsets.UTF_8)))
        }
    }

    /**
     * One attempt to sign in: the page to open, and what the answer to it must
     * be checked against ([parseCallback]) and traded with ([exchangeCode]).
     */
    class AuthorizationRequest private constructor(
        /** The page to open in the reader's browser. */
        val url: HttpUrl,
        val redirectUri: String,
        val state: String,
        val nonce: String,
        val pkce: Pkce,
        val hostId: String,
        val existingClientId: String?,
    ) {
        override fun equals(other: Any?): Boolean = other is AuthorizationRequest &&
            other.url == url && other.redirectUri == redirectUri && other.state == state && other.nonce == nonce &&
            other.pkce == pkce && other.hostId == hostId && other.existingClientId == existingClientId

        override fun hashCode(): Int = url.hashCode()

        /** The URL carries the state and the challenge, so it is not printed. */
        override fun toString(): String = "AuthorizationRequest"

        companion object {
            /**
             * @param port the loopback port the app is listening on, for the redirect.
             * @param existingClientId the client id an earlier sign-in on this
             *   device was issued, or null for a first sign-in.
             */
            fun make(
                port: Int,
                hostId: String,
                existingClientId: String? = null,
                agentName: String = DEFAULT_AGENT_NAME,
                pkce: Pkce = Pkce.generate(),
                state: String? = null,
                nonce: String? = null,
                authorizeEndpoint: HttpUrl = OpenAiOAuth.authorizeEndpoint,
            ): AuthorizationRequest {
                val stateValue = state ?: randomBase64Url(byteCount = 24)
                val nonceValue = nonce ?: randomBase64Url(byteCount = 24)
                val redirectUri = "http://127.0.0.1:$port$CALLBACK_PATH"
                val known = existingClientId?.takeIf { it.isNotEmpty() }
                val clientId = known ?: DYNAMIC_CLIENT_ID

                val url = authorizeEndpoint.newBuilder().apply {
                    addQueryParameter("client_id", clientId)
                    addQueryParameter("response_type", "code")
                    addQueryParameter("redirect_uri", redirectUri)
                    addQueryParameter("scope", SCOPES)
                    addQueryParameter("resource", RESOURCE)
                    addQueryParameter("code_challenge", pkce.challenge)
                    addQueryParameter("code_challenge_method", "S256")
                    addQueryParameter("state", stateValue)
                    addQueryParameter("nonce", nonceValue)
                    addQueryParameter("ext_agent_host_id", hostId)
                    // OpenAI's dynamic registration takes `agent_name_hint` only
                    // on first-time registration and expects it left out on
                    // re-authorisation.
                    if (clientId == DYNAMIC_CLIENT_ID) addQueryParameter("agent_name_hint", agentName)
                }.build()

                return AuthorizationRequest(url, redirectUri, stateValue, nonceValue, pkce, hostId, known)
            }
        }
    }

    class CallbackResult(val code: String, val clientId: String) {
        override fun equals(other: Any?): Boolean = other is CallbackResult && other.code == code && other.clientId == clientId

        override fun hashCode(): Int = 31 * code.hashCode() + clientId.hashCode()

        /** The code is as good as a token until it is spent, so it is not printed. */
        override fun toString(): String = "CallbackResult"
    }

    /** Why a sign-in did not finish, and what to tell the reader. */
    sealed class Failure(name: String) : Exception(name) {
        data object Cancelled : Failure("cancelled")
        data object StateMismatch : Failure("state mismatch")
        data class ProviderError(val code: String, val description: String?) : Failure("provider error") {
            override val needsNewClient: Boolean get() = code in UNKNOWN_CLIENT_CODES
        }
        data object MissingCode : Failure("missing code")
        data object MissingClientId : Failure("missing client id")

        /** @param clientUnknown whether the token endpoint said it does not know the client id sent. */
        data class TokenExchangeFailed(val status: Int, val clientUnknown: Boolean = false) : Failure("token exchange failed") {
            override val needsNewClient: Boolean get() = clientUnknown
        }

        /** @param clientUnknown whether the token endpoint said it does not know the client id sent. */
        data class RefreshFailed(val status: Int, val clientUnknown: Boolean = false) : Failure("refresh failed") {
            override val needsNewClient: Boolean get() = clientUnknown
        }
        data object Unreachable : Failure("unreachable")
        data object CouldNotStartListener : Failure("could not start listener")
        data class CouldNotOpenBrowser(val reason: String) : Failure("could not open browser")

        /**
         * Whether OpenAI no longer knows the client id this device was issued
         * (`invalid_client`, `unauthorized_client`) — at the sign-in page, as
         * the code was traded, or at a refresh. The app forgets the id, so the
         * next sign-in registers afresh.
         */
        open val needsNewClient: Boolean get() = false

        val userMessage: String
            get() = when (this) {
                Cancelled -> "Sign-in was cancelled."
                StateMismatch -> "Couldn't verify the ChatGPT sign-in response. Try again."
                // The code and the description arrive in a redirect, which
                // anything able to open a URL can write. The description is
                // free text, so it is never shown; the code is shown only
                // when it has the shape of one.
                is ProviderError -> when {
                    code == "access_denied" -> "ChatGPT sign-in wasn't approved."
                    needsNewClient -> "ChatGPT sign-in needs to be set up again. Try signing in once more."
                    SHOWABLE_CODE.matches(code) -> "ChatGPT sign-in failed ($code). Try again."
                    else -> "ChatGPT sign-in failed. Try again."
                }
                MissingCode, MissingClientId -> "ChatGPT didn't finish signing in. Try again."
                is TokenExchangeFailed ->
                    if (clientUnknown) {
                        "ChatGPT sign-in needs to be set up again. Try signing in once more."
                    } else {
                        "ChatGPT signed you in but wouldn't finish ($status). Try again."
                    }
                is RefreshFailed -> "Your ChatGPT sign-in expired. Sign in again in Settings › Advanced."
                Unreachable -> "Couldn't reach ChatGPT. Check your connection and try again."
                CouldNotStartListener -> "Couldn't start the local sign-in callback on this device. Try again or use an API key."
                is CouldNotOpenBrowser -> reason
            }

        private companion object {
            /** An OAuth error code as RFC 6749 names them: a short lower-case token. */
            val SHOWABLE_CODE = Regex("[a-z0-9_]{1,40}")
        }
    }

    /**
     * Checks the redirect `auth.openai.com` sent the browser back with.
     *
     * @param url the whole callback URL, or only its path and query as the
     *   loopback listener read them from the request line.
     * @throws Failure
     */
    fun parseCallback(url: String, expectedState: String, existingClientId: String? = null): CallbackResult {
        // The first of a repeated name counts, and a name with no `=`, or one
        // that is not percent-encoded properly, is not an item at all. A `+`
        // is left a `+`: only `error_description`, which arrives form-encoded,
        // has its pluses read as spaces.
        val query = HashMap<String, String>()
        val encoded = url.substringBefore('#').substringAfter('?', missingDelimiterValue = "")
        for (item in encoded.split('&')) {
            val equals = item.indexOf('=')
            if (equals < 0) continue
            val name = item.substring(0, equals).removingPercentEncoding() ?: continue
            val value = item.substring(equals + 1).removingPercentEncoding() ?: continue
            query.putIfAbsent(name, value)
        }
        val errorCode = query["error"]
        if (!errorCode.isNullOrEmpty()) {
            throw Failure.ProviderError(errorCode, query["error_description"]?.replace("+", " "))
        }
        if (query["state"] != expectedState) throw Failure.StateMismatch
        val code = query["code"]?.takeIf { it.isNotEmpty() } ?: throw Failure.MissingCode
        val clientId = query["client_id"]?.takeIf { it.isNotEmpty() }
            ?: existingClientId?.takeIf { it.isNotEmpty() }
            ?: throw Failure.MissingClientId
        return CallbackResult(code, clientId)
    }

    /**
     * Trades an authorization code and its PKCE verifier for the access and
     * refresh tokens.
     *
     * @param client and [tokenEndpoint] are a test's to replace, with a local server.
     * @throws Failure
     */
    suspend fun exchangeCode(
        callback: CallbackResult,
        request: AuthorizationRequest,
        client: OkHttpClient = ProviderHttp.client,
        tokenEndpoint: HttpUrl = OpenAiOAuth.tokenEndpoint,
        now: Instant = swiftNow(),
    ): OpenAiOAuthSession {
        val fields = listOf(
            "grant_type" to "authorization_code",
            "client_id" to callback.clientId,
            "code" to callback.code,
            "redirect_uri" to request.redirectUri,
            "code_verifier" to request.pkce.verifier,
            "resource" to RESOURCE,
        )
        val (status, body) = post(client, tokenEndpoint, fields, TOKEN_TIMEOUT_SECONDS, acceptsJson = true) ?: throw Failure.Unreachable
        if (status !in 200..299) {
            IssaLog.info("openai oauth code exchange failed", mapOf("status" to status.toString()))
            throw Failure.TokenExchangeFailed(status, clientUnknown = saysClientUnknown(status, body))
        }
        val tokens = TokenResponse.parse(body) ?: throw Failure.TokenExchangeFailed(status)
        return OpenAiOAuthSession(
            accessToken = tokens.accessToken,
            refreshToken = tokens.refreshToken,
            expiresAt = expiry(now, tokens.expiresIn),
            clientId = tokens.clientId ?: callback.clientId,
            hostId = request.hostId,
            accountEmail = tokens.email,
        )
    }

    /**
     * Renews an access token with the stored refresh token. A response that
     * rotates the refresh token replaces it; one that returns none, or no
     * `id_token`, keeps what [current] had.
     *
     * Called through [OpenAiTokenProvider], never directly while a provider
     * for the same session is alive: a refresh token is spent by its use.
     *
     * @throws Failure
     */
    suspend fun refresh(
        current: OpenAiOAuthSession,
        client: OkHttpClient = ProviderHttp.client,
        tokenEndpoint: HttpUrl = OpenAiOAuth.tokenEndpoint,
        now: Instant = swiftNow(),
    ): OpenAiOAuthSession {
        val refreshToken = current.refreshToken?.takeIf { it.isNotEmpty() } ?: throw Failure.RefreshFailed(401)
        val fields = listOf(
            "grant_type" to "refresh_token",
            "client_id" to current.clientId,
            "refresh_token" to refreshToken,
            "resource" to RESOURCE,
        )
        val (status, body) = post(client, tokenEndpoint, fields, TOKEN_TIMEOUT_SECONDS, acceptsJson = true) ?: throw Failure.Unreachable
        if (status !in 200..299) {
            IssaLog.info("openai oauth refresh failed", mapOf("status" to status.toString()))
            throw Failure.RefreshFailed(status, clientUnknown = saysClientUnknown(status, body))
        }
        val tokens = TokenResponse.parse(body) ?: throw Failure.RefreshFailed(status)
        return OpenAiOAuthSession(
            accessToken = tokens.accessToken,
            refreshToken = tokens.refreshToken ?: current.refreshToken,
            expiresAt = expiry(now, tokens.expiresIn),
            clientId = current.clientId,
            hostId = current.hostId,
            accountEmail = tokens.email ?: current.accountEmail,
        )
    }

    /**
     * Asks OpenAI to revoke the session when the reader disconnects ChatGPT.
     * Best effort: the reader is signed out here whatever the answer, so the
     * answer is not read.
     */
    suspend fun revoke(
        current: OpenAiOAuthSession,
        client: OkHttpClient = ProviderHttp.client,
        revocationEndpoint: HttpUrl = OpenAiOAuth.revocationEndpoint,
    ) {
        val token = current.refreshToken?.takeIf { it.isNotEmpty() } ?: current.accessToken
        if (token.isEmpty()) return
        post(
            client, revocationEndpoint, listOf("client_id" to current.clientId, "token" to token),
            REVOCATION_TIMEOUT_SECONDS, acceptsJson = false,
        )
    }

    // Helpers

    /**
     * Posts a form, answering the status and the body, or null when the
     * endpoint could not be reached. The body of an error is read only where
     * JSON was asked for — the token endpoint, whose error names why — and
     * only for [saysClientUnknown] to look at: it is never shown or logged.
     *
     * No redirect is followed, whatever [client] would do: a 307 would carry
     * the form — a code and its verifier, or a refresh token — to wherever it
     * pointed.
     */
    private suspend fun post(
        client: OkHttpClient,
        url: HttpUrl,
        fields: List<Pair<String, String>>,
        timeoutSeconds: Long,
        acceptsJson: Boolean,
    ): Pair<Int, String>? {
        val quick = client.newBuilder()
            .callTimeout(timeoutSeconds, TimeUnit.SECONDS)
            .followRedirects(false)
            .followSslRedirects(false)
            .build()
        // As bytes, so the content type goes out as written, with no charset appended.
        val request = Request.Builder().url(url)
            .post(formEncode(fields).toByteArray(Charsets.UTF_8).toRequestBody(FORM))
            .apply { if (acceptsJson) header("Accept", "application/json") }
            .build()
        return try {
            ProviderHttp.exchange(quick, request) { response ->
                response.code to when {
                    response.isSuccessful -> response.body.string()
                    acceptsJson -> ProviderHttp.errorBody(response)
                    else -> ""
                }
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            // A failure that is the reader's Cancel arriving is a cancellation.
            currentCoroutineContext().ensureActive()
            null
        }
    }

    /** The error codes that mean OpenAI does not know the client id it was sent. */
    private val UNKNOWN_CLIENT_CODES = setOf("invalid_client", "unauthorized_client")

    /**
     * Whether a token endpoint's error says the client id is not one it knows:
     * RFC 6749's `{"error":"invalid_client"}`, or the same code inside an
     * `error` object. Nothing else of the body is used.
     */
    internal fun saysClientUnknown(status: Int, body: String): Boolean {
        // A refusal's word only: a server in trouble says nothing about the client.
        if (status !in 400..499) return false
        val listing = runCatching { IssaJson.parseToJsonElement(body) as? JsonObject }.getOrNull() ?: return false
        val code = listing.string("error") ?: (listing["error"] as? JsonObject)?.string("code")
        return code in UNKNOWN_CLIENT_CODES
    }

    /** What the token endpoint answers an exchange or a refresh with. */
    private class TokenResponse(
        val accessToken: String,
        val refreshToken: String?,
        val expiresIn: Double,
        val clientId: String?,
        val email: String?,
    ) {
        companion object {
            /** Null for a body that is not JSON or carries no access token. */
            fun parse(body: String): TokenResponse? {
                val listing = runCatching { IssaJson.parseToJsonElement(body) as? JsonObject }.getOrNull() ?: return null
                val accessToken = listing.string("access_token")?.takeIf { it.isNotEmpty() } ?: return null
                val expiresIn = (listing["expires_in"] as? JsonPrimitive)?.takeIf { !it.isString }?.content?.toDoubleOrNull()
                return TokenResponse(
                    accessToken = accessToken,
                    refreshToken = listing.string("refresh_token")?.takeIf { it.isNotEmpty() },
                    expiresIn = expiresIn ?: DEFAULT_LIFETIME_SECONDS,
                    clientId = listing.string("client_id")?.takeIf { it.isNotEmpty() },
                    email = listing.string("id_token")?.let(::extractEmailFromJwt),
                )
            }
        }
    }

    private fun expiry(now: Instant, expiresIn: Double): Instant {
        val seconds = expiresIn.coerceIn(MINIMUM_LIFETIME_SECONDS, MAXIMUM_LIFETIME_SECONDS)
        return now.plusMillis(Math.round(seconds * 1000))
    }

    /**
     * A form body: every character but RFC 3986's unreserved ones is
     * percent-encoded, a space as `%20` and never as `+`.
     */
    internal fun formEncode(fields: List<Pair<String, String>>): String =
        fields.joinToString("&") { (name, value) -> "${percentEncode(name)}=${percentEncode(value)}" }

    private fun percentEncode(text: String): String = buildString {
        for (byte in text.toByteArray(Charsets.UTF_8)) {
            val character = (byte.toInt() and 0xFF).toChar()
            if (character in 'A'..'Z' || character in 'a'..'z' || character in '0'..'9' || character in "-._~") {
                append(character)
            } else {
                append('%').append(HEX[(byte.toInt() shr 4) and 0xF]).append(HEX[byte.toInt() and 0xF])
            }
        }
    }

    private const val HEX = "0123456789ABCDEF"

    internal fun randomBase64Url(byteCount: Int): String = base64UrlEncode(ByteArray(byteCount).also { SecureRandom().nextBytes(it) })

    internal fun base64UrlEncode(data: ByteArray): String = Base64.getUrlEncoder().withoutPadding().encodeToString(data)

    /**
     * Reads the `email` claim from the OIDC ID token OpenAI's token endpoint
     * returned over TLS, for display only: nothing is decided by it, so its
     * signature is not checked.
     */
    internal fun extractEmailFromJwt(jwt: String): String? {
        val parts = jwt.split('.').filter { it.isNotEmpty() }
        if (parts.size < 2) return null
        var payload = parts[1].replace('-', '+').replace('_', '/')
        val remainder = payload.length % 4
        if (remainder != 0) payload += "=".repeat(4 - remainder)
        val claims = runCatching {
            IssaJson.parseToJsonElement(String(Base64.getDecoder().decode(payload), Charsets.UTF_8)) as? JsonObject
        }.getOrNull()
        return claims?.string("email")?.takeIf { it.isNotEmpty() }
    }
}

/**
 * The bearer token for a reader signed in with ChatGPT, renewed when it is
 * about to expire or has been refused.
 *
 * **One provider for a sign-in, shared by every question.** A refresh token is
 * spent by its use: OpenAI answers a refresh with a new one, and the old one
 * stops working. Two questions asked at once must therefore not both refresh,
 * and the lock that stops them is this object's — two providers made from one
 * stored session are two locks.
 *
 * - **Single flight.** The whole of check, refresh and save happens under one
 *   lock. A caller that waited for it reads the session again, and uses the
 *   token the caller before it obtained rather than refreshing a second time.
 * - **A refusal names the token refused.** After an HTTP 401 the caller passes
 *   the token it sent. If the session has moved on from it, someone else has
 *   already refreshed, and the newer token is the answer.
 * - **A refresh is never abandoned half-way.** Once the request is sent the
 *   old refresh token may be spent, so a reader's Cancel does not stop the
 *   answer being read and saved: dropping it would sign them out.
 * - **A session that could not be saved is not used.** If the app's storage
 *   fails, the question fails with it — the next launch would otherwise start
 *   from a refresh token that no longer works — and every later call saves
 *   first, before it hands out the token.
 *
 * @param client and [tokenEndpoint] are a test's to replace, with a local server.
 * @param now the clock, a test's to replace.
 * @param onClientUnknown told when a refresh is refused because OpenAI no
 *   longer knows the client id: the app forgets it, so the sign-in the reader
 *   is about to be asked for registers afresh. Called with the lock held.
 * @param onUpdate saves a renewed session, and throws if it could not. Called
 *   with the lock held, so it must not ask this provider for anything.
 */
class OpenAiTokenProvider(
    session: OpenAiOAuthSession,
    private val client: OkHttpClient = ProviderHttp.client,
    private val tokenEndpoint: HttpUrl = OpenAiOAuth.tokenEndpoint,
    private val now: () -> Instant = ::swiftNow,
    private val onClientUnknown: suspend () -> Unit = {},
    private val onUpdate: suspend (OpenAiOAuthSession) -> Unit,
) {
    private val mutex = Mutex()

    /** Written under [mutex]; read anywhere, as the last session a refresh finished with. */
    @Volatile
    private var session: OpenAiOAuthSession = session

    /** Whether [session] is newer than what the app has stored. Guarded by [mutex]. */
    private var unsaved = false

    /** Whether the reader has signed out. Guarded by [mutex]. */
    private var retired = false

    /** The session as it stands, for Settings to show the account. Does not wait for a refresh in flight. */
    fun currentSession(): OpenAiOAuthSession = session

    /**
     * A bearer token that should be accepted, refreshing first when the
     * current one is close to expiry — or is [rejected], the token a request
     * was just refused with.
     *
     * @throws AskFailure [AskFailure.SignInExpired] when OpenAI will not renew
     *   the session, [AskFailure.ProviderUnreachable] when it could not be
     *   asked, and a sentence of its own when the renewed session could not
     *   be saved.
     */
    suspend fun accessToken(rejected: String? = null): String = mutex.withLock {
        if (retired) throw AskFailure.SignInExpired
        if (unsaved) withContext(NonCancellable) { save(session) }
        // Read here, inside the lock: a caller that waited sees what the
        // caller before it left.
        val current = session
        val refused = rejected != null && rejected == current.accessToken
        if (!refused && !current.isExpiringSoon(now())) return@withLock current.accessToken
        withContext(NonCancellable) {
            val updated = try {
                OpenAiOAuth.refresh(current, client, tokenEndpoint, now())
            } catch (failure: OpenAiOAuth.Failure) {
                if (failure.needsNewClient) forgetClient()
                throw if (isRefusal(failure)) AskFailure.SignInExpired else AskFailure.ProviderUnreachable
            }
            session = updated
            unsaved = true
            save(updated)
            updated.accessToken
        }
    }

    /**
     * Ends this provider for a reader who is signing out, answering the
     * session to revoke. Waits for a refresh in flight, so the session it
     * answers is the last there will be, and nothing is saved after the app
     * has cleared its storage.
     */
    suspend fun retire(): OpenAiOAuthSession = mutex.withLock {
        retired = true
        session
    }

    /** Best effort: the reader is told to sign in again whether or not the id could be forgotten. */
    private suspend fun forgetClient() {
        try {
            onClientUnknown()
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            IssaLog.error("openai oauth client id not forgotten", mapOf("kind" to error.javaClass.simpleName))
        }
    }

    private suspend fun save(updated: OpenAiOAuthSession) {
        try {
            onUpdate(updated)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            // The kind of failure, never its message: storage errors can quote what they were storing.
            IssaLog.error("openai oauth session not saved", mapOf("kind" to error.javaClass.simpleName))
            throw AskFailure.Other(NOT_SAVED)
        }
        unsaved = false
    }

    companion object {
        /** What a reader is told when a renewed sign-in could not be stored. */
        const val NOT_SAVED = "Couldn't save your ChatGPT sign-in. Try again, or sign in again in Settings › Advanced."

        /**
         * Whether a failed refresh means the sign-in is over. OpenAI says so
         * with a 4xx (`invalid_grant` is a 400); a server error, a timeout or
         * a rate limit says nothing about the session, and telling the reader
         * to sign in again for those would sign them out over a bad minute.
         */
        internal fun isRefusal(failure: OpenAiOAuth.Failure): Boolean = when (failure) {
            is OpenAiOAuth.Failure.RefreshFailed -> failure.status in 400..499 && failure.status != 408 && failure.status != 429
            else -> false
        }
    }
}
