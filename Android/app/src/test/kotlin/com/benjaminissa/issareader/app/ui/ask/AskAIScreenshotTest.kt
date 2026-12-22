package com.benjaminissa.issareader.app.ui.ask

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.TestTokens
import com.benjaminissa.issareader.app.ask.AIKeys
import com.benjaminissa.issareader.app.ask.AskAICopy
import com.benjaminissa.issareader.app.ask.AskCoordinator
import com.benjaminissa.issareader.app.ask.AskCopy
import com.benjaminissa.issareader.app.ask.AskDefaults
import com.benjaminissa.issareader.app.ask.AskHarness
import com.benjaminissa.issareader.app.ask.ChatGptSignIn
import com.benjaminissa.issareader.app.ask.CountingPlatform
import com.benjaminissa.issareader.app.ask.OpenAiSignInBrowser
import com.benjaminissa.issareader.app.ask.SearchModelCopy
import com.benjaminissa.issareader.app.ask.SearchModelRow
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.app.model.SignOutCentre
import com.benjaminissa.issareader.app.ui.settings.AddAIAccountSheet
import com.benjaminissa.issareader.app.ui.settings.ChangeProviderModelScreen
import com.benjaminissa.issareader.app.ui.settings.ChatGPTConnect
import com.benjaminissa.issareader.app.ui.settings.ProviderKeyEntry
import com.benjaminissa.issareader.app.ui.settings.ProviderManagePage
import com.benjaminissa.issareader.ask.AskAnswerer
import com.benjaminissa.issareader.ask.AskIndexStore
import com.benjaminissa.issareader.ask.AskSuggestions
import com.benjaminissa.issareader.ask.OpenAiOAuthSession
import com.benjaminissa.issareader.ask.ProviderCatalog
import com.benjaminissa.issareader.ask.ProviderKind
import com.benjaminissa.issareader.ask.ProviderModel
import com.benjaminissa.issareader.ask.android.EmbeddingModelState
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import com.benjaminissa.issareader.ui.IssaTheme
import com.benjaminissa.issareader.ui.Palette
import com.github.takahirom.roborazzi.captureScreenRoboImage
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
 * Ask AI's page and every screen it leads to, named after the design's
 * mockups (`askai-02-…` is `And-02-…`), for reading beside them by eye.
 * Tall enough to hold each page whole, as the mockups are drawn; the sheet
 * and the dialogs over a plain page, as windows of their own. Written to
 * `app/build/askai-shots/`.
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w402dp-h2700dp-xxhdpi")
class AskAIScreenshotTest {
    @get:Rule val compose = createComposeRule()

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
    private val directory = AskHarness.temporaryDirectory()
    private val defaults = InMemoryKeyValueStore()
    private val settings = PlaybackSettings(defaults, SignOutCentre()).also { it.askEnabled = true }
    private val listed = CompletableDeferred<List<ProviderModel>>()
    private val browserAnswer = CompletableDeferred<OpenAiOAuthSession>()

    private val terra = ProviderModel("gpt-6.1-terra", "GPT-6.1 Terra", 1_050_000, supportsEffort = true)
    private val sol = ProviderModel("gpt-6.2-sol", "GPT-6.2 Sol", 1_050_000, supportsEffort = true)
    private val astra = ProviderModel("gpt-6.2-astra", "GPT-6.2 Astra", 1_050_000)
    private val luna = ProviderModel("gpt-6-luna", "GPT-6 Luna", 400_000)

    /** A ChatGPT plan's list as the catalogue orders it: the model a connection starts on, then the server's order. */
    private val planModels = listOf(terra, sol, astra, luna)

    /**
     * A key's list, as the iPhone's fixture has it: the four the app was
     * tested with, then models it was not, which the page folds under "Other
     * models".
     */
    private val keyModels = planModels + listOf(
        ProviderModel("gpt-5.6-terra", "GPT-5.6 Terra", 400_000),
        ProviderModel("gpt-5.6-sol", "GPT-5.6 Sol", 400_000),
        ProviderModel("gpt-4.1-mini", "GPT-4.1 Mini", 1_000_000),
        ProviderModel("gpt-4o", "GPT-4o", 128_000),
    )
    private val opus = ProviderModel("claude-opus-5-5", "Claude Opus 5.5", 1_000_000, supportsEffort = true)
    private val sonnet = ProviderModel("claude-sonnet-5-5", "Claude Sonnet 5.5", 1_000_000)
    private val haiku = ProviderModel("claude-haiku-5-5", "Claude Haiku 5.5", 200_000)

    private fun session() = OpenAiOAuthSession(
        "at_1", "rt_1", Instant.now().plusSeconds(3600), clientId = "oaiapp_issued", hostId = "urn:uuid:host-1", accountEmail = "reader@example.com",
    )

    private val coordinator = AskCoordinator(
        settings = settings,
        platform = CountingPlatform(),
        defaults = defaults,
        scope = scope,
        store = AskIndexStore(directory),
        centre = SignOutCentre(),
        keys = AIKeys(TestTokens(), defaults),
        catalog = { _, _, _ -> listed.await() },
        chatGpt = ChatGptSignIn(browser = OpenAiSignInBrowser { _, _, _ -> browserAnswer.await() }, catalog = { planModels }),
    )

    @After
    fun tearDown() {
        coordinator.close()
        settings.close()
        scope.cancel()
        directory.deleteRecursively()
    }

    private fun show(dark: Boolean = false, eink: Boolean = false, content: @Composable () -> Unit) {
        compose.setContent {
            CompositionLocalProvider(LocalAskMotion provides false) {
                IssaTheme(darkTheme = dark, eink = eink) {
                    Box(Modifier.fillMaxSize().background(Palette.paper)) { content() }
                }
            }
        }
        compose.waitForIdle()
    }

    private fun capture(name: String) {
        compose.waitForIdle()
        compose.mainClock.advanceTimeBy(1_000)
        compose.waitForIdle()
        captureScreenRoboImage("build/askai-shots/$name.png")
    }

    private fun waitFor(tag: String) = compose.waitUntil(5_000) { compose.onAllNodes(hasTestTag(tag), useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty() }

    // The page

    private val firstTime = AskAIPageState(
        switchOn = true,
        defaultPlace = "This phone",
        device = DeviceCardModel(available = true, isDefault = true),
        searchModel = SearchModelRow(EmbeddingModelState.NotInstalled, SIZE),
        noun = "phone",
    )

    private val setUp = AskAIPageState(
        switchOn = true,
        defaultPlace = "OpenAI",
        device = DeviceCardModel(available = true, isDefault = false),
        accounts = listOf(
            AccountRowModel(AccountMethod.CHATGPT, AskAICopy.accountSubChatGpt("GPT-6.1 Terra"), connected = true, isDefault = true),
            AccountRowModel(AccountMethod.OPENAI_KEY, AskAICopy.REPLACES_CHATGPT, connected = false),
            AccountRowModel(AccountMethod.ANTHROPIC_KEY, AskAICopy.accountSubKey("Claude Opus 5.5"), connected = true, isOn = false),
        ),
        searchModel = SearchModelRow(EmbeddingModelState.Ready, SIZE),
        noun = "phone",
    )

    private val noDeviceAI = AskAIPageState(
        switchOn = true,
        defaultPlace = null,
        device = DeviceCardModel(available = false, isDefault = false),
        searchModel = SearchModelRow(EmbeddingModelState.NotInstalled, SIZE),
        noun = "phone",
    )

    private fun page(state: AskAIPageState, name: String, dark: Boolean = false, eink: Boolean = false) {
        show(dark = dark, eink = eink) { AskAISettingsContent(state, AskAIPageActions(), onBack = {}) }
        capture(name)
    }

    @Test fun firstTime() = page(firstTime, "askai-02-first-time-402")

    @Test @Config(qualifiers = "w360dp-h2900dp-xxhdpi")
    fun firstTime360() = page(firstTime, "askai-02-first-time-360")

    @Test @Config(qualifiers = "w440dp-h2700dp-xxhdpi")
    fun firstTime440() = page(firstTime, "askai-02-first-time-440")

    @Test fun firstTimeEInk() = page(firstTime, "askai-02-first-time-eink-402", eink = true)

    @Test fun firstTimeDark() = page(firstTime, "askai-02-first-time-dark-402", dark = true)

    @Test fun setUp() = page(setUp, "askai-03-set-up-402")

    @Test @Config(qualifiers = "w360dp-h2900dp-xxhdpi")
    fun setUp360() = page(setUp, "askai-03-set-up-360")

    @Test @Config(qualifiers = "w440dp-h2700dp-xxhdpi")
    fun setUp440() = page(setUp, "askai-03-set-up-440")

    @Test fun setUpEInk() = page(setUp, "askai-03-set-up-eink-402", eink = true)

    @Test fun setUpDark() = page(setUp, "askai-03-set-up-dark-402", dark = true)

    @Test @Config(qualifiers = "w402dp-h874dp-xxhdpi")
    fun off() = page(AskAIPageState(switchOn = false, noun = "phone"), "askai-04-off-402")

    @Test fun noDeviceAI() = page(noDeviceAI, "askai-05-no-device-ai-402")

    @Test @Config(qualifiers = "w360dp-h2900dp-xxhdpi")
    fun noDeviceAI360() = page(noDeviceAI, "askai-05-no-device-ai-360")

    @Test fun noDeviceAIEInk() = page(noDeviceAI, "askai-05-no-device-ai-eink-402", eink = true)

    /** Gemini Nano still downloading: the phone's card keeps its band and says so under it. */
    @Test fun deviceDownloading() = page(
        firstTime.copy(device = DeviceCardModel(available = true, isDefault = true, note = "Gemini Nano is still downloading its model to this phone. Asking will work once it finishes.")),
        "askai-02b-device-downloading-402",
    )

    /** An account answers, and the phone's model has not been fetched: the card says so, and what would bring it (1.13.0). */
    private val notDownloaded = setUp.copy(device = DeviceCardModel(available = true, isDefault = false, note = AskCopy.notDownloaded("phone")))

    @Test @Config(qualifiers = "w360dp-h2900dp-xxhdpi")
    fun deviceNotDownloaded360() = page(notDownloaded, "askai-02c-device-not-downloaded-360")

    @Test fun deviceNotDownloadedDark() = page(notDownloaded, "askai-02c-device-not-downloaded-dark-402", dark = true)

    // The default picker

    @Test @Config(qualifiers = "w402dp-h874dp-xxhdpi")
    fun defaultPicker() {
        show {
            DefaultPlaceDialog(
                offered = listOf(AskAnswerer.OPENAI, AskAnswerer.DEVICE),
                switchedOff = listOf(ProviderKind.ANTHROPIC),
                current = AskAnswerer.OPENAI,
                title = { AskDefaults.choiceTitle(it, mapOf(AskAnswerer.OPENAI to "GPT-6.1 Terra", AskAnswerer.ANTHROPIC to "Claude Opus 5.5")[it], noun = "phone") },
                onChoose = {},
                onDismiss = {},
                noun = "phone",
            )
        }
        capture("askai-06-default-picker-402")
    }

    @Test @Config(qualifiers = "w402dp-h874dp-xxhdpi")
    fun defaultPickerEInk() {
        show(eink = true) {
            DefaultPlaceDialog(
                offered = listOf(AskAnswerer.OPENAI, AskAnswerer.DEVICE),
                switchedOff = listOf(ProviderKind.ANTHROPIC),
                current = AskAnswerer.OPENAI,
                title = { AskDefaults.choiceTitle(it, noun = "phone") },
                onChoose = {},
                onDismiss = {},
                noun = "phone",
            )
        }
        capture("askai-06-default-picker-eink-402")
    }

    // Adding an account

    @Test @Config(qualifiers = "w402dp-h874dp-xxhdpi")
    fun addAccount() {
        show { AddAIAccountSheet(onDismiss = {}, onChatGpt = {}, onKey = {}) }
        capture("askai-08-add-account-402")
    }

    @Test @Config(qualifiers = "w402dp-h874dp-xxhdpi")
    fun addAccountEInk() {
        show(eink = true) { AddAIAccountSheet(onDismiss = {}, onChatGpt = {}, onKey = {}) }
        capture("askai-08-add-account-eink-402")
    }

    private fun chatGpt(eink: Boolean = false) = show(eink = eink) { ChatGPTConnect(coordinator, onBack = {}, onUseKey = {}, onDone = {}) }

    @Test @Config(qualifiers = "w402dp-h1200dp-xxhdpi")
    fun chatGptConsent() {
        chatGpt()
        capture("askai-09-chatgpt-402")
    }

    @Test @Config(qualifiers = "w360dp-h1300dp-xxhdpi")
    fun chatGptConsent360() {
        chatGpt()
        capture("askai-09-chatgpt-360")
    }

    @Test @Config(qualifiers = "w402dp-h1200dp-xxhdpi")
    fun chatGptConsentEInk() {
        chatGpt(eink = true)
        capture("askai-09-chatgpt-eink-402")
    }

    @Test @Config(qualifiers = "w402dp-h1200dp-xxhdpi")
    fun chatGptSigningIn() {
        chatGpt()
        compose.onNodeWithTag("aiKey.signInWithChatGPT").performClick()
        waitFor("aiKey.signingIn")
        capture("askai-10-chatgpt-signing-in-402")
    }

    // The model pages are drawn at a phone's own height: what they show is
    // the bar at the foot of the screen, with the list scrolling above it.

    @Test @Config(qualifiers = "w402dp-h874dp-xxhdpi")
    fun chatGptModel() {
        chatGpt()
        compose.onNodeWithTag("aiKey.signInWithChatGPT").performClick()
        browserAnswer.complete(session())
        waitFor("aiKey.model.gpt-6.1-terra")
        capture("askai-11-chatgpt-model-402")
    }

    private fun key(kind: ProviderKind, eink: Boolean = false) = show(eink = eink) { ProviderKeyEntry(kind, coordinator, onBack = {}, onDone = {}) }

    @Test @Config(qualifiers = "w402dp-h1200dp-xxhdpi")
    fun openAiKey() {
        key(ProviderKind.OPENAI)
        capture("askai-13-key-enter-402")
    }

    private fun keyModel(kind: ProviderKind, models: List<ProviderModel>, eink: Boolean = false, fontScale: Float = 1f) {
        show(eink = eink) {
            val density = LocalDensity.current
            CompositionLocalProvider(LocalDensity provides Density(density.density, fontScale)) {
                ProviderKeyEntry(kind, coordinator, onBack = {}, onDone = {})
            }
        }
        // At twice the text size the key's own page is longer than a small
        // screen, and with the band's third label the field begins below it.
        compose.onNodeWithTag("screen.aiKey").performScrollToNode(hasTestTag("aiKey.field"))
        compose.onNodeWithTag("aiKey.field").performTextInput("sk-proj-test-1")
        compose.onNodeWithTag("screen.aiKey").performScrollToNode(hasTestTag("aiKey.check"))
        compose.onNodeWithTag("aiKey.check").performClick()
        listed.complete(models)
        waitFor("aiKey.agree")
    }

    /** The tested models, "Other models" folded under them, and the bar: the iPhone sweep's `askModel`. */
    @Test @Config(qualifiers = "w402dp-h874dp-xxhdpi")
    fun openAiKeyModel() {
        keyModel(ProviderKind.OPENAI, keyModels)
        capture("askai-14-key-model-402")
    }

    @Test @Config(qualifiers = "w360dp-h640dp-xxhdpi")
    fun openAiKeyModel360() {
        keyModel(ProviderKind.OPENAI, keyModels)
        capture("askai-14-key-model-360")
    }

    @Test @Config(qualifiers = "w402dp-h874dp-xxhdpi")
    fun openAiKeyModelEInk() {
        keyModel(ProviderKind.OPENAI, keyModels, eink = true)
        capture("askai-14-key-model-eink-402")
    }

    /** At twice the text size on a small phone the bar stops at half the page, and opens on the sentence over its button. */
    @Test @Config(qualifiers = "w360dp-h640dp-xxhdpi")
    fun openAiKeyModelLargeText() {
        keyModel(ProviderKind.OPENAI, keyModels, fontScale = 2f)
        capture("askai-14-key-model-large-text-360")
    }

    /** "Other models" unfolded, with the choice inside it: the iPhone sweep's `askModelOthers`. */
    @Test @Config(qualifiers = "w402dp-h874dp-xxhdpi")
    fun openAiKeyModelOthers() {
        keyModel(ProviderKind.OPENAI, keyModels)
        compose.onNodeWithTag("aiKey.model.others").performClick()
        compose.onNodeWithTag("screen.aiKey").performScrollToNode(hasTestTag("aiKey.model.gpt-4.1-mini"))
        compose.onNodeWithTag("aiKey.model.gpt-4.1-mini").performClick()
        capture("askai-14b-key-model-others-402")
    }

    /** Folded again over the reader's choice, the row names it. */
    @Test @Config(qualifiers = "w402dp-h874dp-xxhdpi")
    fun openAiKeyModelOthersFolded() {
        keyModel(ProviderKind.OPENAI, keyModels)
        compose.onNodeWithTag("aiKey.model.others").performClick()
        compose.onNodeWithTag("screen.aiKey").performScrollToNode(hasTestTag("aiKey.model.gpt-4.1-mini"))
        compose.onNodeWithTag("aiKey.model.gpt-4.1-mini").performClick()
        compose.onNodeWithTag("aiKey.model.others").performClick()
        capture("askai-14c-key-model-others-folded-402")
    }

    @Test @Config(qualifiers = "w402dp-h1300dp-xxhdpi")
    fun anthropicKey() {
        key(ProviderKind.ANTHROPIC)
        capture("askai-16-key-anthropic-402")
    }

    @Test @Config(qualifiers = "w360dp-h1400dp-xxhdpi")
    fun anthropicKey360() {
        key(ProviderKind.ANTHROPIC)
        capture("askai-16-key-anthropic-360")
    }

    @Test @Config(qualifiers = "w402dp-h1300dp-xxhdpi")
    fun anthropicKeyEInk() {
        key(ProviderKind.ANTHROPIC, eink = true)
        capture("askai-16-key-anthropic-eink-402")
    }

    @Test @Config(qualifiers = "w402dp-h1300dp-xxhdpi")
    fun anthropicKeyRefused() {
        key(ProviderKind.ANTHROPIC)
        compose.onNodeWithTag("aiKey.field").performTextInput("sk-ant-api03-wrong-7Qx")
        compose.onNodeWithTag("aiKey.check").performClick()
        listed.completeExceptionally(ProviderCatalog.Failure.KeyRefused)
        waitFor("aiKey.problem")
        capture("askai-17-key-refused-402")
    }

    @Test @Config(qualifiers = "w402dp-h874dp-xxhdpi")
    fun anthropicKeyModel() {
        keyModel(ProviderKind.ANTHROPIC, listOf(opus, sonnet, haiku))
        capture("askai-18-key-model-anthropic-402")
    }

    // Managing an account

    @Test @Config(qualifiers = "w402dp-h1300dp-xxhdpi")
    fun manageChatGpt() {
        coordinator.registerSignIn(ProviderKind.OPENAI, session(), terra, makeDefault = true)
        show { ProviderManagePage(ProviderKind.OPENAI, coordinator, onBack = {}, onChangeModel = {}, onKey = {}) }
        capture("askai-20-manage-chatgpt-402")
    }

    @Test @Config(qualifiers = "w402dp-h874dp-xxhdpi")
    fun signOut() {
        coordinator.registerSignIn(ProviderKind.OPENAI, session(), terra)
        show { ProviderManagePage(ProviderKind.OPENAI, coordinator, onBack = {}, onChangeModel = {}, onKey = {}) }
        compose.onNodeWithTag("aiKey.remove").performClick()
        capture("askai-21-sign-out-402")
    }

    @Test @Config(qualifiers = "w402dp-h1300dp-xxhdpi")
    fun manageKey() {
        coordinator.registerKey(ProviderKind.ANTHROPIC, "sk-ant-api03-test-7Qx", opus)
        coordinator.setProvider(ProviderKind.ANTHROPIC, on = false)
        show { ProviderManagePage(ProviderKind.ANTHROPIC, coordinator, onBack = {}, onChangeModel = {}, onKey = {}) }
        compose.waitUntil(5_000) { compose.onAllNodes(androidx.compose.ui.test.hasText("sk-ant-…7Qx"), useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty() }
        capture("askai-22-manage-key-402")
    }

    @Test @Config(qualifiers = "w402dp-h1300dp-xxhdpi")
    fun manageKeyEInk() {
        coordinator.registerKey(ProviderKind.ANTHROPIC, "sk-ant-api03-test-7Qx", opus)
        show(eink = true) { ProviderManagePage(ProviderKind.ANTHROPIC, coordinator, onBack = {}, onChangeModel = {}, onKey = {}) }
        capture("askai-22-manage-key-eink-402")
    }

    /** Manage › Model, with "Use This Model" in the bar: the iPhone sweep's `askManageModel`. */
    private fun showManageModel(eink: Boolean = false) {
        coordinator.registerKey(ProviderKind.OPENAI, "sk-proj-test-1", astra)
        show(eink = eink) { ChangeProviderModelScreen(ProviderKind.OPENAI, coordinator, onBack = {}) }
        listed.complete(keyModels)
        waitFor("aiKey.useModel")
    }

    @Test @Config(qualifiers = "w402dp-h874dp-xxhdpi")
    fun manageModel() {
        showManageModel()
        capture("askai-22b-manage-model-402")
    }

    @Test @Config(qualifiers = "w402dp-h874dp-xxhdpi")
    fun manageModelEInk() {
        showManageModel(eink = true)
        capture("askai-22b-manage-model-eink-402")
    }

    /** With another model picked, the button can be pressed. */
    @Test @Config(qualifiers = "w402dp-h874dp-xxhdpi")
    fun manageModelChanged() {
        showManageModel()
        compose.onNodeWithTag("aiKey.model.gpt-6-luna").performClick()
        capture("askai-22c-manage-model-changed-402")
    }

    // The search model

    @Test @Config(qualifiers = "w402dp-h1200dp-xxhdpi")
    fun searchHowItWorks() {
        show { SearchModelPageContent(SIZE, SearchModelRow(EmbeddingModelState.NotInstalled, SIZE), SearchModelActions(), onBack = {}, noun = "phone") }
        capture("askai-23-search-how-it-works-402")
    }

    private fun searchStates(name: String, eink: Boolean = false) {
        show(eink = eink) {
            val flow = rememberSearchModelFlow(SearchModelActions())
            Column(Modifier.fillMaxWidth().padding(16.dp), verticalArrangement = Arrangement.spacedBy(20.dp)) {
                SearchModelCard(SearchModelRow(EmbeddingModelState.Downloading(0.42), SIZE), flow, onHowItWorks = {}, noun = "phone")
                SearchModelCard(SearchModelRow(EmbeddingModelState.Ready, SIZE), flow, onHowItWorks = {}, preparing = true, noun = "phone")
                SearchModelCard(SearchModelRow(EmbeddingModelState.Ready, SIZE), flow, onHowItWorks = {}, noun = "phone")
                SearchModelCard(SearchModelRow(EmbeddingModelState.Failed(SearchModelCopy.OFFLINE), SIZE), flow, onHowItWorks = {}, noun = "phone")
            }
        }
        capture(name)
    }

    @Test @Config(qualifiers = "w402dp-h1300dp-xxhdpi")
    fun searchStates() = searchStates("askai-24-search-states-402")

    @Test @Config(qualifiers = "w360dp-h1400dp-xxhdpi")
    fun searchStates360() = searchStates("askai-24-search-states-360")

    @Test @Config(qualifiers = "w402dp-h1300dp-xxhdpi")
    fun searchStatesEInk() = searchStates("askai-24-search-states-eink-402", eink = true)

    @Test
    fun searchRemove() {
        show { AskAISettingsContent(setUp, AskAIPageActions(), onBack = {}) }
        compose.onNodeWithTag("settings.ask.searchModel.remove").performClick()
        capture("askai-25-search-remove-402")
    }

    @Test
    fun searchMobileData() {
        show { AskAISettingsContent(firstTime, AskAIPageActions(searchModel = SearchModelActions(needsMobileDataConsent = { true })), onBack = {}) }
        compose.onNodeWithTag("settings.ask.searchModel.download").performClick()
        capture("askai-25b-search-mobile-data-402")
    }

    // The Ask sheet's place menu (27)

    @Test @Config(qualifiers = "w402dp-h874dp-xxhdpi")
    fun placeMenu() {
        show {
            AskSheetContent(
                notice = null,
                isReady = true,
                job = null,
                chips = AskSuggestions.chips(listOf("Alice", "White Rabbit")),
                question = "Who is the White Rabbit?",
                onQuestionChange = {},
                isStillOpening = false,
                actions = AskSheetActions(),
                focusesField = false,
                answererChoice = AskAnswererChoice(
                    choices = listOf(AskAnswerer.OPENAI, AskAnswerer.DEVICE),
                    chosen = AskAnswerer.OPENAI,
                    default = AskAnswerer.OPENAI,
                    title = { AskDefaults.choiceTitle(it, if (it == AskAnswerer.OPENAI) "GPT-6.1 Terra" else null, noun = "phone") },
                    band = AskDisclosure.caption(AskAnswerer.OPENAI, chatGptPlan = true, noun = "phone"),
                    onChoose = {},
                    noun = "phone",
                ),
            )
        }
        compose.onNodeWithTag("ask.answerer").performClick()
        capture("sheet-11-place-menu-402")
    }

    private companion object {
        const val SIZE = "164.6 MB"
    }
}
