package com.benjaminissa.issareader.app.ui.settings

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import com.benjaminissa.issareader.app.TestTokens
import com.benjaminissa.issareader.app.ask.AIKeys
import com.benjaminissa.issareader.app.ask.AskCoordinator
import com.benjaminissa.issareader.app.ask.AskHarness
import com.benjaminissa.issareader.app.ask.ChatGptSignIn
import com.benjaminissa.issareader.app.ask.CountingPlatform
import com.benjaminissa.issareader.app.ask.OpenAiSignInBrowser
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.app.model.SignOutCentre
import com.benjaminissa.issareader.ask.AskIndexStore
import com.benjaminissa.issareader.ask.OpenAiOAuth
import com.benjaminissa.issareader.ask.OpenAiOAuthSession
import com.benjaminissa.issareader.ask.ProviderKind
import com.benjaminissa.issareader.ask.ProviderModel
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import com.benjaminissa.issareader.ui.IssaTheme
import com.benjaminissa.issareader.ui.Palette
import com.benjaminissa.issareader.ui.PaperSection
import com.github.takahirom.roborazzi.captureRoboImage
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import org.junit.After
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.time.Instant

/**
 * "Your own AI accounts", drawn at each step of signing in with ChatGPT, for
 * comparing by eye with the iPhone's. The pictures land in
 * `app/build/settings-shots/` when the suite runs with
 * `-Proborazzi.test.record=true`. The account is a made-up one.
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w402dp-h874dp-xxhdpi")
class ProviderKeyScreenshotTest {
    @get:Rule val compose = createComposeRule()

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
    private val directory = AskHarness.temporaryDirectory()
    private val defaults = InMemoryKeyValueStore()
    private val settings = PlaybackSettings(defaults, SignOutCentre())
    private val browserAnswer = CompletableDeferred<OpenAiOAuthSession>()
    private val models = listOf(
        ProviderModel("gpt-6.2-sol", "GPT-6.2 Sol", 1_050_000, supportsEffort = true),
        ProviderModel("gpt-6.2-astra", "GPT-6.2 Astra", 1_050_000, supportsEffort = true),
        ProviderModel("gpt-6-luna", "GPT-6 Luna", 400_000),
        ProviderModel("gpt-6-nova-preview", "GPT-6 Nova Preview", 400_000),
    )
    private val opus = ProviderModel("claude-opus-5-5", "Claude Opus 5.5", 1_000_000, supportsEffort = true)

    private val coordinator = AskCoordinator(
        settings = settings,
        platform = CountingPlatform(),
        defaults = defaults,
        scope = scope,
        store = AskIndexStore(directory),
        centre = SignOutCentre(),
        keys = AIKeys(TestTokens(), defaults),
        chatGpt = ChatGptSignIn(browser = OpenAiSignInBrowser { _, _, _ -> browserAnswer.await() }, catalog = { models }),
    )

    @After
    fun tearDown() {
        coordinator.close()
        settings.close()
        scope.cancel()
        directory.deleteRecursively()
    }

    private fun session() = OpenAiOAuthSession(
        "at_1", "rt_1", Instant.now().plusSeconds(3600), clientId = "oaiapp_issued", hostId = "urn:uuid:host-1", accountEmail = "reader@example.com",
    )

    private fun show(content: @Composable () -> Unit) {
        compose.setContent {
            IssaTheme(darkTheme = false) { Box(Modifier.fillMaxSize().background(Palette.paper)) { content() } }
        }
    }

    private fun showOpenAi() = show { ProviderKeyScreen(ProviderKind.OPENAI, coordinator, onBack = {}, onChangeModel = {}) }

    private fun capture(name: String) {
        compose.waitForIdle()
        compose.onRoot().captureRoboImage("build/settings-shots/$name.png")
    }

    private fun waitFor(tag: String) = compose.waitUntil(5_000) { compose.onAllNodes(hasTestTag(tag)).fetchSemanticsNodes().isNotEmpty() }

    @Test
    fun accountsRows() {
        show { PaperSection { providerKeyRows(coordinator, onNavigate = {}) } }
        capture("aikey-1-rows")
    }

    @Test
    fun accountsRowsSignedIn() {
        coordinator.registerKey(ProviderKind.ANTHROPIC, "sk-ant-test-1", opus)
        coordinator.registerSignIn(ProviderKind.OPENAI, session(), models[0])
        show { PaperSection { providerKeyRows(coordinator, onNavigate = {}) } }
        capture("aikey-2-rows-signed-in")
    }

    @Test
    fun openAiEnter() {
        showOpenAi()
        capture("aikey-3-openai-enter")
    }

    @Test
    fun openAiSigningIn() {
        showOpenAi()
        compose.onNodeWithTag("aiKey.signInWithChatGPT").performClick()
        waitFor("aiKey.signIn.cancel")
        capture("aikey-4-openai-signing-in")
    }

    @Test
    fun openAiSignInFailed() {
        showOpenAi()
        compose.onNodeWithTag("aiKey.signInWithChatGPT").performClick()
        browserAnswer.completeExceptionally(OpenAiOAuth.Failure.ProviderError("access_denied", null))
        waitFor("aiKey.signIn.problem")
        capture("aikey-5-openai-sign-in-failed")
    }

    @Test
    fun openAiPlanModels() {
        showOpenAi()
        compose.onNodeWithTag("aiKey.signInWithChatGPT").performClick()
        browserAnswer.complete(session())
        waitFor("aiKey.continue")
        capture("aikey-6-openai-plan-models")
    }

    @Test
    @Config(qualifiers = "w402dp-h1100dp-xxhdpi")
    fun openAiConsent() {
        showOpenAi()
        compose.onNodeWithTag("aiKey.signInWithChatGPT").performClick()
        browserAnswer.complete(session())
        waitFor("aiKey.continue")
        compose.onNodeWithTag("aiKey.continue").performClick()
        waitFor("aiKey.agree")
        capture("aikey-7-openai-consent")
    }

    @Test
    fun openAiSignedIn() {
        coordinator.registerSignIn(ProviderKind.OPENAI, session(), models[0])
        showOpenAi()
        capture("aikey-8-openai-signed-in")
    }

    @Test
    fun openAiSigningOut() {
        coordinator.registerSignIn(ProviderKind.OPENAI, session(), models[0])
        showOpenAi()
        compose.onNodeWithTag("aiKey.remove").performClick()
        waitFor("aiKey.remove.confirm")
        capture("aikey-9-openai-signing-out")
    }

    @Test
    fun openAiChangeModel() {
        coordinator.registerSignIn(ProviderKind.OPENAI, session(), models[0])
        show { ChangeProviderModelScreen(ProviderKind.OPENAI, coordinator, onBack = {}) }
        waitFor("aiKey.useModel")
        capture("aikey-10-openai-change-model")
    }

    @Test
    fun anthropicEnter() {
        show { ProviderKeyScreen(ProviderKind.ANTHROPIC, coordinator, onBack = {}, onChangeModel = {}) }
        capture("aikey-11-anthropic-enter")
    }
}
