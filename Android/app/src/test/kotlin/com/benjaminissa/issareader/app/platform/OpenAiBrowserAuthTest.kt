package com.benjaminissa.issareader.app.platform

import com.benjaminissa.issareader.ask.OpenAiOAuth
import com.benjaminissa.issareader.ask.OpenAiOAuthSession
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import mockwebserver3.Dispatcher
import mockwebserver3.MockResponse
import mockwebserver3.MockWebServer
import mockwebserver3.RecordedRequest
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.OkHttpClient
import okhttp3.Request
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Rule
import org.junit.Test
import org.junit.rules.Timeout
import java.io.IOException
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.util.Collections
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import kotlin.concurrent.thread

/**
 * A whole ChatGPT sign-in: the listener, the page, the hold on the process and
 * the exchange, against a local server standing where `auth.openai.com`
 * stands, with a plain HTTP client where the browser would be. Every code and
 * token is a fake.
 */
class OpenAiBrowserAuthTest {
    private val server = MockWebServer().apply { start() }
    private val client = OkHttpClient.Builder().retryOnConnectionFailure(false).build()

    /** The browser: follows no redirect on its own, so each hop can be looked at. */
    private val browser = OkHttpClient.Builder().followRedirects(false).retryOnConnectionFailure(false).build()

    /** Nothing here waits for long: a test still running after this has hung, and fails instead. */
    @get:Rule val timeout: Timeout = Timeout.seconds(120)

    @After
    fun tearDown() {
        server.close()
    }

    /** What the browser was shown at the end: the listener's answer to the redirect. */
    private class Landed(val status: Int, val location: String?, val body: String)

    /**
     * The sign-in page: a browser that opens the address, is redirected by the
     * authorize endpoint, and asks the loopback listener for where it was sent.
     */
    private inner class Page(
        private val refusal: String? = null,
        /** Requests made of the listener before the redirect is followed: something else on the phone. */
        private val probes: List<String> = emptyList(),
        /** Whether the browser ever asks for the page: false is a tab closed before it loaded. */
        private val loads: Boolean = true,
    ) : SignInPage {
        @Volatile var opened: HttpUrl? = null
        @Volatile var landed: Landed? = null
        val probed: MutableList<Int> = Collections.synchronizedList(ArrayList())
        val returns = AtomicInteger()
        val finished = CountDownLatch(1)

        /** The loopback port the app asked to be sent back to. */
        val port: Int get() = opened!!.queryParameter("redirect_uri")!!.toHttpUrl().port

        override fun open(url: HttpUrl): String? {
            opened = url
            if (refusal != null) return refusal
            if (!loads) return null
            thread(isDaemon = true) {
                try {
                    val redirect = browser.newCall(Request.Builder().url(url).build()).execute().use { it.header("Location")!! }
                    val callback = redirect.toHttpUrl()
                    for (probe in probes) {
                        val target = callback.newBuilder().encodedPath("/").query(null).build().toString().dropLast(1) + probe
                        probed += browser.newCall(Request.Builder().url(target).build()).execute().use { it.code }
                    }
                    landed = browser.newCall(Request.Builder().url(redirect).build()).execute().use { response ->
                        Landed(response.code, response.header("Location"), response.body.string())
                    }
                } finally {
                    finished.countDown()
                }
            }
            return null
        }

        override fun returnToApp() {
            returns.incrementAndGet()
        }
    }

    /** A hold on the process that counts, or is refused. */
    private class Hold(private val refused: Boolean = false) : ProcessHold {
        val acquired = AtomicInteger()
        val released = AtomicInteger()

        override suspend fun acquire(): AutoCloseable? {
            if (refused) return null
            acquired.incrementAndGet()
            return AutoCloseable { released.incrementAndGet() }
        }
    }

    private val requests: MutableList<RecordedRequest> = Collections.synchronizedList(ArrayList())

    /**
     * OpenAI: the authorize endpoint sends the browser back with [answer]
     * appended to the redirect address it was given, and the token endpoint
     * answers [tokenStatus].
     */
    private fun openAi(
        answer: (state: String) -> String = { state -> "code=c0de-1&state=$state&client_id=oaiapp_issued" },
        tokenStatus: Int = 200,
        tokenGate: CountDownLatch? = null,
        tokenArrived: CountDownLatch? = null,
    ) {
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                requests += request
                val url = request.url
                return when (url.encodedPath) {
                    "/api/accounts/authorize" -> MockResponse.Builder()
                        .code(302)
                        .setHeader("Location", "${url.queryParameter("redirect_uri")}?${answer(url.queryParameter("state")!!)}")
                        .build()
                    "/api/accounts/oauth/token" -> {
                        tokenArrived?.countDown()
                        tokenGate?.await(20, TimeUnit.SECONDS)
                        MockResponse.Builder()
                            .code(tokenStatus)
                            .setHeader("Content-Type", "application/json")
                            .body("""{"access_token":"at_1","refresh_token":"rt_1","expires_in":3600}""")
                            .build()
                    }
                    "/api/accounts/oauth/revoke" -> MockResponse.Builder().code(200).build()
                    else -> MockResponse.Builder().code(404).build()
                }
            }
        }
    }

    private fun auth(page: SignInPage, hold: ProcessHold, waitMillis: Long = 20_000) = OpenAiBrowserAuth(
        page,
        hold,
        OpenAiSignInWire(
            authorizeEndpoint = server.url("/api/accounts/authorize"),
            exchange = { callback, request -> OpenAiOAuth.exchangeCode(callback, request, client, server.url("/api/accounts/oauth/token")) },
        ),
        waitMillis,
    )

    /** How often a sign-in said OpenAI had answered it. */
    private val answered = AtomicInteger()

    private suspend fun OpenAiBrowserAuth.signIn(hostId: String, existingClientId: String?): OpenAiOAuthSession =
        signIn(hostId, existingClientId) { answered.incrementAndGet() }

    private fun form(request: RecordedRequest): Map<String, String> =
        "http://form/?${request.body!!.utf8()}".toHttpUrl().let { url -> url.queryParameterNames.associateWith { url.queryParameter(it)!! } }

    private fun requestsTo(path: String): List<RecordedRequest> = requests.toList().filter { it.url.encodedPath == path }

    private fun refusesConnections(port: Int): Boolean = try {
        Socket().use { it.connect(InetSocketAddress(InetAddress.getByAddress(byteArrayOf(127, 0, 0, 1)), port), 1_000) }
        false
    } catch (_: IOException) {
        true
    }

    private inline fun <reified T : Throwable> thrown(block: () -> Unit): T {
        try {
            block()
        } catch (error: Throwable) {
            if (error is T) return error
            throw error
        }
        fail("nothing was thrown")
        throw IllegalStateException()
    }

    // The whole of it

    @Test
    fun `a sign-in opens the page, answers the redirect, and trades the code for the session`() = runBlocking {
        openAi()
        val page = Page()
        val hold = Hold()

        val session: OpenAiOAuthSession = withTimeout(20_000) { auth(page, hold).signIn("urn:uuid:host-1", existingClientId = null) }

        // The page OpenAI was asked for.
        val opened = page.opened!!
        assertEquals("/api/accounts/authorize", opened.encodedPath)
        assertEquals("dynamic_agent_client", opened.queryParameter("client_id"))
        assertEquals("urn:uuid:host-1", opened.queryParameter("ext_agent_host_id"))
        val redirect = opened.queryParameter("redirect_uri")!!
        assertTrue("the loopback address by its number, on a port, and the callback path", Regex("http://127\\.0\\.0\\.1:\\d+/auth/callback").matches(redirect))

        // The browser was sent on to the app's own link, with a page that says so.
        assertTrue(page.finished.await(10, TimeUnit.SECONDS))
        val landed = page.landed!!
        assertEquals(302, landed.status)
        assertEquals("issareader://openai-auth/done", landed.location)
        assertTrue(landed.body, landed.body.endsWith("<p>Signed in. Returning to Issa Reader…</p>"))
        assertEquals("and the app came forward itself", 1, page.returns.get())

        // The code was traded with the verifier the challenge was made from.
        val exchange = form(requestsTo("/api/accounts/oauth/token").single())
        assertEquals("authorization_code", exchange["grant_type"])
        assertEquals("c0de-1", exchange["code"])
        assertEquals("oaiapp_issued", exchange["client_id"])
        assertEquals(redirect, exchange["redirect_uri"])
        assertEquals(opened.queryParameter("code_challenge"), OpenAiOAuth.Pkce.challenge(exchange.getValue("code_verifier")))

        assertEquals("at_1", session.accessToken)
        assertEquals("rt_1", session.refreshToken)
        assertEquals("oaiapp_issued", session.clientId)
        assertEquals("urn:uuid:host-1", session.hostId)

        assertEquals("OpenAI's answer was said to have come, once", 1, answered.get())

        // And nothing is left running.
        assertEquals(1, hold.acquired.get())
        assertEquals(1, hold.released.get())
        assertTrue("the port is closed", refusesConnections(page.port))
        assertTrue("nothing was revoked", requestsTo("/api/accounts/oauth/revoke").isEmpty())
    }

    @Test
    fun `a second sign-in sends the client id the first was issued`() = runBlocking {
        // On re-authorisation OpenAI's redirect need not name the client again.
        openAi(answer = { state -> "code=c0de-2&state=$state" })
        val page = Page()

        val session = withTimeout(20_000) { auth(page, Hold()).signIn("urn:uuid:host-1", existingClientId = "oaiapp_known") }

        assertEquals("oaiapp_known", page.opened!!.queryParameter("client_id"))
        assertNull("the name is a first registration's", page.opened!!.queryParameter("agent_name_hint"))
        assertEquals("oaiapp_known", form(requestsTo("/api/accounts/oauth/token").single())["client_id"])
        assertEquals("oaiapp_known", session.clientId)
    }

    @Test
    fun `requests that do not know the state neither end the sign-in nor change its answer`() = runBlocking {
        openAi()
        // Something else on the phone, asking first: a guessed code, a made-up refusal, a look around.
        val page = Page(probes = listOf("/auth/callback?code=stolen&state=guess", "/auth/callback?error=access_denied&error_description=Call+now", "/"))

        val session = withTimeout(20_000) { auth(page, Hold()).signIn("urn:uuid:host-1", null) }

        assertTrue(page.finished.await(10, TimeUnit.SECONDS))
        assertEquals(listOf(404, 404, 404), page.probed.toList())
        assertEquals("the real code was the one traded", "c0de-1", form(requestsTo("/api/accounts/oauth/token").single())["code"])
        assertEquals("at_1", session.accessToken)
    }

    // The ways it does not finish

    @Test
    fun `OpenAI's refusal ends the sign-in as a refusal, and the browser is shown a page that says nothing of it`() = runBlocking {
        openAi(answer = { state -> "error=access_denied&error_description=Call+555+0100&state=$state" })
        val page = Page()
        val hold = Hold()

        val failure = thrown<OpenAiOAuth.Failure.ProviderError> { withTimeout(20_000) { auth(page, hold).signIn("urn:uuid:host-1", null) } }

        assertEquals("access_denied", failure.code)
        assertEquals("ChatGPT sign-in wasn't approved.", failure.userMessage)
        assertEquals("a refusal is an answer", 1, answered.get())
        assertTrue(page.finished.await(10, TimeUnit.SECONDS))
        assertEquals("issareader://openai-auth/done", page.landed!!.location)
        assertTrue(page.landed!!.body.endsWith("<p>You can go back to Issa Reader now.</p>"))
        assertEquals(1, page.returns.get())
        assertTrue("no code, so nothing to trade", requestsTo("/api/accounts/oauth/token").isEmpty())
        assertEquals(1, hold.released.get())
        assertTrue(refusesConnections(page.port))
    }

    @Test
    fun `a client OpenAI no longer knows is said as one to set up again`() = runBlocking {
        openAi(answer = { state -> "error=invalid_client&state=$state" })
        val failure = thrown<OpenAiOAuth.Failure.ProviderError> {
            withTimeout(20_000) { auth(Page(), Hold()).signIn("urn:uuid:host-1", "oaiapp_gone") }
        }
        assertTrue(failure.needsNewClient)
        assertEquals("ChatGPT sign-in needs to be set up again. Try signing in once more.", failure.userMessage)
    }

    @Test
    fun `a token endpoint that refuses the code fails the sign-in and leaves nothing running`() = runBlocking {
        openAi(tokenStatus = 400)
        val page = Page()
        val hold = Hold()

        val failure = thrown<OpenAiOAuth.Failure.TokenExchangeFailed> { withTimeout(20_000) { auth(page, hold).signIn("urn:uuid:host-1", null) } }

        assertEquals(400, failure.status)
        assertEquals(1, hold.released.get())
        assertTrue(refusesConnections(page.port))
    }

    @Test
    fun `a process the system will not keep running is a listener that could not start, and no page is opened`() = runBlocking {
        openAi()
        val page = Page()

        val failure = thrown<OpenAiOAuth.Failure> { auth(page, Hold(refused = true)).signIn("urn:uuid:host-1", null) }

        assertEquals(OpenAiOAuth.Failure.CouldNotStartListener, failure)
        assertEquals(0, answered.get())
        assertNull("the browser was never opened", page.opened)
        assertTrue(requests.isEmpty())
    }

    @Test
    fun `with nothing to open the page, the sign-in says so and stops listening`() = runBlocking {
        openAi()
        val page = Page(refusal = "There is no browser.")
        val hold = Hold()

        val failure = thrown<OpenAiOAuth.Failure.CouldNotOpenBrowser> { auth(page, hold).signIn("urn:uuid:host-1", null) }

        assertEquals("There is no browser.", failure.userMessage)
        assertEquals(1, hold.acquired.get())
        assertEquals(1, hold.released.get())
        assertTrue(refusesConnections(page.port))
    }

    @Test
    fun `a page that never answers ends as a sign-in cancelled, when the wait is up`() = runBlocking {
        openAi()
        // The tab was closed before it loaded: nothing ever comes back.
        val page = Page(loads = false)
        val hold = Hold()

        val failure = thrown<OpenAiOAuth.Failure> { withTimeout(20_000) { auth(page, hold, waitMillis = 300).signIn("urn:uuid:host-1", null) } }

        assertEquals(OpenAiOAuth.Failure.Cancelled, failure)
        assertEquals("nothing ever came back", 0, answered.get())
        assertEquals(0, page.returns.get())
        assertEquals(1, hold.released.get())
        assertTrue(refusesConnections(page.port))
    }

    @Test
    fun `cancelling while the browser is open stops listening and lets the process go`() = runBlocking {
        openAi()
        val page = Page(loads = false)
        val hold = Hold()
        val signingIn = async(Dispatchers.IO) { auth(page, hold).signIn("urn:uuid:host-1", null) }
        withTimeout(10_000) { while (page.opened == null || hold.acquired.get() == 0) kotlinx.coroutines.delay(10) }
        assertFalse("listening while it waits", refusesConnections(page.port))

        withTimeout(20_000) { signingIn.cancelAndJoin() }

        assertTrue(signingIn.isCancelled)
        assertEquals("nothing ever came back", 0, answered.get())
        assertEquals(1, hold.released.get())
        assertTrue(refusesConnections(page.port))
        assertTrue(requestsTo("/api/accounts/oauth/token").isEmpty())
    }

    /**
     * Once the code is sent OpenAI may have issued tokens. A Cancel arriving
     * then does not abandon the answer, and does not revoke here either: the
     * session goes back to the caller, which knows whether another sign-in is
     * being kept and so whether this one may be revoked.
     */
    @Test
    fun `cancelling while the code is being traded still hands back the session, unrevoked, for the caller to decide`() = runBlocking {
        val arrived = CountDownLatch(1)
        val gate = CountDownLatch(1)
        openAi(tokenArrived = arrived, tokenGate = gate)
        val page = Page()
        val hold = Hold()
        val handedBack = CompletableDeferred<OpenAiOAuthSession>()
        val signingIn = async(Dispatchers.IO) { handedBack.complete(auth(page, hold).signIn("urn:uuid:host-1", null)) }
        assertTrue("the code was sent", arrived.await(10, TimeUnit.SECONDS))

        // The reader's Cancel, with OpenAI's answer still on its way.
        signingIn.cancel()
        gate.countDown()
        withTimeout(20_000) { signingIn.join() }

        assertTrue(signingIn.isCancelled)
        assertEquals("the tokens just issued are not lost", "rt_1", withTimeout(5_000) { handedBack.await() }.refreshToken)
        assertEquals(1, answered.get())
        assertTrue("and nothing was revoked on the way", requestsTo("/api/accounts/oauth/revoke").isEmpty())
        assertEquals(1, hold.released.get())
        assertTrue(refusesConnections(page.port))
    }
}
