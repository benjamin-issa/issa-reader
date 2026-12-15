package com.benjaminissa.issareader.app.ui.settings

import android.os.Looper
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.test.assertHasClickAction
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotDisplayed
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertIsNotSelected
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.assertIsOff
import androidx.compose.ui.test.assertIsOn
import androidx.compose.ui.test.assertTextEquals
import androidx.compose.ui.test.getUnclippedBoundsInRoot
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasAnyDescendant
import androidx.compose.ui.test.isToggleable
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.performTextClearance
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.height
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
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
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
import org.robolectric.annotation.GraphicsMode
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

    /** Sealed storage that can be made to refuse a write, and says which thread unsealed each key. */
    private class Sealed(private val inner: TestTokens = TestTokens()) : TokenPersisting by inner {
        var refuses = false

        /** Each read, by account, and whether it was on the main thread. */
        val reads: MutableList<Pair<String, Boolean>> = Collections.synchronizedList(ArrayList())

        override fun write(token: String, account: String): Boolean = !refuses && inner.write(token, account)

        override fun read(account: String): String? {
            reads += account to Looper.getMainLooper().isCurrentThread
            return inner.read(account)
        }
    }

    private val tokens = Sealed()
    private val listed = CompletableDeferred<List<ProviderModel>>()
    private val checked: MutableList<String> = Collections.synchronizedList(ArrayList())
    private val checkedUrls: MutableList<HttpUrl?> = Collections.synchronizedList(ArrayList())
    private val opus = ProviderModel("claude-opus-5-5", "Claude Opus 5.5", 1_000_000, supportsEffort = true)
    private val sol = ProviderModel("gpt-6.2-sol", "GPT-6.2 Sol", 1_050_000, supportsEffort = true)
    private val terra = ProviderModel("gpt-6.1-terra", "GPT-6.1 Terra", 1_050_000, supportsEffort = true)
    private val luna = ProviderModel("gpt-6-luna", "GPT-6 Luna", 400_000)

    /** Models an account lists that the app was never tested with: the ones folded under "Other models". */
    private val oldTerra = ProviderModel("gpt-5.6-terra", "GPT-5.6 Terra", 400_000)
    private val mini = ProviderModel("gpt-4.1-mini", "GPT-4.1 Mini", 1_000_000)
    private val fourO = ProviderModel("gpt-4o", "GPT-4o", 128_000)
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
        catalog = { _, key, baseUrl ->
            checked += key
            checkedUrls += baseUrl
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

    /**
     * Readers who are already connected keep the model they chose. Replace
     * Key ticked the newest default, and "Agree and Add Key" stored it over
     * the reader's own choice without a word.
     */
    @Test
    fun `a replacement key keeps the model the reader chose`() {
        assertTrue(coordinator.registerKey(ProviderKind.OPENAI, "sk-test-1", sol))
        showKey(ProviderKind.OPENAI)
        compose.onNodeWithTag("aiKey.field").performTextInput("sk-test-2")
        compose.onNodeWithTag("aiKey.check").performClick()
        listed.complete(listOf(luna, sol, terra))
        compose.waitUntil(5_000) { exists("aiKey.agree") }

        compose.onNodeWithTag("aiKey.model.gpt-6.2-sol").assertIsSelected()
        compose.onNodeWithTag("aiKey.model.gpt-6.1-terra").assertIsNotSelected()
        compose.onNodeWithTag("aiKey.agree").performClick()
        compose.waitForIdle()
        assertEquals("sk-test-2", tokens.read("openai"))
        assertEquals(sol, coordinator.keys.registration(ProviderKind.OPENAI)?.model)
    }

    /** A sign-in in place of OpenAI's key starts on the key's model, which is not the plan's default. */
    @Test
    fun `a sign-in in place of a key keeps the model the reader chose`() {
        assertTrue(coordinator.registerKey(ProviderKind.OPENAI, "sk-test-1", luna))
        signInToTheList()

        compose.onNodeWithTag("aiKey.model.gpt-6-luna").assertIsSelected()
        compose.onNodeWithTag("aiKey.model.gpt-6.1-terra").assertIsNotSelected()
        compose.onNodeWithTag("aiKey.agree").performClick()
        compose.waitForIdle()
        val registration = coordinator.keys.registration(ProviderKind.OPENAI)!!
        assertTrue(registration.isChatGptSignIn)
        assertEquals(luna, registration.model)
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
        // The consent is the sentence the button agrees to, so it is read
        // before the button is reached: above it, and naming a series.
        compose.onNodeWithTag("aiKey.chatGPT.consent").assertTextEquals(AskAICopy.chatGptConsent())
        assertTrue("the consent names the earlier books of a series", AskAICopy.chatGptConsent().contains("across a series"))
        val consent = compose.onNodeWithTag("aiKey.chatGPT.consent").getUnclippedBoundsInRoot()
        val agree = compose.onNodeWithTag("aiKey.signInWithChatGPT").getUnclippedBoundsInRoot()
        assertTrue("the consent sits above Agree and Sign In", consent.bottom <= agree.top)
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
        assertFalse("and so there is nothing to fold", exists("aiKey.model.others"))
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

    // The model pages: the list, its fold, and the bar under it

    /** A key's list with models the app was never tested with, as OpenAI lists them: in the catalogue's order. */
    private val longList get() = listOf(terra, sol, oldTerra, luna, mini, fourO)

    private fun checkAKey(models: List<ProviderModel>, kind: ProviderKind = ProviderKind.OPENAI) {
        showKey(kind)
        compose.onNodeWithTag("aiKey.field").performTextInput("sk-test-1")
        compose.onNodeWithTag("aiKey.check").performClick()
        listed.complete(models)
        compose.waitUntil(5_000) { exists("aiKey.agree") }
    }

    private fun inTheBar(tag: String) = compose.onNode(hasTestTag(tag) and hasAnyAncestor(hasTestTag("ask.pinnedBar")), useUnmergedTree = true)

    private fun inTheList(tag: String) = compose.onNode(hasTestTag(tag) and hasAnyAncestor(hasTestTag("screen.aiKey")), useUnmergedTree = true)

    @Test
    fun `the tested models are the list, and the rest are under Other models until it is opened`() {
        checkAKey(longList)

        for (model in listOf(terra, sol, luna)) rowSays("aiKey.model.${model.id}", AskAICopy.MODEL_TESTED)
        compose.onNodeWithTag("aiKey.model.gpt-6.1-terra").assertIsSelected()
        rowSays("aiKey.model.others", AskAICopy.MODEL_OTHERS)
        for (model in listOf(oldTerra, mini, fourO)) assertFalse("${model.id} is folded away", exists("aiKey.model.${model.id}"))

        compose.onNodeWithTag("aiKey.model.others").performClick()
        compose.waitForIdle()

        for (model in listOf(oldTerra, mini, fourO)) assertTrue(model.id, exists("aiKey.model.${model.id}"))
        assertEquals("only the three were tested", 3, compose.onAllNodes(hasText(AskAICopy.MODEL_TESTED)).fetchSemanticsNodes().size)
        // The last of the folded rows, and it is that one that is chosen and saved.
        compose.onNodeWithTag("aiKey.model.gpt-4o").performClick()
        compose.onNodeWithTag("aiKey.model.gpt-4o").assertIsSelected()
        compose.onNodeWithTag("aiKey.model.gpt-4.1-mini").assertIsNotSelected()
        compose.onNodeWithTag("aiKey.model.gpt-6.1-terra").assertIsNotSelected()

        // Folded over the reader's own choice, the row names it.
        compose.onNodeWithTag("aiKey.model.others").performClick()
        compose.waitForIdle()
        assertFalse(exists("aiKey.model.gpt-4o"))
        rowSays("aiKey.model.others", "GPT-4o")

        compose.onNodeWithTag("aiKey.agree").performClick()
        compose.waitForIdle()
        assertEquals(fourO, coordinator.keys.registration(ProviderKind.OPENAI)?.model)
    }

    @Test
    fun `a model chosen above the fold leaves it as the reader left it, and the closed row names nothing`() {
        checkAKey(longList)
        compose.onNodeWithTag("aiKey.model.others").performClick()
        compose.waitForIdle()

        // A middle row of the folded ones, then one of the tested: the fold
        // stays open, as the reader left it.
        compose.onNodeWithTag("aiKey.model.gpt-4.1-mini").performClick()
        compose.onNodeWithTag("aiKey.model.gpt-4.1-mini").assertIsSelected()
        compose.onNodeWithTag("aiKey.model.gpt-6-luna").performClick()
        compose.waitForIdle()
        assertTrue("the fold closed under the reader", exists("aiKey.model.gpt-4.1-mini"))
        compose.onNodeWithTag("aiKey.model.gpt-6-luna").assertIsSelected()
        compose.onNodeWithTag("aiKey.model.gpt-4.1-mini").assertIsNotSelected()

        compose.onNodeWithTag("aiKey.model.others").performClick()
        compose.waitForIdle()
        for (model in longList) compose.onNode(hasTestTag("aiKey.model.others") and hasAnyDescendant(hasText(model.displayName)), useUnmergedTree = true).assertDoesNotExist()
    }

    @Test
    fun `an account with none of the tested models lists them all, with no fold`() {
        checkAKey(listOf(oldTerra, mini, fourO))

        assertFalse(exists("aiKey.model.others"))
        for (model in listOf(oldTerra, mini, fourO)) assertTrue(model.id, exists("aiKey.model.${model.id}"))
        doesNotSay(AskAICopy.MODEL_TESTED)
        // No Sol and no tested Terra: the newest Terra it has.
        compose.onNodeWithTag("aiKey.model.gpt-5.6-terra").assertIsSelected()
    }

    @Test
    fun `the switch, the consent and the button are in the bar, not in the list`() {
        checkAKey(longList)

        compose.onNodeWithTag("ask.pinnedBar").assertIsDisplayed()
        inTheBar("aiKey.makeDefault").assertExists()
        inTheBar("ask.model.consent").assertExists()
        inTheBar("aiKey.agree").assertExists()
        for (tag in listOf("aiKey.makeDefault", "ask.model.consent", "aiKey.agree")) inTheList(tag).assertDoesNotExist()
        inTheList("aiKey.model.gpt-6.1-terra").assertExists()
        compose.onNodeWithTag("ask.model.consent", useUnmergedTree = true).assertTextEquals(AskAICopy.keyConsent(ProviderKind.OPENAI))
    }

    @Test
    fun `a plan's page has the bar without a consent sentence`() {
        planModels = { longList }
        signInToTheList()

        inTheBar("aiKey.makeDefault").assertExists()
        inTheBar("aiKey.agree").assertExists()
        assertFalse("what is sent was agreed to before the browser opened", exists("ask.model.consent"))
        rowSays("aiKey.agree", AskAICopy.CHATGPT_CONNECT)
        rowSays("aiKey.model.others", AskAICopy.MODEL_OTHERS)
    }

    /**
     * What the bar is for. The button was the list's last row, and under a
     * list of everything an account may use it was pages away: on a phone's
     * screen, with thirty models, it is in view as the page opens, and still
     * there when the list has been scrolled to its end.
     */
    @Test
    @Config(qualifiers = "w360dp-h640dp-xxhdpi")
    @GraphicsMode(GraphicsMode.Mode.NATIVE)
    fun `under a long list the button is in view without scrolling, and the list scrolls above it`() {
        val many = (1..30).map { ProviderModel("gpt-4.1-custom-%02d".format(it), "Custom %02d".format(it), 128_000) }
        checkAKey(many)

        val bar = compose.onNodeWithTag("ask.pinnedBar").getUnclippedBoundsInRoot()
        val page = compose.onRoot().getUnclippedBoundsInRoot()
        assertEquals("the bar is at the foot of the page", page.bottom, bar.bottom)
        compose.onNodeWithTag("aiKey.agree").assertIsDisplayed()
        compose.onNode(hasTestTag("aiKey.makeDefault") and isToggleable()).assertIsDisplayed()
        compose.onNodeWithTag("ask.model.consent", useUnmergedTree = true).assertIsDisplayed()
        val last = many.last()
        compose.onNodeWithTag("aiKey.model.${last.id}").assertIsNotDisplayed()

        compose.onNodeWithTag("screen.aiKey").performScrollToNode(hasTestTag("aiKey.model.${last.id}"))
        compose.waitForIdle()

        val row = compose.onNodeWithTag("aiKey.model.${last.id}").assertIsDisplayed().getUnclippedBoundsInRoot()
        assertTrue("the last row is above the bar, not behind it", row.bottom <= compose.onNodeWithTag("ask.pinnedBar").getUnclippedBoundsInRoot().top)
        compose.onNodeWithTag("aiKey.agree").assertIsDisplayed()
        assertEquals("the bar did not move", bar, compose.onNodeWithTag("ask.pinnedBar").getUnclippedBoundsInRoot())

        // The last row of thirty, and a middle one before it: each is the one chosen.
        compose.onNodeWithTag("aiKey.model.${many[14].id}").assertIsNotSelected()
        compose.onNodeWithTag("aiKey.model.${last.id}").performClick()
        compose.onNodeWithTag("aiKey.model.${last.id}").assertIsSelected()
        compose.onNodeWithTag("aiKey.model.${many[28].id}").assertIsNotSelected()
        compose.onNodeWithTag("aiKey.agree").performClick()
        compose.waitForIdle()
        assertEquals(last, coordinator.keys.registration(ProviderKind.OPENAI)?.model)
    }

    /**
     * At the largest text a switch, a sentence and a button are most of a
     * phone's screen. The bar stops at half the page, so the list keeps room
     * to scroll; what is above the button scrolls inside the bar, which opens
     * on the sentence the button agrees to; and the button never leaves.
     *
     * Under native graphics, as the test above, so that text is measured at
     * its size: under Robolectric's default ones twice the size changed
     * nothing, and the bar never had to scroll.
     */
    @Test
    @Config(qualifiers = "w360dp-h640dp-xxhdpi")
    @GraphicsMode(GraphicsMode.Mode.NATIVE)
    fun `at the largest text the bar takes half the page at most, and its button stays`() {
        compose.setContent {
            val density = LocalDensity.current
            CompositionLocalProvider(LocalDensity provides Density(density.density, fontScale = 2f)) {
                IssaTheme(darkTheme = false) { ProviderKeyEntry(ProviderKind.OPENAI, coordinator, onBack = {}, onDone = { dones += 1 }) }
            }
        }
        // At this size the key's own page is longer than the screen, and with
        // the band's third label the field itself begins below the first one.
        compose.onNodeWithTag("screen.aiKey").performScrollToNode(hasTestTag("aiKey.field"))
        compose.onNodeWithTag("aiKey.field").performTextInput("sk-test-1")
        compose.onNodeWithTag("screen.aiKey").performScrollToNode(hasTestTag("aiKey.check"))
        compose.onNodeWithTag("aiKey.check").performClick()
        listed.complete(longList)
        compose.waitUntil(5_000) { exists("aiKey.agree") }

        val page = compose.onRoot().getUnclippedBoundsInRoot()
        val bar = compose.onNodeWithTag("ask.pinnedBar").getUnclippedBoundsInRoot()
        assertTrue("the bar took ${bar.height} of ${page.height}", bar.height <= page.height / 2 + 1.dp)
        assertEquals(page.bottom, bar.bottom)
        val button = compose.onNodeWithTag("aiKey.agree").assertIsDisplayed().getUnclippedBoundsInRoot()
        assertTrue("the button is whole, inside the bar", button.top >= bar.top && button.bottom <= bar.bottom)
        // It opens at its end: the sentence the button agrees to ends directly
        // above it, and the switch is what has scrolled up past the bar's top.
        val consent = compose.onNodeWithTag("ask.model.consent", useUnmergedTree = true).assertIsDisplayed().getUnclippedBoundsInRoot()
        assertTrue("the sentence ends ${button.top - consent.bottom} above the button", consent.bottom <= button.top && button.top - consent.bottom <= 13.dp)
        val switch = compose.onNode(hasTestTag("aiKey.makeDefault") and isToggleable()).getUnclippedBoundsInRoot()
        assertTrue("what is above the button did not need to scroll: the switch is at ${switch.top}, the bar from ${bar.top} to ${bar.bottom} of ${page.height}", switch.top < bar.top)
        // And the list still has room: its first row is in view above the bar.
        val first = compose.onNodeWithTag("aiKey.model.gpt-6.1-terra").assertIsDisplayed().getUnclippedBoundsInRoot()
        assertTrue(first.bottom <= bar.top)

        compose.onNodeWithTag("aiKey.agree").performClick()
        compose.waitForIdle()
        assertEquals(terra, coordinator.keys.registration(ProviderKind.OPENAI)?.model)
        assertEquals(1, dones)
    }

    /**
     * The model in use can be one the app never tested: a reader chose it
     * from the long list. Folded, Manage › Model would open with nothing
     * chosen anywhere on it.
     */
    @Test
    fun `the Model page opens the fold on a model in use that is inside it`() {
        planModels = { longList }
        assertTrue(coordinator.registerSignIn(ProviderKind.OPENAI, session(), mini))
        var backed = 0
        compose.setContent { IssaTheme(darkTheme = false) { ChangeProviderModelScreen(ProviderKind.OPENAI, coordinator, onBack = { backed += 1 }) } }
        compose.waitUntil(5_000) { exists("aiKey.useModel") }

        compose.onNodeWithTag("aiKey.model.gpt-4.1-mini").assertIsSelected()
        compose.onNodeWithTag("aiKey.model.gpt-4o").assertIsNotSelected()
        inTheBar("aiKey.useModel").assertExists()
        compose.onNode(hasTestTag("aiKey.useModel") and hasAnyAncestor(hasTestTag("screen.aiKey.model")), useUnmergedTree = true).assertDoesNotExist()
        compose.onNodeWithTag("aiKey.useModel").assertIsNotEnabled()
        assertFalse("the Model page asks nothing but the model", exists("aiKey.makeDefault"))
        assertFalse(exists("ask.model.consent"))

        // The row after it in the fold, and it is that one the account is given.
        compose.onNodeWithTag("aiKey.model.gpt-4o").performClick()
        compose.onNodeWithTag("aiKey.useModel").assertIsEnabled()
        compose.onNodeWithTag("aiKey.useModel").performClick()
        assertEquals(fourO, coordinator.keys.registration(ProviderKind.OPENAI)?.model)
        assertEquals(1, backed)
    }

    @Test
    fun `the Model page keeps the fold closed over a tested model in use, and has no bar until there is a list`() {
        assertTrue(coordinator.registerKey(ProviderKind.OPENAI, "sk-test-1", sol))
        compose.setContent { IssaTheme(darkTheme = false) { ChangeProviderModelScreen(ProviderKind.OPENAI, coordinator, onBack = {}) } }
        compose.waitForIdle()
        assertFalse("nothing to finish yet", exists("ask.pinnedBar"))

        listed.complete(longList)
        compose.waitUntil(5_000) { exists("aiKey.useModel") }

        says(AskAICopy.MODEL_HEADER_KEY)
        compose.onNodeWithTag("aiKey.model.gpt-6.2-sol").assertIsSelected()
        compose.onNodeWithTag("aiKey.model.gpt-6.1-terra").assertIsNotSelected()
        rowSays("aiKey.model.others", AskAICopy.MODEL_OTHERS)
        assertFalse(exists("aiKey.model.gpt-4o"))
        inTheBar("aiKey.useModel").assertExists()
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
        says("Use This Model")
        compose.onNodeWithTag("aiKey.useModel").assertIsNotEnabled()
        // Pressed while it is the model in use, it does nothing.
        compose.onNodeWithTag("aiKey.useModel").performClick()
        assertEquals(0, backed)

        // Another row of the list, which is not the one in use.
        compose.onNodeWithTag("aiKey.model.gpt-6-luna").performClick()
        compose.onNodeWithTag("aiKey.useModel").assertIsEnabled()
        // Back on the model in use, there is nothing to change again.
        compose.onNodeWithTag("aiKey.model.gpt-6.2-sol").performClick()
        compose.onNodeWithTag("aiKey.useModel").assertIsNotEnabled()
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
        assertFalse("no bar with nothing in it", exists("ask.pinnedBar"))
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

    // A reader's own server

    private val served = ProviderModel("qwen3:32b", "qwen3:32b", 131_072)
    private val embedder = ProviderModel("nomic-embed-text", "nomic-embed-text", 8_192)

    private fun showServer() {
        compose.setContent {
            IssaTheme(darkTheme = false) { CustomServerEntry(coordinator, onBack = { backs += 1 }, onDone = { dones += 1 }) }
        }
    }

    @Test
    fun `a server says what it sends before its address, warns of plain http off this phone, and saves nothing before Agree`() {
        showServer()
        says(AskAICopy.bandKey(ProviderKind.OPENAI_COMPATIBLE))
        says(AskAICopy.SERVER_FACT_COST)
        says(AskAICopy.SERVER_GOVERNED_BY)
        says(AskAICopy.serverAddressHelp())
        assertFalse(exists("aiServer.httpWarning"))

        compose.onNodeWithTag("aiServer.url").performTextInput("http://localhost:11434")
        assertFalse("this phone itself: nothing crosses a network", exists("aiServer.httpWarning"))
        compose.onNodeWithTag("aiServer.url").performTextClearance()
        compose.onNodeWithTag("aiServer.url").performTextInput("http://192.168.1.20:11434")
        compose.waitForIdle()
        assertTrue(exists("aiServer.httpWarning"))
        says(AskAICopy.SERVER_HTTP_WARNING)
        // Named by its address now it has one.
        says(AskAICopy.bandServer("192.168.1.20:11434"))

        compose.onNodeWithTag("aiServer.connect").performClick()
        compose.waitForIdle()
        listed.complete(listOf(served, embedder))
        compose.waitUntil(5_000) { exists("aiKey.agree") }
        assertEquals(listOf(""), checked.toList())
        assertEquals(listOf("http://192.168.1.20:11434/v1/".toHttpUrl()), checkedUrls.toList())
        says(AskAICopy.MODEL_HEADER_SERVER)
        says(AskAICopy.serverConsent("192.168.1.20:11434"))
        says(AskAICopy.makeDefaultSub("192.168.1.20:11434"))
        compose.onNodeWithTag("aiKey.model.qwen3:32b").assertIsSelected()
        assertNull("nothing saved before Agree", coordinator.keys.registration(ProviderKind.OPENAI_COMPATIBLE))

        compose.onNodeWithTag("aiKey.agree").performClick()
        compose.waitForIdle()
        val saved = coordinator.keys.registration(ProviderKind.OPENAI_COMPATIBLE)!!
        assertEquals(AIKeys.AuthMethod.NO_KEY, saved.authMethod)
        assertEquals("http://192.168.1.20:11434/v1/".toHttpUrl(), saved.baseUrl)
        assertEquals(served, saved.model)
        assertNull(tokens.read(ProviderKind.OPENAI_COMPATIBLE.rawValue))
        assertEquals("openai-compatible", settings.askDefaultAnswerer)
        assertEquals(1, dones)
    }

    @Test
    fun `an address that is not one says so, and nothing is asked`() {
        showServer()
        compose.onNodeWithTag("aiServer.url").performTextInput("https://user:pass@example.com/v1")
        compose.onNodeWithTag("aiServer.connect").performClick()
        compose.waitForIdle()
        says(AskAICopy.SERVER_INVALID_URL)
        assertTrue(checked.isEmpty())
        assertFalse(exists("aiServer.manualModel"))
    }

    @Test
    fun `a saved key is offered again only at the address it was saved for`() {
        assertTrue(coordinator.registerServer("https://openrouter.ai/api/v1/".toHttpUrl(), "or-key", served))
        listed.complete(listOf(served))
        showServer()
        compose.onNode(hasTestTag("aiServer.url") and hasText("https://openrouter.ai/api/v1/")).assertExists()
        says(AskAICopy.SERVER_KEY_KEEP_PLACEHOLDER)
        compose.onNodeWithTag("aiServer.connect").performClick()
        compose.waitUntil(5_000) { exists("aiKey.agree") }
        assertEquals(listOf("or-key"), checked.toList())

        // Back, and to another host: the key does not go with it.
        compose.onNodeWithContentDescription("Back").performClick()
        compose.waitForIdle()
        compose.onNodeWithTag("aiServer.url").performTextClearance()
        compose.onNodeWithTag("aiServer.url").performTextInput("https://example.com/v1")
        compose.waitForIdle()
        doesNotSay(AskAICopy.SERVER_KEY_KEEP_PLACEHOLDER)
        compose.onNodeWithTag("aiServer.connect").performClick()
        compose.waitUntil(5_000) { exists("aiKey.agree") }
        assertEquals(listOf("or-key", ""), checked.toList())
    }

    /**
     * Finding 2 of the Android review: a server whose key no longer reads
     * back — a backup restored to another phone — opened the page that asks
     * for the key with an empty address, though the app still had it.
     */
    @Test
    fun `a server whose key no longer reads back is asked for the key at the address it has`() {
        assertTrue(coordinator.registerServer("http://192.168.1.20:11434/v1/".toHttpUrl(), "local-key", served))
        tokens.delete(ProviderKind.OPENAI_COMPATIBLE.rawValue)
        coordinator.keys.refresh()
        assertTrue(coordinator.keys.needsKeyAgain(ProviderKind.OPENAI_COMPATIBLE))
        showServer()
        compose.onNode(hasTestTag("aiServer.url") and hasText("http://192.168.1.20:11434/v1/")).assertExists()
        says(keyUnreadable(ProviderKind.OPENAI_COMPATIBLE))
        doesNotSay(AskAICopy.SERVER_KEY_KEEP_PLACEHOLDER)
    }

    /**
     * Finding 7 of the Android review: Connect and Enter Model ID Manually
     * unsealed the saved key on the main thread. It is unsealed off it, as
     * Manage's masked key is.
     */
    @Test
    fun `the saved key is unsealed off the main thread, for Connect and for a model typed in`() {
        assertTrue(coordinator.registerServer("https://openrouter.ai/api/v1/".toHttpUrl(), "or-key", served))
        listed.completeExceptionally(ProviderCatalog.Failure.CannotListModels)
        showServer()
        tokens.reads.clear()
        compose.onNodeWithTag("aiServer.connect").performClick()
        compose.waitUntil(5_000) { exists("aiServer.manualModel") }
        assertEquals(listOf("or-key"), checked.toList())
        compose.onNodeWithTag("aiServer.manualModel").performClick()
        compose.waitUntil(5_000) { exists("aiServer.manualModelField") }
        val keyReads = tokens.reads.filter { it.first == ProviderKind.OPENAI_COMPATIBLE.rawValue }
        assertEquals("one for Connect and one for the model page", 2, keyReads.size)
        assertTrue("unsealed on the main thread: $keyReads", keyReads.none { it.second })
        compose.onNodeWithTag("aiServer.manualModelField").performTextClearance()
        compose.onNodeWithTag("aiServer.manualModelField").performTextInput("other-model")
        compose.onNodeWithTag("aiKey.agree").performClick()
        compose.waitForIdle()
        assertEquals("the saved key went with it", "or-key", coordinator.keys.key(ProviderKind.OPENAI_COMPATIBLE))
    }

    /**
     * Finding 12 of the Android review, finding 8's swap on Edit Server: with
     * the server down, the model typed in is filled with the one saved, and
     * saving it kept its id but swapped the window the server had reported
     * for an assumed 32K.
     */
    @Test
    fun `editing a server that is down keeps the saved model's window when its id is kept`() {
        val address = "http://192.168.1.20:11434/v1/".toHttpUrl()
        assertTrue(coordinator.registerServer(address, null, served))
        listed.completeExceptionally(ProviderCatalog.Failure.Unreachable)
        showServer()
        compose.onNodeWithTag("aiServer.connect").performClick()
        compose.waitUntil(5_000) { exists("aiServer.manualModel") }
        compose.onNodeWithTag("aiServer.manualModel").performClick()
        compose.waitUntil(5_000) { exists("aiServer.manualModelField") }
        compose.onNode(hasTestTag("aiServer.manualModelField") and hasText("qwen3:32b")).assertExists()
        compose.onNodeWithTag("aiKey.agree").performClick()
        compose.waitForIdle()
        val saved = coordinator.keys.registration(ProviderKind.OPENAI_COMPATIBLE)!!
        assertEquals("the reported window is kept", served, saved.model)
        assertTrue(saved.model.hasReportedContextSize)
    }

    @Test
    fun `a server that lists no models can be given one by its id, but a refused key cannot`() {
        listed.completeExceptionally(ProviderCatalog.Failure.CannotListModels)
        showServer()
        compose.onNodeWithTag("aiServer.url").performTextInput("http://192.168.1.20:8080")
        compose.onNodeWithTag("aiServer.connect").performClick()
        compose.waitUntil(5_000) { exists("aiServer.manualModel") }
        says(ProviderCatalog.Failure.CannotListModels.message(ProviderKind.OPENAI_COMPATIBLE))
        compose.onNodeWithTag("aiServer.manualModel").performClick()
        compose.waitUntil(5_000) { exists("aiServer.manualModelField") }
        compose.onNodeWithTag("aiKey.agree").assertIsNotEnabled()
        compose.onNodeWithTag("aiServer.manualModelField").performTextInput("llama3.2")
        compose.onNodeWithTag("aiKey.agree").assertIsEnabled()
        compose.onNodeWithTag("aiKey.agree").performClick()
        compose.waitForIdle()
        val saved = coordinator.keys.registration(ProviderKind.OPENAI_COMPATIBLE)!!
        assertEquals("llama3.2", saved.model.id)
        assertFalse("an id typed in has no window it reported", saved.model.hasReportedContextSize)
        assertEquals(ProviderCatalog.DEFAULT_OPENAI_COMPATIBLE_CONTEXT_SIZE, saved.model.contextSize)
    }

    /**
     * Finding 8: with the server unreachable, Swift filled the field with the
     * model in use and offered "Use This Model" with nothing changed, and
     * tapping it swapped the reported window for an assumed 32K. Here the id
     * of the model in use is that model, and the button waits for a change.
     */
    @Test
    fun `with the server unreachable, Use This Model waits for a real change`() {
        assertTrue(coordinator.registerServer("http://192.168.1.20:11434/v1/".toHttpUrl(), null, served))
        listed.completeExceptionally(ProviderCatalog.Failure.Unreachable)
        compose.setContent { IssaTheme(darkTheme = false) { ChangeProviderModelScreen(ProviderKind.OPENAI_COMPATIBLE, coordinator, onBack = { backs += 1 }) } }
        compose.waitUntil(5_000) { exists("aiKey.useModel") }
        says(ProviderCatalog.Failure.Unreachable.message(ProviderKind.OPENAI_COMPATIBLE))
        compose.onNode(hasTestTag("aiServer.manualModelField") and hasText("qwen3:32b")).assertExists()
        compose.onNodeWithTag("aiKey.useModel").assertIsNotEnabled()

        compose.onNodeWithTag("aiServer.manualModelField").performTextInput("-q8")
        compose.onNodeWithTag("aiKey.useModel").assertIsEnabled()
        compose.onNodeWithTag("aiServer.manualModelField").performTextClearance()
        compose.onNodeWithTag("aiServer.manualModelField").performTextInput("qwen3:32b")
        compose.onNodeWithTag("aiKey.useModel").assertIsNotEnabled()
        assertEquals("the reported window is kept", served, coordinator.keys.registration(ProviderKind.OPENAI_COMPATIBLE)?.model)
    }

    @Test
    fun `the model a server's page would store is the one in use when its id is, and a new one only when it is new`() {
        val listedEntry = served.copy(contextSize = 262_144)
        assertEquals("nothing typed: the one ticked", served, serverModelChoice("", served, emptyList(), current = null))
        assertNull(serverModelChoice("  ", null, emptyList(), current = null))
        assertEquals("the id in use is the model in use", served, serverModelChoice(" qwen3:32b ", null, emptyList(), current = served))
        assertEquals("a listed id is the list's entry", listedEntry, serverModelChoice("qwen3:32b", null, listOf(listedEntry), current = served))
        val typed = serverModelChoice("mistral", null, listOf(listedEntry), current = served)!!
        assertEquals("mistral", typed.id)
        assertFalse(typed.hasReportedContextSize)
    }

    @Test
    fun `a server's Manage shows its address, its key or none, its Thinking, and Edit Server`() {
        assertTrue(coordinator.registerServer("http://192.168.1.20:11434/v1/".toHttpUrl(), null, served))
        showManage(ProviderKind.OPENAI_COMPATIBLE)
        compose.waitForIdle()
        rowSays("aiServer.address", "192.168.1.20:11434")
        rowSays("aiKey.key", AskAICopy.MANAGE_SERVER_KEY_NONE)
        rowSays("aiServer.thinking", AskAICopy.thinkingLabel(com.benjaminissa.issareader.ask.OpenAiCompatibleThinking.SERVER_DEFAULT))
        says(AskAICopy.MANAGE_EDIT_SERVER)
        says(AskAICopy.MANAGE_REMOVE_SERVER)
        says(AskAICopy.manageFooterServer())
        says(AskAICopy.bandServer("192.168.1.20:11434"))
        compose.onNodeWithTag("aiKey.replace").performClick()
        assertEquals("Edit Server opens the server's page", 1, keyPages)
    }
}
