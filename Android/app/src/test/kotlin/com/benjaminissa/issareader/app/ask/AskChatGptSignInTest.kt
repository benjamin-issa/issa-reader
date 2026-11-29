package com.benjaminissa.issareader.app.ask

import com.benjaminissa.issareader.app.TestTokens
import com.benjaminissa.issareader.app.ask.AskHarness.Companion.boundary
import com.benjaminissa.issareader.app.ask.AskHarness.Companion.source
import com.benjaminissa.issareader.app.ui.ask.AskOriginLabel
import com.benjaminissa.issareader.app.ui.ask.AskOriginState
import com.benjaminissa.issareader.ask.AskAnswer
import com.benjaminissa.issareader.ask.AskAnswerer
import com.benjaminissa.issareader.ask.AskAvailability
import com.benjaminissa.issareader.ask.AskFailure
import com.benjaminissa.issareader.ask.OpenAiOAuth
import com.benjaminissa.issareader.ask.OpenAiOAuthSession
import com.benjaminissa.issareader.ask.OpenAiTokenProvider
import com.benjaminissa.issareader.ask.ProviderAnswerModel
import com.benjaminissa.issareader.ask.ProviderCatalog
import com.benjaminissa.issareader.ask.ProviderKind
import com.benjaminissa.issareader.ask.ProviderModel
import com.benjaminissa.issareader.ask.ProviderToken
import com.benjaminissa.issareader.ask.ScriptedAnswerModel
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import com.benjaminissa.issareader.core.auth.TokenPersisting
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import mockwebserver3.Dispatcher
import mockwebserver3.MockResponse
import mockwebserver3.MockWebServer
import mockwebserver3.RecordedRequest
import okhttp3.OkHttpClient
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Instant
import java.util.Collections
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

/**
 * Sign in with ChatGPT, as the coordinator runs it: nothing stored before the
 * reader agrees, one token provider for every question, renewed tokens sealed
 * through the keys, and a session revoked whenever it is dropped. The browser
 * is a script and OpenAI a local server; every token and address is a fake.
 */
class AskChatGptSignInTest {
    private val server = MockWebServer().apply { start() }
    private val client = OkHttpClient.Builder().retryOnConnectionFailure(false).build()

    private val sol = ProviderModel(id = "gpt-6.2-sol", displayName = "GPT-6.2 Sol", contextSize = 1_050_000, supportsEffort = true)
    private val luna = ProviderModel(id = "gpt-6-luna", displayName = "GPT-6 Luna", contextSize = 400_000)
    private val claude = ProviderModel(id = "claude-test", displayName = "Claude Test", contextSize = 200_000, supportsEffort = true)
    private val email = "reader@example.com"

    @After
    fun tearDown() {
        server.close()
    }

    private fun session(
        access: String = "at_1",
        refresh: String? = "rt_1",
        clientId: String = "oaiapp_issued",
        expiresIn: Long = 3600,
        email: String? = this.email,
    ) = OpenAiOAuthSession(access, refresh, Instant.now().plusSeconds(expiresIn), clientId, hostId = "urn:uuid:host-1", accountEmail = email)

    /** The browser, answering from a script and remembering what it was asked with. */
    private class Browser(var answer: suspend Browser.() -> OpenAiOAuthSession) : OpenAiSignInBrowser {
        val asked: MutableList<Pair<String, String?>> = Collections.synchronizedList(ArrayList())

        /** Says OpenAI sent the browser back, as the real one does before it acts on what came. */
        @Volatile var sayAnswered: () -> Unit = {}

        override suspend fun signIn(hostId: String, existingClientId: String?, onAnswered: () -> Unit): OpenAiOAuthSession {
            asked += hostId to existingClientId
            sayAnswered = onAnswered
            return answer()
        }
    }

    /** Sealed storage that can refuse a write, or stop reading back, as a Keystore at fault does. */
    private class Refusing(private val inner: TestTokens = TestTokens()) : TokenPersisting by inner {
        @Volatile var refuses = false
        @Volatile var unreadable = false

        override fun read(account: String): String? = if (unreadable) null else inner.read(account)

        override fun write(token: String, account: String): Boolean = !refuses && inner.write(token, account)
    }

    /** A harness and everything Sign in with ChatGPT did through it. */
    private inner class SignedIn(
        val browser: Browser = Browser { session() },
        val keyStore: TokenPersisting = TestTokens(),
        val defaults: InMemoryKeyValueStore = InMemoryKeyValueStore(),
        models: suspend (ProviderToken) -> List<ProviderModel> = { listOf(sol, luna) },
        platform: CountingPlatform? = null,
    ) : AutoCloseable {
        /** The sessions token providers were made from: one per sign-in, or the sign-in is not shared. */
        val providersMade: MutableList<OpenAiOAuthSession> = Collections.synchronizedList(ArrayList())
        val tokenProviders: MutableList<OpenAiTokenProvider> = Collections.synchronizedList(ArrayList())

        /** The plan's models the coordinator built, as (model id, where its token comes from). */
        val planModels: MutableList<Pair<String, ProviderToken>> = Collections.synchronizedList(ArrayList())

        /** The tokens the plan's model list was read with. */
        val listedWith: MutableList<String> = Collections.synchronizedList(ArrayList())
        val revoked: MutableList<OpenAiOAuthSession> = Collections.synchronizedList(ArrayList())

        /** How often a token provider said OpenAI no longer knows the client. */
        val clientsUnknown = AtomicInteger()
        val plan = ScriptedAnswerModel(
            listOf(ScriptedAnswerModel.Turn.answer("Alice followed a white rabbit (plan).\nSources: 1")),
            contextSize = 200_000,
        )
        private val device = ScriptedAnswerModel()

        val harness = AskHarness(
            model = device,
            platform = platform ?: CountingPlatform(model = device),
            defaults = defaults,
            keyStore = keyStore,
            chatGpt = ChatGptSignIn(
                browser = browser,
                makeTokenProvider = { session, onClientUnknown, onUpdate ->
                    providersMade += session
                    OpenAiTokenProvider(
                        session, client, server.url("/api/accounts/oauth/token"),
                        onClientUnknown = {
                            clientsUnknown.incrementAndGet()
                            onClientUnknown()
                        },
                        onUpdate = onUpdate,
                    ).also { tokenProviders += it }
                },
                makeModel = { model, token ->
                    planModels += model.id to token
                    plan
                },
                catalog = { token ->
                    listedWith += token(null)
                    models(token)
                },
            ),
            revoker = { revoked += it },
        )
        val coordinator get() = harness.coordinator
        val keys get() = harness.keys

        fun <T> run(block: suspend SignedIn.() -> T): T = harness.run { block() }

        /** Starts a sign-in and waits for it to be ready to agree to, failed, or gone. */
        suspend fun signIn(): PendingSignIn? {
            coordinator.startChatGptSignIn()
            settled { coordinator.pendingSignIn != PendingSignIn.SigningIn }
            return coordinator.pendingSignIn
        }

        /** Signs in and agrees, with [model]. */
        suspend fun signInAndAgree(model: ProviderModel = sol) {
            assertTrue("${coordinator.pendingSignIn}", signIn() is PendingSignIn.Ready)
            assertTrue(coordinator.finishChatGptSignIn(model))
        }

        suspend fun ask(answerer: AskAnswerer = AskAnswerer.OPENAI): AskJob {
            val job = coordinator.ask("What did Alice follow?", source(), boundary(), answerer)!!
            job.task?.join()
            return job
        }

        override fun close() = harness.close()
    }

    /** Waits, in bounded steps, for something the coordinator does on its own time. */
    private suspend fun settled(condition: () -> Boolean) = withTimeout(10_000) { while (!condition()) delay(5) }

    private fun text(job: AskJob): String? = (job.state as? AskJob.State.Answered)?.answer?.text

    /** A token endpoint that rotates: the nth refresh answers `at_(n+1)` and `rt_(n+1)`. */
    private fun rotating(arrived: CountDownLatch? = null, gate: CountDownLatch? = null): AtomicInteger {
        val refreshes = AtomicInteger()
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                val next = refreshes.incrementAndGet() + 1
                arrived?.countDown()
                gate?.await(20, TimeUnit.SECONDS)
                return MockResponse.Builder()
                    .setHeader("Content-Type", "application/json")
                    .body("""{"access_token":"at_$next","refresh_token":"rt_$next","expires_in":3600}""")
                    .build()
            }
        }
        return refreshes
    }

    // Signing in

    @Test
    fun `nothing is stored until the reader agrees, and then the session is sealed and asked through`() = SignedIn().use { test ->
        test.run {
            val pending = signIn()

            // Signed in, the plan's models read with the new token — and nothing kept.
            val ready = pending as PendingSignIn.Ready
            assertEquals(listOf(sol, luna), ready.models)
            assertEquals(listOf("at_1"), listedWith.toList())
            assertEquals("asked with this phone's own name, and no client before the first", 1, browser.asked.size)
            assertEquals(keys.openAiHostId(), browser.asked.single().first)
            assertNull(browser.asked.single().second)
            assertFalse(keys.hasAny)
            assertNull("nothing is sealed before Agree", keyStore.read("openai.oauth"))
            assertNull(keys.openAiClientId())
            assertNull(defaults.getString(AIKeys.REGISTRATIONS_KEY))
            assertTrue("no token provider for a sign-in nobody agreed to", providersMade.isEmpty())

            assertTrue(coordinator.finishChatGptSignIn(luna))

            assertNull(coordinator.pendingSignIn)
            val registration = keys.registration(ProviderKind.OPENAI)!!
            assertTrue(registration.isChatGptSignIn)
            assertEquals(luna, registration.model)
            assertEquals(ready.session.toJson(), keyStore.read("openai.oauth"))
            assertEquals("oaiapp_issued", keys.openAiClientId())
            assertEquals(email, coordinator.signedInAccount(ProviderKind.OPENAI))
            assertTrue(coordinator.usesChatGptPlan(AskAnswerer.OPENAI))
            assertFalse(coordinator.usesChatGptPlan(AskAnswerer.DEVICE))
            assertTrue("nothing was revoked", revoked.isEmpty())

            // A question goes to the plan's model, with the sign-in's token and no key.
            val job = ask()
            assertTrue("${job.state}", text(job)?.contains("(plan)") == true)
            assertEquals("GPT-6 Luna", job.providerModelName)
            assertTrue(job.providerUsesChatGptPlan)
            assertEquals(listOf("gpt-6-luna"), planModels.map { it.first })
            assertEquals("at_1", planModels.single().second(null))
            assertTrue("no key was used to build a model", harness.built.isEmpty())
            assertEquals(1, plan.received.size)
        }
    }

    @Test
    fun `the model built for a sign-in is OpenAI's, asked with the sign-in's token and never counted with a key`() {
        var asked = 0
        val model = ChatGptSignIn().makeModel(sol) { asked += 1; "at_1" }

        val provider = model as ProviderAnswerModel
        assertEquals(ProviderKind.OPENAI, provider.kind)
        assertEquals(sol, provider.model)
        // A plan has no token count to ask for: nothing is sent, and the estimate stands.
        assertNull(kotlinx.coroutines.runBlocking { provider.exactTokenCount("rules", "prompt", emptyList()) })
        assertEquals(0, asked)
    }

    @Test
    fun `a second sign-in sends the client id the first was issued`() = SignedIn().use { test ->
        test.run {
            signInAndAgree()
            browser.answer = { session(access = "at_b", refresh = "rt_b") }

            signInAndAgree()

            assertEquals(listOf(null, "oaiapp_issued"), browser.asked.map { it.second })
            assertEquals("the same name for this phone both times", 1, browser.asked.map { it.first }.toSet().size)
        }
    }

    // One provider of tokens

    @Test
    fun `one token provider is made for a sign-in, and every question and the model list share it`() = SignedIn().use { test ->
        test.run {
            signInAndAgree()

            val first = ask()
            val listed = coordinator.registeredModels(ProviderKind.OPENAI)
            val second = ask()
            coordinator.refreshKeys()
            val third = ask()

            for (job in listOf(first, second, third)) assertTrue("${job.state}", text(job)?.contains("(plan)") == true)
            assertEquals(listOf(sol, luna), listed)
            assertEquals("one provider, however many asked", 1, providersMade.size)
            assertEquals("and one model built on it", 1, planModels.size)
            // The list was read with the provider's token: once for the new sign-in, once for the registered one.
            assertEquals(listOf("at_1", "at_1"), listedWith.toList())
            assertEquals(tokenProviders.single().currentSession().accountEmail, coordinator.signedInAccount(ProviderKind.OPENAI))
        }
    }

    @Test
    fun `another model for the sign-in is built on the same token provider`() = SignedIn().use { test ->
        test.run {
            signInAndAgree()
            ask()

            coordinator.chooseModel(ProviderKind.OPENAI, luna)
            val job = ask()

            assertEquals("GPT-6 Luna", job.providerModelName)
            assertEquals(listOf("gpt-6.2-sol", "gpt-6-luna"), planModels.map { it.first })
            assertEquals("the sign-in is the same sign-in", 1, providersMade.size)
        }
    }

    @Test
    fun `a relaunch finds the sign-in and makes its one provider when a question needs it`() {
        val defaults = InMemoryKeyValueStore()
        val tokens = TestTokens()
        assertTrue(AIKeys(tokens, defaults).registerSignIn(ProviderKind.OPENAI, session(), sol))

        SignedIn(keyStore = tokens, defaults = defaults).use { test ->
            test.run {
                assertTrue("nothing is made, or sent, before the reader asks", providersMade.isEmpty())
                assertEquals(email, coordinator.signedInAccount(ProviderKind.OPENAI))
                val job = ask()
                assertTrue("${job.state}", text(job)?.contains("(plan)") == true)
                assertEquals(1, providersMade.size)
                assertEquals("at_1", providersMade.single().accessToken)
            }
        }
    }

    // Renewals

    @Test
    fun `a renewed session is sealed through the keys`() = SignedIn(browser = Browser { session(expiresIn = 30) }).use { test ->
        test.run {
            val refreshes = rotating()
            signInAndAgree()
            ask()

            // The model's own request for a token: the session is about to expire, so it is renewed first.
            val token = planModels.single().second(null)

            assertEquals("at_2", token)
            assertEquals(1, refreshes.get())
            val sealed = OpenAiOAuthSession.fromJson(keyStore.read("openai.oauth")!!)!!
            assertEquals("at_2", sealed.accessToken)
            assertEquals("rt_2", sealed.refreshToken)
            assertEquals("the account is kept through a renewal that names none", email, sealed.accountEmail)
            assertEquals(sealed, keys.signInSession(ProviderKind.OPENAI))
            // And the model list is read with the renewed token, from the same provider.
            coordinator.registeredModels(ProviderKind.OPENAI)
            assertEquals("at_2", listedWith.last())
            assertEquals(1, refreshes.get())
            assertEquals(1, providersMade.size)
        }
    }

    @Test
    fun `a renewed session that cannot be sealed fails the request, and is not used`() {
        val storage = Refusing()
        SignedIn(browser = Browser { session(expiresIn = 30) }, keyStore = storage).use { test ->
            test.run {
                rotating()
                signInAndAgree()
                ask()
                storage.refuses = true

                val failure = runCatching { planModels.single().second(null) }.exceptionOrNull()

                assertEquals(AskFailure.Other(OpenAiTokenProvider.NOT_SAVED), failure)
                assertEquals("what is sealed is still the last session that was", "at_1", keys.signInSession(ProviderKind.OPENAI)?.accessToken)

                // Once it can be sealed, it is — before any token is handed out.
                storage.refuses = false
                assertEquals("at_2", planModels.single().second(null))
                assertEquals("at_2", keys.signInSession(ProviderKind.OPENAI)?.accessToken)
            }
        }
    }

    // Signing out, and replacing

    @Test
    fun `signing out forgets the session, revokes it exactly once, and keeps the client id`() = SignedIn().use { test ->
        test.run {
            signInAndAgree()
            coordinator.setDefaultAnswerer(AskAnswerer.OPENAI)
            ask()

            coordinator.removeKey(ProviderKind.OPENAI)

            assertFalse(keys.hasAny)
            assertNull(keyStore.read("openai.oauth"))
            assertNull(keys.signInSession(ProviderKind.OPENAI))
            assertNull(coordinator.signedInAccount(ProviderKind.OPENAI))
            assertNull("the default that named it went with it", harness.settings.askDefaultAnswerer)
            assertEquals("oaiapp_issued", keys.openAiClientId())
            settled { revoked.isNotEmpty() }
            // The store revoked what it displaced; the token provider, retired, had nothing newer.
            delay(200)
            assertEquals("once, not once by the store and again by the coordinator", listOf("rt_1"), revoked.map { it.refreshToken })

            // And a question for OpenAI is not sent anywhere.
            val job = ask()
            assertTrue(job.state is AskJob.State.Failed)
            assertEquals("no model was built for a reader who signed out", 1, planModels.size)
        }
    }

    @Test
    fun `signing out revokes the tokens a renewal last issued, not the ones first sealed`() =
        SignedIn(browser = Browser { session(expiresIn = 30) }).use { test ->
            test.run {
                rotating()
                signInAndAgree()
                ask()
                assertEquals("at_2", planModels.single().second(null))

                coordinator.removeKey(ProviderKind.OPENAI)

                settled { revoked.isNotEmpty() }
                delay(200)
                assertEquals("rt_1 was spent by the renewal, and rt_2 is revoked once", listOf("rt_2"), revoked.map { it.refreshToken })
            }
        }

    @Test
    fun `a renewal that lands after the reader signed out is revoked, and nothing is written back`() =
        SignedIn(browser = Browser { session(expiresIn = 30) }).use { test ->
            test.run {
                val arrived = CountDownLatch(1)
                val gate = CountDownLatch(1)
                rotating(arrived, gate)
                signInAndAgree()
                ask()
                val token = planModels.single().second
                val renewing = CompletableDeferred<Result<String>>()
                harness.scope.launch { renewing.complete(runCatching { token(null) }) }
                withTimeout(10_000) { while (arrived.count > 0) delay(5) }

                // Signed out with the renewal's answer still on its way.
                coordinator.removeKey(ProviderKind.OPENAI)
                assertNull(keyStore.read("openai.oauth"))
                gate.countDown()
                assertEquals("the question in flight still got its token", "at_2", renewing.await().getOrNull())

                settled { revoked.size == 2 }
                assertEquals(
                    "what was sealed as the reader signed out, and then the session the renewal ended with",
                    listOf("rt_1", "rt_2"),
                    revoked.map { it.refreshToken },
                )
                assertNull("and it was not sealed again after the sign-out", keyStore.read("openai.oauth"))
                assertFalse(keys.hasAny)
                assertNull(keys.registration(ProviderKind.OPENAI))
                assertNull("nor is the registration back in the preferences", defaults.getString(AIKeys.REGISTRATIONS_KEY)?.takeIf { "openai" in it })
            }
        }

    @Test
    fun `removing the second of two accounts removes that one, and only a sign-in is revoked`() = SignedIn().use { test ->
        test.run {
            // Anthropic's key first, then the ChatGPT sign-in: OpenAI is the second row.
            assertTrue(coordinator.registerKey(ProviderKind.ANTHROPIC, "sk-ant-test-1", claude))
            signInAndAgree()
            assertEquals(listOf(ProviderKind.ANTHROPIC, ProviderKind.OPENAI), keys.registered)

            coordinator.removeKey(ProviderKind.OPENAI)

            assertEquals("the first row is still there, and still itself", listOf(ProviderKind.ANTHROPIC), keys.registered)
            assertEquals("sk-ant-test-1", keys.key(ProviderKind.ANTHROPIC))
            assertEquals(claude, keys.registration(ProviderKind.ANTHROPIC)?.model)
            assertNull(keys.registration(ProviderKind.OPENAI))
            settled { revoked.isNotEmpty() }
            delay(200)
            assertEquals(listOf("at_1"), revoked.map { it.accessToken })
            val job = ask(AskAnswerer.ANTHROPIC)
            assertTrue("${job.state}", text(job)?.contains("(anthropic)") == true)
        }
    }

    @Test
    fun `removing the first of two accounts leaves the sign-in signed in`() = SignedIn().use { test ->
        test.run {
            assertTrue(coordinator.registerKey(ProviderKind.ANTHROPIC, "sk-ant-test-1", claude))
            signInAndAgree()
            ask()

            coordinator.removeKey(ProviderKind.ANTHROPIC)

            assertEquals(listOf(ProviderKind.OPENAI), keys.registered)
            assertNull(keyStore.read("anthropic"))
            assertTrue(keys.registration(ProviderKind.OPENAI)!!.isChatGptSignIn)
            assertEquals("at_1", keys.signInSession(ProviderKind.OPENAI)?.accessToken)
            val job = ask()
            assertTrue("${job.state}", text(job)?.contains("(plan)") == true)
            assertEquals("the same sign-in, on the same provider of tokens", 1, providersMade.size)
            delay(100)
            assertTrue("a key has nothing to revoke", revoked.isEmpty())
        }
    }

    @Test
    fun `a key added for OpenAI replaces the sign-in, which is revoked`() = SignedIn().use { test ->
        test.run {
            signInAndAgree()
            ask()

            assertTrue(coordinator.registerKey(ProviderKind.OPENAI, "sk-test-1", sol))

            assertEquals(AIKeys.AuthMethod.API_KEY, keys.registration(ProviderKind.OPENAI)?.authMethod)
            assertNull(keyStore.read("openai.oauth"))
            assertEquals("sk-test-1", keyStore.read("openai"))
            assertFalse(coordinator.usesChatGptPlan(AskAnswerer.OPENAI))
            settled { revoked.isNotEmpty() }
            delay(200)
            assertEquals(listOf("rt_1"), revoked.map { it.refreshToken })

            // The next question is the key's, not the plan's.
            val job = ask()
            assertFalse(job.providerUsesChatGptPlan)
            assertEquals(listOf(Triple(ProviderKind.OPENAI, "gpt-6.2-sol", "sk-test-1")), harness.built.toList())
            assertEquals(1, planModels.size)
        }
    }

    @Test
    fun `signing in replaces a key, and there is nothing to revoke`() = SignedIn().use { test ->
        test.run {
            assertTrue(coordinator.registerKey(ProviderKind.OPENAI, "sk-test-1", sol))

            signInAndAgree()

            assertTrue(keys.registration(ProviderKind.OPENAI)!!.isChatGptSignIn)
            assertNull("the key went", keyStore.read("openai"))
            assertEquals(1, keys.registrations.size)
            val job = ask()
            assertTrue(job.providerUsesChatGptPlan)
            assertTrue("the key built no model", harness.built.isEmpty())
            delay(100)
            assertTrue(revoked.isEmpty())
        }
    }

    /**
     * Whether revoking one session ends another for the same account is not
     * known, so the old session is dropped and left to expire: revoking it
     * could sign the reader out of the one they have just made.
     */
    @Test
    fun `signing in again replaces the sign-in without revoking the old one, and makes a provider for the new`() = SignedIn().use { test ->
        test.run {
            signInAndAgree()
            ask()
            browser.answer = { session(access = "at_b", refresh = "rt_b") }

            signInAndAgree()

            delay(300)
            assertTrue("a session was revoked while a sign-in is kept: ${revoked.map { it.refreshToken }}", revoked.isEmpty())
            assertEquals("at_b", keys.signInSession(ProviderKind.OPENAI)?.accessToken)
            ask()
            assertEquals(listOf("at_1", "at_b"), providersMade.map { it.accessToken })
            assertEquals("at_b", planModels.last().second(null))
            // The old provider is retired: nothing asks through it again.
            assertEquals(AskFailure.SignInExpired, runCatching { tokenProviders.first().accessToken() }.exceptionOrNull())
        }
    }

    @Test
    fun `a renewal that lands after another sign-in replaced its session is dropped — not written over the new one, and not revoked`() =
        SignedIn(browser = Browser { session(expiresIn = 30) }).use { test ->
            test.run {
                val arrived = CountDownLatch(1)
                val gate = CountDownLatch(1)
                rotating(arrived, gate)
                signInAndAgree()
                ask()
                val token = planModels.single().second
                val renewing = CompletableDeferred<Result<String>>()
                harness.scope.launch { renewing.complete(runCatching { token(null) }) }
                withTimeout(10_000) { while (arrived.count > 0) delay(5) }

                // Reconnected, with the old session's renewal still on its way.
                browser.answer = { session(access = "at_b", refresh = "rt_b", expiresIn = 3600) }
                signInAndAgree()
                gate.countDown()
                withTimeout(10_000) { renewing.await() }
                delay(300)

                assertEquals("the new sign-in is the one sealed", "at_b", keys.signInSession(ProviderKind.OPENAI)?.accessToken)
                assertEquals("rt_b", keys.signInSession(ProviderKind.OPENAI)?.refreshToken)
                assertTrue("nothing is revoked while a sign-in is kept: ${revoked.map { it.refreshToken }}", revoked.isEmpty())
                ask()
                assertEquals("at_b", planModels.last().second(null))
            }
        }

    // A sealed session that cannot be read just now

    /**
     * A Keystore fault that keeps the old session from being read is no
     * reason to throw the renewed one away: the refresh token it replaced is
     * spent, and the reader would have to sign in again.
     */
    @Test
    fun `a session renewed while the sealed one cannot be read is saved all the same`() {
        val storage = Refusing()
        SignedIn(browser = Browser { session(expiresIn = 30) }, keyStore = storage).use { test ->
            test.run {
                val refreshes = rotating()
                signInAndAgree()
                ask()
                storage.unreadable = true
                coordinator.refreshKeys()
                assertTrue("the sign-in does not read back", keys.needsSignInAgain(ProviderKind.OPENAI))

                assertEquals("at_2", planModels.single().second(null))

                assertEquals(1, refreshes.get())
                storage.unreadable = false
                coordinator.refreshKeys()
                val sealed = keys.signInSession(ProviderKind.OPENAI)
                assertEquals("the renewed session was sealed, read or not", "at_2", sealed?.accessToken)
                assertEquals("rt_2", sealed?.refreshToken)
                assertTrue(revoked.isEmpty())
                // And the provider that renewed it is still the sign-in's one provider.
                val job = ask()
                assertTrue("${job.state}", text(job)?.contains("(plan)") == true)
                assertEquals(1, providersMade.size)
                assertEquals(1, refreshes.get())
            }
        }
    }

    @Test
    fun `a session renewed while the store neither reads nor writes is held, and saved when it can be`() {
        val storage = Refusing()
        SignedIn(browser = Browser { session(expiresIn = 30) }, keyStore = storage).use { test ->
            test.run {
                val refreshes = rotating()
                signInAndAgree()
                ask()
                storage.unreadable = true
                storage.refuses = true

                assertEquals(AskFailure.Other(OpenAiTokenProvider.NOT_SAVED), runCatching { planModels.single().second(null) }.exceptionOrNull())

                storage.unreadable = false
                storage.refuses = false
                assertEquals("held, not thrown away", "at_2", planModels.single().second(null))
                assertEquals("at_2", keys.signInSession(ProviderKind.OPENAI)?.accessToken)
                assertEquals("and not renewed a second time", 1, refreshes.get())
            }
        }
    }

    /**
     * After a write that failed, the token provider holds a newer session
     * than the store does. Signing out revokes what the provider holds, which
     * is the session that works, and what was sealed as well.
     */
    @Test
    fun `signing out revokes the session the token provider holds, and the sealed one where it differs`() {
        val storage = Refusing()
        SignedIn(browser = Browser { session(expiresIn = 30) }, keyStore = storage).use { test ->
            test.run {
                rotating()
                signInAndAgree()
                ask()
                storage.refuses = true
                assertEquals(AskFailure.Other(OpenAiTokenProvider.NOT_SAVED), runCatching { planModels.single().second(null) }.exceptionOrNull())
                assertEquals("the store still has the old one", "rt_1", keys.signInSession(ProviderKind.OPENAI)?.refreshToken)
                assertEquals("the provider has the new", "rt_2", tokenProviders.single().currentSession().refreshToken)

                coordinator.removeKey(ProviderKind.OPENAI)

                settled { revoked.size == 2 }
                delay(200)
                assertEquals(setOf("rt_1", "rt_2"), revoked.map { it.refreshToken }.toSet())
                assertEquals(2, revoked.size)
                assertFalse(keys.hasAny)
            }
        }
    }

    @Test
    fun `signing out while the sealed session cannot be read revokes what the token provider holds`() {
        val storage = Refusing()
        SignedIn(keyStore = storage).use { test ->
            test.run {
                signInAndAgree()
                ask()
                storage.unreadable = true
                coordinator.refreshKeys()

                coordinator.removeKey(ProviderKind.OPENAI)

                settled { revoked.isNotEmpty() }
                delay(200)
                assertEquals(listOf("rt_1"), revoked.map { it.refreshToken })
                storage.unreadable = false
                coordinator.refreshKeys()
                assertFalse("signed out, whatever could be read", keys.hasAny)
                assertNull(keyStore.read("openai.oauth"))
            }
        }
    }

    // Backing out

    @Test
    fun `backing out after the tokens were issued revokes them, and nothing was stored`() = SignedIn().use { test ->
        test.run {
            assertTrue(signIn() is PendingSignIn.Ready)

            coordinator.abandonChatGptSignIn()

            assertNull(coordinator.pendingSignIn)
            settled { revoked.isNotEmpty() }
            assertEquals(listOf("rt_1"), revoked.map { it.refreshToken })
            assertFalse(keys.hasAny)
            assertNull(keyStore.read("openai.oauth"))
            assertNull(keys.openAiClientId())
            assertFalse("there is nothing left to agree to", coordinator.finishChatGptSignIn(sol))
        }
    }

    /**
     * The session backed out of is dropped and not revoked: a sign-in is
     * still kept, and revoking the new one might end it.
     */
    @Test
    fun `backing out of a new sign-in leaves the one already there signed in, and revokes nothing`() = SignedIn().use { test ->
        test.run {
            signInAndAgree()
            browser.answer = { session(access = "at_b", refresh = "rt_b") }
            assertTrue(signIn() is PendingSignIn.Ready)

            coordinator.abandonChatGptSignIn()

            delay(300)
            assertNull(coordinator.pendingSignIn)
            assertTrue("a session was revoked while a sign-in is kept: ${revoked.map { it.refreshToken }}", revoked.isEmpty())
            assertEquals("at_1", keys.signInSession(ProviderKind.OPENAI)?.accessToken)
            assertTrue(keys.registration(ProviderKind.OPENAI)!!.isChatGptSignIn)
            val job = ask()
            assertTrue("${job.state}", text(job)?.contains("(plan)") == true)
        }
    }

    @Test
    fun `a new sign-in whose models cannot be read, or which cannot be sealed, is dropped unrevoked while another is kept`() {
        val storage = Refusing()
        var listing: () -> List<ProviderModel> = { listOf(sol, luna) }
        SignedIn(keyStore = storage, models = { listing() }).use { test ->
            test.run {
                signInAndAgree()
                browser.answer = { session(access = "at_b", refresh = "rt_b") }

                // The plan's list fails for the new session.
                listing = { throw ProviderCatalog.Failure.PlanCannotListModels }
                assertTrue(signIn() is PendingSignIn.Failed)

                // And one that got as far as Agree, and could not be sealed.
                listing = { listOf(sol, luna) }
                assertTrue(signIn() is PendingSignIn.Ready)
                storage.refuses = true
                assertFalse(coordinator.finishChatGptSignIn(sol))

                delay(300)
                assertTrue("a session was revoked while a sign-in is kept: ${revoked.map { it.refreshToken }}", revoked.isEmpty())
                assertEquals("the first sign-in is the one kept", "at_1", keys.signInSession(ProviderKind.OPENAI)?.accessToken)
            }
        }
    }

    // A sign-in that arrives after the reader has gone

    /**
     * The code can be traded after the reader has left the screen: the
     * browser hands the session back all the same. It is never shown and
     * never registered — and, with no sign-in kept, it is revoked.
     */
    @Test
    fun `a session that arrives after the reader left is never registered, and is revoked when no sign-in is kept`() {
        val arrive = CompletableDeferred<Unit>()
        SignedIn(browser = Browser { withContext(NonCancellable) { arrive.await() }; session() }).use { test ->
            test.run {
                coordinator.startChatGptSignIn()
                settled { browser.asked.isNotEmpty() }

                coordinator.abandonChatGptSignIn()
                assertNull(coordinator.pendingSignIn)
                arrive.complete(Unit)

                settled { revoked.isNotEmpty() }
                delay(200)
                assertEquals(listOf("rt_1"), revoked.map { it.refreshToken })
                assertNull("it is not offered to a reader who left", coordinator.pendingSignIn)
                assertFalse(keys.hasAny)
                assertNull(keyStore.read("openai.oauth"))
                assertNull(defaults.getString(AIKeys.REGISTRATIONS_KEY))
                assertNull(keys.openAiClientId())
                assertTrue("its models were never asked for", listedWith.isEmpty())
                assertFalse(coordinator.finishChatGptSignIn(sol))
            }
        }
    }

    @Test
    fun `a session that arrives after the reader left is dropped unrevoked while a sign-in is kept`() {
        val arrive = CompletableDeferred<Unit>()
        SignedIn().use { test ->
            test.run {
                signInAndAgree()
                browser.answer = { withContext(NonCancellable) { arrive.await() }; session(access = "at_b", refresh = "rt_b") }
                coordinator.startChatGptSignIn()
                settled { browser.asked.size == 2 }

                coordinator.abandonChatGptSignIn()
                arrive.complete(Unit)
                delay(300)

                assertNull(coordinator.pendingSignIn)
                assertTrue("a session was revoked while a sign-in is kept: ${revoked.map { it.refreshToken }}", revoked.isEmpty())
                assertEquals("the sign-in kept is the one from before", "at_1", keys.signInSession(ProviderKind.OPENAI)?.accessToken)
                assertEquals("oaiapp_issued", keys.openAiClientId())
            }
        }
    }

    @Test
    fun `a session that arrives as its models are being read, after the reader left, is not offered either`() {
        val listing = CompletableDeferred<Unit>()
        SignedIn(models = { withContext(NonCancellable) { listing.await() }; listOf(sol, luna) }).use { test ->
            test.run {
                coordinator.startChatGptSignIn()
                settled { listedWith.isNotEmpty() }

                coordinator.abandonChatGptSignIn()
                listing.complete(Unit)

                settled { revoked.isNotEmpty() }
                assertEquals(listOf("rt_1"), revoked.map { it.refreshToken })
                assertNull(coordinator.pendingSignIn)
                assertFalse(keys.hasAny)
            }
        }
    }

    // A client id OpenAI refuses on its own page

    /**
     * OpenAI's page refuses a client id it no longer knows without sending
     * the browser back: the app sees a tab the reader closed, or the wait
     * running out. Two such sign-ins in a row with the saved id give it up.
     */
    @Test
    fun `two sign-ins in a row that sent the saved client id and heard nothing back forget it`() {
        val never = CompletableDeferred<OpenAiOAuthSession>()
        SignedIn().use { test ->
            test.run {
                signInAndAgree()
                coordinator.removeKey(ProviderKind.OPENAI)
                assertEquals("oaiapp_issued", keys.openAiClientId())

                // The reader's Cancel, with the page still open.
                browser.answer = { never.await() }
                coordinator.startChatGptSignIn()
                settled { browser.asked.size == 2 }
                coordinator.abandonChatGptSignIn()
                settled { defaults.getInt(AIKeys.OPENAI_CLIENT_UNANSWERED_KEY) == 1 }
                assertEquals("one is a reader who changed their mind", "oaiapp_issued", keys.openAiClientId())

                // The wait running out.
                browser.answer = { throw OpenAiOAuth.Failure.Cancelled }
                assertNull("and still nothing is said", signIn())

                assertNull("the second in a row gives the id up", keys.openAiClientId())
                assertEquals(0, defaults.getInt(AIKeys.OPENAI_CLIENT_UNANSWERED_KEY))
                // The next attempt registers afresh.
                browser.answer = { session(access = "at_c", refresh = "rt_c", clientId = "oaiapp_new") }
                signInAndAgree()
                assertEquals(listOf(null, "oaiapp_issued", "oaiapp_issued", null), browser.asked.map { it.second })
                assertEquals("oaiapp_new", keys.openAiClientId())
            }
        }
    }

    @Test
    fun `any answer from OpenAI, a code or a refusal, starts the count of unanswered sign-ins again`() = SignedIn().use { test ->
        test.run {
            signInAndAgree()
            val unanswered = { defaults.getInt(AIKeys.OPENAI_CLIENT_UNANSWERED_KEY) }

            // Unanswered, then refused: OpenAI knows the client well enough to refuse the reader.
            browser.answer = { throw OpenAiOAuth.Failure.Cancelled }
            signIn()
            assertEquals(1, unanswered())
            browser.answer = { throw OpenAiOAuth.Failure.ProviderError("access_denied", null) }
            signIn()
            assertEquals(0, unanswered())

            // Unanswered, then answered with a code whose exchange then failed.
            browser.answer = { throw OpenAiOAuth.Failure.Cancelled }
            signIn()
            assertEquals(1, unanswered())
            browser.answer = { sayAnswered(); throw OpenAiOAuth.Failure.Unreachable }
            signIn()
            assertEquals(0, unanswered())

            // Unanswered, then a sign-in that finished and was backed out of.
            browser.answer = { throw OpenAiOAuth.Failure.Cancelled }
            signIn()
            assertEquals(1, unanswered())
            browser.answer = { session(access = "at_b", refresh = "rt_b") }
            assertTrue(signIn() is PendingSignIn.Ready)
            assertEquals(0, unanswered())
            coordinator.abandonChatGptSignIn()

            // And one more unanswered is one, not two: the id is kept.
            browser.answer = { throw OpenAiOAuth.Failure.Cancelled }
            signIn()
            assertEquals(1, unanswered())
            assertEquals("oaiapp_issued", keys.openAiClientId())
        }
    }

    @Test
    fun `a sign-in that never reached OpenAI, or sent no saved client id, is not counted`() {
        val never = CompletableDeferred<OpenAiOAuthSession>()
        SignedIn().use { test ->
            test.run {
                val unanswered = { defaults.getInt(AIKeys.OPENAI_CLIENT_UNANSWERED_KEY) }

                // A first sign-in sends the placeholder every first one does: nothing saved, nothing to give up.
                browser.answer = { throw OpenAiOAuth.Failure.Cancelled }
                signIn()
                signIn()
                assertEquals(0, unanswered())

                browser.answer = { session() }
                signInAndAgree()

                // The page never opened: OpenAI was not asked.
                for (failure in listOf(OpenAiOAuth.Failure.CouldNotStartListener, OpenAiOAuth.Failure.CouldNotOpenBrowser("There is no browser."))) {
                    browser.answer = { throw failure }
                    signIn()
                    signIn()
                }
                assertEquals(0, unanswered())
                assertEquals("oaiapp_issued", keys.openAiClientId())

                // Cancelled after OpenAI had answered, as the code was being traded: answered.
                browser.answer = { sayAnswered(); never.await() }
                repeat(2) {
                    val before = browser.asked.size
                    coordinator.startChatGptSignIn()
                    settled { browser.asked.size == before + 1 }
                    coordinator.abandonChatGptSignIn()
                    delay(100)
                }
                assertEquals(0, unanswered())
                assertEquals("oaiapp_issued", keys.openAiClientId())
            }
        }
    }

    @Test
    fun `cancelling while the browser is open stops waiting, and says nothing`() {
        val opened = CompletableDeferred<Unit>()
        val never = CompletableDeferred<OpenAiOAuthSession>()
        SignedIn(browser = Browser { opened.complete(Unit); never.await() }).use { test ->
            test.run {
                coordinator.startChatGptSignIn()
                opened.await()
                assertEquals(PendingSignIn.SigningIn, coordinator.pendingSignIn)
                // Pressing the button again does not open a second page.
                coordinator.startChatGptSignIn()
                assertEquals(1, browser.asked.size)

                coordinator.abandonChatGptSignIn()

                assertNull(coordinator.pendingSignIn)
                delay(100)
                assertNull("the cancelled sign-in left nothing behind", coordinator.pendingSignIn)
                assertTrue(revoked.isEmpty())
                assertFalse(keys.hasAny)
            }
        }
    }

    @Test
    fun `a sign-in the reader cancelled in the browser shows nothing`() =
        SignedIn(browser = Browser { throw OpenAiOAuth.Failure.Cancelled }).use { test ->
            test.run {
                assertNull(signIn())
                assertFalse(keys.hasAny)
            }
        }

    @Test
    fun `a sign-in that fails says why, in the app's own words`() {
        val table = listOf(
            OpenAiOAuth.Failure.ProviderError("access_denied", "User declined") to "ChatGPT sign-in wasn't approved.",
            // OpenAI's own description is never shown.
            OpenAiOAuth.Failure.ProviderError("server_error", "Call 555 0100 now") to "ChatGPT sign-in failed (server_error). Try again.",
            OpenAiOAuth.Failure.ProviderError("Call 555 0100 now", null) to "ChatGPT sign-in failed. Try again.",
            OpenAiOAuth.Failure.StateMismatch to "Couldn't verify the ChatGPT sign-in response. Try again.",
            OpenAiOAuth.Failure.TokenExchangeFailed(400) to "ChatGPT signed you in but wouldn't finish (400). Try again.",
            OpenAiOAuth.Failure.Unreachable to "Couldn't reach ChatGPT. Check your connection and try again.",
            OpenAiOAuth.Failure.CouldNotStartListener to "Couldn't start the local sign-in callback on this device. Try again or use an API key.",
            OpenAiOAuth.Failure.CouldNotOpenBrowser("There is no browser.") to "There is no browser.",
        )
        for ((failure, sentence) in table) {
            SignedIn(browser = Browser { throw failure }).use { test ->
                test.run {
                    assertEquals(PendingSignIn.Failed(sentence), signIn())
                    assertFalse(keys.hasAny)
                    assertTrue(revoked.isEmpty())
                }
            }
        }
    }

    @Test
    fun `a client id OpenAI no longer knows is forgotten, so the next sign-in registers afresh`() {
        for (code in listOf("invalid_client", "unauthorized_client")) {
            SignedIn().use { test ->
                test.run {
                    signInAndAgree()
                    assertEquals("oaiapp_issued", keys.openAiClientId())
                    browser.answer = { throw OpenAiOAuth.Failure.ProviderError(code, "Unknown client") }

                    val pending = signIn()

                    assertEquals(PendingSignIn.Failed("ChatGPT sign-in needs to be set up again. Try signing in once more."), pending)
                    assertNull("$code left the client id", keys.openAiClientId())
                    assertNull(defaults.getString(AIKeys.OPENAI_CLIENT_ID_KEY))
                    assertTrue("the sign-in already there is not touched", keys.registration(ProviderKind.OPENAI)!!.isChatGptSignIn)

                    // The next attempt is a first registration again.
                    browser.answer = { session(access = "at_c", refresh = "rt_c", clientId = "oaiapp_new") }
                    signInAndAgree()
                    assertEquals(listOf(null, "oaiapp_issued", null), browser.asked.map { it.second })
                    assertEquals("oaiapp_new", keys.openAiClientId())
                }
            }
        }
    }

    @Test
    fun `a client id the token endpoint no longer knows is forgotten as the code is traded`() = SignedIn().use { test ->
        test.run {
            signInAndAgree()
            browser.answer = { throw OpenAiOAuth.Failure.TokenExchangeFailed(401, clientUnknown = true) }

            val pending = signIn()

            assertEquals(PendingSignIn.Failed("ChatGPT sign-in needs to be set up again. Try signing in once more."), pending)
            assertNull(keys.openAiClientId())
        }
    }

    @Test
    fun `a client id a refresh is refused for is forgotten, and the reader is asked to sign in again`() =
        SignedIn(browser = Browser { session(expiresIn = 30) }).use { test ->
            test.run {
                signInAndAgree()
                ask()
                assertEquals("oaiapp_issued", keys.openAiClientId())
                val token = planModels.single().second

                // An ordinary end to the sign-in says nothing about the client.
                server.enqueue(MockResponse.Builder().code(400).setHeader("Content-Type", "application/json").body("""{"error":"invalid_grant"}""").build())
                assertEquals(AskFailure.SignInExpired, runCatching { token(null) }.exceptionOrNull())
                assertEquals("oaiapp_issued", keys.openAiClientId())
                assertEquals(0, clientsUnknown.get())

                server.enqueue(MockResponse.Builder().code(401).setHeader("Content-Type", "application/json").body("""{"error":"invalid_client"}""").build())
                assertEquals(AskFailure.SignInExpired, runCatching { token(null) }.exceptionOrNull())

                assertEquals(1, clientsUnknown.get())
                assertNull("the next sign-in registers afresh", keys.openAiClientId())
                assertNull(defaults.getString(AIKeys.OPENAI_CLIENT_ID_KEY))
                assertEquals(
                    "Your ChatGPT sign-in expired. Sign in again in Settings › Advanced.",
                    AskFailure.SignInExpired.message("phone", AskAnswerer.OPENAI),
                )
                // And it does: the browser is asked with no client id.
                browser.answer = { session(access = "at_c", refresh = "rt_c", clientId = "oaiapp_new") }
                signInAndAgree()
                assertNull(browser.asked.last().second)
                assertEquals("oaiapp_new", keys.openAiClientId())
            }
        }

    @Test
    fun `any other failure keeps the client id`() = SignedIn().use { test ->
        test.run {
            signInAndAgree()
            for (failure in listOf(OpenAiOAuth.Failure.ProviderError("access_denied", null), OpenAiOAuth.Failure.Unreachable, OpenAiOAuth.Failure.Cancelled)) {
                browser.answer = { throw failure }
                signIn()
                assertEquals("$failure", "oaiapp_issued", keys.openAiClientId())
            }
        }
    }

    @Test
    fun `a plan whose models cannot be read is not signed in to, and its session is revoked`() {
        val table = listOf(
            ProviderCatalog.Failure.PlanHasNoModels to "Your ChatGPT plan doesn't include a model the app can ask with.",
            ProviderCatalog.Failure.PlanCannotListModels to
                "ChatGPT wouldn't list the models your plan can use, so the app can't show which ones it can ask. Try signing in again.",
            ProviderCatalog.Failure.Unreachable to "Couldn't reach OpenAI. Check your connection and try again.",
            IllegalStateException("anything else") to "Couldn't reach OpenAI. Check your connection and try again.",
        )
        for ((failure, sentence) in table) {
            SignedIn(models = { throw failure }).use { test ->
                test.run {
                    assertEquals(PendingSignIn.Failed(sentence), signIn())
                    settled { revoked.isNotEmpty() }
                    assertEquals(listOf("rt_1"), revoked.map { it.refreshToken })
                    assertFalse(keys.hasAny)
                    assertNull(keyStore.read("openai.oauth"))
                }
            }
        }
    }

    @Test
    fun `a sign-in that cannot be sealed is revoked, and what was registered before stays`() {
        val storage = Refusing()
        SignedIn(keyStore = storage).use { test ->
            test.run {
                assertTrue(coordinator.registerKey(ProviderKind.OPENAI, "sk-test-1", sol))
                assertTrue(signIn() is PendingSignIn.Ready)
                storage.refuses = true

                assertFalse(coordinator.finishChatGptSignIn(sol))

                assertNull(coordinator.pendingSignIn)
                settled { revoked.isNotEmpty() }
                assertEquals(listOf("rt_1"), revoked.map { it.refreshToken })
                assertEquals("the key is still the key", AIKeys.AuthMethod.API_KEY, keys.registration(ProviderKind.OPENAI)?.authMethod)
                assertEquals("sk-test-1", keys.key(ProviderKind.OPENAI))
            }
        }
    }

    @Test
    fun `with no browser to show, a sign-in says it could not start`() {
        AskHarness(keyStore = TestTokens()).use { harness ->
            harness.run {
                coordinator.startChatGptSignIn()
                assertEquals(
                    PendingSignIn.Failed("Couldn't start the local sign-in callback on this device. Try again or use an API key."),
                    coordinator.pendingSignIn,
                )
            }
        }
    }

    // A sign-in that stops reading back

    @Test
    fun `a question for a sign-in that no longer reads back says to sign in again, not to add a key`() {
        val defaults = InMemoryKeyValueStore()
        val tokens = TestTokens()
        assertTrue(AIKeys(tokens, defaults).registerSignIn(ProviderKind.OPENAI, session(), sol))
        tokens.delete("openai.oauth")

        SignedIn(keyStore = tokens, defaults = defaults).use { test ->
            test.run {
                assertTrue(keys.needsSignInAgain(ProviderKind.OPENAI))
                val job = ask()
                val failure = (job.state as AskJob.State.Failed).failure
                assertEquals(
                    "Your ChatGPT sign-in isn't on this phone any more. Sign in again in Settings › Advanced.",
                    failure.message("phone", AskAnswerer.OPENAI),
                )
                assertEquals(AskCopy.signInGone(noun = "phone"), failure.message("phone", AskAnswerer.OPENAI))
                assertFalse("they never had a key", failure.message("phone", AskAnswerer.OPENAI).contains("key"))
                assertTrue(planModels.isEmpty())
                assertNull(coordinator.registeredModels(ProviderKind.OPENAI))
            }
        }
    }

    // What the reader is told

    @Test
    fun `the caption and the pill say plan where they would say key`() {
        assertEquals(
            "Sends your question and the book so far to OpenAI, using your ChatGPT plan.",
            AskDefaults.caption(AskAnswerer.OPENAI, noun = "phone", chatGptPlan = true),
        )
        assertEquals(
            "Sends your question and the book so far to OpenAI, using your key.",
            AskDefaults.caption(AskAnswerer.OPENAI, noun = "phone"),
        )
        assertEquals(
            "a plan is not said of the phone",
            AskDefaults.caption(AskAnswerer.DEVICE, noun = "phone"),
            AskDefaults.caption(AskAnswerer.DEVICE, noun = "phone", chatGptPlan = true),
        )

        val before = AskOriginLabel.forState(AskOriginState.Unanswered(AskAnswerer.OPENAI), "GPT-6.2 Sol", chatGptPlan = true)!!
        assertEquals("the glyph is the key's still: only the words change", "key", before.glyph)
        assertEquals(AskOriginLabel.forState(AskOriginState.Unanswered(AskAnswerer.OPENAI), "GPT-6.2 Sol")!!.icon, before.icon)
        assertEquals("OpenAI · GPT-6.2 Sol", before.phrase)
        assertEquals("Answers are worked out by OpenAI, with your ChatGPT plan", before.spoken)
        val after = AskOriginLabel.forState(AskOriginState.Answered(AskAnswer.Origin.MODEL, AskAnswerer.OPENAI), "GPT-6.2 Sol", chatGptPlan = true)!!
        assertEquals("key", after.glyph)
        assertEquals("Answered by OpenAI · GPT-6.2 Sol", after.phrase)
        assertEquals("Answered by OpenAI, with your ChatGPT plan", after.spoken)
        // A key is still a key, and the phone and the book are neither.
        assertEquals(
            "Answered by OpenAI, with your key",
            AskOriginLabel.forState(AskOriginState.Answered(AskAnswer.Origin.MODEL, AskAnswerer.OPENAI), "GPT-6.2 Sol")!!.spoken,
        )
        assertEquals(
            AskOriginLabel.forState(AskOriginState.Unanswered(AskAnswerer.DEVICE)),
            AskOriginLabel.forState(AskOriginState.Unanswered(AskAnswerer.DEVICE), chatGptPlan = true),
        )
        assertEquals(
            "Taken from the book's own words",
            AskOriginLabel.forState(AskOriginState.Answered(AskAnswer.Origin.BOOK, AskAnswerer.OPENAI), chatGptPlan = true)!!.spoken,
        )
    }

    @Test
    fun `the settings footer says plan for a sign-in, key for a key, and both for both`() {
        val both = listOf(ProviderKind.ANTHROPIC, ProviderKind.OPENAI)
        val openAi = listOf(ProviderKind.OPENAI)
        val plan = setOf(ProviderKind.OPENAI)

        assertEquals(
            " Questions you send to OpenAI go there with the text of the book up to where you've read, using your ChatGPT plan. " +
                "Accounts are in Settings › Advanced.",
            AskCopy.providerSentence(openAi, plan),
        )
        assertEquals(
            " Questions you send with your own key or ChatGPT plan go to Anthropic and OpenAI, with the text of the book up to " +
                "where you've read. Accounts are in Settings › Advanced.",
            AskCopy.providerSentence(both, plan),
        )
        assertEquals(
            "as it has always said, with only keys",
            " Questions you send with your own key go to Anthropic and OpenAI, with the text of the book up to where you've read. " +
                "Keys are in Settings › Advanced.",
            AskCopy.providerSentence(both),
        )
        assertEquals("", AskCopy.providerSentence(emptyList(), plan))

        assertEquals(
            "This phone can't run Gemini Nano, so your questions and the text of the book up to where you've read are sent to " +
                "OpenAI, using your ChatGPT plan. Accounts are in Settings › Advanced. Answers can contain spoilers and mistakes.",
            AskCopy.keysOnly(openAi, noun = "phone", chatGptPlans = plan),
        )
        assertEquals(
            "This phone can't run Gemini Nano, so your questions and the text of the book up to where you've read are sent to " +
                "Anthropic and OpenAI, using your own key or ChatGPT plan. Accounts are in Settings › Advanced. Answers can " +
                "contain spoilers and mistakes.",
            AskCopy.keysOnly(both, noun = "phone", chatGptPlans = plan),
        )
        assertEquals(
            "This phone can't run Gemini Nano, so your questions and the text of the book up to where you've read are sent to " +
                "OpenAI, using your own key. Keys are in Settings › Advanced. Answers can contain spoilers and mistakes.",
            AskCopy.keysOnly(openAi, noun = "phone"),
        )
    }

    @Test
    fun `the coordinator's footer follows what is registered`() = SignedIn().use { test ->
        test.run {
            signInAndAgree()
            assertTrue(coordinator.settingsFooter, coordinator.settingsFooter.endsWith("using your ChatGPT plan. Accounts are in Settings › Advanced."))

            assertTrue(coordinator.registerKey(ProviderKind.ANTHROPIC, "sk-ant-test-1", claude))
            assertTrue(coordinator.settingsFooter, "your own key or ChatGPT plan" in coordinator.settingsFooter)
            assertTrue(coordinator.settingsFooter.endsWith("Accounts are in Settings › Advanced."))

            coordinator.removeKey(ProviderKind.OPENAI)
            assertTrue(coordinator.settingsFooter, coordinator.settingsFooter.endsWith("Keys are in Settings › Advanced."))
            assertFalse("ChatGPT" in coordinator.settingsFooter)
        }
    }

    @Test
    fun `on a phone that cannot run Gemini Nano, a sign-in keeps Ask on as a key does`() {
        // ML Kit saying the phone will never run it.
        val platform = CountingPlatform(availability = AskAvailability.UNSUPPORTED_DEVICE)
        SignedIn(platform = platform).use { test ->
            test.run {
                signInAndAgree()
                coordinator.checkAvailability()?.join()

                assertTrue("the sign-in keeps Ask on", harness.settings.askEnabled)
                assertFalse(coordinator.deviceSupported)
                assertTrue(coordinator.canAsk)
                assertEquals(AskAnswerer.OPENAI, coordinator.defaultAnswerer)
                assertEquals(listOf(AskAnswerer.OPENAI), coordinator.offeredAnswerers)
                assertEquals(
                    AskCopy.keysOnly(listOf(ProviderKind.OPENAI), chatGptPlans = setOf(ProviderKind.OPENAI)),
                    coordinator.settingsFooter,
                )
                val job = ask(coordinator.defaultAnswerer!!)
                assertTrue("${job.state}", text(job)?.contains("(plan)") == true)

                // Signed out, the phone is one that cannot ask again.
                coordinator.removeKey(ProviderKind.OPENAI)
                assertFalse(harness.settings.askEnabled)
            }
        }
    }
}
