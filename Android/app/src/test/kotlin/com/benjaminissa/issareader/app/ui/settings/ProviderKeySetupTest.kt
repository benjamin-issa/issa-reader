package com.benjaminissa.issareader.app.ui.settings

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.assertHasClickAction
import androidx.compose.ui.test.assertHasNoClickAction
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertIsNotSelected
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.assertIsOff
import androidx.compose.ui.test.assertIsOn
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasAnyDescendant
import androidx.compose.ui.test.isToggleable
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextInput
import com.benjaminissa.issareader.app.TestTokens
import com.benjaminissa.issareader.app.ask.AIKeys
import com.benjaminissa.issareader.app.ask.AskAICopy
import com.benjaminissa.issareader.app.ask.AskCoordinator
import com.benjaminissa.issareader.app.ask.AskHarness
import com.benjaminissa.issareader.app.ask.ChatGptSignIn
import com.benjaminissa.issareader.app.ask.CountingPlatform
import com.benjaminissa.issareader.app.ask.OpenAiSignInBrowser
import com.benjaminissa.issareader.app.ask.PendingSignIn
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.app.model.SignOutCentre
import com.benjaminissa.issareader.ask.AskIndexStore
import com.benjaminissa.issareader.ask.OpenAiOAuth
import com.benjaminissa.issareader.ask.OpenAiOAuthSession
import com.benjaminissa.issareader.ask.ProviderCatalog
import com.benjaminissa.issareader.ask.ProviderKind
import com.benjaminissa.issareader.ask.ProviderModel
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import com.benjaminissa.issareader.core.auth.TokenPersisting
import com.benjaminissa.issareader.ui.IssaTheme
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.time.Instant
import java.util.Collections

/**
 * Adding a key: what the provider checked is what is saved, and nothing can
 * change it while it is being checked. Signing in with ChatGPT: what is sent
 * is agreed to before the browser opens, nothing is saved before "Connect
 * ChatGPT", and nothing is left issued when the reader backs out. And
 * managing either. Keys, tokens and addresses are fakes.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w402dp-h1960dp-xxhdpi")
class ProviderKeySetupTest {
    @get:Rule val compose = createComposeRule()

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
    private val directory = AskHarness.temporaryDirectory()
    private val defaults = InMemoryKeyValueStore()
    private val settings = PlaybackSettings(defaults, SignOutCentre())

    /** Sealed storage that can be made to refuse a write. */
    private class Sealed(private val inner: TestTokens = TestTokens()) : TokenPersisting by inner {
        var refuses = false

        override fun write(token: String, account: String): Boolean = !refuses && inner.write(token, account)
    }

    private val tokens = Sealed()
    private val listed = CompletableDeferred<List<ProviderModel>>()
    private val checked: MutableList<String> = Collections.synchronizedList(ArrayList())
    private val opus = ProviderModel("claude-opus-5-5", "Claude Opus 5.5", 1_000_000, supportsEffort = true)
    private val sol = ProviderModel("gpt-6.2-sol", "GPT-6.2 Sol", 1_050_000, supportsEffort = true)
    private val terra = ProviderModel("gpt-6.1-terra", "GPT-6.1 Terra", 1_050_000, supportsEffort = true)
    private val luna = ProviderModel("gpt-6-luna", "GPT-6 Luna", 400_000)
    private val email = "reader@example.com"

    /** The browser: open until the test says how the sign-in ended. */
    private val browserAnswer = CompletableDeferred<OpenAiOAuthSession>()
    private var browserOpened = 0

    /** What the plan's model list answers: a list, or what went wrong reading it. */
    private var planModels: () -> List<ProviderModel> = { listOf(luna, sol, terra) }
    private val revoked: MutableList<OpenAiOAuthSession> = Collections.synchronizedList(ArrayList())

    private fun session(email: String? = this.email) = OpenAiOAuthSession(
        "at_1", "rt_1", Instant.now().plusSeconds(3600), clientId = "oaiapp_issued", hostId = "urn:uuid:host-1", accountEmail = email,
    )

    private val coordinator = AskCoordinator(
        settings = settings,
        platform = CountingPlatform(),
        defaults = defaults,
        scope = scope,
        store = AskIndexStore(directory),
        centre = SignOutCentre(),
        keys = AIKeys(tokens, defaults, revoker = { revoked += it }),
        catalog = { _, key ->
            checked += key
            listed.await()
        },
        chatGpt = ChatGptSignIn(
            browser = OpenAiSignInBrowser { _, _, _ ->
                browserOpened += 1
                browserAnswer.await()
            },
            catalog = { planModels() },
        ),
    )

    @After
    fun tearDown() {
        coordinator.close()
        settings.close()
        scope.cancel()
        directory.deleteRecursively()
    }

    private var backs = 0
    private var dones = 0
    private var keyPages = 0

    private fun showKey(kind: ProviderKind) {
        compose.setContent {
            IssaTheme(darkTheme = false) { ProviderKeyEntry(kind, coordinator, onBack = { backs += 1 }, onDone = { dones += 1 }) }
        }
    }

    private fun showChatGpt() {
        compose.setContent {
            IssaTheme(darkTheme = false) {
                ChatGPTConnect(coordinator, onBack = { backs += 1 }, onUseKey = { keyPages += 1 }, onDone = { dones += 1 })
            }
        }
    }

    private fun showManage(kind: ProviderKind) {
        compose.setContent {
            IssaTheme(darkTheme = false) {
                ProviderManagePage(kind, coordinator, onBack = { backs += 1 }, onChangeModel = {}, onKey = { keyPages += 1 })
            }
        }
    }

    private fun exists(tag: String): Boolean = compose.onAllNodes(hasTestTag(tag), useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty()

    private fun says(text: String) = compose.onNodeWithText(text).assertExists()

    private fun doesNotSay(text: String) = compose.onNodeWithText(text).assertDoesNotExist()

    /** Whether the row tagged [tag] shows [text]: the row itself, not some other row that might. */
    private fun rowSays(tag: String, text: String) {
        compose.onNode(hasTestTag(tag) and (hasText(text) or hasAnyDescendant(hasText(text))), useUnmergedTree = true).assertExists()
    }

    /** Agrees, and signs in as far as the list of the plan's models. */
    private fun signInToTheList(answer: OpenAiOAuthSession = session()) {
        showChatGpt()
        compose.onNodeWithTag("aiKey.signInWithChatGPT").performClick()
        compose.waitForIdle()
        browserAnswer.complete(answer)
        compose.waitUntil(5_000) { exists("aiKey.model.gpt-6.1-terra") }
    }

    // A key

    @Test
    fun `the key checked is the key saved, and neither the field nor paste works while it is checked`() {
        showKey(ProviderKind.ANTHROPIC)
        // What it is for, before the key: what is sent, to whom, and whose policy.
        says(AskAICopy.bandKey(ProviderKind.ANTHROPIC))
        says(AskAICopy.keyFactCost(ProviderKind.ANTHROPIC))
        says(AskAICopy.ANTHROPIC_WHY)
        says(AskAICopy.WHY)
        says(AskAICopy.HOW_TO_GET_KEY)
        says(AskAICopy.governedOne(ProviderKind.ANTHROPIC).text)
        says(AskAICopy.keyFooter(ProviderKind.ANTHROPIC).text)

        compose.onNodeWithTag("aiKey.field").performTextInput("sk-ant-test-1")
        compose.onNodeWithTag("aiKey.check").performClick()
        compose.waitForIdle()

        compose.onNodeWithTag("aiKey.field").assertIsNotEnabled()
        compose.onNodeWithTag("aiKey.paste").assertIsNotEnabled()
        assertNull("nothing is saved before Agree", tokens.read("anthropic"))

        listed.complete(listOf(opus))
        compose.waitUntil(5_000) { exists("aiKey.agree") }
        says(AskAICopy.MODEL_TESTED)
        says(AskAICopy.MODEL_HEADER_KEY)
        says(AskAICopy.MODEL_FOOTER_KEY)
        says(AskAICopy.makeDefaultSub("Anthropic"))
        compose.onNode(hasTestTag("aiKey.makeDefault") and isToggleable()).assertIsOn()
        says(AskAICopy.keyConsent(ProviderKind.ANTHROPIC))
        assertNull("nor before the consent is agreed to", tokens.read("anthropic"))
        compose.onNodeWithTag("aiKey.agree").performClick()
        compose.waitForIdle()

        assertEquals(listOf("sk-ant-test-1"), checked.toList())
        assertEquals("sk-ant-test-1", tokens.read("anthropic"))
        assertEquals("Claude Opus 5.5", coordinator.keys.registration(ProviderKind.ANTHROPIC)?.model?.displayName)
        assertEquals("made the default, as the switch said", "anthropic", settings.askDefaultAnswerer)
        assertEquals(1, dones)
    }

    @Test
    fun `with Make it my default off, the key is added and the default stays`() {
        showKey(ProviderKind.OPENAI)
        compose.onNodeWithTag("aiKey.field").performTextInput("sk-test-1")
        compose.onNodeWithTag("aiKey.check").performClick()
        listed.complete(listOf(luna, sol, terra))
        compose.waitUntil(5_000) { exists("aiKey.agree") }
        // The preferred model is chosen, wherever it is in the list: the
        // newest Terra, where it was Sol.
        compose.onNodeWithTag("aiKey.model.gpt-6.1-terra").assertIsSelected()
        compose.onNodeWithTag("aiKey.model.gpt-6.2-sol").assertIsNotSelected()

        compose.onNode(hasTestTag("aiKey.makeDefault") and isToggleable()).performClick()
        compose.onNode(hasTestTag("aiKey.makeDefault") and isToggleable()).assertIsOff()
        compose.onNodeWithTag("aiKey.agree").performClick()
        compose.waitForIdle()

        assertEquals(terra, coordinator.keys.registration(ProviderKind.OPENAI)?.model)
        assertNull(settings.askDefaultAnswerer)
        assertTrue("connected is on", coordinator.isProviderOn(ProviderKind.OPENAI))
    }

    /**
     * Replace Key, or a key entered again: "Make it my default" starts where
     * the reader left the default, and the account's switch stays as it was.
     */
    @Test
    fun `a replacement key starts at the default as it stands, and keeps the account's switch`() {
        assertTrue(coordinator.registerKey(ProviderKind.ANTHROPIC, "sk-ant-test-1", opus))
        coordinator.setProvider(ProviderKind.ANTHROPIC, on = false)
        showKey(ProviderKind.ANTHROPIC)
        compose.onNodeWithTag("aiKey.field").performTextInput("sk-ant-test-2")
        compose.onNodeWithTag("aiKey.check").performClick()
        listed.complete(listOf(opus))
        compose.waitUntil(5_000) { exists("aiKey.agree") }

        compose.onNode(hasTestTag("aiKey.makeDefault") and isToggleable()).assertIsOff()
        compose.onNodeWithTag("aiKey.agree").performClick()
        compose.waitForIdle()

        assertEquals("sk-ant-test-2", tokens.read("anthropic"))
        assertEquals("still off, as the reader left it", listOf("anthropic"), settings.askProvidersOff)
        assertNull(settings.askDefaultAnswerer)
    }

    @Test
    fun `a replacement key for the default starts as the default`() {
        assertTrue(coordinator.registerKey(ProviderKind.ANTHROPIC, "sk-ant-test-1", opus, makeDefault = true))
        showKey(ProviderKind.ANTHROPIC)
        compose.onNodeWithTag("aiKey.field").performTextInput("sk-ant-test-2")
        compose.onNodeWithTag("aiKey.check").performClick()
        listed.complete(listOf(opus))
        compose.waitUntil(5_000) { exists("aiKey.agree") }

        compose.onNode(hasTestTag("aiKey.makeDefault") and isToggleable()).assertIsOn()
        // Turned off here, it stops being the default.
        compose.onNode(hasTestTag("aiKey.makeDefault") and isToggleable()).performClick()
        compose.onNodeWithTag("aiKey.agree").performClick()
        compose.waitForIdle()
        assertNull(settings.askDefaultAnswerer)
        assertTrue(coordinator.isProviderOn(ProviderKind.ANTHROPIC))
    }

    @Test
    fun `a sign-in in place of OpenAI's key starts at the default as it stands`() {
        assertTrue(coordinator.registerKey(ProviderKind.OPENAI, "sk-test-1", sol))
        signInToTheList()
        compose.onNode(hasTestTag("aiKey.makeDefault") and isToggleable()).assertIsOff()
        compose.onNodeWithTag("aiKey.agree").performClick()
        compose.waitForIdle()
        assertTrue(coordinator.keys.registration(ProviderKind.OPENAI)!!.isChatGptSignIn)
        assertNull(settings.askDefaultAnswerer)
    }

    @Test
    fun `a key the provider refuses is said under the field, in the alert colour, and nothing is saved`() {
        showKey(ProviderKind.ANTHROPIC)
        compose.onNodeWithTag("aiKey.field").performTextInput("sk-ant-wrong")
        compose.onNodeWithTag("aiKey.check").performClick()
        listed.completeExceptionally(ProviderCatalog.Failure.KeyRefused)
        compose.waitUntil(5_000) { exists("aiKey.problem") }

        rowSays("aiKey.problem", "Anthropic didn't accept that key. Check it was copied whole.")
        assertNull(tokens.read("anthropic"))
        assertFalse(coordinator.keys.hasAny)
        // And it can be checked again.
        compose.onNodeWithTag("aiKey.check").assertHasClickAction()
    }

    @Test
    fun `back from the models returns to the key, which is still there`() {
        showKey(ProviderKind.ANTHROPIC)
        compose.onNodeWithTag("aiKey.field").performTextInput("sk-ant-test-1")
        compose.onNodeWithTag("aiKey.check").performClick()
        listed.complete(listOf(opus))
        compose.waitUntil(5_000) { exists("aiKey.agree") }

        compose.onNodeWithContentDescription("Back").performClick()
        compose.waitForIdle()
        assertTrue(exists("aiKey.field"))
        assertEquals("the page was not left", 0, backs)
        assertNull(tokens.read("anthropic"))
    }

    @Test
    fun `OpenAI's key page is a key's alone`() {
        showKey(ProviderKind.OPENAI)
        says(AskAICopy.bandKey(ProviderKind.OPENAI))
        says(AskAICopy.keyFooter(ProviderKind.OPENAI).text)
        assertFalse(exists("aiKey.signInWithChatGPT"))
        doesNotSay(AskAICopy.ANTHROPIC_WHY)
        assertTrue(exists("aiKey.field"))
    }

    // Signing in with ChatGPT

    @Test
    fun `ChatGPT says what it sends before the browser opens`() {
        showChatGpt()

        says(AskAICopy.CHATGPT_INTRO)
        says(AskAICopy.BAND_CHATGPT)
        says(AskAICopy.CHATGPT_FACT_COST)
        says(AskAICopy.FACT_WHEN)
        says(AskAICopy.chatGptFactSignIn())
        says(AskAICopy.governedOne(ProviderKind.OPENAI).text)
        says(AskAICopy.CHATGPT_FOOTER)
        compose.onNodeWithTag("aiKey.signInWithChatGPT").assertHasClickAction()
        assertEquals("nothing opened before Agree", 0, browserOpened)
        assertFalse("no problem before anything was tried", exists("aiKey.signIn.problem"))

        compose.onNodeWithTag("aiKey.useKeyInstead").performClick()
        assertEquals(1, keyPages)
    }

    @Test
    fun `signing in goes through the plan's models, and nothing is saved before Connect`() {
        showChatGpt()
        compose.onNodeWithTag("aiKey.signInWithChatGPT").performClick()
        compose.waitForIdle()

        // The browser is open: the page says so, and offers the way out.
        says(AskAICopy.SIGNING_IN)
        says(AskAICopy.SIGNING_IN_FOOTER)
        compose.onNodeWithTag("aiKey.signIn.cancel").assertHasClickAction()
        assertFalse(exists("aiKey.signInWithChatGPT"))
        assertEquals(1, browserOpened)

        browserAnswer.complete(session())
        compose.waitUntil(5_000) { exists("aiKey.model.gpt-6.1-terra") }

        // The plan's list, in the plan's words, with the preferred model chosen whatever its place in it.
        says(AskAICopy.MODEL_HEADER_PLAN)
        says(AskAICopy.MODEL_FOOTER_PLAN)
        doesNotSay(AskAICopy.MODEL_HEADER_KEY)
        says(AskAICopy.makeDefaultSub("ChatGPT"))
        compose.onNodeWithTag("aiKey.model.gpt-6.1-terra").assertIsSelected()
        compose.onNodeWithTag("aiKey.model.gpt-6.2-sol").assertIsNotSelected()
        assertEquals("all three are models the app was tested with", 3, compose.onAllNodes(hasText(AskAICopy.MODEL_TESTED)).fetchSemanticsNodes().size)
        assertNull("nothing is saved by signing in", tokens.read("openai.oauth"))
        assertFalse(coordinator.keys.hasAny)

        // Another row of the three, and it is that one that is chosen.
        compose.onNodeWithTag("aiKey.model.gpt-6-luna").performClick()
        compose.onNodeWithTag("aiKey.model.gpt-6-luna").assertIsSelected()
        assertNull(defaults.getString(AIKeys.REGISTRATIONS_KEY))

        compose.onNodeWithTag("aiKey.agree").performClick()
        compose.waitForIdle()

        val registration = coordinator.keys.registration(ProviderKind.OPENAI)!!
        assertTrue(registration.isChatGptSignIn)
        assertEquals("the model picked, not the one preselected", luna, registration.model)
        assertEquals("at_1", OpenAiOAuthSession.fromJson(tokens.read("openai.oauth")!!)?.accessToken)
        assertNull(tokens.read("openai"))
        assertFalse("the account is not in the preferences", defaults.getString(AIKeys.REGISTRATIONS_KEY)!!.contains("example.com"))
        assertEquals("the default, as the switch said", "openai", settings.askDefaultAnswerer)
        assertTrue(revoked.isEmpty())
        assertNull(coordinator.pendingSignIn)
        assertEquals(1, dones)
    }

    @Test
    fun `with Make it my default off, ChatGPT connects and the default stays`() {
        signInToTheList()
        compose.onNode(hasTestTag("aiKey.makeDefault") and isToggleable()).performClick()
        compose.onNodeWithTag("aiKey.agree").performClick()
        compose.waitForIdle()
        assertTrue(coordinator.keys.registration(ProviderKind.OPENAI)!!.isChatGptSignIn)
        assertNull(settings.askDefaultAnswerer)
    }

    @Test
    fun `cancelling while the browser is open goes back to the button, and says nothing`() {
        showChatGpt()
        compose.onNodeWithTag("aiKey.signInWithChatGPT").performClick()
        compose.waitForIdle()

        compose.onNodeWithTag("aiKey.signIn.cancel").performClick()
        compose.waitForIdle()

        assertTrue(exists("aiKey.signInWithChatGPT"))
        doesNotSay(AskAICopy.SIGNING_IN)
        assertFalse(exists("aiKey.signIn.problem"))
        assertNull(coordinator.pendingSignIn)
        // An answer arriving for a sign-in already cancelled changes nothing.
        browserAnswer.complete(session())
        compose.waitForIdle()
        assertTrue(exists("aiKey.signInWithChatGPT"))
        assertFalse(coordinator.keys.hasAny)
    }

    @Test
    fun `a sign-in the reader cancelled in the browser says nothing`() {
        showChatGpt()
        compose.onNodeWithTag("aiKey.signInWithChatGPT").performClick()
        browserAnswer.completeExceptionally(OpenAiOAuth.Failure.Cancelled)
        compose.waitUntil(5_000) { exists("aiKey.signInWithChatGPT") }

        assertFalse(exists("aiKey.signIn.problem"))
        doesNotSay("Sign-in was cancelled.")
    }

    @Test
    fun `a sign-in OpenAI refused says so under the button, never in OpenAI's words`() {
        showChatGpt()
        compose.onNodeWithTag("aiKey.signInWithChatGPT").performClick()
        browserAnswer.completeExceptionally(OpenAiOAuth.Failure.ProviderError("server_error", "Call 555 0100 now"))
        compose.waitUntil(5_000) { exists("aiKey.signIn.problem") }

        rowSays("aiKey.signIn.problem", "ChatGPT sign-in failed (server_error). Try again.")
        doesNotSay("Call 555 0100 now")
        // And the reader can try again.
        compose.onNodeWithTag("aiKey.signInWithChatGPT").assertHasClickAction()
    }

    @Test
    fun `a plan with no model the app can ask says so, and the session is revoked`() {
        planModels = { throw ProviderCatalog.Failure.PlanHasNoModels }
        showChatGpt()
        compose.onNodeWithTag("aiKey.signInWithChatGPT").performClick()
        browserAnswer.complete(session())
        compose.waitUntil(5_000) { exists("aiKey.signIn.problem") }

        rowSays("aiKey.signIn.problem", "Your ChatGPT plan doesn't include a model the app can ask with.")
        assertEquals(listOf("rt_1"), revoked.map { it.refreshToken })
        assertFalse(coordinator.keys.hasAny)
    }

    @Test
    fun `back from the models revokes what was issued and saves nothing`() {
        signInToTheList()

        compose.onNodeWithContentDescription("Back").performClick()
        compose.waitUntil(5_000) { revoked.isNotEmpty() }

        assertEquals(listOf("rt_1"), revoked.map { it.refreshToken })
        assertNull(tokens.read("openai.oauth"))
        assertFalse(coordinator.keys.hasAny)
        assertNull(defaults.getString(AIKeys.OPENAI_CLIENT_ID_KEY))
        assertTrue("back where it started", exists("aiKey.signInWithChatGPT"))
        assertEquals("the page was not left", 0, backs)
    }

    /**
     * Reconnecting and thinking better of it: the new session is dropped, and
     * not revoked, because the reader is still signed in with the old one and
     * revoking the new might end it.
     */
    @Test
    fun `backing out of the models while a sign-in is kept revokes nothing, and the reader is still signed in`() {
        assertTrue(coordinator.registerSignIn(ProviderKind.OPENAI, session(), sol))
        showChatGpt()
        compose.onNodeWithTag("aiKey.signInWithChatGPT").performClick()
        compose.waitForIdle()
        browserAnswer.complete(
            OpenAiOAuthSession("at_b", "rt_b", Instant.now().plusSeconds(3600), clientId = "oaiapp_issued", hostId = "urn:uuid:host-1", accountEmail = email),
        )
        compose.waitUntil(5_000) { exists("aiKey.model.gpt-6.1-terra") }

        compose.onNodeWithContentDescription("Back").performClick()
        compose.waitForIdle()

        assertTrue("a session was revoked while a sign-in is kept", revoked.isEmpty())
        assertNull(coordinator.pendingSignIn)
        assertEquals("at_1", coordinator.keys.signInSession(ProviderKind.OPENAI)?.accessToken)
    }

    @Test
    fun `leaving the screen with a new session while a sign-in is kept revokes nothing`() {
        assertTrue(coordinator.registerSignIn(ProviderKind.OPENAI, session(), sol))
        var showing by mutableStateOf(true)
        compose.setContent {
            IssaTheme(darkTheme = false) {
                if (showing) ChatGPTConnect(coordinator, onBack = {}, onUseKey = {}, onDone = {})
            }
        }
        compose.onNodeWithTag("aiKey.signInWithChatGPT").performClick()
        compose.waitForIdle()
        browserAnswer.complete(
            OpenAiOAuthSession("at_b", "rt_b", Instant.now().plusSeconds(3600), clientId = "oaiapp_issued", hostId = "urn:uuid:host-1", accountEmail = email),
        )
        compose.waitUntil(5_000) { exists("aiKey.model.gpt-6.1-terra") }

        showing = false
        compose.waitForIdle()

        assertNull(coordinator.pendingSignIn)
        assertTrue("a session was revoked while a sign-in is kept", revoked.isEmpty())
        assertEquals("at_1", coordinator.keys.signInSession(ProviderKind.OPENAI)?.accessToken)
    }

    @Test
    fun `leaving the screen with a session nobody agreed to revokes it`() {
        var showing by mutableStateOf(true)
        compose.setContent {
            IssaTheme(darkTheme = false) {
                if (showing) ChatGPTConnect(coordinator, onBack = {}, onUseKey = {}, onDone = {})
            }
        }
        compose.onNodeWithTag("aiKey.signInWithChatGPT").performClick()
        browserAnswer.complete(session())
        compose.waitUntil(5_000) { exists("aiKey.model.gpt-6.1-terra") }
        assertTrue(coordinator.pendingSignIn is PendingSignIn.Ready)

        showing = false
        compose.waitForIdle()

        assertEquals(listOf("rt_1"), revoked.map { it.refreshToken })
        assertNull(coordinator.pendingSignIn)
        assertFalse(coordinator.keys.hasAny)
    }

    @Test
    fun `leaving the screen while the browser is open stops the sign-in`() {
        var showing by mutableStateOf(true)
        compose.setContent {
            IssaTheme(darkTheme = false) {
                if (showing) ChatGPTConnect(coordinator, onBack = {}, onUseKey = {}, onDone = {})
            }
        }
        compose.onNodeWithTag("aiKey.signInWithChatGPT").performClick()
        compose.waitForIdle()
        assertEquals(PendingSignIn.SigningIn, coordinator.pendingSignIn)

        showing = false
        compose.waitForIdle()

        assertNull(coordinator.pendingSignIn)
        browserAnswer.complete(session())
        compose.waitForIdle()
        assertNull("its answer is not taken up later", coordinator.pendingSignIn)
        assertFalse(coordinator.keys.hasAny)
    }

    @Test
    fun `a screen rebuilt while the browser was in front finds the sign-in where it had got to`() {
        // As after the phone was turned in the browser: the screen is new, the sign-in is not.
        coordinator.startChatGptSignIn()
        showChatGpt()

        says(AskAICopy.SIGNING_IN)
        assertEquals("and no second page was opened", 1, browserOpened)

        browserAnswer.complete(session())
        compose.waitUntil(5_000) { exists("aiKey.model.gpt-6.1-terra") }
        says(AskAICopy.MODEL_HEADER_PLAN)
    }

    @Test
    fun `a sign-in that cannot be sealed says so, is revoked, and registers nothing`() {
        signInToTheList()
        tokens.refuses = true

        compose.onNodeWithTag("aiKey.agree").performClick()
        compose.waitUntil(5_000) { exists("aiKey.signIn.problem") }

        rowSays("aiKey.signIn.problem", "Your ChatGPT sign-in couldn't be saved on this phone. Try again.")
        assertFalse(coordinator.keys.hasAny)
        assertEquals(listOf("rt_1"), revoked.map { it.refreshToken })
        assertTrue(exists("aiKey.signInWithChatGPT"))
        assertEquals(0, dones)
    }

    @Test
    fun `a sign-in this phone can no longer read says so as the screen opens`() {
        assertTrue(coordinator.registerSignIn(ProviderKind.OPENAI, session(), sol))
        tokens.delete("openai.oauth")
        coordinator.refreshKeys()

        showChatGpt()

        rowSays("aiKey.signIn.problem", "Your ChatGPT sign-in can't be read on this phone any more. Sign in again to keep using it.")
        assertTrue(exists("aiKey.signInWithChatGPT"))
    }

    // Managing an account

    @Test
    fun `a sign-in is managed as a sign-in — the account, a key instead, and signing out`() {
        assertTrue(coordinator.registerSignIn(ProviderKind.OPENAI, session(), sol, makeDefault = true))
        showManage(ProviderKind.OPENAI)

        says(AskAICopy.MANAGE_SUB_CHATGPT)
        rowSays("aiKey.default", AskAICopy.MANAGE_DEFAULT_YES)
        rowSays("aiKey.account", AskAICopy.MANAGE_ACCOUNT)
        rowSays("aiKey.account", email)
        rowSays("aiKey.changeModel", "GPT-6.2 Sol")
        says(AskAICopy.MANAGE_HEADER)
        says(AskAICopy.bandProvider(ProviderKind.OPENAI))
        says(AskAICopy.CHATGPT_FACT_COST)
        says(AskAICopy.manageFooterSignIn())
        doesNotSay(AskAICopy.REPLACE_KEY)
        doesNotSay(AskAICopy.REMOVE_KEY)

        compose.onNodeWithTag("aiKey.replace").performClick()
        assertEquals("a key instead, and nothing given up by looking", 1, keyPages)
        assertTrue(revoked.isEmpty())

        compose.onNodeWithTag("aiKey.remove").performClick()
        says(AskAICopy.SIGN_OUT_TITLE)
        says(AskAICopy.SIGN_OUT_BODY)
        compose.onNodeWithText(AskAICopy.CANCEL).performClick()
        compose.waitForIdle()
        assertTrue("kept", coordinator.keys.registration(ProviderKind.OPENAI)!!.isChatGptSignIn)
        assertTrue(revoked.isEmpty())

        compose.onNodeWithTag("aiKey.remove").performClick()
        compose.onNodeWithTag("aiKey.remove.confirm", useUnmergedTree = true).performClick()
        compose.waitUntil(5_000) { revoked.isNotEmpty() }

        assertFalse(coordinator.keys.hasAny)
        assertNull(tokens.read("openai.oauth"))
        assertEquals(listOf("rt_1"), revoked.map { it.refreshToken })
        assertNull("no longer anyone's default", settings.askDefaultAnswerer)
        assertEquals("the page was left, once", 1, backs)
    }

    @Test
    fun `an account OpenAI gave no address for is called ChatGPT`() {
        assertTrue(coordinator.registerSignIn(ProviderKind.OPENAI, session(email = null), sol))
        showManage(ProviderKind.OPENAI)
        rowSays("aiKey.account", "ChatGPT")
    }

    @Test
    fun `a key is managed as a key — masked, replaced, removed`() {
        assertTrue(coordinator.registerKey(ProviderKind.ANTHROPIC, "sk-ant-test-1", opus))
        showManage(ProviderKind.ANTHROPIC)

        says(AskAICopy.MANAGE_SUB_KEY)
        // Unsealed off the main thread, so shown a moment after the page.
        compose.waitUntil(5_000) { compose.onAllNodes(hasText("sk-ant-…t-1"), useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty() }
        rowSays("aiKey.key", "sk-ant-…t-1")
        doesNotSay("sk-ant-test-1")
        says(AskAICopy.keyFactCost(ProviderKind.ANTHROPIC))
        says(AskAICopy.manageFooterKey())
        doesNotSay(AskAICopy.SIGN_OUT_CHATGPT)

        compose.onNodeWithTag("aiKey.replace").performClick()
        assertEquals(1, keyPages)

        compose.onNodeWithTag("aiKey.remove").performClick()
        says(AskAICopy.removeKeyTitle(ProviderKind.ANTHROPIC))
        says(AskAICopy.removeKeyBody(ProviderKind.ANTHROPIC))
        compose.onNodeWithTag("aiKey.remove.confirm", useUnmergedTree = true).performClick()
        compose.waitForIdle()
        assertFalse(coordinator.keys.hasAny)
        assertNull(tokens.read("anthropic"))
        assertEquals(1, backs)
    }

    @Test
    fun `switched off, an account cannot be made the default, and says why`() {
        assertTrue(coordinator.registerKey(ProviderKind.ANTHROPIC, "sk-ant-test-1", opus))
        showManage(ProviderKind.ANTHROPIC)

        compose.onNode(isToggleable() and hasAnyAncestor(hasTestTag("aiKey.use"))).assertIsOn()
        compose.onNodeWithTag("aiKey.makeDefault").performClick()
        compose.waitForIdle()
        assertEquals("anthropic", settings.askDefaultAnswerer)
        rowSays("aiKey.default", AskAICopy.MANAGE_DEFAULT_YES)

        compose.onNode(isToggleable() and hasAnyAncestor(hasTestTag("aiKey.use"))).performClick()
        compose.waitForIdle()
        assertEquals(listOf("anthropic"), settings.askProvidersOff)
        rowSays("aiKey.makeDefault", AskAICopy.MANAGE_MAKE_DEFAULT_OFF)
        compose.onNodeWithTag("aiKey.makeDefault").performClick()
        assertEquals("still stored, and passed over while off", "anthropic", settings.askDefaultAnswerer)
        assertEquals(com.benjaminissa.issareader.ask.AskAnswerer.DEVICE, coordinator.defaultAnswerer)
    }

    // Changing the model

    @Test
    fun `the model of a sign-in is changed from the plan's list`() {
        assertTrue(coordinator.registerSignIn(ProviderKind.OPENAI, session(), sol))
        var backed = 0
        compose.setContent { IssaTheme(darkTheme = false) { ChangeProviderModelScreen(ProviderKind.OPENAI, coordinator, onBack = { backed += 1 }) } }
        compose.waitUntil(5_000) { exists("aiKey.useModel") }

        says(AskAICopy.MODEL_HEADER_PLAN)
        says(AskAICopy.MODEL_FOOTER_PLAN)
        // The account's own model, though the list now leads with Terra: a
        // reader already connected is not moved.
        compose.onNodeWithTag("aiKey.model.gpt-6.2-sol").assertIsSelected()
        compose.onNodeWithTag("aiKey.model.gpt-6.1-terra").assertIsNotSelected()
        compose.onNodeWithTag("aiKey.useModel").assertHasNoClickAction()

        // Another row of the list, which is not the one in use.
        compose.onNodeWithTag("aiKey.model.gpt-6-luna").performClick()
        compose.onNodeWithTag("aiKey.useModel").performClick()

        assertEquals(luna, coordinator.keys.registration(ProviderKind.OPENAI)?.model)
        assertTrue("still the sign-in", coordinator.keys.registration(ProviderKind.OPENAI)!!.isChatGptSignIn)
        assertEquals(1, backed)
        assertTrue(revoked.isEmpty())
    }

    @Test
    fun `the model screen of a sign-in that is gone says the sign-in is gone`() {
        assertTrue(coordinator.registerSignIn(ProviderKind.OPENAI, session(), sol))
        tokens.delete("openai.oauth")
        coordinator.refreshKeys()

        compose.setContent { IssaTheme(darkTheme = false) { ChangeProviderModelScreen(ProviderKind.OPENAI, coordinator, onBack = {}) } }

        compose.waitUntil(5_000) {
            compose.onAllNodes(hasText("Your ChatGPT sign-in isn't on this phone any more.")).fetchSemanticsNodes().isNotEmpty()
        }
        assertFalse(exists("aiKey.useModel"))
    }

    @Test
    fun `a plan that will not list its models says so on the model screen`() {
        assertTrue(coordinator.registerSignIn(ProviderKind.OPENAI, session(), sol))
        planModels = { throw ProviderCatalog.Failure.SignInExpired }

        compose.setContent { IssaTheme(darkTheme = false) { ChangeProviderModelScreen(ProviderKind.OPENAI, coordinator, onBack = {}) } }

        compose.waitUntil(5_000) {
            compose.onAllNodes(hasText("Your ChatGPT sign-in expired. Sign in again in Settings › Ask AI.")).fetchSemanticsNodes().isNotEmpty()
        }
    }
}
