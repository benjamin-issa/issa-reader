package com.benjaminissa.issareader.app.ui.settings

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.assertHasClickAction
import androidx.compose.ui.test.assertHasNoClickAction
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.hasAnyDescendant
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextInput
import com.benjaminissa.issareader.app.TestTokens
import com.benjaminissa.issareader.app.ask.AIKeys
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
import com.benjaminissa.issareader.ui.PaperSection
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
 * change it while it is being checked. And signing in with ChatGPT, through
 * the same steps: nothing saved before the reader agrees, and nothing left
 * issued when they back out. Keys, tokens and addresses are fakes.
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
    private val luna = ProviderModel("gpt-6-luna", "GPT-6 Luna", 400_000)
    private val email = "reader@example.com"

    /** The browser: open until the test says how the sign-in ended. */
    private val browserAnswer = CompletableDeferred<OpenAiOAuthSession>()
    private var browserOpened = 0

    /** What the plan's model list answers: a list, or what went wrong reading it. */
    private var planModels: () -> List<ProviderModel> = { listOf(luna, sol) }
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

    private fun show(kind: ProviderKind) {
        compose.setContent {
            IssaTheme(darkTheme = false) { ProviderKeyScreen(kind, coordinator, onBack = { backs += 1 }, onChangeModel = {}) }
        }
    }

    private fun exists(tag: String): Boolean = compose.onAllNodes(hasTestTag(tag)).fetchSemanticsNodes().isNotEmpty()

    private fun says(text: String) = compose.onNodeWithText(text).assertExists()

    private fun doesNotSay(text: String) = compose.onNodeWithText(text).assertDoesNotExist()

    /** Whether the row tagged [tag] shows [text]: the row itself, not some other row that might. */
    private fun rowSays(tag: String, text: String) {
        compose.onNode(hasTestTag(tag) and (hasText(text) or hasAnyDescendant(hasText(text))), useUnmergedTree = true).assertExists()
    }

    /** Signs in as far as the list of the plan's models. */
    private fun signInToTheList(answer: OpenAiOAuthSession = session()) {
        show(ProviderKind.OPENAI)
        compose.onNodeWithTag("aiKey.signInWithChatGPT").performClick()
        compose.waitForIdle()
        browserAnswer.complete(answer)
        compose.waitUntil(5_000) { exists("aiKey.continue") }
    }

    /** Signs in and agrees, landing on the screen that manages the sign-in. */
    private fun signInAndAgree(answer: OpenAiOAuthSession = session()) {
        signInToTheList(answer)
        compose.onNodeWithTag("aiKey.continue").performClick()
        compose.onNodeWithTag("aiKey.agree").performClick()
        compose.waitUntil(5_000) { exists("aiKey.replace") }
    }

    // A key

    @Test
    fun `the key checked is the key saved, and neither the field nor paste works while it is checked`() {
        show(ProviderKind.ANTHROPIC)
        compose.onNodeWithTag("aiKey.field").performTextInput("sk-ant-test-1")
        compose.onNodeWithTag("aiKey.check").performClick()
        compose.waitForIdle()

        compose.onNodeWithTag("aiKey.field").assertIsNotEnabled()
        compose.onNodeWithTag("aiKey.paste").assertHasNoClickAction()
        assertNull("nothing is saved before Agree", tokens.read("anthropic"))

        listed.complete(listOf(opus))
        compose.waitUntil(5_000) { exists("aiKey.continue") }
        compose.onNodeWithText("Tested with Issa Reader").assertExists()
        says("Models your key can use")
        says("Larger models answer better and cost more per question.")
        compose.onNodeWithTag("aiKey.continue").performClick()
        assertNull("nor before the consent screen is agreed to", tokens.read("anthropic"))
        says("Before you add this key")
        compose.onNodeWithTag("aiKey.agree").performClick()
        compose.waitForIdle()

        assertEquals(listOf("sk-ant-test-1"), checked.toList())
        assertEquals("sk-ant-test-1", tokens.read("anthropic"))
        assertEquals("Claude Opus 5.5", coordinator.keys.registration(ProviderKind.ANTHROPIC)?.model?.displayName)
        // A key's own screen, with nothing of ChatGPT on it.
        says("Replace key…")
        says("Questions you send to Anthropic go there with the book so far, billed to your account.")
        doesNotSay("Account")
        says("Remove key…")
    }

    // Signing in with ChatGPT

    @Test
    fun `OpenAI's screen offers the sign-in above the key`() {
        show(ProviderKind.OPENAI)

        says("ChatGPT subscription")
        compose.onNodeWithTag("aiKey.signInWithChatGPT").assertHasClickAction()
        says("Continue with ChatGPT")
        says("Use your ChatGPT Plus or Pro plan without an API key. Your session stays on this phone only.")
        says("Or use an API key")
        says("Create a key on the OpenAI platform, under API keys. Questions you ask are billed to that account. The key is kept on this phone only.")
        assertTrue(exists("aiKey.field"))
        assertFalse("no problem before anything was tried", exists("aiKey.signIn.problem"))
    }

    @Test
    fun `Anthropic's screen has no sign-in`() {
        show(ProviderKind.ANTHROPIC)

        assertFalse(exists("aiKey.signInWithChatGPT"))
        doesNotSay("ChatGPT subscription")
        doesNotSay("Or use an API key")
        assertTrue(exists("aiKey.field"))
    }

    @Test
    fun `signing in goes through the plan's models and the consent screen, and nothing is saved before Agree`() {
        show(ProviderKind.OPENAI)
        compose.onNodeWithTag("aiKey.signInWithChatGPT").performClick()
        compose.waitForIdle()

        // The browser is open: the screen says so, offers the way out, and takes no key meanwhile.
        says("Signing in with ChatGPT…")
        compose.onNodeWithTag("aiKey.signIn.cancel").assertHasClickAction()
        assertFalse(exists("aiKey.signInWithChatGPT"))
        compose.onNodeWithTag("aiKey.field").assertIsNotEnabled()
        compose.onNodeWithTag("aiKey.paste").assertHasNoClickAction()
        compose.onNodeWithTag("aiKey.check").assertHasNoClickAction()
        assertEquals(1, browserOpened)

        browserAnswer.complete(session())
        compose.waitUntil(5_000) { exists("aiKey.continue") }

        // The plan's list, in the plan's words, with the preferred model chosen whatever its place in it.
        says("Models your ChatGPT plan can use")
        says("Larger models answer better and use more of your weekly shared limit.")
        doesNotSay("Models your key can use")
        compose.onNodeWithTag("aiKey.model.gpt-6.2-sol").assertIsSelected()
        assertEquals("both are models the app was tested with", 2, compose.onAllNodes(hasText("Tested with Issa Reader")).fetchSemanticsNodes().size)
        assertNull("nothing is saved by signing in", tokens.read("openai.oauth"))
        assertFalse(coordinator.keys.hasAny)

        // The other row of the two, and it is that one that is chosen.
        compose.onNodeWithTag("aiKey.model.gpt-6-luna").performClick()
        compose.onNodeWithTag("aiKey.model.gpt-6-luna").assertIsSelected()
        compose.onNodeWithTag("aiKey.continue").performClick()

        says("Before you connect ChatGPT")
        says("When you ask with ChatGPT, your question and the text of the book up to where you've read are sent to OpenAI.")
        says("OpenAI decides how that is stored and used. Issa Reader has no control over it. Read OpenAI's privacy policy before you agree.")
        says(
            "Nothing goes to OpenAI unless you choose it for a question or make it your default. Questions count toward your " +
                "ChatGPT plan's shared usage limit.",
        )
        says("OpenAI's privacy policy")
        says("Agree and connect ChatGPT")
        doesNotSay("Before you add this key")
        assertNull("nor by reaching the consent screen", tokens.read("openai.oauth"))
        assertNull(defaults.getString(AIKeys.REGISTRATIONS_KEY))

        compose.onNodeWithTag("aiKey.agree").performClick()
        compose.waitUntil(5_000) { exists("aiKey.replace") }

        val registration = coordinator.keys.registration(ProviderKind.OPENAI)!!
        assertTrue(registration.isChatGptSignIn)
        assertEquals("the model picked, not the one preselected", luna, registration.model)
        assertEquals("at_1", OpenAiOAuthSession.fromJson(tokens.read("openai.oauth")!!)?.accessToken)
        assertNull(tokens.read("openai"))
        assertFalse("the account is not in the preferences", defaults.getString(AIKeys.REGISTRATIONS_KEY)!!.contains("example.com"))
        assertTrue(revoked.isEmpty())
        assertNull(coordinator.pendingSignIn)
    }

    @Test
    fun `a sign-in is managed as a sign-in — the account, reconnecting, and signing out`() {
        signInAndAgree()

        rowSays("aiKey.account", "Account")
        rowSays("aiKey.account", email)
        rowSays("aiKey.changeModel", "GPT-6.2 Sol")
        says("Reconnect or use API key…")
        says("Questions you send to OpenAI go there with the book so far, using your ChatGPT plan.")
        says("Sign out of ChatGPT…")
        doesNotSay("Replace key…")
        doesNotSay("Remove key…")

        compose.onNodeWithTag("aiKey.remove").performClick()
        says("Sign out of ChatGPT on this phone? Questions can't be sent to OpenAI until you sign in or add a key again.")
        says("Sign out")
        says("Keep it")
        compose.onNodeWithTag("aiKey.remove.keep").performClick()
        says("Sign out of ChatGPT…")
        assertTrue("kept", coordinator.keys.registration(ProviderKind.OPENAI)!!.isChatGptSignIn)
        assertTrue(revoked.isEmpty())

        compose.onNodeWithTag("aiKey.remove").performClick()
        compose.onNodeWithTag("aiKey.remove.confirm").performClick()
        compose.waitUntil(5_000) { revoked.isNotEmpty() }

        assertFalse(coordinator.keys.hasAny)
        assertNull(tokens.read("openai.oauth"))
        assertEquals(listOf("rt_1"), revoked.map { it.refreshToken })
        assertEquals("the screen was left", 1, backs)
    }

    @Test
    fun `an account OpenAI gave no address for is called ChatGPT`() {
        signInAndAgree(session(email = null))

        rowSays("aiKey.account", "ChatGPT")
    }

    @Test
    fun `reconnecting offers the sign-in and the key again, and looking gives nothing up`() {
        signInAndAgree()

        compose.onNodeWithTag("aiKey.replace").performClick()

        assertTrue(exists("aiKey.signInWithChatGPT"))
        assertTrue(exists("aiKey.field"))
        assertTrue(coordinator.keys.registration(ProviderKind.OPENAI)!!.isChatGptSignIn)
        assertTrue(revoked.isEmpty())
    }

    @Test
    fun `cancelling while the browser is open goes back to the button, and says nothing`() {
        show(ProviderKind.OPENAI)
        compose.onNodeWithTag("aiKey.signInWithChatGPT").performClick()
        compose.waitForIdle()

        compose.onNodeWithTag("aiKey.signIn.cancel").performClick()
        compose.waitForIdle()

        assertTrue(exists("aiKey.signInWithChatGPT"))
        doesNotSay("Signing in with ChatGPT…")
        assertFalse(exists("aiKey.signIn.problem"))
        assertFalse(exists("aiKey.problem"))
        assertNull(coordinator.pendingSignIn)
        // An answer arriving for a sign-in already cancelled changes nothing.
        browserAnswer.complete(session())
        compose.waitForIdle()
        assertTrue(exists("aiKey.signInWithChatGPT"))
        assertFalse(coordinator.keys.hasAny)
    }

    @Test
    fun `a sign-in the reader cancelled in the browser says nothing`() {
        show(ProviderKind.OPENAI)
        compose.onNodeWithTag("aiKey.signInWithChatGPT").performClick()
        browserAnswer.completeExceptionally(OpenAiOAuth.Failure.Cancelled)
        compose.waitUntil(5_000) { exists("aiKey.signInWithChatGPT") }

        assertFalse(exists("aiKey.signIn.problem"))
        doesNotSay("Sign-in was cancelled.")
    }

    @Test
    fun `a sign-in OpenAI refused says so under the button, never in OpenAI's words`() {
        show(ProviderKind.OPENAI)
        compose.onNodeWithTag("aiKey.signInWithChatGPT").performClick()
        browserAnswer.completeExceptionally(OpenAiOAuth.Failure.ProviderError("server_error", "Call 555 0100 now"))
        compose.waitUntil(5_000) { exists("aiKey.signIn.problem") }

        rowSays("aiKey.signIn.problem", "ChatGPT sign-in failed (server_error). Try again.")
        doesNotSay("Call 555 0100 now")
        assertFalse("it is not a problem with a key", exists("aiKey.problem"))
        // And the reader can try again.
        compose.onNodeWithTag("aiKey.signInWithChatGPT").assertHasClickAction()
    }

    @Test
    fun `a plan with no model the app can ask says so, and the session is revoked`() {
        planModels = { throw ProviderCatalog.Failure.PlanHasNoModels }
        show(ProviderKind.OPENAI)
        compose.onNodeWithTag("aiKey.signInWithChatGPT").performClick()
        browserAnswer.complete(session())
        compose.waitUntil(5_000) { exists("aiKey.signIn.problem") }

        rowSays("aiKey.signIn.problem", "Your ChatGPT plan doesn't include a model the app can ask with.")
        assertEquals(listOf("rt_1"), revoked.map { it.refreshToken })
        assertFalse(coordinator.keys.hasAny)
    }

    @Test
    fun `Cancel on the consent screen revokes what was issued and saves nothing`() {
        signInToTheList()
        compose.onNodeWithTag("aiKey.continue").performClick()

        compose.onNodeWithTag("aiKey.cancel").performClick()
        compose.waitUntil(5_000) { revoked.isNotEmpty() }

        assertEquals(listOf("rt_1"), revoked.map { it.refreshToken })
        assertNull(tokens.read("openai.oauth"))
        assertFalse(coordinator.keys.hasAny)
        assertNull(defaults.getString(AIKeys.OPENAI_CLIENT_ID_KEY))
        assertTrue("back where it started", exists("aiKey.signInWithChatGPT"))
    }

    /**
     * Reconnecting and thinking better of it: the new session is dropped, and
     * not revoked, because the reader is still signed in with the old one and
     * revoking the new might end it.
     */
    @Test
    fun `Cancel on the consent screen while a sign-in is kept revokes nothing, and the reader is still signed in`() {
        assertTrue(coordinator.registerSignIn(ProviderKind.OPENAI, session(), sol))
        show(ProviderKind.OPENAI)
        compose.onNodeWithTag("aiKey.replace").performClick()
        compose.onNodeWithTag("aiKey.signInWithChatGPT").performClick()
        compose.waitForIdle()
        browserAnswer.complete(
            OpenAiOAuthSession("at_b", "rt_b", Instant.now().plusSeconds(3600), clientId = "oaiapp_issued", hostId = "urn:uuid:host-1", accountEmail = email),
        )
        compose.waitUntil(5_000) { exists("aiKey.continue") }
        compose.onNodeWithTag("aiKey.continue").performClick()

        compose.onNodeWithTag("aiKey.cancel").performClick()
        compose.waitUntil(5_000) { exists("aiKey.replace") }

        assertTrue("a session was revoked while a sign-in is kept", revoked.isEmpty())
        assertNull(coordinator.pendingSignIn)
        assertEquals("at_1", coordinator.keys.signInSession(ProviderKind.OPENAI)?.accessToken)
        rowSays("aiKey.account", email)
    }

    @Test
    fun `leaving the screen with a new session while a sign-in is kept revokes nothing`() {
        assertTrue(coordinator.registerSignIn(ProviderKind.OPENAI, session(), sol))
        var showing by mutableStateOf(true)
        compose.setContent {
            IssaTheme(darkTheme = false) {
                if (showing) ProviderKeyScreen(ProviderKind.OPENAI, coordinator, onBack = {}, onChangeModel = {})
            }
        }
        compose.onNodeWithTag("aiKey.replace").performClick()
        compose.onNodeWithTag("aiKey.signInWithChatGPT").performClick()
        compose.waitForIdle()
        browserAnswer.complete(
            OpenAiOAuthSession("at_b", "rt_b", Instant.now().plusSeconds(3600), clientId = "oaiapp_issued", hostId = "urn:uuid:host-1", accountEmail = email),
        )
        compose.waitUntil(5_000) { exists("aiKey.continue") }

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
                if (showing) ProviderKeyScreen(ProviderKind.OPENAI, coordinator, onBack = {}, onChangeModel = {})
            }
        }
        compose.onNodeWithTag("aiKey.signInWithChatGPT").performClick()
        browserAnswer.complete(session())
        compose.waitUntil(5_000) { exists("aiKey.continue") }
        assertTrue(coordinator.pendingSignIn is PendingSignIn.Ready)

        // Back, from the list of models.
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
                if (showing) ProviderKeyScreen(ProviderKind.OPENAI, coordinator, onBack = {}, onChangeModel = {})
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
        show(ProviderKind.OPENAI)

        says("Signing in with ChatGPT…")
        assertEquals("and no second page was opened", 1, browserOpened)

        browserAnswer.complete(session())
        compose.waitUntil(5_000) { exists("aiKey.continue") }
        says("Models your ChatGPT plan can use")
    }

    @Test
    fun `a sign-in that cannot be sealed says so, is revoked, and registers nothing`() {
        signInToTheList()
        compose.onNodeWithTag("aiKey.continue").performClick()
        tokens.refuses = true

        compose.onNodeWithTag("aiKey.agree").performClick()
        compose.waitUntil(5_000) { exists("aiKey.signIn.problem") }

        rowSays("aiKey.signIn.problem", "Your ChatGPT sign-in couldn't be saved on this phone. Try again.")
        assertFalse(coordinator.keys.hasAny)
        assertEquals(listOf("rt_1"), revoked.map { it.refreshToken })
        assertTrue(exists("aiKey.signInWithChatGPT"))
    }

    // Changing the model

    @Test
    fun `the model of a sign-in is changed from the plan's list`() {
        assertTrue(coordinator.registerSignIn(ProviderKind.OPENAI, session(), sol))
        var backed = 0
        compose.setContent { IssaTheme(darkTheme = false) { ChangeProviderModelScreen(ProviderKind.OPENAI, coordinator, onBack = { backed += 1 }) } }
        compose.waitUntil(5_000) { exists("aiKey.useModel") }

        says("Models your ChatGPT plan can use")
        says("Larger models answer better and use more of your weekly shared limit.")
        compose.onNodeWithTag("aiKey.model.gpt-6.2-sol").assertIsSelected()
        compose.onNodeWithTag("aiKey.useModel").assertHasNoClickAction()

        // The other row of the list, which is not the one in use.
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
            compose.onAllNodes(hasText("Your ChatGPT sign-in expired. Sign in again in Settings › Advanced.")).fetchSemanticsNodes().isNotEmpty()
        }
    }

    // A sign-in that no longer reads back

    @Test
    fun `a sign-in this phone can no longer read says so as the screen opens`() {
        assertTrue(coordinator.registerSignIn(ProviderKind.OPENAI, session(), sol))
        tokens.delete("openai.oauth")
        coordinator.refreshKeys()

        show(ProviderKind.OPENAI)

        rowSays("aiKey.signIn.problem", "Your ChatGPT sign-in can't be read on this phone any more. Sign in again to keep using it.")
        assertTrue(exists("aiKey.signInWithChatGPT"))
        assertFalse("it was never a key", exists("aiKey.problem"))
    }

    // The rows in Advanced

    @Test
    fun `Advanced lists each account by what it is, and the second row is OpenAI's own`() {
        compose.setContent {
            IssaTheme(darkTheme = false) { PaperSection { providerKeyRows(coordinator, onNavigate = {}) } }
        }

        // An overline, drawn in capitals.
        compose.onNodeWithText("Your own AI accounts", ignoreCase = true).assertExists()
        says("Use your own Anthropic key, OpenAI key, or ChatGPT subscription for “Ask about this book”. Questions go there only when you choose it.")
        rowSays("settings.aiKey.anthropic", "Add key…")
        rowSays("settings.aiKey.openai", "Sign in or add key…")

        // A key for the first and a sign-in for the second: each row shows its own model.
        assertTrue(coordinator.registerKey(ProviderKind.ANTHROPIC, "sk-ant-test-1", opus))
        assertTrue(coordinator.registerSignIn(ProviderKind.OPENAI, session(), luna))
        compose.waitForIdle()
        rowSays("settings.aiKey.anthropic", "Claude Opus 5.5")
        rowSays("settings.aiKey.openai", "GPT-6 Luna")

        // Signing out of the second leaves the first as it was.
        coordinator.removeKey(ProviderKind.OPENAI)
        compose.waitForIdle()
        rowSays("settings.aiKey.anthropic", "Claude Opus 5.5")
        rowSays("settings.aiKey.openai", "Sign in or add key…")
        assertEquals("sk-ant-test-1", tokens.read("anthropic"))
    }

    @Test
    fun `the rows open their own provider`() {
        val opened = ArrayList<String>()
        compose.setContent {
            IssaTheme(darkTheme = false) { PaperSection { providerKeyRows(coordinator, onNavigate = { opened += it }) } }
        }

        // The second row, then the first.
        compose.onNodeWithTag("settings.aiKey.openai").performClick()
        compose.onNodeWithTag("settings.aiKey.anthropic").performClick()

        assertEquals(listOf(SettingsRoutes.aiKey(ProviderKind.OPENAI), SettingsRoutes.aiKey(ProviderKind.ANTHROPIC)), opened)
    }
}
