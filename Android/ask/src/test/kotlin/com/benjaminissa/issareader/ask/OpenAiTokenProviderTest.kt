package com.benjaminissa.issareader.ask

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import mockwebserver3.Dispatcher
import mockwebserver3.MockResponse
import mockwebserver3.MockWebServer
import mockwebserver3.RecordedRequest
import okhttp3.OkHttpClient
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.IOException
import java.time.Instant
import java.util.Collections
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

/**
 * The token a signed-in reader's questions share: refreshed once however many
 * ask at once, never left half-refreshed, and never used unsaved. The first
 * test is Swift's `tokenProviderRefreshesExpiredSession`; the rest hold the
 * rules a rotating refresh token needs. Every token is a fake.
 */
class OpenAiTokenProviderTest {
    private val server = MockWebServer().apply { start() }
    private val client = OkHttpClient.Builder().retryOnConnectionFailure(false).build()
    private val now: Instant = Instant.ofEpochSecond(1_800_000_000)
    private val saved: MutableList<OpenAiOAuthSession> = Collections.synchronizedList(ArrayList())

    @After
    fun tearDown() {
        server.close()
    }

    private fun session(accessToken: String = "at_1", refreshToken: String? = "rt_1", expiresIn: Long = 3600) = OpenAiOAuthSession(
        accessToken, refreshToken, now.plusSeconds(expiresIn), clientId = "oaiapp_123", hostId = "urn:uuid:host-1", accountEmail = "reader@example.com",
    )

    private fun providerFor(
        session: OpenAiOAuthSession,
        onUpdate: suspend (OpenAiOAuthSession) -> Unit = { saved += it },
    ) = OpenAiTokenProvider(session, client, server.url("/api/accounts/oauth/token"), now = { now }, onUpdate = onUpdate)

    /**
     * A token endpoint that rotates: the nth refresh is answered with
     * `at_(n+1)` and `rt_(n+1)`, so a second refresh would show as a
     * different token as well as a second request. The answer comes after
     * [delayMillis], and not before [gate] opens; [arrived] says a refresh
     * has been received.
     */
    private fun rotating(delayMillis: Long = 0, arrived: CountDownLatch? = null, gate: CountDownLatch? = null): AtomicInteger {
        val refreshes = AtomicInteger()
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                val next = refreshes.incrementAndGet() + 1
                arrived?.countDown()
                gate?.await(20, TimeUnit.SECONDS)
                return MockResponse.Builder()
                    .setHeader("Content-Type", "application/json")
                    .body("""{"access_token":"at_$next","refresh_token":"rt_$next","expires_in":3600}""")
                    .headersDelay(delayMillis, TimeUnit.MILLISECONDS)
                    .build()
            }
        }
        return refreshes
    }

    private fun json(body: String, status: Int = 200) {
        server.enqueue(MockResponse.Builder().code(status).setHeader("Content-Type", "application/json").body(body).build())
    }

    private suspend fun failure(block: suspend () -> Unit): Throwable? = try {
        block()
        null
    } catch (cancelled: CancellationException) {
        throw cancelled
    } catch (error: Throwable) {
        error
    }

    @Test
    fun `OpenAITokenProvider rotates expired tokens once and notifies persistence callback`() = runBlocking {
        json("""{"access_token":"at_rotated_2","refresh_token":"rt_rotated_2","expires_in":3600}""")
        val provider = providerFor(session(accessToken = "at_old", refreshToken = "rt_old", expiresIn = -10))

        assertEquals("at_rotated_2", provider.accessToken())
        assertEquals("rt_rotated_2", saved.single().refreshToken)
        assertEquals("reader@example.com", saved.single().accountEmail)
        assertEquals(saved.single(), provider.currentSession())

        // A second call within its lifetime uses the token it has, with no request.
        assertEquals("at_rotated_2", provider.accessToken())
        assertEquals(1, server.requestCount)
        assertEquals("refresh_token=rt_old", server.takeRequest().body!!.utf8().split("&").single { it.startsWith("refresh_token=") })
    }

    @Test
    fun `a token with time left is handed out as it is`() = runBlocking {
        val provider = providerFor(session())
        assertEquals("at_1", provider.accessToken())
        // Refused, a caller says — but with a token the session has already moved on from.
        assertEquals("at_1", provider.accessToken(rejected = "at_0"))
        assertEquals(0, server.requestCount)
        assertTrue(saved.isEmpty())
    }

    @Test
    fun `many questions at once with an expiring token refresh it once, and all use the new one`() = runBlocking {
        val refreshes = rotating(delayMillis = 300)
        // Inside the leeway: not expired yet, but refreshed first.
        val provider = providerFor(session(expiresIn = 90))
        val tokens = (1..24).map { async(Dispatchers.Default) { provider.accessToken() } }.awaitAll()
        assertEquals("exactly one refresh reached the server", 1, server.requestCount)
        assertEquals(1, refreshes.get())
        assertEquals(List(24) { "at_2" }, tokens)
        assertEquals("saved once", listOf("rt_2"), saved.map { it.refreshToken })
        assertEquals("the one refresh spent the old refresh token", "rt_1", refreshTokenSent(server.takeRequest()))
    }

    @Test
    fun `a token two questions were both refused with is refreshed once`() = runBlocking {
        rotating(delayMillis = 300)
        val provider = providerFor(session())
        val tokens = (1..8).map { async(Dispatchers.Default) { provider.accessToken(rejected = "at_1") } }.awaitAll()
        assertEquals(1, server.requestCount)
        assertEquals(List(8) { "at_2" }, tokens)
    }

    @Test
    fun `a refusal reported after another question already refreshed does not refresh again`() = runBlocking {
        rotating()
        val provider = providerFor(session())
        // The first question's 401 refreshes.
        assertEquals("at_2", provider.accessToken(rejected = "at_1"))
        assertEquals(1, server.requestCount)
        // The second question was refused with the same old token, and reports it late.
        assertEquals("at_2", provider.accessToken(rejected = "at_1"))
        assertEquals("no second request", 1, server.requestCount)
        // Only the token now in use being refused refreshes again.
        assertEquals("at_3", provider.accessToken(rejected = "at_2"))
        assertEquals(2, server.requestCount)
        assertEquals(listOf("rt_2", "rt_3"), saved.map { it.refreshToken })
    }

    @Test
    fun `two answers at once, both refused, reach the token endpoint once between them`() = runBlocking {
        val refreshes = AtomicInteger()
        val answers = AtomicInteger()
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse = when {
                request.url.encodedPath == "/api/accounts/oauth/token" -> {
                    refreshes.incrementAndGet()
                    MockResponse.Builder().setHeader("Content-Type", "application/json")
                        .body("""{"access_token":"at_2","refresh_token":"rt_2"}""").headersDelay(200, TimeUnit.MILLISECONDS).build()
                }
                request.headers["Authorization"] == "Bearer at_1" ->
                    MockResponse.Builder().code(401).body("""{"error":{"message":"expired","type":"invalid_request_error"}}""").build()
                else -> {
                    answers.incrementAndGet()
                    MockResponse.Builder().setHeader("Content-Type", "text/event-stream").body(
                        "event: response.output_text.delta\ndata: {\"type\":\"response.output_text.delta\",\"delta\":\"Answered.\"}\n\n" +
                            "event: response.completed\ndata: {\"type\":\"response.completed\",\"response\":{}}\n\n",
                    ).build()
                }
            }
        }
        val provider = providerFor(session())
        val gpt = ProviderModel(id = "gpt-6.2-sol", displayName = "GPT-6.2 Sol", contextSize = 1_050_000, supportsEffort = true)
        val model = ProviderAnswerModel(ProviderKind.OPENAI, gpt, tokenProvider = provider::accessToken, client = client, baseUrl = server.url("/v1/"))
        val answered = (1..4).map {
            async(Dispatchers.Default) { model.answer("Rules.", "Hi", emptyList(), AskGenerationOptions()).toList().last() }
        }.awaitAll()
        assertEquals(List(4) { "Answered." }, answered)
        assertEquals("one refresh for all four", 1, refreshes.get())
        assertEquals(4, answers.get())
    }

    @Test
    fun `a refresh refused because the client is unknown says so once, and the sign-in has expired all the same`() = runBlocking {
        val forgotten = AtomicInteger()
        val provider = OpenAiTokenProvider(
            session(expiresIn = -10), client, server.url("/api/accounts/oauth/token"), now = { now },
            onClientUnknown = { forgotten.incrementAndGet() },
            onUpdate = { saved += it },
        )

        // An ordinary refusal says nothing about the client.
        json("""{"error":"invalid_grant"}""", status = 400)
        assertEquals(AskFailure.SignInExpired, failure { provider.accessToken() })
        assertEquals(0, forgotten.get())
        // Nor does a bad minute.
        json("""{"error":"invalid_client"}""", status = 503)
        assertEquals(AskFailure.ProviderUnreachable, failure { provider.accessToken() })
        assertEquals(0, forgotten.get())

        json("""{"error":"invalid_client"}""", status = 401)
        assertEquals(AskFailure.SignInExpired, failure { provider.accessToken() })
        assertEquals(1, forgotten.get())
        json("""{"error":"unauthorized_client"}""", status = 400)
        assertEquals(AskFailure.SignInExpired, failure { provider.accessToken() })
        assertEquals(2, forgotten.get())
        assertTrue("nothing was saved by a refresh that failed", saved.isEmpty())

        // A hook that throws does not change what the reader is told.
        val throwing = OpenAiTokenProvider(
            session(expiresIn = -10), client, server.url("/api/accounts/oauth/token"), now = { now },
            onClientUnknown = { throw IOException("preferences unavailable") },
            onUpdate = { saved += it },
        )
        json("""{"error":"invalid_client"}""", status = 401)
        assertEquals(AskFailure.SignInExpired, failure { throwing.accessToken() })
    }

    @Test
    fun `a sign-in OpenAI will not renew has expired, and one it could not ask about has not`() = runBlocking {
        val provider = providerFor(session(expiresIn = -10))

        json("""{"error":"invalid_grant"}""", status = 400)
        assertEquals(AskFailure.SignInExpired, failure { provider.accessToken() })
        json("""{"error":"invalid_client"}""", status = 401)
        assertEquals(AskFailure.SignInExpired, failure { provider.accessToken() })

        // A bad minute at OpenAI is not the end of the sign-in.
        for (status in listOf(500, 503, 429, 408)) {
            json("""{"error":"server_error"}""", status = status)
            assertEquals("$status", AskFailure.ProviderUnreachable, failure { provider.accessToken() })
        }
        json("""{"token_type":"Bearer"}""")
        assertEquals(AskFailure.ProviderUnreachable, failure { provider.accessToken() })

        assertEquals("a failed refresh leaves the session as it was", "rt_1", provider.currentSession().refreshToken)
        assertTrue(saved.isEmpty())

        // With no refresh token there is nothing to renew with, and nothing is sent.
        val before = server.requestCount
        assertEquals(AskFailure.SignInExpired, failure { providerFor(session(refreshToken = null, expiresIn = -10)).accessToken() })
        assertEquals(before, server.requestCount)

        server.close()
        assertEquals(AskFailure.ProviderUnreachable, failure { provider.accessToken() })
    }

    @Test
    fun `a renewed session that could not be saved fails the question, and is saved before it is used`() = runBlocking {
        rotating()
        var storageWorks = false
        val provider = providerFor(session(expiresIn = -10)) { updated ->
            if (!storageWorks) throw IOException("disk full")
            saved += updated
        }

        assertEquals(AskFailure.Other(OpenAiTokenProvider.NOT_SAVED), failure { provider.accessToken() })
        assertEquals(1, server.requestCount)
        // Still failing: the token is not handed out, and the refresh token just spent is not spent again.
        assertEquals(AskFailure.Other(OpenAiTokenProvider.NOT_SAVED), failure { provider.accessToken() })
        assertEquals(AskFailure.Other(OpenAiTokenProvider.NOT_SAVED), failure { provider.accessToken(rejected = "at_1") })
        assertEquals("no second refresh", 1, server.requestCount)
        assertTrue(saved.isEmpty())

        storageWorks = true
        assertEquals("at_2", provider.accessToken())
        assertEquals(listOf("rt_2"), saved.map { it.refreshToken })
        assertEquals("at_2", provider.accessToken())
        assertEquals("saved once, and not again", 1, saved.size)
        assertEquals(1, server.requestCount)
    }

    @Test
    fun `a question cancelled while its refresh is in flight does not lose the new refresh token`() = runBlocking {
        val arrived = CountDownLatch(1)
        rotating(delayMillis = 400, arrived = arrived)
        val provider = providerFor(session(expiresIn = -10))
        val asking = launch(Dispatchers.Default) { provider.accessToken() }
        assertTrue("the refresh was sent", arrived.await(10, TimeUnit.SECONDS))
        // The old refresh token is spent from here on.
        withTimeout(10_000) { asking.cancelAndJoin() }
        assertTrue(asking.isCancelled)
        assertEquals("the answer was read and saved all the same", listOf("rt_2"), saved.map { it.refreshToken })
        assertEquals("at_2", provider.accessToken())
        assertEquals(1, server.requestCount)
    }

    @Test
    fun `a question cancelled while it waits its turn just stops`() = runBlocking {
        val arrived = CountDownLatch(1)
        val gate = CountDownLatch(1)
        rotating(arrived = arrived, gate = gate)
        val provider = providerFor(session(expiresIn = -10))
        val first = async(Dispatchers.Default) { provider.accessToken() }
        assertTrue(arrived.await(10, TimeUnit.SECONDS))
        val waiting = launch(Dispatchers.Default) { provider.accessToken() }
        // The refresh cannot finish until the gate opens, so a waiter that
        // stops now did not wait for it.
        withTimeout(10_000) { waiting.cancelAndJoin() }
        assertTrue(waiting.isCancelled)
        gate.countDown()
        assertEquals("at_2", first.await())
        assertEquals(1, server.requestCount)
        assertEquals(1, saved.size)
    }

    @Test
    fun `signing out ends the provider, after any refresh in flight`() = runBlocking {
        val arrived = CountDownLatch(1)
        rotating(delayMillis = 300, arrived = arrived)
        val provider = providerFor(session(expiresIn = -10))
        val asking = async(Dispatchers.Default) { provider.accessToken() }
        assertTrue(arrived.await(10, TimeUnit.SECONDS))

        val last = provider.retire()
        assertEquals("the session to revoke is the one the refresh ended with", "rt_2", last.refreshToken)
        assertEquals("at_2", asking.await())
        assertEquals(1, saved.size)

        // From here nothing is handed out, refreshed or saved.
        assertEquals(AskFailure.SignInExpired, failure { provider.accessToken() })
        assertEquals(AskFailure.SignInExpired, failure { provider.accessToken(rejected = "at_2") })
        assertEquals(1, server.requestCount)
        assertEquals(1, saved.size)
        assertNull(failure { provider.retire() })
    }

    private fun refreshTokenSent(request: RecordedRequest): String =
        request.body!!.utf8().split("&").single { it.startsWith("refresh_token=") }.substringAfter("=")
}
