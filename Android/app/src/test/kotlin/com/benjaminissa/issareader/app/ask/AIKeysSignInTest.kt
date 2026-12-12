package com.benjaminissa.issareader.app.ask

import com.benjaminissa.issareader.app.TestTokens
import com.benjaminissa.issareader.app.platform.KeystoreTokenStorage
import com.benjaminissa.issareader.app.ui.ask.AccountMethod
import com.benjaminissa.issareader.app.ui.settings.AddAccountReplaces
import com.benjaminissa.issareader.app.ui.ask.AskAIPageState
import com.benjaminissa.issareader.app.ui.settings.signInNotSaved
import com.benjaminissa.issareader.app.ui.settings.signInUnreadable
import com.benjaminissa.issareader.ask.OpenAiOAuthSession
import com.benjaminissa.issareader.ask.ProviderKind
import com.benjaminissa.issareader.ask.ProviderModel
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import com.benjaminissa.issareader.core.KeyValueStore
import com.benjaminissa.issareader.core.auth.TokenPersisting
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.security.InvalidKeyException
import java.time.Instant
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey

/**
 * A ChatGPT sign-in as the reader's keys keep it: sealed as one string beside
 * the keys, never beside a key for the same provider, and with nothing of the
 * account in the preferences, which travel in a backup. Every token and
 * address is a fake.
 */
class AIKeysSignInTest {
    @get:Rule val folder = TemporaryFolder()

    private val gpt = ProviderModel(id = "gpt-6.2-sol", displayName = "GPT-6.2 Sol", contextSize = 1_050_000, supportsEffort = true)
    private val claude = ProviderModel(id = "claude-test", displayName = "Claude Test", contextSize = 200_000)
    private val email = "reader@example.com"

    private fun session(access: String = "at_1", refresh: String? = "rt_1", clientId: String = "oaiapp_issued", email: String? = this.email) =
        OpenAiOAuthSession(access, refresh, Instant.ofEpochSecond(1_800_003_600), clientId, hostId = "urn:uuid:host-1", accountEmail = email)

    /** Preferences that remember everything ever written to them, removed since or not. */
    private class RecordingStore(private val inner: InMemoryKeyValueStore = InMemoryKeyValueStore()) : KeyValueStore by inner {
        val written = ArrayList<Pair<String, String?>>()

        override fun putString(key: String, value: String?) {
            written += key to value
            inner.putString(key, value)
        }
    }

    /** The Keystore key the sealed strings are sealed with, which can be made to fail. */
    private class Key : KeystoreTokenStorage.KeyProvider {
        var broken = false
        private val key: SecretKey = KeyGenerator.getInstance("AES").apply { init(256) }.generateKey()

        override fun key(): SecretKey {
            if (broken) throw InvalidKeyException("Keystore operation failed")
            return key
        }
    }

    /** Sealed storage that can refuse a write, as a Keystore that will not seal does. */
    private class Refusing(private val inner: TestTokens = TestTokens()) : TokenPersisting by inner {
        var refuses = false

        override fun write(token: String, account: String): Boolean = !refuses && inner.write(token, account)
    }

    // Round trip

    @Test
    fun `a sign-in is sealed as one string under a name of its own, and reads back whole`() {
        val defaults = InMemoryKeyValueStore()
        val storage = KeystoreTokenStorage(folder.root, Key())
        val keys = AIKeys(storage, defaults)

        assertTrue(keys.registerSignIn(ProviderKind.OPENAI, session(), gpt))

        val registration = keys.registration(ProviderKind.OPENAI)!!
        assertEquals(AIKeys.AuthMethod.CHATGPT_SIGN_IN, registration.authMethod)
        assertTrue(registration.isChatGptSignIn)
        assertEquals(gpt, registration.model)
        assertEquals(session(), keys.signInSession(ProviderKind.OPENAI))
        assertEquals(email, keys.accountEmail(ProviderKind.OPENAI))
        assertEquals("openai.oauth", AIKeys.sessionAccount(ProviderKind.OPENAI))
        assertEquals("the one string the session is", session().toJson(), storage.read("openai.oauth"))
        assertNull("a sign-in is not a key", keys.key(ProviderKind.OPENAI))
        assertNull(storage.read("openai"))
        // Sealed: what is on disk is not the tokens.
        val onDisk = folder.root.listFiles().orEmpty()
        assertEquals(1, onDisk.size)
        val bytes = onDisk.single().readBytes().toString(Charsets.ISO_8859_1)
        for (secret in listOf("at_1", "rt_1", email)) assertFalse(secret in bytes)

        // A relaunch finds it.
        val relaunched = AIKeys(storage, defaults)
        assertEquals(listOf(ProviderKind.OPENAI), relaunched.registered)
        assertTrue(relaunched.registration(ProviderKind.OPENAI)!!.isChatGptSignIn)
        assertEquals(session(), relaunched.signInSession(ProviderKind.OPENAI))
    }

    @Test
    fun `nothing of the account or its tokens is ever written to the preferences`() {
        val defaults = RecordingStore()
        val keys = AIKeys(TestTokens(), defaults)

        keys.openAiHostId()
        assertTrue(keys.registerSignIn(ProviderKind.OPENAI, session(), gpt))
        assertTrue(keys.updateSignIn(ProviderKind.OPENAI, session(access = "at_2", refresh = "rt_2")))
        keys.choose(gpt.copy(id = "gpt-6-luna", displayName = "GPT-6 Luna"), ProviderKind.OPENAI)
        keys.remove(ProviderKind.OPENAI)

        assertTrue("the registration was written", defaults.written.any { it.first == AIKeys.REGISTRATIONS_KEY })
        for ((key, value) in defaults.written) {
            for (secret in listOf(email, "example.com", "at_1", "rt_1", "at_2", "rt_2")) {
                assertFalse("$key held part of the session", value.orEmpty().contains(secret))
            }
        }
        assertEquals(
            "and only the three things it is for",
            setOf(AIKeys.REGISTRATIONS_KEY, AIKeys.OPENAI_HOST_ID_KEY, AIKeys.OPENAI_CLIENT_ID_KEY),
            defaults.written.map { it.first }.toSet(),
        )
    }

    @Test
    fun `a sign-in OpenAI gave no address for has none, and an empty one is none`() {
        val keys = AIKeys(TestTokens(), InMemoryKeyValueStore())
        assertTrue(keys.registerSignIn(ProviderKind.OPENAI, session(email = null), gpt))
        assertNull(keys.accountEmail(ProviderKind.OPENAI))
        assertTrue(keys.registerSignIn(ProviderKind.OPENAI, session(email = ""), gpt))
        assertNull(keys.accountEmail(ProviderKind.OPENAI))
    }

    @Test
    fun `a registration saved before there were sign-ins is a key`() {
        val defaults = InMemoryKeyValueStore()
        val tokens = TestTokens()
        // As 1.8.0 wrote it: no method at all.
        defaults.putString(
            AIKeys.REGISTRATIONS_KEY,
            """[{"kind":"anthropic","model":{"id":"claude-test","displayName":"Claude Test","contextSize":200000},"added":1000},""" +
                """{"kind":"openai","model":{"id":"gpt-6.2-sol","displayName":"GPT-6.2 Sol","contextSize":1050000},"added":2000}]""",
        )
        tokens.write("sk-ant-test-1", "anthropic")
        tokens.write("sk-test-1", "openai")

        val keys = AIKeys(tokens, defaults)

        assertEquals(listOf(ProviderKind.ANTHROPIC, ProviderKind.OPENAI), keys.registered)
        assertTrue(keys.registrations.all { it.authMethod == AIKeys.AuthMethod.API_KEY })
        assertEquals("sk-test-1", keys.key(ProviderKind.OPENAI))
        assertNull(keys.signInSession(ProviderKind.OPENAI))
    }

    @Test
    fun `a method this build does not know is not guessed at`() {
        val defaults = InMemoryKeyValueStore()
        val tokens = TestTokens()
        defaults.putString(
            AIKeys.REGISTRATIONS_KEY,
            """[{"kind":"openai","model":{"id":"gpt-6.2-sol","displayName":"GPT-6.2 Sol","contextSize":1050000},"added":2000,"authMethod":"passkey"}]""",
        )
        tokens.write("sk-test-1", "openai")

        val keys = AIKeys(tokens, defaults)

        assertFalse("a key was used for a registration that never said key", keys.hasAny)
        assertNull(keys.key(ProviderKind.OPENAI))
    }

    // One or the other

    @Test
    fun `a key and a sign-in for OpenAI are never both kept — saving either removes the other`() {
        val tokens = TestTokens()
        val keys = AIKeys(tokens, InMemoryKeyValueStore(), now = { 5_000 })

        assertTrue(keys.register(ProviderKind.OPENAI, "sk-test-1", gpt))
        assertTrue(keys.registerSignIn(ProviderKind.OPENAI, session(), gpt))
        assertNull("the key went when the reader signed in", tokens.read("openai"))
        assertEquals(session().toJson(), tokens.read("openai.oauth"))
        assertEquals(1, keys.registrations.size)
        assertTrue(keys.registration(ProviderKind.OPENAI)!!.isChatGptSignIn)

        assertTrue(keys.register(ProviderKind.OPENAI, "sk-test-2", gpt))
        assertNull("the sign-in went when the reader added a key", tokens.read("openai.oauth"))
        assertEquals("sk-test-2", tokens.read("openai"))
        assertEquals(1, keys.registrations.size)
        assertEquals(AIKeys.AuthMethod.API_KEY, keys.registration(ProviderKind.OPENAI)!!.authMethod)
        assertNull(keys.signInSession(ProviderKind.OPENAI))
        assertNull(keys.accountEmail(ProviderKind.OPENAI))
        assertEquals("when it was first added is kept through both", 5_000, keys.registration(ProviderKind.OPENAI)!!.added)
    }

    @Test
    fun `a sign-in beside another provider's key touches only its own`() {
        val tokens = TestTokens()
        var clock = 1_000L
        val keys = AIKeys(tokens, InMemoryKeyValueStore(), now = { clock })
        assertTrue(keys.register(ProviderKind.ANTHROPIC, "sk-ant-test-1", claude))
        clock = 2_000
        assertTrue(keys.registerSignIn(ProviderKind.OPENAI, session(), gpt))

        assertEquals(listOf(ProviderKind.ANTHROPIC, ProviderKind.OPENAI), keys.registered)
        assertEquals("sk-ant-test-1", keys.key(ProviderKind.ANTHROPIC))

        // Signing out of the second of the two leaves the first as it was.
        keys.remove(ProviderKind.OPENAI)
        assertEquals(listOf(ProviderKind.ANTHROPIC), keys.registered)
        assertEquals("sk-ant-test-1", tokens.read("anthropic"))
        assertNull(tokens.read("openai.oauth"))
    }

    @Test
    fun `only OpenAI can be signed in to`() {
        val tokens = TestTokens()
        val keys = AIKeys(tokens, InMemoryKeyValueStore())
        assertFalse(keys.registerSignIn(ProviderKind.ANTHROPIC, session(), claude))
        assertFalse(keys.hasAny)
        assertNull(tokens.read("anthropic.oauth"))
    }

    @Test
    fun `a sign-in that cannot be sealed is not registered, and what was there before stays`() {
        val storage = Refusing()
        val keys = AIKeys(storage, InMemoryKeyValueStore())
        assertTrue(keys.register(ProviderKind.OPENAI, "sk-test-1", gpt))
        storage.refuses = true

        assertFalse(keys.registerSignIn(ProviderKind.OPENAI, session(), gpt))

        assertEquals(AIKeys.AuthMethod.API_KEY, keys.registration(ProviderKind.OPENAI)!!.authMethod)
        assertEquals("sk-test-1", keys.key(ProviderKind.OPENAI))
        assertNull("no client id is kept from a sign-in that was not", keys.openAiClientId())
        assertEquals("Your ChatGPT sign-in couldn't be saved on this phone. Try again.", signInNotSaved("phone"))
    }

    // Revoking, and when not to

    /**
     * Whether OpenAI's revocation ends one token or everything granted to the
     * client is not known, so nothing is revoked while a sign-in is being
     * kept: a key over a sign-in and a sign-out revoke; a sign-in over a
     * sign-in does not.
     */
    @Test
    fun `a session is revoked when a key replaces it or the reader signs out, and never when another sign-in replaces it`() {
        val revoked = ArrayList<OpenAiOAuthSession>()
        val tokens = TestTokens()
        var clock = 1_000L
        val keys = AIKeys(tokens, InMemoryKeyValueStore(), now = { clock }, revoker = { revoked += it })
        // Anthropic's key is the first row throughout, and is never the one acted on.
        assertTrue(keys.register(ProviderKind.ANTHROPIC, "sk-ant-test-1", claude))
        clock = 2_000

        // A first sign-in, and a key over a key, displace no session.
        assertTrue(keys.registerSignIn(ProviderKind.OPENAI, session(), gpt))
        assertTrue(keys.register(ProviderKind.ANTHROPIC, "sk-ant-test-2", claude))
        assertTrue(revoked.isEmpty())

        // Renewed tokens replace the sealed ones without anything being revoked.
        assertTrue(keys.updateSignIn(ProviderKind.OPENAI, session(access = "at_2", refresh = "rt_2")))
        assertTrue(revoked.isEmpty())

        // Another sign-in: the one that was there is dropped, not revoked —
        // revoking it might end the one now kept.
        assertTrue(keys.registerSignIn(ProviderKind.OPENAI, session(access = "at_b", refresh = "rt_b"), gpt))
        assertTrue("the old session was revoked while a sign-in is kept", revoked.isEmpty())
        assertEquals("at_b", keys.signInSession(ProviderKind.OPENAI)?.accessToken)

        // A key over the sign-in: no sign-in remains, so the one displaced is revoked.
        assertTrue(keys.register(ProviderKind.OPENAI, "sk-test-1", gpt))
        assertEquals(listOf("rt_b"), revoked.map { it.refreshToken })

        // Removing a key revokes nothing; signing out revokes the session, once.
        keys.remove(ProviderKind.OPENAI)
        assertEquals(1, revoked.size)
        assertTrue(keys.registerSignIn(ProviderKind.OPENAI, session(access = "at_c", refresh = "rt_c"), gpt))
        keys.remove(ProviderKind.OPENAI)
        assertEquals(listOf("rt_b", "rt_c"), revoked.map { it.refreshToken })
        keys.remove(ProviderKind.OPENAI)
        assertEquals("nothing is there to revoke a second time", 2, revoked.size)

        // And the other provider's key was never touched.
        assertEquals(listOf(ProviderKind.ANTHROPIC), keys.registered)
        assertEquals("sk-ant-test-2", keys.key(ProviderKind.ANTHROPIC))
        keys.remove(ProviderKind.ANTHROPIC)
        assertEquals(2, revoked.size)
    }

    @Test
    fun `a session nobody kept is revoked only while no sign-in is kept`() {
        val revoked = ArrayList<OpenAiOAuthSession>()
        val tokens = TestTokens()
        val keys = AIKeys(tokens, InMemoryKeyValueStore(), revoker = { revoked += it })
        val stray = session(access = "at_x", refresh = "rt_x")

        // Nothing registered, or only a key: revoked.
        assertTrue(keys.discardSession(ProviderKind.OPENAI, stray))
        assertTrue(keys.register(ProviderKind.OPENAI, "sk-test-1", gpt))
        assertTrue(keys.discardSession(ProviderKind.OPENAI, stray))
        assertEquals(listOf("rt_x", "rt_x"), revoked.map { it.refreshToken })
        assertEquals("letting go of one stores nothing", AIKeys.AuthMethod.API_KEY, keys.registration(ProviderKind.OPENAI)?.authMethod)

        // A sign-in kept: dropped, and not revoked.
        assertTrue(keys.registerSignIn(ProviderKind.OPENAI, session(), gpt))
        assertFalse(keys.discardSession(ProviderKind.OPENAI, stray))
        assertEquals(2, revoked.size)
        assertEquals("the one kept is untouched", "at_1", keys.signInSession(ProviderKind.OPENAI)?.accessToken)

        // Kept still, though it cannot be read just now.
        tokens.delete("openai.oauth")
        keys.refresh()
        assertTrue(keys.needsSignInAgain(ProviderKind.OPENAI))
        assertFalse(keys.discardSession(ProviderKind.OPENAI, stray))
        assertEquals(2, revoked.size)

        // Signed out: revoked again.
        keys.remove(ProviderKind.OPENAI)
        assertTrue(keys.discardSession(ProviderKind.OPENAI, stray))
        assertEquals(3, revoked.size)
    }

    @Test
    fun `a save that fails displaces nothing, so nothing is revoked`() {
        val revoked = ArrayList<OpenAiOAuthSession>()
        val storage = Refusing()
        val keys = AIKeys(storage, InMemoryKeyValueStore(), revoker = { revoked += it })
        assertTrue(keys.registerSignIn(ProviderKind.OPENAI, session(), gpt))
        storage.refuses = true

        assertFalse(keys.register(ProviderKind.OPENAI, "sk-test-1", gpt))
        assertFalse(keys.register(ProviderKind.OPENAI, "   ", gpt))
        assertFalse(keys.registerSignIn(ProviderKind.OPENAI, session(access = "at_b", refresh = "rt_b"), gpt))

        assertTrue(revoked.isEmpty())
        assertEquals("the sign-in is still the one there", "at_1", keys.signInSession(ProviderKind.OPENAI)?.accessToken)
    }

    @Test
    fun `the app's way of revoking does not wait, and keeps what goes wrong to itself`() {
        val asked = ArrayList<String?>()
        val scope = kotlinx.coroutines.CoroutineScope(kotlinx.coroutines.Dispatchers.Unconfined)
        val revoking = AIKeys.revoking(scope) { gone ->
            asked += gone.refreshToken
            if (gone.refreshToken == "rt_fails") throw java.io.IOException("unreachable")
        }
        revoking(session(refresh = "rt_fails"))
        revoking(session(refresh = "rt_y"))
        assertEquals(listOf("rt_fails", "rt_y"), asked)
    }

    // A client id OpenAI refuses on its own page

    /**
     * OpenAI's page refuses a client id it does not know without sending the
     * browser back, so the app sees only a sign-in nobody answered. Two in a
     * row with the saved id give it up.
     */
    @Test
    fun `two unanswered sign-ins in a row forget the saved client id, and an answer starts the count again`() {
        val defaults = InMemoryKeyValueStore()
        val keys = AIKeys(TestTokens(), defaults)

        // With no client id saved there is nothing to count.
        keys.signInWentUnanswered()
        keys.signInWentUnanswered()
        assertEquals(0, defaults.getInt(AIKeys.OPENAI_CLIENT_UNANSWERED_KEY))

        assertTrue(keys.registerSignIn(ProviderKind.OPENAI, session(clientId = "oaiapp_issued"), gpt))
        keys.remove(ProviderKind.OPENAI)

        // One is a reader who changed their mind.
        keys.signInWentUnanswered()
        assertEquals("oaiapp_issued", keys.openAiClientId())
        assertEquals("kept beside the client id", 1, defaults.getInt("issa.ask.openaiClientIDUnanswered"))
        assertEquals("and across a relaunch", "oaiapp_issued", AIKeys(TestTokens(), defaults).openAiClientId())

        // An answer — a code or a refusal — and the count starts again.
        keys.signInWasAnswered()
        assertEquals(0, defaults.getInt(AIKeys.OPENAI_CLIENT_UNANSWERED_KEY))
        keys.signInWentUnanswered()
        assertEquals("not two in a row", "oaiapp_issued", keys.openAiClientId())

        // The second in a row, counted by a store made after a relaunch.
        AIKeys(TestTokens(), defaults).signInWentUnanswered()
        assertNull(keys.openAiClientId())
        assertNull(defaults.getString(AIKeys.OPENAI_CLIENT_ID_KEY))
        assertEquals("the count goes with the id", 0, defaults.getInt(AIKeys.OPENAI_CLIENT_UNANSWERED_KEY))
    }

    @Test
    fun `a client id saved or forgotten starts the count of unanswered sign-ins again`() {
        val defaults = InMemoryKeyValueStore()
        val keys = AIKeys(TestTokens(), defaults)
        assertTrue(keys.registerSignIn(ProviderKind.OPENAI, session(clientId = "oaiapp_issued"), gpt))
        keys.signInWentUnanswered()
        assertEquals(1, defaults.getInt(AIKeys.OPENAI_CLIENT_UNANSWERED_KEY))

        // A sign-in that finished: OpenAI knows the id.
        assertTrue(keys.registerSignIn(ProviderKind.OPENAI, session(clientId = "oaiapp_issued", access = "at_b"), gpt))
        assertEquals(0, defaults.getInt(AIKeys.OPENAI_CLIENT_UNANSWERED_KEY))

        keys.signInWentUnanswered()
        keys.forgetOpenAiClientId()
        assertEquals(0, defaults.getInt(AIKeys.OPENAI_CLIENT_UNANSWERED_KEY))
        assertNull(keys.openAiClientId())
    }

    // Renewals

    @Test
    fun `renewed tokens replace the sealed session, and say so when they could not`() {
        val storage = Refusing()
        val keys = AIKeys(storage, InMemoryKeyValueStore())
        assertTrue(keys.registerSignIn(ProviderKind.OPENAI, session(), gpt))

        val renewed = session(access = "at_2", refresh = "rt_2")
        assertTrue(keys.updateSignIn(ProviderKind.OPENAI, renewed))
        assertEquals(renewed, keys.signInSession(ProviderKind.OPENAI))

        storage.refuses = true
        assertFalse(keys.updateSignIn(ProviderKind.OPENAI, session(access = "at_3", refresh = "rt_3")))
        assertEquals("the last one sealed is still the one there", renewed, keys.signInSession(ProviderKind.OPENAI))
    }

    @Test
    fun `a renewal for a provider no longer signed in writes nothing`() {
        val tokens = TestTokens()
        val keys = AIKeys(tokens, InMemoryKeyValueStore())

        assertFalse("never signed in", keys.updateSignIn(ProviderKind.OPENAI, session()))
        assertNull(tokens.read("openai.oauth"))

        assertTrue(keys.registerSignIn(ProviderKind.OPENAI, session(), gpt))
        keys.remove(ProviderKind.OPENAI)
        assertFalse("signed out", keys.updateSignIn(ProviderKind.OPENAI, session(access = "at_2")))
        assertNull(tokens.read("openai.oauth"))

        assertTrue(keys.register(ProviderKind.OPENAI, "sk-test-1", gpt))
        assertFalse("a key now", keys.updateSignIn(ProviderKind.OPENAI, session(access = "at_2")))
        assertNull(tokens.read("openai.oauth"))
    }

    // The host and the client

    @Test
    fun `the host id is made once, as a lower-case UUID URN, beside the registrations`() {
        val defaults = InMemoryKeyValueStore()
        val keys = AIKeys(TestTokens(), defaults)
        assertNull("not before a reader signs in", defaults.getString("issa.ask.openaiHostID"))

        val host = keys.openAiHostId()

        assertTrue(host, Regex("urn:uuid:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}").matches(host))
        assertEquals(host, defaults.getString("issa.ask.openaiHostID"))
        assertEquals("the same every time", host, keys.openAiHostId())
        assertEquals("and after a relaunch", host, AIKeys(TestTokens(), defaults).openAiHostId())
        assertNotEquals("another install has another", host, AIKeys(TestTokens(), InMemoryKeyValueStore()).openAiHostId())
    }

    @Test
    fun `the client id OpenAI issued is kept when the reader agrees, outlives a sign-out, and can be forgotten`() {
        val defaults = InMemoryKeyValueStore()
        val keys = AIKeys(TestTokens(), defaults)
        assertNull(keys.openAiClientId())

        assertTrue(keys.registerSignIn(ProviderKind.OPENAI, session(clientId = "oaiapp_issued"), gpt))
        assertEquals("oaiapp_issued", keys.openAiClientId())
        assertEquals("oaiapp_issued", defaults.getString("issa.ask.openaiClientID"))

        keys.remove(ProviderKind.OPENAI)
        assertEquals("OpenAI asks for it to be used again", "oaiapp_issued", keys.openAiClientId())
        assertEquals("oaiapp_issued", AIKeys(TestTokens(), defaults).openAiClientId())

        keys.forgetOpenAiClientId()
        assertNull(keys.openAiClientId())
        assertNull(defaults.getString("issa.ask.openaiClientID"))
    }

    @Test
    fun `the placeholder every first sign-in sends is not kept as a client id`() {
        val keys = AIKeys(TestTokens(), InMemoryKeyValueStore())
        assertTrue(keys.registerSignIn(ProviderKind.OPENAI, session(clientId = "dynamic_agent_client"), gpt))
        assertNull(keys.openAiClientId())
        assertTrue(keys.registerSignIn(ProviderKind.OPENAI, session(clientId = ""), gpt))
        assertNull(keys.openAiClientId())
    }

    // Sealed storage that stops reading

    @Test
    fun `a sign-in that no longer decrypts is asked for again and nothing is deleted`() {
        val defaults = InMemoryKeyValueStore()
        val key = Key()
        val storage = KeystoreTokenStorage(folder.root, key)
        assertTrue(AIKeys(storage, defaults).registerSignIn(ProviderKind.OPENAI, session(), gpt))
        val sealed = folder.root.listFiles().orEmpty().toList()
        val registration = defaults.getString(AIKeys.REGISTRATIONS_KEY)
        key.broken = true

        val keys = AIKeys(storage, defaults)

        assertFalse("an unreadable sign-in was offered to Ask", keys.hasAny)
        assertNull(keys.registration(ProviderKind.OPENAI))
        assertNull(keys.signInSession(ProviderKind.OPENAI))
        assertNull(keys.accountEmail(ProviderKind.OPENAI))
        assertEquals(listOf(ProviderKind.OPENAI), keys.unreadable)
        assertTrue(keys.needsSignInAgain(ProviderKind.OPENAI))
        assertFalse("it was never a key", keys.needsKeyAgain(ProviderKind.OPENAI))
        assertFalse(keys.needsSignInAgain(ProviderKind.ANTHROPIC))
        assertEquals("Sign in again", AskAIPageState.accountRow(AccountMethod.CHATGPT, keys).subtitle)
        assertTrue(AskAIPageState.accountRow(AccountMethod.CHATGPT, keys).needsAgain)
        // A key in its place would replace it.
        assertEquals("Replaces your ChatGPT sign-in", AskAIPageState.accountRow(AccountMethod.OPENAI_KEY, keys).subtitle)
        // And the add sheet, opened from None yet, says the same.
        assertEquals(AddAccountReplaces.CHATGPT, AskAIPageState.openAiReplaces(keys))
        assertEquals("the registration was forgotten", registration, defaults.getString(AIKeys.REGISTRATIONS_KEY))
        assertTrue("the sealed session was deleted", sealed.isNotEmpty() && sealed.all { it.exists() })

        // The fault passes: the sign-in is back, with nothing done again.
        key.broken = false
        keys.refresh()
        assertEquals(listOf(ProviderKind.OPENAI), keys.registered)
        assertEquals(session(), keys.signInSession(ProviderKind.OPENAI))
        assertTrue(keys.unreadable.isEmpty())
        assertFalse(keys.needsSignInAgain(ProviderKind.OPENAI))
    }

    @Test
    fun `a sealed string that is not a session reads as a sign-in that is gone`() {
        val tokens = TestTokens()
        val defaults = InMemoryKeyValueStore()
        assertTrue(AIKeys(tokens, defaults).registerSignIn(ProviderKind.OPENAI, session(), gpt))
        tokens.write("not a session", "openai.oauth")

        val keys = AIKeys(tokens, defaults)

        assertFalse(keys.hasAny)
        assertTrue(keys.needsSignInAgain(ProviderKind.OPENAI))
    }

    /**
     * What Ask AI's page says on each of its four rows — a ChatGPT account,
     * an OpenAI key, an Anthropic key, a server of the reader's own — and for
     * a key it cannot read.
     */
    @Test
    fun `the rows say what can be done there`() {
        val tokens = TestTokens()
        val defaults = InMemoryKeyValueStore()
        val keys = AIKeys(tokens, defaults)
        fun row(method: AccountMethod) = AskAIPageState.accountRow(method, keys)
        assertEquals(
            listOf("ChatGPT account", "OpenAI API key", "Anthropic API key", "OpenAI-compatible server"),
            AccountMethod.entries.map { row(it).title },
        )
        assertEquals("Ollama, LM Studio, llama.cpp, OpenRouter or your own server.", row(AccountMethod.OPENAI_COMPATIBLE).subtitle)
        assertEquals("Use your ChatGPT Plus or Pro plan. No key needed.", row(AccountMethod.CHATGPT).subtitle)
        assertEquals("Billed to your OpenAI account, per question.", row(AccountMethod.OPENAI_KEY).subtitle)
        assertEquals("Billed to your Anthropic account, per question.", row(AccountMethod.ANTHROPIC_KEY).subtitle)
        assertTrue(AccountMethod.entries.none { row(it).connected || row(it).needsAgain })
        assertNull(AskAIPageState.openAiReplaces(keys))

        // An OpenAI key: its row is the account; ChatGPT says it replaces it;
        // Anthropic's is as it was.
        assertTrue(keys.register(ProviderKind.OPENAI, "sk-test-1", gpt))
        assertTrue(row(AccountMethod.OPENAI_KEY).connected)
        assertEquals("OpenAI", row(AccountMethod.OPENAI_KEY).title)
        assertFalse(row(AccountMethod.CHATGPT).connected)
        assertEquals("Replaces your OpenAI key", row(AccountMethod.CHATGPT).subtitle)
        assertEquals("ChatGPT account", row(AccountMethod.CHATGPT).title)
        assertEquals("Billed to your Anthropic account, per question.", row(AccountMethod.ANTHROPIC_KEY).subtitle)

        // A key that no longer reads back, on the row that is not the first.
        tokens.delete("openai")
        keys.refresh()
        assertEquals("Enter key again", row(AccountMethod.OPENAI_KEY).subtitle)
        assertTrue(row(AccountMethod.OPENAI_KEY).needsAgain)
        assertEquals("Replaces your OpenAI key", row(AccountMethod.CHATGPT).subtitle)
        assertFalse(row(AccountMethod.CHATGPT).needsAgain)
        assertEquals("the add sheet says the same", AddAccountReplaces.KEY, AskAIPageState.openAiReplaces(keys))
        assertEquals("Billed to your Anthropic account, per question.", row(AccountMethod.ANTHROPIC_KEY).subtitle)

        // A ChatGPT sign-in in its place: that row is the account, and the
        // key says it replaces the sign-in.
        assertTrue(keys.registerSignIn(ProviderKind.OPENAI, session(), gpt))
        assertTrue(row(AccountMethod.CHATGPT).connected)
        assertFalse(row(AccountMethod.OPENAI_KEY).connected || row(AccountMethod.OPENAI_KEY).needsAgain)
        assertEquals("Replaces your ChatGPT sign-in", row(AccountMethod.OPENAI_KEY).subtitle)

        // The last row, by identity: Anthropic's own key.
        assertTrue(keys.register(ProviderKind.ANTHROPIC, "sk-ant-test-1", gpt))
        assertTrue(row(AccountMethod.ANTHROPIC_KEY).connected)
        assertEquals("Anthropic", row(AccountMethod.ANTHROPIC_KEY).title)
        assertTrue("OpenAI's sign-in is untouched", row(AccountMethod.CHATGPT).connected)

        assertEquals(
            "Your ChatGPT sign-in can't be read on this tablet any more. Sign in again to keep using it.",
            signInUnreadable(noun = "tablet"),
        )
    }
}
