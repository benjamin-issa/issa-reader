package com.benjaminissa.issareader.app.ask

import com.benjaminissa.issareader.app.TestTokens
import com.benjaminissa.issareader.app.ask.AskHarness.Companion.boundary
import com.benjaminissa.issareader.app.ask.AskHarness.Companion.source
import com.benjaminissa.issareader.app.ui.ask.AccountMethod
import com.benjaminissa.issareader.app.ui.ask.AskRetry
import com.benjaminissa.issareader.app.ui.ask.AskAIPageState
import com.benjaminissa.issareader.ask.AskAnswerer
import com.benjaminissa.issareader.ask.AskFailure
import com.benjaminissa.issareader.ask.AskProfile
import com.benjaminissa.issareader.ask.AskPromptBuilder
import com.benjaminissa.issareader.ask.OpenAiCompatibleThinking
import com.benjaminissa.issareader.ask.ProviderKind
import com.benjaminissa.issareader.ask.ProviderModel
import com.benjaminissa.issareader.ask.ScriptedAnswerModel
import com.benjaminissa.issareader.core.IssaJson
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import okhttp3.HttpUrl.Companion.toHttpUrl
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * A reader's own OpenAI-compatible server, as the keys keep it and the
 * coordinator routes it: Swift's `AskProviderTests.openAICompatibleKeylessAndKeyed`
 * and `AskAccountRowsTests`' server cases, and the review's findings 5 and 14,
 * which Android does not copy. Keys are fakes.
 */
class AskServerTest {
    private val local = "http://192.168.1.20:11434/v1/".toHttpUrl()
    private val remote = "https://openrouter.ai/api/v1/".toHttpUrl()
    private val qwen = ProviderModel(id = "qwen3:32b", displayName = "qwen3:32b", contextSize = 32_768)
    private val claude = ProviderModel(id = "claude-test", displayName = "Claude Test", contextSize = 200_000)
    private val gpt = ProviderModel(id = "gpt-6.2-sol", displayName = "GPT-6.2 Sol", contextSize = 1_050_000)

    // The keys

    @Test
    fun `a server without a key keeps nothing sealed, and one with a key keeps it as any key is kept`() {
        val tokens = TestTokens()
        val keys = AIKeys(tokens, InMemoryKeyValueStore(), now = { 1_000 })
        assertTrue(keys.registerOpenAiCompatible(local, key = "  ", model = qwen))
        val keyless = keys.registration(ProviderKind.OPENAI_COMPATIBLE)!!
        assertEquals(AIKeys.AuthMethod.NO_KEY, keyless.authMethod)
        assertEquals(local, keyless.baseUrl)
        assertNull("nothing sealed for a server with no key", tokens.read(ProviderKind.OPENAI_COMPATIBLE.rawValue))
        assertNull(keys.key(ProviderKind.OPENAI_COMPATIBLE))
        assertEquals(listOf(ProviderKind.OPENAI_COMPATIBLE), keys.registered)

        assertTrue(keys.registerOpenAiCompatible(remote, key = " or-key-123 ", model = qwen))
        val keyed = keys.registration(ProviderKind.OPENAI_COMPATIBLE)!!
        assertEquals(AIKeys.AuthMethod.API_KEY, keyed.authMethod)
        assertEquals("or-key-123", keys.key(ProviderKind.OPENAI_COMPATIBLE))
        assertEquals("first added stays", 1_000, keyed.added)

        // Edited back to no key: the sealed key goes.
        assertTrue(keys.registerOpenAiCompatible(local, key = null, model = qwen))
        assertNull(tokens.read(ProviderKind.OPENAI_COMPATIBLE.rawValue))
    }

    @Test
    fun `the Thinking level is kept through an edit, and changed on its own`() {
        val keys = AIKeys(TestTokens(), InMemoryKeyValueStore())
        assertTrue(keys.registerOpenAiCompatible(local, key = null, model = qwen))
        assertEquals(OpenAiCompatibleThinking.SERVER_DEFAULT, keys.registration(ProviderKind.OPENAI_COMPATIBLE)!!.thinking)
        keys.setThinking(OpenAiCompatibleThinking.HIGH, ProviderKind.OPENAI_COMPATIBLE)
        assertTrue(keys.registerOpenAiCompatible(remote, key = "k", model = qwen))
        assertEquals(OpenAiCompatibleThinking.HIGH, keys.registration(ProviderKind.OPENAI_COMPATIBLE)!!.thinking)
    }

    @Test
    fun `a saved key goes only to the scheme, host and port it was saved for`() {
        val keys = AIKeys(TestTokens(), InMemoryKeyValueStore())
        assertFalse("nothing saved", keys.serverKeyApplies(remote))
        assertTrue(keys.registerOpenAiCompatible(remote, key = "or-key", model = qwen))
        assertTrue(keys.serverKeyApplies("https://OpenRouter.ai:443/api/v2/".toHttpUrl()))
        assertFalse(keys.serverKeyApplies("http://openrouter.ai/api/v1/".toHttpUrl()))
        assertFalse(keys.serverKeyApplies("https://openrouter.ai:8443/api/v1/".toHttpUrl()))
        assertFalse(keys.serverKeyApplies("https://evil.example/api/v1/".toHttpUrl()))
        assertTrue(keys.registerOpenAiCompatible(remote, key = null, model = qwen))
        assertFalse("a server with no key has no key to reuse", keys.serverKeyApplies(remote))
    }

    /** A 1.11.0 build's `Stored`, as it decodes the registrations: field for field, and its model too. */
    @Serializable
    private data class OldModel(val id: String, val displayName: String, val contextSize: Int, val created: Long? = null, val supportsEffort: Boolean = false)

    @Serializable
    private data class OldStored(val kind: String, val model: OldModel, val added: Long, val authMethod: String? = null)

    /** An older build's load and save: what it keeps of the list, written back over it. */
    private fun olderBuildRoundTrip(defaults: InMemoryKeyValueStore): List<OldStored> {
        val text = defaults.getString(AIKeys.REGISTRATIONS_KEY)!!
        val decoded = IssaJson.decodeFromString(ListSerializer(OldStored.serializer()), text)
        val kept = decoded.filter { it.kind == "anthropic" || it.kind == "openai" }
        defaults.putString(AIKeys.REGISTRATIONS_KEY, IssaJson.encodeToString(ListSerializer(OldStored.serializer()), kept))
        return kept
    }

    /**
     * Finding 14: Swift kept the server in the same array as the other
     * accounts, with values older builds cannot decode, and an older build
     * then lost every account. Here the server has a preferences name of its
     * own: an older build decodes the list it always did, with the accounts it
     * knows unchanged, and writing its list back does not touch the server.
     */
    @Test
    fun `an older build reads the accounts it knows, and its save never erases the server`() {
        val tokens = TestTokens()
        val defaults = InMemoryKeyValueStore()
        val keys = AIKeys(tokens, defaults, now = { 1_000 })
        assertTrue(keys.register(ProviderKind.ANTHROPIC, "sk-ant-test-1", claude))
        assertTrue(keys.register(ProviderKind.OPENAI, "sk-test-1", gpt))
        assertTrue(keys.registerOpenAiCompatible(local, key = "local-key", model = qwen))
        keys.setThinking(OpenAiCompatibleThinking.MEDIUM, ProviderKind.OPENAI_COMPATIBLE)

        // The older build: both accounts, as they were, and no server among them.
        val old = olderBuildRoundTrip(defaults)
        assertEquals(listOf("anthropic", "openai"), old.map { it.kind })
        assertEquals(listOf("claude-test", "gpt-6.2-sol"), old.map { it.model.id })
        assertEquals(listOf("apiKey", "apiKey"), old.map { it.authMethod })
        assertFalse("the server is under its own name", defaults.getString(AIKeys.REGISTRATIONS_KEY)!!.contains("openai-compatible"))

        // This build again, after the older one saved: all three.
        val again = AIKeys(tokens, defaults)
        assertEquals(setOf(ProviderKind.ANTHROPIC, ProviderKind.OPENAI, ProviderKind.OPENAI_COMPATIBLE), again.registered.toSet())
        val server = again.registration(ProviderKind.OPENAI_COMPATIBLE)!!
        assertEquals(local, server.baseUrl)
        assertEquals(OpenAiCompatibleThinking.MEDIUM, server.thinking)
        assertEquals("local-key", again.key(ProviderKind.OPENAI_COMPATIBLE))

        // Finding 6 of the Android review: a later build's server, asked a way
        // this build does not know, goes through an older build untouched, as
        // this build's does — and this build's own saves write it back as it
        // was, where they used to erase it.
        val later = """{"kind":"openai-compatible","model":{"id":"qwen3:32b","displayName":"qwen3:32b","contextSize":32768},""" +
            """"added":4000,"authMethod":"deviceCode","baseUrl":"http://192.168.1.20:11434/v1/","thinking":"medium"}"""
        defaults.putString(AIKeys.SERVER_KEY, later)
        olderBuildRoundTrip(defaults)
        val thisBuild = AIKeys(tokens, defaults)
        assertNull("a server this build cannot read is not offered", thisBuild.registration(ProviderKind.OPENAI_COMPATIBLE))
        assertFalse("nor asked a key for", thisBuild.needsKeyAgain(ProviderKind.OPENAI_COMPATIBLE))
        thisBuild.choose(claude.copy(id = "claude-test-2"), ProviderKind.ANTHROPIC)
        assertEquals(later, defaults.getString(AIKeys.SERVER_KEY))
        assertEquals(listOf("claude-test-2", "gpt-6.2-sol"), olderBuildRoundTrip(defaults).map { it.model.id })
        assertEquals(later, defaults.getString(AIKeys.SERVER_KEY))
    }

    /** The entries [AIKeys.REGISTRATIONS_KEY] holds, each as JSON. */
    private fun InMemoryKeyValueStore.registrationEntries(): List<JsonElement> =
        IssaJson.parseToJsonElement(getString(AIKeys.REGISTRATIONS_KEY)!!).jsonArray.toList()

    @Test
    fun `this build reads both names, one entry at a time, and keeps what a later build wrote`() {
        val defaults = InMemoryKeyValueStore()
        val tokens = TestTokens()
        tokens.write("sk-ant-test-1", "anthropic")
        val gemini = """{"kind":"gemini","model":{"id":"g"},"added":2000,"authMethod":"apiKey"}"""
        val brokenOpenAi = """{"kind":"openai","model":"not a model","added":3000}"""
        val passkeyOpenAi = """{"kind":"openai","model":{"id":"gpt-7","displayName":"GPT-7","contextSize":2000000},"added":3500,"authMethod":"passkey"}"""
        defaults.putString(
            AIKeys.REGISTRATIONS_KEY,
            """[{"kind":"anthropic","model":{"id":"claude-test","displayName":"Claude Test","contextSize":200000},"added":1000,"authMethod":"apiKey"},""" +
                "$gemini,$brokenOpenAi,$passkeyOpenAi]",
        )
        defaults.putString(
            AIKeys.SERVER_KEY,
            """{"kind":"openai-compatible","model":{"id":"qwen3:32b","displayName":"qwen3:32b","contextSize":32768,"hasReportedContextSize":false},""" +
                """"added":4000,"authMethod":"noKey","baseUrl":"http://192.168.1.20:11434/v1/","thinking":"ultra"}""",
        )
        val keys = AIKeys(tokens, defaults)
        // The broken OpenAI entry costs itself alone.
        assertEquals(listOf(ProviderKind.ANTHROPIC, ProviderKind.OPENAI_COMPATIBLE), keys.registered)
        val server = keys.registration(ProviderKind.OPENAI_COMPATIBLE)!!
        assertFalse(server.model.hasReportedContextSize)
        assertEquals("a later build's level reads as the default", OpenAiCompatibleThinking.SERVER_DEFAULT, server.thinking)

        // Saving keeps every entry it could not read, as it was written: a
        // later build's provider, and a provider it knows with a method or a
        // field of a later build's (the Android review's finding 6), and the
        // server's Thinking level a later build named (finding 14).
        keys.choose(claude.copy(id = "claude-test-2"), ProviderKind.ANTHROPIC)
        val kept = defaults.registrationEntries()
        for (entry in listOf(gemini, brokenOpenAi, passkeyOpenAi)) {
            assertTrue("$entry was not written back as it was", IssaJson.parseToJsonElement(entry) in kept)
        }
        assertEquals("ultra", IssaJson.parseToJsonElement(defaults.getString(AIKeys.SERVER_KEY)!!).jsonObject["thinking"]?.jsonPrimitive?.content)

        // A level the reader chooses here is saved in its place.
        keys.setThinking(OpenAiCompatibleThinking.LOW, ProviderKind.OPENAI_COMPATIBLE)
        assertTrue(defaults.getString(AIKeys.SERVER_KEY)!!.contains("\"low\""))
        keys.choose(claude, ProviderKind.ANTHROPIC)
        assertTrue(defaults.getString(AIKeys.SERVER_KEY)!!.contains("\"low\""))

        // OpenAI connected here: what the reader chose is its one entry, and the later build's go.
        assertTrue(keys.register(ProviderKind.OPENAI, "sk-test-1", gpt))
        val openAi = defaults.registrationEntries().filter { it.jsonObject["kind"]?.jsonPrimitive?.content == "openai" }
        assertEquals(1, openAi.size)
        assertEquals("gpt-6.2-sol", openAi.single().jsonObject["model"]?.jsonObject?.get("id")?.jsonPrimitive?.content)
        assertTrue(IssaJson.parseToJsonElement(gemini) in defaults.registrationEntries())

        // Removed, its name goes.
        keys.remove(ProviderKind.OPENAI_COMPATIBLE)
        assertNull(defaults.getString(AIKeys.SERVER_KEY))
        assertEquals(listOf(ProviderKind.ANTHROPIC, ProviderKind.OPENAI), keys.registered)
    }

    /** Finding 6: a later build's server this build cannot read stays until the reader adds one here. */
    @Test
    fun `a later build's server is written back by every save, and replaced only by one added here`() {
        val defaults = InMemoryKeyValueStore()
        val tokens = TestTokens()
        val later = """{"kind":"openai-compatible","model":{"id":"qwen3:32b","contextSize":"32K"},"added":4000,"authMethod":"apiKey",""" +
            """"baseUrl":"http://192.168.1.20:11434/v1/"}"""
        defaults.putString(AIKeys.SERVER_KEY, later)
        val keys = AIKeys(tokens, defaults)
        assertTrue(keys.registered.isEmpty())
        assertTrue(keys.register(ProviderKind.OPENAI, "sk-test-1", gpt))
        keys.choose(gpt.copy(id = "gpt-6.1-terra"), ProviderKind.OPENAI)
        keys.remove(ProviderKind.OPENAI)
        assertEquals(later, defaults.getString(AIKeys.SERVER_KEY))
        assertEquals(later, AIKeys(tokens, defaults).let { again -> again.choose(gpt, ProviderKind.OPENAI); defaults.getString(AIKeys.SERVER_KEY) })

        assertTrue(keys.registerOpenAiCompatible(remote, key = null, model = qwen))
        assertEquals(remote, AIKeys(tokens, defaults).registration(ProviderKind.OPENAI_COMPATIBLE)?.baseUrl)
    }

    /**
     * The preferences go into a backup and the keys do not: a server with no
     * key comes back connected on a restored phone, as its address does, and
     * one with a key asks for the key again.
     */
    @Test
    fun `restored from a backup, a keyless server is connected and a keyed one asks for its key`() {
        val defaults = InMemoryKeyValueStore()
        assertTrue(AIKeys(TestTokens(), defaults).registerOpenAiCompatible(local, key = null, model = qwen))
        assertEquals(listOf(ProviderKind.OPENAI_COMPATIBLE), AIKeys(TestTokens(), defaults).registered)

        val keyed = InMemoryKeyValueStore()
        assertTrue(AIKeys(TestTokens(), keyed).registerOpenAiCompatible(remote, key = "or-key", model = qwen))
        val restored = AIKeys(TestTokens(), keyed)
        assertTrue(restored.registered.isEmpty())
        assertTrue(restored.needsKeyAgain(ProviderKind.OPENAI_COMPATIBLE))
        assertEquals("Enter key again", AskAIPageState.accountRow(AccountMethod.OPENAI_COMPATIBLE, restored).subtitle)
    }

    @Test
    fun `a connected server's row is it, with or without a key, named by its address`() {
        val keys = AIKeys(TestTokens(), InMemoryKeyValueStore())
        fun row() = AskAIPageState.accountRow(AccountMethod.OPENAI_COMPATIBLE, keys)
        assertFalse(row().connected)
        assertEquals("OpenAI-compatible server", row().title)
        assertTrue(keys.registerOpenAiCompatible(local, key = null, model = qwen))
        assertTrue(row().connected)
        assertEquals("Your AI server", row().title)
        assertEquals("192.168.1.20:11434 · qwen3:32b", row().subtitle)
        assertTrue(keys.registerOpenAiCompatible(remote, key = "k", model = qwen))
        assertTrue(row().connected)
        assertEquals("openrouter.ai · qwen3:32b", row().subtitle)
        // The other three are as they were.
        assertFalse(AskAIPageState.accountRow(AccountMethod.OPENAI_KEY, keys).connected)
        assertEquals(listOf(ProviderKind.OPENAI, ProviderKind.ANTHROPIC, ProviderKind.OPENAI_COMPATIBLE), AskDefaults.providerOrder)
    }

    // The coordinator

    /** A provider's wire for each, so the engine keeps a conversation, answering with its own mark. */
    private fun harness(): AskHarness {
        val device = ScriptedAnswerModel()
        return AskHarness(
            model = device,
            platform = CountingPlatform(model = device),
            keyStore = TestTokens(),
            providers = ProviderKind.entries.associateWith { kind ->
                ScriptedAnswerModel(
                    listOf(ScriptedAnswerModel.Turn.answer("Alice followed a white rabbit (${kind.rawValue}).\nSources: 1")),
                    contextSize = 200_000,
                    runsItsOwnToolLoop = true,
                )
            },
        )
    }

    private suspend fun AskHarness.ask(question: String = "What did Alice follow?"): AskJob {
        val job = coordinator.ask(question, source(), boundary(), AskAnswerer.OPENAI_COMPATIBLE)!!
        job.task?.join()
        return job
    }

    @Test
    fun `a server is asked without a key, at its address, and an edit rebuilds it with the new address and key`() = harness().use { harness ->
        harness.run {
            assertTrue(coordinator.registerServer(local, key = null, model = qwen, makeDefault = true))
            assertEquals(AIKeys.AuthMethod.NO_KEY, keys.registration(ProviderKind.OPENAI_COMPATIBLE)?.authMethod)
            assertEquals(AskAnswerer.OPENAI_COMPATIBLE, coordinator.defaultAnswerer)

            val job = ask()
            assertEquals(AskAnswerer.OPENAI_COMPATIBLE, job.answerer)
            assertTrue("${job.state}", (job.state as? AskJob.State.Answered)?.answer?.text?.contains("(openai-compatible)") == true)
            assertEquals(listOf(Triple(ProviderKind.OPENAI_COMPATIBLE, "qwen3:32b", "")), built.toList())
            assertEquals(listOf(local), builtBaseUrls.toList())
            // Passages, GPT's rules and the server's reminder.
            val received = providers.getValue(ProviderKind.OPENAI_COMPATIBLE).received.single()
            assertEquals(AskPromptBuilder.openAiInstructions, received.instructions)
            assertTrue(received.prompt.contains(AskPromptBuilder.openAiCompatibleReminder))
            assertNull(received.options.reasoningEffort)

            coordinator.setThinking(OpenAiCompatibleThinking.HIGH)
            assertTrue(coordinator.registerServer(remote, key = "or-key-123", model = qwen))
            coordinator.discard("alice-uuid")
            ask()
            assertEquals(2, built.size)
            assertEquals("or-key-123", built[1].third)
            assertEquals(remote, builtBaseUrls[1])
            assertEquals("high", providers.getValue(ProviderKind.OPENAI_COMPATIBLE).received.last().options.reasoningEffort)
            assertEquals("openrouter.ai", coordinator.serverHost)
        }
    }

    /**
     * Finding 5: Swift's follow-up in a conversation still open went on to the
     * old address with the old key after the reader edited the server — the
     * whole conversation, book's passages and all. Here an edit ends the
     * server's open conversations: the answer stays on screen, no follow-up is
     * offered, and the next question goes to the new address.
     */
    @Test
    fun `after the server is edited, an open conversation takes no follow-up to the old address`() = harness().use { harness ->
        harness.run {
            assertTrue(coordinator.registerServer(local, key = null, model = qwen))
            assertTrue(coordinator.registerKey(ProviderKind.ANTHROPIC, "sk-ant-test-1", claude))
            val first = ask()
            assertTrue("${first.state}", first.canFollowUp)
            val other = coordinator.ask("What did Alice follow?", source("other-uuid"), boundary(), AskAnswerer.ANTHROPIC)!!
            other.task?.join()
            assertTrue(other.canFollowUp)

            assertTrue(coordinator.registerServer(remote, key = "or-key-123", model = qwen))
            val shown = coordinator.job("alice-uuid")!!
            assertSame("the answer stays on screen", first, shown)
            assertTrue(shown.state.isAnswered)
            assertFalse("no follow-up is offered", shown.canFollowUp)
            assertNull("and none is sent", coordinator.followUp("And then?", "alice-uuid"))
            assertEquals("nothing more reached the old server", 1, providers.getValue(ProviderKind.OPENAI_COMPATIBLE).received.size)
            assertTrue("another provider's conversation goes on", coordinator.job("other-uuid")!!.canFollowUp)

            // A new question at the same place goes to the new address, with the new key.
            ask("What did Alice follow next?")
            assertEquals(remote, builtBaseUrls.last())
            assertEquals("or-key-123", built.last().third)
        }
    }

    /**
     * Finding 10 of the Android review: a follow-up that failed, with the
     * server edited after it, has no conversation to be asked again in. Try
     * again asked `followUp`, which said no, and nothing happened. It asks
     * the question afresh now, at the new address.
     */
    @Test
    fun `Try again on a follow-up whose server was edited asks it afresh, at the new address`() {
        val device = ScriptedAnswerModel()
        val server = ScriptedAnswerModel(
            listOf(
                ScriptedAnswerModel.Turn.answer("Alice followed a white rabbit.\nSources: 1"),
                ScriptedAnswerModel.Turn(failure = AskFailure.ProviderUnreachable),
                ScriptedAnswerModel.Turn.answer("Down a rabbit-hole.\nSources: 1"),
            ),
            contextSize = 200_000,
            runsItsOwnToolLoop = true,
        )
        AskHarness(
            model = device, platform = CountingPlatform(model = device), keyStore = TestTokens(),
            providers = mapOf(ProviderKind.OPENAI_COMPATIBLE to server),
        ).use { harness ->
            harness.run {
                assertTrue(coordinator.registerServer(local, key = null, model = qwen))
                assertTrue(ask().state.isAnswered)
                val followed = coordinator.followUp("And then?", "alice-uuid")!!
                followed.task?.join()
                assertTrue("${followed.state}", followed.state is AskJob.State.Failed)
                assertTrue(followed.earlier.isNotEmpty())

                assertTrue(coordinator.registerServer(remote, key = "or-key-123", model = qwen))
                var askedAgain = 0
                AskRetry.tryAgain(
                    followed,
                    followUp = { asked -> coordinator.followUp(asked, "alice-uuid") },
                    askAgain = { failed ->
                        askedAgain += 1
                        coordinator.ask(failed.question, source(), boundary(), failed.answerer)
                    },
                )
                assertEquals("asked afresh, since the conversation could not go on", 1, askedAgain)
                val again = coordinator.job("alice-uuid")!!
                again.task?.join()
                assertEquals("And then?", again.question)
                assertTrue("${again.state}", again.state.isAnswered)
                assertEquals(remote, builtBaseUrls.last())
                assertEquals("or-key-123", built.last().third)
            }
        }
    }

    @Test
    fun `a server edited while it is answering takes no follow-up once it has answered`() {
        val device = ScriptedAnswerModel()
        val slow = ScriptedAnswerModel(
            listOf(ScriptedAnswerModel.Turn(partials = listOf("Alice ", "Alice followed a white rabbit.\nSources: 1"), holdsAfterPartials = 1)),
            contextSize = 200_000,
            runsItsOwnToolLoop = true,
        )
        AskHarness(
            model = device, platform = CountingPlatform(model = device), keyStore = TestTokens(),
            providers = mapOf(ProviderKind.OPENAI_COMPATIBLE to slow),
        ).use { harness ->
            harness.run {
                assertTrue(coordinator.registerServer(local, key = null, model = qwen))
                val job = coordinator.ask("What did Alice follow?", source(), boundary(), AskAnswerer.OPENAI_COMPATIBLE)!!
                kotlinx.coroutines.withTimeout(5_000) { while (job.partial.isEmpty()) kotlinx.coroutines.delay(10) }
                assertTrue(coordinator.registerServer(remote, key = "or-key-123", model = qwen))
                slow.release()
                job.task?.join()
                assertTrue("${job.state}", job.state.isAnswered)
                assertFalse(job.canFollowUp)
                assertNull(coordinator.followUp("And then?", "alice-uuid"))
            }
        }
    }

    @Test
    fun `a question to a server that is not there says to add it, and is sent nowhere`() = harness().use { harness ->
        harness.run {
            val job = ask()
            val failure = (job.state as AskJob.State.Failed).failure
            assertEquals(AskFailure.Other("Add your AI server in Settings › Ask AI."), failure)
            assertTrue(built.isEmpty())
        }
    }

    /**
     * Finding 8 of the Android review: a server still added, whose key this
     * phone can no longer read — after a backup was restored — was answered
     * "Add your AI server", while Settings listed it as needing its key.
     */
    @Test
    fun `a question to a server whose key no longer reads back asks for the key, and is sent nowhere`() = harness().use { harness ->
        harness.run {
            assertTrue(coordinator.registerServer(remote, key = "or-key-123", model = qwen, makeDefault = true))
            keyStore.delete(ProviderKind.OPENAI_COMPATIBLE.rawValue)
            keys.refresh()
            assertTrue(keys.needsKeyAgain(ProviderKind.OPENAI_COMPATIBLE))
            val failure = (ask().state as AskJob.State.Failed).failure
            assertEquals(
                AskFailure.Other("The key for your AI server can't be read on this phone any more. Enter it again in Settings › Ask AI."),
                failure,
            )
            assertTrue(built.isEmpty())
        }
    }

    @Test
    fun `the server's profile is passages with its Thinking level`() {
        val profile = AskProfile.provider(qwen, ProviderKind.OPENAI_COMPATIBLE, reasoningEffort = OpenAiCompatibleThinking.XHIGH.wireValue)
        assertEquals(AskProfile.ContextShape.PASSAGES, profile.shape)
        assertEquals("xhigh", profile.reasoningEffort)
        assertNotNull(AskDefaults.answerer("openai-compatible"))
        assertEquals("Your AI server · qwen3:32b", AskDefaults.choiceTitle(AskAnswerer.OPENAI_COMPATIBLE, "qwen3:32b"))
    }
}
