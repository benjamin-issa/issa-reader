package com.benjaminissa.issareader.ask

import com.benjaminissa.issareader.core.IssaJson
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.double
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import mockwebserver3.Dispatcher
import mockwebserver3.MockResponse
import mockwebserver3.MockWebServer
import mockwebserver3.RecordedRequest
import okhttp3.OkHttpClient
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Instant
import java.util.Collections

/**
 * Sign in with ChatGPT, against a local server that answers as OpenAI's
 * sign-in and its API do. Swift's `OpenAIOAuthTests`, with every branch of the
 * protocol beside the ones it walks, and the sentences a signed-in reader is
 * told. The token provider's own rules are `OpenAiTokenProviderTest`.
 * Every token, code and address is a fake.
 */
class OpenAiOAuthTest {
    private val server = MockWebServer().apply { start() }
    private val client = OkHttpClient.Builder().retryOnConnectionFailure(false).build()
    private val now: Instant = Instant.ofEpochSecond(1_800_000_000)
    private val sol = ProviderModel(id = "gpt-6.2-sol", displayName = "GPT-6.2 Sol", contextSize = 1_050_000, supportsEffort = true)

    @After
    fun tearDown() {
        server.close()
    }

    private fun json(body: String, status: Int = 200) {
        server.enqueue(MockResponse.Builder().code(status).setHeader("Content-Type", "application/json").body(body).build())
    }

    private fun respond(handler: (RecordedRequest) -> MockResponse) {
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse = handler(request)
        }
    }

    private fun RecordedRequest.text(): String = body!!.utf8()

    private fun RecordedRequest.json(): JsonObject = IssaJson.parseToJsonElement(text()).jsonObject

    private fun jwt(claims: String): String {
        val header = OpenAiOAuth.base64UrlEncode("""{"alg":"RS256"}""".toByteArray())
        return "$header.${OpenAiOAuth.base64UrlEncode(claims.toByteArray())}.sig"
    }

    private fun session(
        accessToken: String = "at_old",
        refreshToken: String? = "rt_old",
        expiresAt: Instant = now.plusSeconds(3600),
        accountEmail: String? = "reader@example.com",
    ) = OpenAiOAuthSession(accessToken, refreshToken, expiresAt, clientId = "oaiapp_123", hostId = "urn:uuid:host-1", accountEmail = accountEmail)

    private fun request(port: Int = 50000) = OpenAiOAuth.AuthorizationRequest.make(
        port = port, hostId = "urn:uuid:host-1", pkce = OpenAiOAuth.Pkce("ver_1", "chal_1"), state = "st", nonce = "no",
    )

    private inline fun <reified T : Throwable> thrown(block: () -> Unit): T {
        try {
            block()
        } catch (error: Throwable) {
            if (error is T) return error
            throw error
        }
        throw AssertionError("expected ${T::class.simpleName}, and nothing was thrown")
    }

    // PKCE and the authorize URL

    @Test
    fun `PKCE S256 matches RFC 7636 Appendix B test vector`() {
        assertEquals(
            "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM",
            OpenAiOAuth.Pkce.challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
        )
    }

    @Test
    fun `a verifier is 48 random bytes and a state or nonce 24, base64url without padding`() {
        val unpadded = Regex("[A-Za-z0-9_-]+")
        val pkce = OpenAiOAuth.Pkce.generate()
        assertEquals("48 bytes are 64 characters", 64, pkce.verifier.length)
        assertTrue(unpadded.matches(pkce.verifier))
        assertEquals(OpenAiOAuth.Pkce.challenge(pkce.verifier), pkce.challenge)
        assertEquals("a SHA-256 is 43 characters", 43, pkce.challenge.length)
        assertNotEquals(pkce.verifier, OpenAiOAuth.Pkce.generate().verifier)

        val made = OpenAiOAuth.AuthorizationRequest.make(port = 1, hostId = "h")
        assertEquals("24 bytes are 32 characters", 32, made.state.length)
        assertEquals(32, made.nonce.length)
        assertTrue(unpadded.matches(made.state) && unpadded.matches(made.nonce))
        assertNotEquals(made.state, made.nonce)
        assertNotEquals(made.state, OpenAiOAuth.AuthorizationRequest.make(port = 1, hostId = "h").state)
    }

    @Test
    fun `first-time authorize request uses dynamic_agent_client, 127_0_0_1 loopback, and agent_name_hint`() {
        val made = OpenAiOAuth.AuthorizationRequest.make(
            port = 54321,
            hostId = "urn:uuid:11111111-2222-4333-8444-555555555555",
            existingClientId = null,
            pkce = OpenAiOAuth.Pkce("verifier-1", "challenge-1"),
            state = "state-abc",
            nonce = "nonce-xyz",
        )
        val url = made.url
        assertEquals("https", url.scheme)
        assertEquals("auth.openai.com", url.host)
        assertEquals("/api/accounts/authorize", url.encodedPath)
        assertEquals("dynamic_agent_client", url.queryParameter("client_id"))
        assertEquals("code", url.queryParameter("response_type"))
        assertEquals("Issa Reader", url.queryParameter("agent_name_hint"))
        assertEquals("urn:uuid:11111111-2222-4333-8444-555555555555", url.queryParameter("ext_agent_host_id"))
        assertEquals("http://127.0.0.1:54321/auth/callback", url.queryParameter("redirect_uri"))
        assertEquals("openid profile email offline_access resource.invoke chatgpt.tokens.use.direct", url.queryParameter("scope"))
        assertEquals("https://api.openai.com/v1", url.queryParameter("resource"))
        assertEquals("challenge-1", url.queryParameter("code_challenge"))
        assertEquals("S256", url.queryParameter("code_challenge_method"))
        assertEquals("state-abc", url.queryParameter("state"))
        assertEquals("nonce-xyz", url.queryParameter("nonce"))
        assertEquals(
            "the items in the order the Swift client sends them",
            listOf(
                "client_id", "response_type", "redirect_uri", "scope", "resource", "code_challenge",
                "code_challenge_method", "state", "nonce", "ext_agent_host_id", "agent_name_hint",
            ),
            (0 until url.querySize).map { url.queryParameterName(it) },
        )
        assertTrue("a space in the scope is %20, never +", "scope=openid%20profile%20email" in url.toString())

        assertEquals("http://127.0.0.1:54321/auth/callback", made.redirectUri)
        assertEquals("state-abc", made.state)
        assertEquals("nonce-xyz", made.nonce)
        assertEquals("verifier-1", made.pkce.verifier)
        assertEquals("urn:uuid:11111111-2222-4333-8444-555555555555", made.hostId)
        assertNull(made.existingClientId)
    }

    @Test
    fun `re-authorization reuses issued oaiapp_ client_id and omits agent_name_hint`() {
        val made = OpenAiOAuth.AuthorizationRequest.make(
            port = 41234,
            hostId = "urn:uuid:11111111-2222-4333-8444-555555555555",
            existingClientId = "oaiapp_existing123",
            state = "s",
            nonce = "n",
        )
        assertEquals("oaiapp_existing123", made.url.queryParameter("client_id"))
        assertNull(made.url.queryParameter("agent_name_hint"))
        assertEquals("ext_agent_host_id", made.url.queryParameterName(made.url.querySize - 1))
        assertEquals("oaiapp_existing123", made.existingClientId)

        // A saved id that is empty is no id: a first sign-in again.
        val blank = OpenAiOAuth.AuthorizationRequest.make(port = 41234, hostId = "h", existingClientId = "")
        assertEquals("dynamic_agent_client", blank.url.queryParameter("client_id"))
        assertEquals("Issa Reader", blank.url.queryParameter("agent_name_hint"))
        assertNull(blank.existingClientId)

        // The page's address is a test's to replace.
        val local = OpenAiOAuth.AuthorizationRequest.make(port = 1, hostId = "h", authorizeEndpoint = server.url("/authorize"))
        assertEquals(server.url("/authorize").host, local.url.host)
        assertEquals("/authorize", local.url.encodedPath)
    }

    // The callback

    @Test
    fun `parseCallback extracts code and dynamically issued client_id`() {
        val result = OpenAiOAuth.parseCallback("http://127.0.0.1:54321/auth/callback?code=code_123&state=st_1&client_id=oaiapp_minted", expectedState = "st_1")
        assertEquals(OpenAiOAuth.CallbackResult(code = "code_123", clientId = "oaiapp_minted"), result)
    }

    @Test
    fun `parseCallback falls back to existingClientID on re-auth`() {
        val result = OpenAiOAuth.parseCallback(
            "http://127.0.0.1:54321/auth/callback?code=code_456&state=st_2", expectedState = "st_2", existingClientId = "oaiapp_saved",
        )
        assertEquals(OpenAiOAuth.CallbackResult(code = "code_456", clientId = "oaiapp_saved"), result)

        // The id the callback names wins over the saved one, and an empty one does not.
        val base = "http://127.0.0.1:54321/auth/callback?code=c&state=s"
        assertEquals("oaiapp_new", OpenAiOAuth.parseCallback("$base&client_id=oaiapp_new", "s", "oaiapp_saved").clientId)
        assertEquals("oaiapp_saved", OpenAiOAuth.parseCallback("$base&client_id=", "s", "oaiapp_saved").clientId)
    }

    @Test
    fun `parseCallback rejects state mismatch and surfaces provider errors`() {
        val base = "http://127.0.0.1:54321/auth/callback"
        assertEquals(
            OpenAiOAuth.Failure.StateMismatch,
            thrown<OpenAiOAuth.Failure> { OpenAiOAuth.parseCallback("$base?code=c&state=wrong&client_id=oaiapp_x", expectedState = "right") },
        )
        assertEquals(
            "a plus in the description is a space",
            OpenAiOAuth.Failure.ProviderError(code = "access_denied", description = "User declined"),
            thrown<OpenAiOAuth.Failure> { OpenAiOAuth.parseCallback("$base?error=access_denied&error_description=User+declined", expectedState = "right") },
        )
    }

    @Test
    fun `every other way a callback can be wrong has its own failure, read in order`() {
        val base = "http://127.0.0.1:54321/auth/callback"
        fun failure(query: String, existing: String? = null): OpenAiOAuth.Failure =
            thrown { OpenAiOAuth.parseCallback("$base$query", expectedState = "right", existingClientId = existing) }

        // An error is reported before the state is looked at, with or without a description.
        assertEquals(OpenAiOAuth.Failure.ProviderError("server_error", null), failure("?error=server_error&state=wrong"))
        assertEquals(OpenAiOAuth.Failure.ProviderError("x", "a b"), failure("?error=x&error_description=a%20b&state=right&code=c"))
        // An empty error is no error.
        assertEquals(OpenAiOAuth.Failure.StateMismatch, failure("?error=&code=c&state=wrong"))
        // No state at all is a mismatch, and the state is checked before the code.
        assertEquals(OpenAiOAuth.Failure.StateMismatch, failure("?code=c&client_id=oaiapp_x"))
        assertEquals(OpenAiOAuth.Failure.StateMismatch, failure(""))
        assertEquals(OpenAiOAuth.Failure.StateMismatch, failure("?state=wrong"))
        assertEquals(OpenAiOAuth.Failure.MissingCode, failure("?state=right&client_id=oaiapp_x"))
        assertEquals(OpenAiOAuth.Failure.MissingCode, failure("?state=right&code=&client_id=oaiapp_x"))
        // A name with no `=` is not an item.
        assertEquals(OpenAiOAuth.Failure.MissingCode, failure("?state=right&code&client_id=oaiapp_x"))
        assertEquals(OpenAiOAuth.Failure.MissingClientId, failure("?state=right&code=c"))
        assertEquals(OpenAiOAuth.Failure.MissingClientId, failure("?state=right&code=c&client_id=", existing = ""))
    }

    @Test
    fun `a callback is read as the listener hands it over`() {
        // Only the path and query, as a request line has them.
        assertEquals(
            OpenAiOAuth.CallbackResult("code_1", "oaiapp_1"),
            OpenAiOAuth.parseCallback("/auth/callback?code=code_1&state=st&client_id=oaiapp_1", expectedState = "st"),
        )
        // Percent-encoding is undone; a plus in a code or a state stays a plus.
        val encoded = OpenAiOAuth.parseCallback("/auth/callback?code=a%2Fb+c%3D&state=s%20t+u&client_id=oaiapp_1", expectedState = "s t+u")
        assertEquals("a/b+c=", encoded.code)
        // The first of a repeated name counts, and a fragment is not part of the query.
        val repeated = OpenAiOAuth.parseCallback("/auth/callback?code=first&code=second&state=st&client_id=oaiapp_1#code=third", expectedState = "st")
        assertEquals("first", repeated.code)
        assertEquals("oaiapp_1", repeated.clientId)
    }

    // The token endpoint

    @Test
    fun `exchangeCode sends form-encoded PKCE request and decodes session + email`() = runBlocking {
        json(
            """{"access_token":"at_fresh_1","refresh_token":"rt_fresh_1","expires_in":3600,""" +
                """"id_token":"${jwt("""{"sub":"u1","email":"reader@example.com"}""")}"}""",
        )
        val callback = OpenAiOAuth.CallbackResult(code = "code_abc", clientId = "oaiapp_123")
        val oauth = OpenAiOAuth.exchangeCode(callback, request(), client, server.url("/api/accounts/oauth/token"), now)
        assertEquals("at_fresh_1", oauth.accessToken)
        assertEquals("rt_fresh_1", oauth.refreshToken)
        assertEquals("oaiapp_123", oauth.clientId)
        assertEquals("urn:uuid:host-1", oauth.hostId)
        assertEquals("reader@example.com", oauth.accountEmail)
        assertEquals(now.plusSeconds(3600), oauth.expiresAt)

        val sent = server.takeRequest()
        assertEquals("/api/accounts/oauth/token", sent.url.encodedPath)
        assertEquals("POST", sent.method)
        assertEquals("application/x-www-form-urlencoded", sent.headers["Content-Type"])
        assertEquals("application/json", sent.headers["Accept"])
        assertNull("a sign-in carries no bearer token of its own", sent.headers["Authorization"])
        assertEquals(
            "the fields in order, everything but unreserved characters percent-encoded",
            "grant_type=authorization_code&client_id=oaiapp_123&code=code_abc" +
                "&redirect_uri=http%3A%2F%2F127.0.0.1%3A50000%2Fauth%2Fcallback&code_verifier=ver_1" +
                "&resource=https%3A%2F%2Fapi.openai.com%2Fv1",
            sent.text(),
        )
    }

    @Test
    fun `a client id in the answer replaces the callback's, and a lifetime is defaulted and floored`() = runBlocking {
        val callback = OpenAiOAuth.CallbackResult(code = "c", clientId = "oaiapp_callback")
        val endpoint = server.url("/token")

        json("""{"access_token":"at","client_id":"oaiapp_issued","refresh_token":""}""")
        val issued = OpenAiOAuth.exchangeCode(callback, request(), client, endpoint, now)
        assertEquals("oaiapp_issued", issued.clientId)
        assertEquals("an hour when the answer does not say", now.plusSeconds(3600), issued.expiresAt)
        assertNull("an empty refresh token is none", issued.refreshToken)
        assertNull(issued.accountEmail)

        json("""{"access_token":"at","client_id":"","expires_in":5}""")
        val short = OpenAiOAuth.exchangeCode(callback, request(), client, endpoint, now)
        assertEquals("an empty client id is none", "oaiapp_callback", short.clientId)
        assertEquals("never less than a minute", now.plusSeconds(60), short.expiresAt)

        json("""{"access_token":"at","expires_in":1800.5}""")
        assertEquals(now.plusMillis(1_800_500), OpenAiOAuth.exchangeCode(callback, request(), client, endpoint, now).expiresAt)

        json("""{"access_token":"at","expires_in":"soon"}""")
        assertEquals(now.plusSeconds(3600), OpenAiOAuth.exchangeCode(callback, request(), client, endpoint, now).expiresAt)

        json("""{"access_token":"at","expires_in":1e300}""")
        assertTrue(OpenAiOAuth.exchangeCode(callback, request(), client, endpoint, now).expiresAt.isAfter(now.plusSeconds(3600)))
    }

    @Test
    fun `an exchange that is refused, answered with no token, or not answered says which`() = runBlocking {
        val callback = OpenAiOAuth.CallbackResult(code = "c", clientId = "oaiapp_1")
        val endpoint = server.url("/token")
        suspend fun failure(): OpenAiOAuth.Failure = try {
            OpenAiOAuth.exchangeCode(callback, request(), client, endpoint, now)
            throw AssertionError("the exchange must fail")
        } catch (failure: OpenAiOAuth.Failure) {
            failure
        }

        json("""{"error":"invalid_grant"}""", status = 400)
        assertEquals(OpenAiOAuth.Failure.TokenExchangeFailed(400), failure())
        json("""{"error":"server_error"}""", status = 503)
        assertEquals(OpenAiOAuth.Failure.TokenExchangeFailed(503), failure())
        json("""{"refresh_token":"rt"}""")
        assertEquals(OpenAiOAuth.Failure.TokenExchangeFailed(200), failure())
        json("""{"access_token":""}""")
        assertEquals(OpenAiOAuth.Failure.TokenExchangeFailed(200), failure())
        json("<html>not json</html>")
        assertEquals(OpenAiOAuth.Failure.TokenExchangeFailed(200), failure())
        // A redirect is never followed, whatever client is passed in: the
        // code and its verifier go to the endpoint they were meant for only.
        server.enqueue(MockResponse.Builder().code(307).setHeader("Location", server.url("/elsewhere").toString()).build())
        json("""{"access_token":"at_from_elsewhere"}""")
        assertEquals(OpenAiOAuth.Failure.TokenExchangeFailed(307), failure())
        assertEquals(6, server.requestCount)
        // (The answer queued for the redirect's target is still there.)
        assertEquals("at_from_elsewhere", OpenAiOAuth.exchangeCode(callback, request(), client, endpoint, now).accessToken)
        server.close()
        assertEquals(OpenAiOAuth.Failure.Unreachable, failure())
    }

    @Test
    fun `a refresh sends the refresh token, and keeps what the answer leaves out`() = runBlocking {
        val endpoint = server.url("/api/accounts/oauth/token")
        json(
            """{"access_token":"at_rotated_2","refresh_token":"rt_rotated_2","expires_in":7200,"client_id":"oaiapp_other",""" +
                """"id_token":"${jwt("""{"email":"other@example.com"}""")}"}""",
        )
        val rotated = OpenAiOAuth.refresh(session(refreshToken = "rt old/+="), client, endpoint, now)
        assertEquals("at_rotated_2", rotated.accessToken)
        assertEquals("rt_rotated_2", rotated.refreshToken)
        assertEquals(now.plusSeconds(7200), rotated.expiresAt)
        assertEquals("a refresh keeps the client it was issued to", "oaiapp_123", rotated.clientId)
        assertEquals("urn:uuid:host-1", rotated.hostId)
        assertEquals("other@example.com", rotated.accountEmail)

        val sent = server.takeRequest()
        assertEquals("POST", sent.method)
        assertEquals("/api/accounts/oauth/token", sent.url.encodedPath)
        assertEquals("application/x-www-form-urlencoded", sent.headers["Content-Type"])
        assertEquals("application/json", sent.headers["Accept"])
        assertEquals(
            "grant_type=refresh_token&client_id=oaiapp_123&refresh_token=rt%20old%2F%2B%3D&resource=https%3A%2F%2Fapi.openai.com%2Fv1",
            sent.text(),
        )

        // No new refresh token and no id token: the old ones stand.
        json("""{"access_token":"at_3","refresh_token":""}""")
        val kept = OpenAiOAuth.refresh(session(), client, endpoint, now)
        assertEquals("at_3", kept.accessToken)
        assertEquals("rt_old", kept.refreshToken)
        assertEquals("reader@example.com", kept.accountEmail)
        assertEquals(now.plusSeconds(3600), kept.expiresAt)
    }

    @Test
    fun `a refresh that is refused, answered with no token, or not answered says which`() = runBlocking {
        val endpoint = server.url("/token")
        suspend fun failure(current: OpenAiOAuthSession = session()): OpenAiOAuth.Failure = try {
            OpenAiOAuth.refresh(current, client, endpoint, now)
            throw AssertionError("the refresh must fail")
        } catch (failure: OpenAiOAuth.Failure) {
            failure
        }

        // With no refresh token there is nothing to send.
        assertEquals(OpenAiOAuth.Failure.RefreshFailed(401), failure(session(refreshToken = null)))
        assertEquals(OpenAiOAuth.Failure.RefreshFailed(401), failure(session(refreshToken = "")))
        assertEquals(0, server.requestCount)

        json("""{"error":"invalid_grant"}""", status = 400)
        assertEquals(OpenAiOAuth.Failure.RefreshFailed(400), failure())
        json("""{"error":"server_error"}""", status = 500)
        assertEquals(OpenAiOAuth.Failure.RefreshFailed(500), failure())
        json("""{"token_type":"Bearer"}""")
        assertEquals(OpenAiOAuth.Failure.RefreshFailed(200), failure())
        server.close()
        assertEquals(OpenAiOAuth.Failure.Unreachable, failure())
    }

    @Test
    fun `signing out revokes the refresh token, and whatever the answer the reader is signed out`() = runBlocking {
        val endpoint = server.url("/api/accounts/oauth/revoke")
        json("{}")
        OpenAiOAuth.revoke(session(), client, endpoint)
        val sent = server.takeRequest()
        assertEquals("POST", sent.method)
        assertEquals("/api/accounts/oauth/revoke", sent.url.encodedPath)
        assertEquals("application/x-www-form-urlencoded", sent.headers["Content-Type"])
        assertEquals("client_id=oaiapp_123&token=rt_old", sent.text())

        // With no refresh token the access token is what is revoked.
        json("{}")
        OpenAiOAuth.revoke(session(refreshToken = null), client, endpoint)
        assertEquals("client_id=oaiapp_123&token=at_old", server.takeRequest().text())

        // With no token at all nothing is sent.
        OpenAiOAuth.revoke(session(accessToken = "", refreshToken = null), client, endpoint)
        assertEquals(2, server.requestCount)

        // A refusal and a server that is not there are both ignored.
        json("""{"error":"unsupported_token_type"}""", status = 400)
        OpenAiOAuth.revoke(session(), client, endpoint)
        assertEquals(3, server.requestCount)
        server.close()
        OpenAiOAuth.revoke(session(), client, endpoint)
    }

    @Test
    fun `a form keeps only unreserved characters, and a space is never a plus`() {
        assertEquals(
            "a-b._~=A%20Z09&%C3%A9=%2B%2F%3D%26%3A%25&empty=",
            OpenAiOAuth.formEncode(listOf("a-b._~" to "A Z09", "é" to "+/=&:%", "empty" to "")),
        )
    }

    @Test
    fun `the account's address is read from the ID token, and anything else is no address`() {
        assertEquals("reader@example.com", OpenAiOAuth.extractEmailFromJwt(jwt("""{"sub":"u1","email":"reader@example.com"}""")))
        // A payload whose length needs padding, in the URL alphabet and the standard one.
        assertEquals("a@example.com", OpenAiOAuth.extractEmailFromJwt(jwt("""{"email":"a@example.com"}""")))
        val claims = """{"n":"~~~???>>>","email":"b@example.com"}"""
        val urlSafe = jwt(claims)
        val standard = "h." + java.util.Base64.getEncoder().encodeToString(claims.toByteArray()) + ".s"
        assertTrue("the fixture uses both alphabets' own characters", '_' in urlSafe && '-' in urlSafe && '/' in standard && '+' in standard)
        assertEquals("b@example.com", OpenAiOAuth.extractEmailFromJwt(urlSafe))
        assertEquals("b@example.com", OpenAiOAuth.extractEmailFromJwt(standard))
        assertNull(OpenAiOAuth.extractEmailFromJwt(jwt("""{"sub":"u1"}""")))
        assertNull(OpenAiOAuth.extractEmailFromJwt(jwt("""{"email":""}""")))
        assertNull(OpenAiOAuth.extractEmailFromJwt(jwt("""{"email":42}""")))
        assertNull(OpenAiOAuth.extractEmailFromJwt(jwt("not json")))
        assertNull(OpenAiOAuth.extractEmailFromJwt("only-one-part"))
        assertNull(OpenAiOAuth.extractEmailFromJwt("a.!!!.c"))
        assertNull(OpenAiOAuth.extractEmailFromJwt(""))
    }

    // The session

    @Test
    fun `a session is stored as one JSON string and read back the same`() {
        val whole = session(expiresAt = now.plusMillis(1_500))
        val stored = whole.toJson()
        assertEquals(whole, OpenAiOAuthSession.fromJson(stored))

        // The names and the date are the ones Swift's encoder writes.
        val fields = IssaJson.parseToJsonElement(stored).jsonObject
        assertEquals(setOf("accessToken", "refreshToken", "expiresAt", "clientID", "hostID", "accountEmail"), fields.keys)
        assertEquals("seconds since 2001", 1_800_000_001.5 - 978_307_200.0, fields["expiresAt"]!!.jsonPrimitive.double, 0.0)

        // What is absent is left out, and read back as absent.
        val bare = session(refreshToken = null, accountEmail = null)
        val bareFields = IssaJson.parseToJsonElement(bare.toJson()).jsonObject
        assertEquals(setOf("accessToken", "expiresAt", "clientID", "hostID"), bareFields.keys)
        assertEquals(bare, OpenAiOAuthSession.fromJson(bare.toJson()))

        // A newer build's extra field is ignored; a string that is no session is none.
        val newer = """{"accessToken":"a","expiresAt":821692800,"clientID":"c","hostID":"h","scope":"x"}"""
        assertEquals(OpenAiOAuthSession("a", null, now, "c", "h"), OpenAiOAuthSession.fromJson(newer))
        assertNull(OpenAiOAuthSession.fromJson("""{"accessToken":"a"}"""))
        assertNull(OpenAiOAuthSession.fromJson("not json"))
        assertNull(OpenAiOAuthSession.fromJson(""))
    }

    @Test
    fun `nothing that could be logged by accident prints a secret`() {
        val whole = session(accessToken = "at_secret", refreshToken = "rt_secret", accountEmail = "reader@example.com")
        val made = OpenAiOAuth.AuthorizationRequest.make(
            port = 1, hostId = "host_secret", pkce = OpenAiOAuth.Pkce("verifier_secret", "challenge_secret"), state = "state_secret", nonce = "nonce_secret",
        )
        val printed = "$whole ${made.pkce} $made ${OpenAiOAuth.CallbackResult("code_secret", "client_secret")}"
        for (secret in listOf("secret", "reader@example.com", "oaiapp_123", "urn:uuid")) {
            assertFalse("$secret is printed: $printed", secret in printed)
        }
    }

    @Test
    fun `a token is refreshed two minutes before it expires`() {
        fun expiring(seconds: Long) = session(expiresAt = now.plusSeconds(seconds))
        assertFalse(expiring(3600).isExpiringSoon(now))
        assertFalse(expiring(121).isExpiringSoon(now))
        assertTrue(expiring(120).isExpiringSoon(now))
        assertTrue(expiring(119).isExpiringSoon(now))
        assertTrue(expiring(0).isExpiringSoon(now))
        assertTrue(expiring(-10).isExpiringSoon(now))
        // The leeway is a parameter.
        assertFalse(expiring(1).isExpiringSoon(now, leeway = 0.0))
        assertTrue(expiring(0).isExpiringSoon(now, leeway = 0.0))
        assertTrue(expiring(299).isExpiringSoon(now, leeway = 300.0))
    }

    @Test
    fun `a token endpoint that does not know the client says so, at the exchange and at a refresh`() = runBlocking {
        val endpoint = server.url("/token")
        val made = OpenAiOAuth.AuthorizationRequest.make(port = 54321, hostId = "urn:uuid:host-1", existingClientId = "oaiapp_gone")
        suspend fun exchange(): OpenAiOAuth.Failure = try {
            OpenAiOAuth.exchangeCode(OpenAiOAuth.CallbackResult("c0de", "oaiapp_gone"), made, client, endpoint, now)
            throw AssertionError("the exchange must fail")
        } catch (failure: OpenAiOAuth.Failure) {
            failure
        }
        suspend fun refresh(): OpenAiOAuth.Failure = try {
            OpenAiOAuth.refresh(session(), client, endpoint, now)
            throw AssertionError("the refresh must fail")
        } catch (failure: OpenAiOAuth.Failure) {
            failure
        }

        // RFC 6749's shape, and the code inside an error object.
        for (body in listOf("""{"error":"invalid_client","error_description":"Call 555 0100"}""", """{"error":{"code":"unauthorized_client","message":"m"}}""")) {
            json(body, status = 401)
            val exchanged = exchange()
            assertEquals(OpenAiOAuth.Failure.TokenExchangeFailed(401, clientUnknown = true), exchanged)
            assertTrue(exchanged.needsNewClient)
            assertEquals("ChatGPT sign-in needs to be set up again. Try signing in once more.", exchanged.userMessage)
            json(body, status = 401)
            val refreshed = refresh()
            assertEquals(OpenAiOAuth.Failure.RefreshFailed(401, clientUnknown = true), refreshed)
            assertTrue(refreshed.needsNewClient)
            assertEquals("the reader is told what they are told when any sign-in ends", OpenAiOAuth.Failure.RefreshFailed(400).userMessage, refreshed.userMessage)
        }

        // Any other refusal says nothing about the client, and an unreadable one says nothing at all.
        for (body in listOf("""{"error":"invalid_grant"}""", """{"error":{"code":"invalid_grant"}}""", """{"error":17}""", "<html>invalid_client</html>", "")) {
            json(body, status = 400)
            assertEquals(body, OpenAiOAuth.Failure.TokenExchangeFailed(400), exchange())
            json(body, status = 400)
            val refreshed = refresh()
            assertEquals(body, OpenAiOAuth.Failure.RefreshFailed(400), refreshed)
            assertFalse(refreshed.needsNewClient)
        }
        assertTrue(OpenAiOAuth.Failure.ProviderError("invalid_client", null).needsNewClient)
        assertTrue(OpenAiOAuth.Failure.ProviderError("unauthorized_client", null).needsNewClient)
        assertFalse(OpenAiOAuth.Failure.ProviderError("access_denied", null).needsNewClient)
        for (failure in listOf(OpenAiOAuth.Failure.Cancelled, OpenAiOAuth.Failure.StateMismatch, OpenAiOAuth.Failure.Unreachable, OpenAiOAuth.Failure.MissingCode)) {
            assertFalse(failure.needsNewClient)
        }
    }

    @Test
    fun `each sign-in failure says what happened`() {
        val expected = mapOf(
            OpenAiOAuth.Failure.Cancelled to "Sign-in was cancelled.",
            OpenAiOAuth.Failure.StateMismatch to "Couldn't verify the ChatGPT sign-in response. Try again.",
            OpenAiOAuth.Failure.ProviderError("access_denied", "User declined") to "ChatGPT sign-in wasn't approved.",
            // The description is whatever the redirect said, and is never shown.
            OpenAiOAuth.Failure.ProviderError("server_error", "Something broke") to "ChatGPT sign-in failed (server_error). Try again.",
            OpenAiOAuth.Failure.ProviderError("server_error", "") to "ChatGPT sign-in failed (server_error). Try again.",
            OpenAiOAuth.Failure.ProviderError("server_error", null) to "ChatGPT sign-in failed (server_error). Try again.",
            // Nor is a code that is not shaped like one.
            OpenAiOAuth.Failure.ProviderError("Call 555 0100 now", "Call 555 0100 now") to "ChatGPT sign-in failed. Try again.",
            OpenAiOAuth.Failure.ProviderError("a".repeat(41), null) to "ChatGPT sign-in failed. Try again.",
            OpenAiOAuth.Failure.ProviderError("Server_Error", null) to "ChatGPT sign-in failed. Try again.",
            OpenAiOAuth.Failure.ProviderError("invalid_client", "Unknown client") to
                "ChatGPT sign-in needs to be set up again. Try signing in once more.",
            OpenAiOAuth.Failure.ProviderError("unauthorized_client", null) to
                "ChatGPT sign-in needs to be set up again. Try signing in once more.",
            OpenAiOAuth.Failure.MissingCode to "ChatGPT didn't finish signing in. Try again.",
            OpenAiOAuth.Failure.MissingClientId to "ChatGPT didn't finish signing in. Try again.",
            OpenAiOAuth.Failure.TokenExchangeFailed(400) to "ChatGPT signed you in but wouldn't finish (400). Try again.",
            OpenAiOAuth.Failure.RefreshFailed(400) to "Your ChatGPT sign-in expired. Sign in again in Settings › Ask AI.",
            OpenAiOAuth.Failure.Unreachable to "Couldn't reach ChatGPT. Check your connection and try again.",
            OpenAiOAuth.Failure.CouldNotStartListener to
                "Couldn't start the local sign-in callback on this device. Try again or use an API key.",
            OpenAiOAuth.Failure.CouldNotOpenBrowser("No browser is installed.") to "No browser is installed.",
        )
        for ((failure, sentence) in expected) assertEquals(sentence, failure.userMessage)
    }

    // The wire, signed in with ChatGPT

    private fun sse(vararg events: String): String = events.joinToString("") { event ->
        val type = IssaJson.parseToJsonElement(event).jsonObject["type"]!!.jsonPrimitive.content
        "event: $type\ndata: $event\n\n"
    }

    private fun answered(text: String): String = sse(
        """{"type":"response.output_text.delta","delta":"$text"}""",
        """{"type":"response.completed","response":{}}""",
    )

    /** A turn that searches, with or without something said first. */
    private fun searching(preamble: String? = null): String = sse(
        *listOfNotNull(
            preamble?.let { """{"type":"response.output_text.delta","delta":"$it"}""" },
            """{"type":"response.output_item.done","item":{"type":"function_call","id":"fc_1","call_id":"call_1","name":"searchBook","arguments":"{\"query\":\"q\"}"}}""",
            """{"type":"response.completed","response":{"id":"r1"}}""",
        ).toTypedArray(),
    )

    private fun stream(body: String): MockResponse = MockResponse.Builder().setHeader("Content-Type", "text/event-stream").body(body).build()

    private fun refusal(status: Int, code: String? = null, type: String = "invalid_request_error"): MockResponse {
        val named = if (code == null) "" else ""","code":"$code""""
        return MockResponse.Builder().code(status).setHeader("Content-Type", "application/json")
            .body("""{"error":{"message":"m","type":"$type"$named}}""").build()
    }

    private val search = object : AskTool {
        override val name = "searchBook"
        override val toolDescription = "Search the book."
        override val callLimit = 2
        override val parametersJsonSchema: String get() = BookSearchTool.PARAMETERS_JSON_SCHEMA

        override suspend fun call(query: String): String = "[9] (Section 3) The rabbit hurried."
    }

    /**
     * A sign-in whose token is "expired_token" until it is asked to replace
     * one, and [fresh] after. Records every token it was told was refused.
     */
    private class Tokens(private val fresh: String = "fresh_token") {
        val rejected: MutableList<String> = Collections.synchronizedList(ArrayList())

        val provider: ProviderToken = { refused ->
            if (refused != null) rejected += refused
            if (rejected.isEmpty()) "expired_token" else fresh
        }
    }

    private fun signedIn(tokenProvider: ProviderToken, model: ProviderModel = sol) =
        ProviderAnswerModel(ProviderKind.OPENAI, model, tokenProvider = tokenProvider, client = client, baseUrl = server.url("/v1/"))

    private fun withKey(model: ProviderModel = sol) =
        ProviderAnswerModel(ProviderKind.OPENAI, model, key = "sk-test-1", client = client, baseUrl = server.url("/v1/"))

    private fun snapshots(
        model: ProviderAnswerModel,
        tools: List<AskTool> = emptyList(),
        options: AskGenerationOptions = AskGenerationOptions(maximumResponseTokens = 100),
    ): List<String> = runBlocking { model.answer("Answer briefly.", "Hi", tools, options).toList() }

    private fun failure(model: ProviderAnswerModel, tools: List<AskTool> = emptyList()): Throwable? = try {
        snapshots(model, tools)
        null
    } catch (error: Throwable) {
        error
    }

    @Test
    fun `OpenAIWire retries once on 401 when tokenProvider yields a refreshed token`() {
        respond { request ->
            if (request.headers["Authorization"] == "Bearer expired_token") refusal(401) else stream(answered("Hello from ChatGPT plan."))
        }
        val tokens = Tokens()
        assertEquals("Hello from ChatGPT plan.", snapshots(signedIn(tokens.provider)).last())
        assertEquals(2, server.requestCount)
        assertEquals("the refresh is told which token was refused", listOf("expired_token"), tokens.rejected)
        assertEquals("Bearer expired_token", server.takeRequest().headers["Authorization"])
        assertEquals("Bearer fresh_token", server.takeRequest().headers["Authorization"])
    }

    @Test
    fun `a refresh that yields the same token is not tried with, and the sign-in is over`() {
        respond { refusal(401) }
        val tokens = Tokens(fresh = "expired_token")
        assertEquals(AskFailure.SignInExpired, failure(signedIn(tokens.provider)))
        assertEquals("asked once, and not again with the token just refused", 1, server.requestCount)
        assertEquals(listOf("expired_token"), tokens.rejected)
    }

    @Test
    fun `a token is refreshed once a question, however often it is refused`() {
        respond { refusal(401) }
        val tokens = Tokens()
        assertEquals(AskFailure.SignInExpired, failure(signedIn(tokens.provider)))
        assertEquals("the first token, and the refreshed one", 2, server.requestCount)
        assertEquals("one refresh", listOf("expired_token"), tokens.rejected)
    }

    @Test
    fun `nothing is retried once the reader has been shown text`() {
        server.enqueue(stream(searching(preamble = "Let me look further back. ")))
        server.enqueue(refusal(401))
        server.enqueue(stream(answered("Never reached.")))
        val tokens = Tokens()
        assertEquals(AskFailure.SignInExpired, failure(signedIn(tokens.provider), listOf(search)))
        assertEquals("the search's turn and the refused one", 2, server.requestCount)
        assertTrue("no refresh was asked for", tokens.rejected.isEmpty())
    }

    @Test
    fun `a token refused after a silent search is refreshed and that turn asked again`() {
        server.enqueue(stream(searching()))
        server.enqueue(refusal(401))
        server.enqueue(stream(answered("The rabbit hurried.")))
        val tokens = Tokens()
        assertEquals("The rabbit hurried.", snapshots(signedIn(tokens.provider), listOf(search)).last())
        assertEquals(3, server.requestCount)
        assertEquals(listOf("expired_token"), tokens.rejected)
        val refused = server.takeRequest().let { server.takeRequest() }
        val again = server.takeRequest()
        assertEquals("Bearer expired_token", refused.headers["Authorization"])
        assertEquals("Bearer fresh_token", again.headers["Authorization"])
        assertEquals("the turn asked again is the same turn", refused.json()["input"], again.json()["input"])
    }

    @Test
    fun `a refresh that fails is the failure the reader is told of`() {
        for (refreshFailure in listOf(AskFailure.ProviderUnreachable, AskFailure.SignInExpired, AskFailure.Other(OpenAiTokenProvider.NOT_SAVED))) {
            val before = server.requestCount
            server.enqueue(refusal(401))
            val provider: ProviderToken = { refused -> if (refused == null) "expired_token" else throw refreshFailure }
            assertEquals(refreshFailure, failure(signedIn(provider)))
            assertEquals(1, server.requestCount - before)
        }
        // And a sign-in that cannot produce a token at all sends nothing.
        val before = server.requestCount
        assertEquals(AskFailure.SignInExpired, failure(signedIn({ throw AskFailure.SignInExpired })))
        assertEquals(before, server.requestCount)
    }

    @Test
    fun `a key that is refused is not asked again, and is said as a key`() {
        server.enqueue(refusal(401))
        server.enqueue(stream(answered("Never reached.")))
        val refused = failure(withKey())
        assertEquals(AskFailure.KeyRefused, refused)
        assertEquals(1, server.requestCount)
        assertEquals("OpenAI refused your key. Check it in Settings › Ask AI.", (refused as AskFailure).message("phone", AskAnswerer.OPENAI))
    }

    @Test
    fun `OpenAIWire omits max_output_tokens and prompt_cache_breakpoint on ChatGPT OAuth while keeping API-key wire unchanged`() {
        val options = AskGenerationOptions(maximumResponseTokens = 8_000, reasoning = AskGenerationOptions.Reasoning.MODERATE, cacheablePrefix = 12)

        val oauthMessage = OpenAiWire.firstMessage("Earlier chapters.\nCurrent chapter.", cacheablePrefix = 17, isOAuth = true)
        assertEquals(JsonPrimitive("Earlier chapters.\nCurrent chapter."), oauthMessage["content"])

        val keyMessage = OpenAiWire.firstMessage("Earlier chapters.\nCurrent chapter.", cacheablePrefix = 17, isOAuth = false)
        assertTrue(keyMessage["content"] is JsonArray)
        assertEquals(keyMessage, OpenAiWire.firstMessage("Earlier chapters.\nCurrent chapter.", cacheablePrefix = 17))

        val oauthBody = IssaJson.parseToJsonElement(
            OpenAiWire.body(sol, "Rules", listOf(oauthMessage), emptyList(), options, sendsReasoning = true, isOAuth = true),
        ).jsonObject
        assertFalse(oauthBody.containsKey("max_output_tokens"))
        assertEquals("false", oauthBody["store"]!!.jsonPrimitive.content)
        assertEquals("true", oauthBody["stream"]!!.jsonPrimitive.content)
        assertEquals("medium", oauthBody["reasoning"]!!.jsonObject["effort"]!!.jsonPrimitive.content)

        val keyBody = IssaJson.parseToJsonElement(
            OpenAiWire.body(sol, "Rules", listOf(keyMessage), emptyList(), options, sendsReasoning = true, isOAuth = false),
        ).jsonObject
        assertEquals(OpenAiWire.MAXIMUM_OUTPUT_TOKENS.toString(), keyBody["max_output_tokens"]!!.jsonPrimitive.content)
    }

    @Test
    fun `the same question goes out without what a plan refuses, and with it for a key`() {
        val prompt = "<excerpts>\n<doc id='1'>old</doc>\n<doc id='2'>this chapter</doc>\n</excerpts>\n\nQuestion: q"
        val options = AskGenerationOptions(cacheablePrefix = "<excerpts>\n<doc id='1'>old</doc>".length)
        fun ask(model: ProviderAnswerModel): RecordedRequest {
            server.enqueue(stream(answered("Ok.")))
            runBlocking { model.answer("Rules.", prompt, emptyList(), options).toList() }
            return server.takeRequest()
        }

        val plan = ask(signedIn({ "at_plan" }))
        assertEquals("/v1/responses", plan.url.encodedPath)
        assertEquals("Bearer at_plan", plan.headers["Authorization"])
        assertFalse("max_output_tokens" in plan.text())
        assertFalse("prompt_cache_breakpoint" in plan.text())
        val planInput = plan.json()["input"]!!.jsonArray.map { it.jsonObject }
        assertEquals("developer", planInput[0]["role"]!!.jsonPrimitive.content)
        assertEquals("the prompt goes whole, as a string", JsonPrimitive(prompt), planInput[1]["content"])
        assertEquals("false", plan.json()["store"]!!.jsonPrimitive.content)
        assertEquals("low", plan.json()["reasoning"]!!.jsonObject["effort"]!!.jsonPrimitive.content)

        val key = ask(withKey())
        assertEquals("Bearer sk-test-1", key.headers["Authorization"])
        assertEquals("8000", key.json()["max_output_tokens"]!!.jsonPrimitive.content)
        val blocks = key.json()["input"]!!.jsonArray[1].jsonObject["content"]!!.jsonArray.map { it.jsonObject }
        assertEquals("explicit", blocks[0]["prompt_cache_breakpoint"]!!.jsonObject["mode"]!!.jsonPrimitive.content)
        assertEquals(prompt, blocks.joinToString("") { it["text"]!!.jsonPrimitive.content })

        // Apart from those two, the requests are the same.
        assertEquals(plan.json() - "input", key.json() - "input" - "max_output_tokens")
    }

    @Test
    fun `a plan's prompt is never counted by the provider, and a key's still is`() = runBlocking {
        val asked = ArrayList<String?>()
        val plan = signedIn({ refused -> asked += refused; "at_plan" })
        assertNull(plan.exactTokenCount("Rules.", "The book.", listOf(search)))
        assertEquals("nothing is sent", 0, server.requestCount)
        assertTrue("and no token is asked for", asked.isEmpty())

        json("""{"object": "response.input_tokens", "input_tokens": 98765}""")
        assertEquals(98_765, withKey().exactTokenCount("Rules.", "The book.", emptyList()))
        assertEquals("/v1/responses/input_tokens", server.takeRequest().url.encodedPath)
    }

    // What a signed-in reader is told

    @Test
    fun `a ChatGPT plan at its shared usage limit is told so in plain words, not that it is out of credit`() {
        val error = ProviderHttp.ApiError.parse(429, """{"error":{"code":"subscription_sharing_usage_limit_exceeded","message":"limit reached"}}""")
        val failure = ProviderHttp.failure(ProviderKind.OPENAI, error)
        assertNotEquals(AskFailure.OutOfCredit, failure)
        val text = failure.message("phone", AskAnswerer.OPENAI)
        assertTrue(text, "ChatGPT plan" in text)
        assertTrue(text, "chatgpt.com" in text)
        assertEquals(
            "Your ChatGPT plan has reached its shared usage limit for now. Manage your usage at chatgpt.com or try again later.",
            text,
        )
    }

    @Test
    fun `a signed-in reader is told of a sign-in and a plan, never a key or credit`() {
        val table = listOf(
            refusal(401) to AskFailure.SignInExpired,
            refusal(403) to AskFailure.SignInExpired,
            refusal(429, code = "subscription_sharing_usage_limit_exceeded") to AskFailure.Other(ProviderHttp.CHATGPT_USAGE_LIMIT),
            refusal(429, code = "insufficient_quota", type = "insufficient_quota") to AskFailure.PlanLimitReached,
            refusal(429, type = "requests") to AskFailure.PlanRateLimited,
            refusal(404, code = "model_not_found") to AskFailure.PlanModelUnavailable,
            refusal(404) to AskFailure.PlanModelUnavailable,
            // What never spoke of a key is as it was.
            refusal(400, code = "context_length_exceeded") to AskFailure.TooMuchContext,
            refusal(503, type = "service_unavailable_error") to AskFailure.Busy,
            refusal(502, type = "server_error") to AskFailure.ProviderUnreachable,
            refusal(400) to AskFailure.Other("OpenAI couldn't take that question. Try again, or choose another model in Settings › Ask AI."),
            // A plan that runs out part-way through an answer.
            stream(sse("""{"type":"response.failed","response":{"error":{"code":"subscription_sharing_usage_limit_exceeded"}}}""")) to
                AskFailure.Other(ProviderHttp.CHATGPT_USAGE_LIMIT),
            stream(sse("""{"type":"response.failed","response":{"error":{"code":"insufficient_quota"}}}""")) to AskFailure.PlanLimitReached,
            stream(sse("""{"type":"response.failed","response":{"error":{"code":"rate_limit_exceeded"}}}""")) to AskFailure.PlanRateLimited,
        )
        for ((response, expected) in table) {
            server.enqueue(response)
            // The same token whatever is refused, so a 401 is not asked twice.
            val told = failure(signedIn({ "at_plan" }, sol.copy(supportsEffort = false)))
            assertEquals(expected, told)
            val sentence = (told as AskFailure).message("phone", AskAnswerer.OPENAI)
            for (word in listOf("key", "credit", "spending")) assertFalse("\"$word\" in: $sentence", word in sentence.lowercase())
        }

        assertEquals(
            "Your ChatGPT sign-in expired. Sign in again in Settings › Ask AI.",
            AskFailure.SignInExpired.message("phone", AskAnswerer.OPENAI),
        )
        assertEquals(
            "You've reached your ChatGPT plan's usage limit for now. Try again later, or choose another way to answer.",
            AskFailure.PlanLimitReached.message("phone", AskAnswerer.OPENAI),
        )
        assertEquals("ChatGPT is limiting how often you can ask. Try again in a minute.", AskFailure.PlanRateLimited.message("phone", AskAnswerer.OPENAI))
        assertEquals(
            "The model you chose isn't part of your ChatGPT plan. Choose another in Settings › Ask AI.",
            AskFailure.PlanModelUnavailable.message("phone", AskAnswerer.OPENAI),
        )
        assertEquals("the two places that say a sign-in expired say it alike", OpenAiOAuth.Failure.RefreshFailed(400).userMessage, AskFailure.SignInExpired.message("phone"))
        for (failure in listOf(AskFailure.SignInExpired, AskFailure.PlanLimitReached, AskFailure.PlanRateLimited, AskFailure.PlanModelUnavailable)) {
            assertTrue("answering on the phone is offered instead", failure.offersDeviceInstead)
        }
    }

    @Test
    fun `a reader with a key is told what they were always told`() {
        val table = listOf(
            refusal(401) to "OpenAI refused your key. Check it in Settings › Ask AI.",
            refusal(403) to "OpenAI refused your key. Check it in Settings › Ask AI.",
            // Only a plan is ever sent this code, and whoever is, is told about the plan.
            refusal(429, code = "subscription_sharing_usage_limit_exceeded") to ProviderHttp.CHATGPT_USAGE_LIMIT,
            refusal(429, code = "insufficient_quota", type = "insufficient_quota") to
                "Your OpenAI account is out of credit or has reached its spending limit.",
            refusal(429, type = "requests") to "OpenAI is limiting how often your key can ask. Try again in a minute.",
            refusal(404, code = "model_not_found") to "The OpenAI model you chose isn't available to your key. Choose another in Settings › Ask AI.",
        )
        for ((response, sentence) in table) {
            server.enqueue(response)
            val told = failure(withKey(sol.copy(supportsEffort = false)))
            assertEquals(sentence, (told as AskFailure).message("phone", AskAnswerer.OPENAI))
        }
        // Only the four that speak of a key or credit have a signed-in form.
        for (failure in listOf(AskFailure.Declined, AskFailure.Busy, AskFailure.TimedOut, AskFailure.TooMuchContext, AskFailure.ProviderUnreachable)) {
            assertEquals(failure, ProviderHttp.signedIn(failure))
        }
    }

    // The catalog

    private val planModels = """
        {"models":[
          {"slug":"gpt-6.1-terra","display_name":"GPT-6.1 Terra","visibility":"list","context_window":400000},
          {"slug":"gpt-6.2-sol","display_name":"GPT-6.2 Sol","visibility":"list"},
          {"slug":"gpt-6-hidden","display_name":"Hidden","visibility":"hide"},
          {"slug":"gpt-image-1","display_name":"Image","visibility":"list"}
        ]}
    """.trimIndent()

    @Test
    fun `ProviderCatalog parses Sign in with ChatGPT v1 models format and filters visibility`() = runBlocking {
        json(planModels)
        val models = ProviderCatalog.models(ProviderKind.OPENAI, "oauth-token", client, server.url("/v1/"))
        // Terra leads: it is the model a new connection starts on. It was
        // Sol, floated above the Terra the server listed first.
        assertEquals(listOf("gpt-6.1-terra", "gpt-6.2-sol"), models.map { it.id })
        assertEquals("GPT-6.1 Terra", models[0].displayName)
        assertTrue(models[0].supportsEffort)
        assertEquals(400_000, models[0].contextSize)
        assertEquals("GPT-6.2 Sol", models[1].displayName)
    }

    /**
     * A plan's list comes in the server's order and without dates. The newest
     * Terra is found by its version alone and moved to the front; nothing
     * else changes place.
     */
    @Test
    fun `a ChatGPT plan's list leads with its newest Terra and keeps the server's order behind it`() = runBlocking {
        json(
            """
            {"models":[
              {"slug":"gpt-6.2-astra","display_name":"GPT-6.2 Astra","visibility":"list"},
              {"slug":"gpt-5.6-terra","display_name":"GPT-5.6 Terra","visibility":"list"},
              {"slug":"gpt-6.2-sol","display_name":"GPT-6.2 Sol","visibility":"list"},
              {"slug":"gpt-6.1-terra","display_name":"GPT-6.1 Terra","visibility":"list"},
              {"slug":"gpt-6-luna","display_name":"GPT-6 Luna","visibility":"list"},
              {"slug":"gpt-6.1-terra","display_name":"GPT-6.1 Terra","visibility":"list"}
            ]}
            """.trimIndent(),
        )
        val models = ProviderCatalog.models(ProviderKind.OPENAI, "oauth-token", client, server.url("/v1/"))
        assertEquals(listOf("gpt-6.1-terra", "gpt-6.2-astra", "gpt-5.6-terra", "gpt-6.2-sol", "gpt-6-luna"), models.map { it.id })
        assertTrue(models.all { it.created == null })
        assertEquals(models[0], ProviderKind.OPENAI.preferredModel(models))
    }

    @Test
    fun `a ChatGPT plan with no Terra still leads with Sol, and one with neither keeps the server's order`() = runBlocking {
        json(
            """
            {"models":[
              {"slug":"gpt-6-luna","display_name":"GPT-6 Luna","visibility":"list"},
              {"slug":"gpt-6.2-sol","display_name":"GPT-6.2 Sol","visibility":"list"}
            ]}
            """.trimIndent(),
        )
        val first = ProviderCatalog.models(ProviderKind.OPENAI, "oauth-token", client, server.url("/v1/"))
        assertEquals(listOf("gpt-6.2-sol", "gpt-6-luna"), first.map { it.id })

        json(
            """
            {"models":[
              {"slug":"gpt-6-luna","display_name":"GPT-6 Luna","visibility":"list"},
              {"slug":"gpt-6.2-astra","display_name":"GPT-6.2 Astra","visibility":"list"}
            ]}
            """.trimIndent(),
        )
        val second = ProviderCatalog.models(ProviderKind.OPENAI, "oauth-token", client, server.url("/v1/"))
        assertEquals(listOf("gpt-6-luna", "gpt-6.2-astra"), second.map { it.id })
        assertEquals("gpt-6-luna", ProviderKind.OPENAI.preferredModel(second)?.id)
    }

    @Test
    fun `a plan's models keep the server's order, with what each entry says about itself`() = runBlocking {
        json(
            """
            {"models":[
              {"slug":"gpt-6-luna","display_name":"","supported_reasoning_levels":[]},
              {"slug":"gpt-6.2-astra","display_name":"Astra","max_input_tokens":272000,"supported_reasoning_levels":[{"effort":"low"}]},
              {"id":"gpt-4.1","visibility":"list"},
              {"slug":"gpt-6.2-sol","visibility":"list","context_window":500000,"max_input_tokens":1},
              {"slug":"gpt-6-luna","display_name":"Luna again"},
              {"slug":"gpt-6.1-terra","visibility":"hidden"},
              {"display_name":"No slug"},
              "not an entry"
            ]}
            """.trimIndent(),
        )
        val models = ProviderCatalog.models({ "at_plan" }, client, server.url("/v1/"))
        // The plan's one Terra is hidden, so Sol is where a connection starts.
        assertEquals("the preferred model first, then the server's order, each once", listOf("gpt-6.2-sol", "gpt-6-luna", "gpt-6.2-astra", "gpt-4.1"), models.map { it.id })
        val luna = models[1]
        assertEquals("an empty name is made from the slug", "GPT-6 Luna", luna.displayName)
        assertFalse("no reasoning levels is no effort setting", luna.supportsEffort)
        assertEquals(1_050_000, luna.contextSize)
        assertEquals("Astra", models[2].displayName)
        assertEquals(272_000, models[2].contextSize)
        assertTrue(models[2].supportsEffort)
        assertFalse("absent, the name decides", models[3].supportsEffort)
        assertEquals("GPT-4.1", models[3].displayName)
        assertEquals("the window before the input limit", 500_000, models[0].contextSize)
        assertTrue(models[0].supportsEffort)
        assertTrue(models.all { it.created == null })

        val sent = server.takeRequest()
        assertEquals("/v1/models", sent.url.encodedPath)
        assertEquals("Bearer at_plan", sent.headers["Authorization"])
    }

    @Test
    fun `a plan's list is asked for again with a refreshed token, once`() = runBlocking {
        respond { request -> if (request.headers["Authorization"] == "Bearer expired_token") refusal(401) else MockResponse.Builder().body(planModels).build() }
        val tokens = Tokens()
        assertEquals(listOf("gpt-6.1-terra", "gpt-6.2-sol"), ProviderCatalog.models(tokens.provider, client, server.url("/v1/")).map { it.id })
        assertEquals(2, server.requestCount)
        assertEquals(listOf("expired_token"), tokens.rejected)
    }

    @Test
    fun `nothing that goes wrong listing a plan's models speaks of a key`() = runBlocking {
        suspend fun failure(tokenProvider: ProviderToken = { "at_plan" }): ProviderCatalog.Failure = try {
            ProviderCatalog.models(tokenProvider, client, server.url("/v1/"))
            throw AssertionError("the list must fail")
        } catch (failure: ProviderCatalog.Failure) {
            failure
        }
        val told = ArrayList<ProviderCatalog.Failure>()

        // Refused, with a sign-in that has no newer token to offer.
        server.enqueue(refusal(401))
        told += failure()
        assertEquals(ProviderCatalog.Failure.SignInExpired, told.last())
        assertEquals("Your ChatGPT sign-in expired. Sign in again in Settings › Ask AI.", told.last().message(ProviderKind.OPENAI))
        assertEquals(1, server.requestCount)

        // Refused again with the refreshed token.
        server.enqueue(refusal(401))
        server.enqueue(refusal(401))
        told += failure(Tokens().provider)
        assertEquals(ProviderCatalog.Failure.SignInExpired, told.last())
        assertEquals(3, server.requestCount)

        server.enqueue(refusal(403, code = "missing_scope"))
        told += failure()
        assertEquals(ProviderCatalog.Failure.PlanCannotListModels, told.last())

        json("""{"models":[{"slug":"gpt-6.2-sol","visibility":"hide"},{"slug":"gpt-image-1"}]}""")
        told += failure()
        assertEquals(ProviderCatalog.Failure.PlanHasNoModels, told.last())
        json("""{"object":"list","data":[{"id":"tts-1","object":"model"}]}""")
        told += failure()
        assertEquals(ProviderCatalog.Failure.PlanHasNoModels, told.last())

        server.enqueue(refusal(429, code = "subscription_sharing_usage_limit_exceeded"))
        told += failure()
        assertEquals(ProviderCatalog.Failure.Other(ProviderHttp.CHATGPT_USAGE_LIMIT), told.last())
        server.enqueue(refusal(429, code = "insufficient_quota", type = "insufficient_quota"))
        told += failure()
        assertEquals(
            ProviderCatalog.Failure.Other("You've reached your ChatGPT plan's usage limit for now. Try again later, or choose another way to answer."),
            told.last(),
        )
        server.enqueue(refusal(429, type = "requests"))
        told += failure()
        assertEquals(ProviderCatalog.Failure.Other("ChatGPT is limiting how often you can ask. Try again in a minute."), told.last())

        json("""{"neither":"shape"}""")
        told += failure()
        assertEquals(ProviderCatalog.Failure.Unreachable, told.last())

        // A sign-in that cannot produce a token fails the list without asking for it.
        val before = server.requestCount
        told += failure { throw AskFailure.SignInExpired }
        assertEquals(ProviderCatalog.Failure.SignInExpired, told.last())
        told += failure { throw AskFailure.ProviderUnreachable }
        assertEquals(ProviderCatalog.Failure.Unreachable, told.last())
        told += failure { throw AskFailure.Other(OpenAiTokenProvider.NOT_SAVED) }
        assertEquals(ProviderCatalog.Failure.Other(OpenAiTokenProvider.NOT_SAVED), told.last())
        assertEquals(before, server.requestCount)

        for (failure in told) {
            val sentence = failure.message(ProviderKind.OPENAI)
            for (word in listOf("key", "credit", "spending")) assertFalse("\"$word\" in: $sentence", word in sentence.lowercase())
        }
    }

    @Test
    fun `a key's list fails as it always did`() = runBlocking {
        suspend fun failure(): ProviderCatalog.Failure = try {
            ProviderCatalog.models(ProviderKind.OPENAI, "sk-test-1", client, server.url("/v1/"))
            throw AssertionError("the list must fail")
        } catch (failure: ProviderCatalog.Failure) {
            failure
        }
        server.enqueue(refusal(401))
        assertEquals(ProviderCatalog.Failure.KeyRefused, failure())
        assertEquals("a refused key is not asked with again", 1, server.requestCount)
        assertEquals("OpenAI didn't accept that key. Check it was copied whole.", ProviderCatalog.Failure.KeyRefused.message(ProviderKind.OPENAI))
        server.enqueue(refusal(403, code = "missing_scope"))
        assertEquals(ProviderCatalog.Failure.CannotListModels, failure())
        // A key answered in the plan's shape, with nothing in it Ask can use.
        json("""{"models":[{"slug":"gpt-image-1"}]}""")
        assertEquals(ProviderCatalog.Failure.NoModels, failure())
        json("""{"object":"list","data":[]}""")
        assertEquals(ProviderCatalog.Failure.NoModels, failure())
        assertEquals("That key can't use any model the app can ask with.", ProviderCatalog.Failure.NoModels.message(ProviderKind.OPENAI))
        server.enqueue(refusal(429, type = "requests"))
        assertEquals(
            ProviderCatalog.Failure.Other("OpenAI is limiting how often your key can ask. Try again in a minute."),
            failure(),
        )
    }
}
