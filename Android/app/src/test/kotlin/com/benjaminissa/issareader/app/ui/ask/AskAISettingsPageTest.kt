package com.benjaminissa.issareader.app.ui.ask

import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assert
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertIsOff
import androidx.compose.ui.test.assertIsOn
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isToggleable
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performScrollToNode
import com.benjaminissa.issareader.app.TestTokens
import com.benjaminissa.issareader.app.ask.AIKeys
import com.benjaminissa.issareader.app.ask.AskAICopy
import com.benjaminissa.issareader.app.ask.AskCopy
import com.benjaminissa.issareader.app.ask.AskCoordinator
import com.benjaminissa.issareader.app.ask.AskHarness
import com.benjaminissa.issareader.app.ask.ChatGptSignIn
import com.benjaminissa.issareader.app.ask.OpenAiSignInBrowser
import com.benjaminissa.issareader.app.ask.CountingPlatform
import com.benjaminissa.issareader.app.ask.NoKeys
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.app.model.SignOutCentre
import com.benjaminissa.issareader.app.ui.settings.SettingsRoutes
import com.benjaminissa.issareader.ask.AskAnswerer
import com.benjaminissa.issareader.ask.AskAvailability
import com.benjaminissa.issareader.ask.AskIndexStore
import com.benjaminissa.issareader.ask.ProviderKind
import com.benjaminissa.issareader.ask.ProviderModel
import com.benjaminissa.issareader.ask.android.MlKitStartup
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import com.benjaminissa.issareader.ui.IssaTheme
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.cancel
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

/**
 * Ask AI's page, drawn: opening it with Ask off asks Gemini Nano nothing, the
 * switch is where it is first asked, several places can be on at once and
 * one is the default, and each account's row is two controls.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w402dp-h2600dp-xxhdpi")
class AskAISettingsPageTest {
    @get:Rule val compose = createComposeRule()

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
    private val directory = AskHarness.temporaryDirectory()
    private val defaults = InMemoryKeyValueStore()
    private val settings = PlaybackSettings(defaults, SignOutCentre())
    private val navigated = mutableListOf<String>()

    private fun coordinator(platform: CountingPlatform, keys: AIKeys = AIKeys(NoKeys, defaults), chatGpt: ChatGptSignIn = ChatGptSignIn()) = AskCoordinator(
        settings = settings,
        platform = platform,
        defaults = defaults,
        scope = scope,
        store = AskIndexStore(directory),
        centre = SignOutCentre(),
        keys = keys,
        chatGpt = chatGpt,
    )

    /** Keys registered in this test's own preferences, over an in-memory store. */
    private fun keysWith(vararg kinds: ProviderKind): AIKeys = AIKeys(TestTokens(), defaults).also { keys ->
        for (kind in kinds) {
            keys.register(kind, "sk-test-1", ProviderModel(id = "m-${kind.rawValue}", displayName = "Model ${kind.displayName}", contextSize = 200_000))
        }
    }

    private fun show(coordinator: AskCoordinator, eink: Boolean = false) {
        compose.setContent {
            IssaTheme(darkTheme = false, eink = eink) { AskAISettingsPage(coordinator, onBack = {}, onNavigate = { navigated += it }) }
        }
        compose.waitForIdle()
    }

    private val masterSwitch get() = compose.onNode(isToggleable() and hasAnyAncestor(hasTestTag("settings.ask.toggle")))

    private fun exists(tag: String): Boolean = compose.onAllNodes(hasTestTag(tag), useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty()

    @After
    fun tearDown() {
        scope.cancel()
        settings.close()
        directory.deleteRecursively()
    }

    @Test
    fun `opening Ask AI with Ask off asks Gemini Nano nothing, and shows only the switch`() {
        val platform = CountingPlatform()
        show(coordinator(platform))

        masterSwitch.assertIsOff()
        compose.onNodeWithText(AskAICopy.MASTER_TITLE).assertExists()
        compose.onNodeWithText(AskAICopy.MASTER_OFF_NOTE).assertExists()
        assertFalse("nothing set up while it is off", exists("settings.ask.card.accounts"))
        assertFalse(exists("settings.ask.defaultAnswerer"))
        assertEquals(0, platform.calls)
        assertFalse(MlKitStartup.isStarted)
    }

    @Test
    fun `the switch is where the phone is first asked, and on, the page is whole`() {
        val platform = CountingPlatform(availability = AskAvailability.AVAILABLE)
        show(coordinator(platform))

        compose.onNodeWithTag("settings.ask.toggle").performClick()
        compose.waitUntil(5_000) { platform.availabilityCalls == 1 }
        compose.waitForIdle()

        masterSwitch.assertIsOn()
        assertTrue(settings.askEnabled)
        assertEquals("only the availability is read; the model waits for a question", 0, platform.modelCalls)
        compose.onNodeWithText(AskAICopy.SPOILERS).assertExists()
        // First time: this phone is the default, and nothing is connected.
        compose.onNode(hasTestTag("settings.ask.defaultAnswerer") and hasText("This phone", substring = true)).assertExists()
        compose.onNodeWithText(AskAICopy.bandDevice()).assertExists()
        compose.onNodeWithText(AskAICopy.governedGoogle.text).assertExists()
        compose.onNodeWithText(AskAICopy.BAND_ACCOUNTS).assertExists()
        compose.onNodeWithText(AskAICopy.governedAccounts.text).assertExists()
        // The four ways in, each its own row, with what it costs.
        for (method in AccountMethod.entries) {
            compose.onNode(hasTestTag("settings.ask.add.${method.tag}") and hasText(method.title, substring = true)).assertExists()
            compose.onNode(hasTestTag("settings.ask.add.${method.tag}") and hasText(method.subtitle, substring = true)).assertExists()
        }
    }

    @Test
    fun `a phone that cannot answer turns the switch back off, and offers an account as the way on`() {
        val platform = CountingPlatform(availability = AskAvailability.UNSUPPORTED_DEVICE)
        show(coordinator(platform))

        compose.onNodeWithTag("settings.ask.toggle").performClick()
        compose.waitUntil(5_000) { platform.availabilityCalls == 1 }
        compose.waitForIdle()

        masterSwitch.assertIsOff()
        assertFalse(settings.askEnabled)
        compose.onNodeWithText(AskAICopy.defaultNoteNone()).assertExists()
        compose.onNodeWithText(AskAICopy.deviceUnavailableBand()).assertExists()
        compose.onNodeWithText(AskAICopy.DEVICE_UNAVAILABLE_FACT).assertExists()
        assertTrue(exists("settings.ask.add.chatgpt"))
        assertTrue(exists("settings.ask.add.openaiKey"))
        assertTrue(exists("settings.ask.add.anthropicKey"))
    }

    @Test
    fun `without the system AI service the switch is disabled and nothing is asked, but an account can be added`() {
        val platform = CountingPlatform().also { it.hasSystemService = false }
        show(coordinator(platform))

        masterSwitch.assertIsOff().assertIsNotEnabled()
        compose.onNodeWithTag("settings.ask.toggle").performClick()
        compose.waitForIdle()
        assertFalse(settings.askEnabled)
        assertEquals(0, platform.calls)
        assertFalse(MlKitStartup.isStarted)

        // Anthropic's Add goes straight to its key, which is the only way in.
        compose.onNodeWithTag("settings.ask.add.anthropicKey").performClick()
        assertEquals(listOf(SettingsRoutes.askAiKey(ProviderKind.ANTHROPIC)), navigated)
    }

    @Test
    fun `with the system AI service the switch is enabled`() {
        show(coordinator(CountingPlatform()))
        masterSwitch.assertIsEnabled()
    }

    @Test
    fun `with keys, the default is one of every place that is on, chosen in the picker`() {
        settings.askEnabled = true
        val coordinator = coordinator(CountingPlatform(), keysWith(ProviderKind.ANTHROPIC, ProviderKind.OPENAI))
        show(coordinator)

        compose.onNodeWithTag("settings.ask.defaultAnswerer").performClick()
        compose.waitForIdle()
        // The default first, then the rest in their order: the phone, OpenAI, Anthropic.
        compose.onNodeWithTag("settings.ask.defaultPicker").assertExists()
        compose.onNodeWithText(AskAICopy.pickerChipDevice()).assertExists()
        compose.onNodeWithText(AskAICopy.pickerChipProvider(ProviderKind.OPENAI)).assertExists()
        compose.onNodeWithText(AskAICopy.pickerChipProvider(ProviderKind.ANTHROPIC)).assertExists()

        // The last of three, by identity.
        compose.onNodeWithTag("settings.ask.defaultPicker.anthropic").performClick()
        compose.onNodeWithTag("settings.ask.defaultPicker.ok", useUnmergedTree = true).performClick()
        compose.waitForIdle()
        assertEquals("anthropic", settings.askDefaultAnswerer)
        compose.onNode(hasTestTag("settings.ask.defaultAnswerer") and hasText("Anthropic", substring = true)).assertExists()
        // Its row says so, and OpenAI's does not.
        compose.onNode(hasTestTag("ask.badge.default") and hasAnyAncestor(hasTestTag("settings.ask.account.anthropic")), useUnmergedTree = true).assertExists()
        compose.onNode(hasTestTag("ask.badge.default") and hasAnyAncestor(hasTestTag("settings.ask.account.openai")), useUnmergedTree = true).assertDoesNotExist()
    }

    /** 1.10.0: which places take follow-up questions, on the cards and in the picker. */
    @Test
    fun `each place says whether it takes follow-ups, on its card and in the picker`() {
        settings.askEnabled = true
        show(coordinator(CountingPlatform(), keysWith(ProviderKind.ANTHROPIC, ProviderKind.OPENAI)))

        compose.onNode(
            hasText(AskAICopy.FACT_ONE_QUESTION) and hasAnyAncestor(hasTestTag("settings.ask.card.device")),
            useUnmergedTree = true,
        ).assertExists()
        compose.onNode(
            hasText(AskAICopy.FACT_FOLLOW_UPS) and hasAnyAncestor(hasTestTag("settings.ask.card.accounts")),
            useUnmergedTree = true,
        ).assertExists()

        compose.onNodeWithTag("settings.ask.defaultAnswerer").performClick()
        compose.waitForIdle()
        // The phone first, the last of three by identity.
        val expected = mapOf(
            "device" to AskAICopy.FACT_ONE_QUESTION,
            "openai" to AskAICopy.FACT_FOLLOW_UPS,
            "anthropic" to AskAICopy.FACT_FOLLOW_UPS,
        )
        for ((place, line) in expected) {
            compose.onNode(hasTestTag("settings.ask.defaultPicker.$place.followUps") and hasText(line), useUnmergedTree = true).assertExists()
        }
    }

    /**
     * 1.12.1: what each place is sent is said under it in the picker, in the
     * words the accounts' card says it in, and the section under the cards
     * is gone. The rows are read by their tags: the middle and the last of
     * three, and the phone's, each by identity, so a line drawn only under
     * the first row, or the phone's line under every row, fails.
     */
    @Test
    fun `the picker says what each place is sent, and the accounts' card says it in the same words`() {
        settings.askEnabled = true
        show(coordinator(CountingPlatform(), keysWith(ProviderKind.ANTHROPIC, ProviderKind.OPENAI)))
        assertFalse("the section under the cards is gone", exists("settings.ask.sent.header"))
        compose.onNode(
            hasTestTag("ask.band.sentence") and hasText(AskAICopy.SENT_SENDING) and hasAnyAncestor(hasTestTag("settings.ask.card.accounts")),
            useUnmergedTree = true,
        ).assertExists()
        // The phone's card keeps its band, and no line of its own.
        assertFalse(
            compose.onAllNodes(hasTestTag("ask.band.sentence") and hasAnyAncestor(hasTestTag("settings.ask.card.device")), useUnmergedTree = true)
                .fetchSemanticsNodes().isNotEmpty(),
        )

        compose.onNodeWithTag("settings.ask.defaultAnswerer").performClick()
        compose.waitForIdle()
        // The phone first, then OpenAI in the middle and Anthropic last.
        val expected = mapOf(
            "device" to "The answer is made on this phone.",
            "openai" to "Your questions and the book up to this point.",
            "anthropic" to "Your questions and the book up to this point.",
        )
        val tops = expected.map { (place, line) ->
            val node = compose.onNode(hasTestTag("settings.ask.defaultPicker.$place.sent"), useUnmergedTree = true)
            node.assertExists()
            node.assert(hasText(line))
            // Inside its own row, under its title.
            compose.onNode(
                hasTestTag("settings.ask.defaultPicker.$place.sent") and hasAnyAncestor(hasTestTag("settings.ask.defaultPicker.$place")),
                useUnmergedTree = true,
            ).assertExists()
            node.fetchSemanticsNode().boundsInRoot.top
        }
        assertEquals("each row's line under the row before's", tops.sorted(), tops)
        assertEquals(AskAICopy.sent(AskAnswerer.DEVICE, "phone"), expected.getValue("device"))
    }

    /**
     * 1.12.1: "Ask across a series", under "Skip intros and previews", on
     * until turned off, with the note that says what it brings and that a
     * series question sends the earlier books. Off, it tells the app model,
     * which removes every hidden copy; on again, it says nothing.
     */
    @Test
    fun `Ask across a series is on until turned off, says what it sends, and turning it off removes the hidden copies`() {
        val coordinator = coordinator(CountingPlatform())
        var turnedOff = 0
        coordinator.seriesEbooks.onSeriesTurnedOff = { turnedOff += 1 }
        show(coordinator)
        assertFalse("not offered with Ask off", exists("settings.ask.series"))

        settings.askEnabled = true
        compose.waitForIdle()
        compose.onNodeWithTag("screen.askAI").performScrollToNode(hasTestTag("settings.ask.series"))
        compose.waitForIdle()
        compose.onNodeWithText(AskAICopy.SERIES_TITLE).assertExists()
        compose.onNodeWithText(AskAICopy.SERIES_NOTE).assertExists()
        // Below the switch it follows, in the same Book extras.
        val skip = compose.onNodeWithTag("settings.ask.skipParatext").fetchSemanticsNode().boundsInRoot
        val series = compose.onNodeWithTag("settings.ask.series").fetchSemanticsNode().boundsInRoot
        assertTrue(series.top >= skip.bottom)
        val toggle = compose.onNode(isToggleable() and hasAnyAncestor(hasTestTag("settings.ask.series")))
        toggle.assertIsOn()
        assertTrue(coordinator.askSeries)
        assertTrue(coordinator.seriesEbooks.seriesOn)

        compose.onNodeWithTag("settings.ask.series").performClick()
        compose.waitForIdle()
        toggle.assertIsOff()
        assertFalse(settings.askSeries)
        assertFalse(coordinator.seriesEbooks.seriesOn)
        assertEquals("off removes every hidden copy", 1, turnedOff)

        compose.onNodeWithTag("settings.ask.series").performClick()
        compose.waitForIdle()
        toggle.assertIsOn()
        assertTrue(settings.askSeries)
        assertEquals("on again removes nothing", 1, turnedOff)
        // Kept.
        assertTrue(PlaybackSettings(defaults, SignOutCentre()).let { reloaded -> reloaded.askSeries.also { reloaded.close() } })
        assertEquals("issa.ask.series", PlaybackSettings.ASK_SERIES_KEY)
    }

    /** PR #21's "Book extras": with Ask on, one switch, on until turned off (1.11.0), in force at once. */
    @Test
    fun `Book extras skips intros and previews until turned off, and is offered only with Ask on`() {
        val coordinator = coordinator(CountingPlatform())
        show(coordinator)
        assertFalse("not offered with Ask off", exists("settings.ask.skipParatext"))

        settings.askEnabled = true
        compose.waitForIdle()
        // Below the places, so scrolled to.
        compose.onNodeWithTag("screen.askAI").performScrollToNode(hasTestTag("settings.ask.skipParatext"))
        compose.waitForIdle()
        compose.onNodeWithText(AskAICopy.SKIP_PARATEXT_HEADER).assertExists()
        compose.onNodeWithText(AskAICopy.SKIP_PARATEXT_NOTE).assertExists()
        val toggle = compose.onNode(isToggleable() and hasAnyAncestor(hasTestTag("settings.ask.skipParatext")))
        toggle.assertIsOn()
        assertTrue(coordinator.store.isParatextFilteringEnabled)

        compose.onNodeWithTag("settings.ask.skipParatext").performClick()
        compose.waitForIdle()
        toggle.assertIsOff()
        assertFalse(settings.askSkipParatext)
        assertFalse(coordinator.store.isParatextFilteringEnabled)

        compose.onNodeWithTag("settings.ask.skipParatext").performClick()
        compose.waitForIdle()
        toggle.assertIsOn()
        assertTrue(settings.askSkipParatext)
        assertTrue(coordinator.store.isParatextFilteringEnabled)
    }

    @Test
    fun `Cancel in the picker keeps the default where it was`() {
        settings.askEnabled = true
        show(coordinator(CountingPlatform(), keysWith(ProviderKind.OPENAI)))

        compose.onNodeWithTag("settings.ask.defaultAnswerer").performClick()
        compose.onNodeWithTag("settings.ask.defaultPicker.openai").performClick()
        compose.onNodeWithText(AskAICopy.CANCEL).performClick()
        compose.waitForIdle()
        assertNull(settings.askDefaultAnswerer)
    }

    @Test
    fun `each account's switch is its own, and turning off the default falls back`() {
        settings.askEnabled = true
        val coordinator = coordinator(CountingPlatform(), keysWith(ProviderKind.OPENAI, ProviderKind.ANTHROPIC))
        coordinator.setDefaultAnswerer(com.benjaminissa.issareader.ask.AskAnswerer.ANTHROPIC)
        show(coordinator)

        // The second row's switch, found by what TalkBack says of it.
        val anthropicSwitch = compose.onNode(hasContentDescription(AskAICopy.accountSwitch(ProviderKind.ANTHROPIC)) and isToggleable())
        anthropicSwitch.assertIsOn()
        anthropicSwitch.performClick()
        compose.waitForIdle()

        assertEquals(listOf("anthropic"), settings.askProvidersOff)
        assertTrue("the other is untouched", coordinator.isProviderOn(ProviderKind.OPENAI))
        compose.onNode(hasTestTag("settings.ask.defaultAnswerer") and hasText("This phone", substring = true)).assertExists()

        // The picker lists it as off, and it cannot be chosen.
        compose.onNodeWithTag("settings.ask.defaultAnswerer").performClick()
        compose.onNodeWithText(AskAICopy.PICKER_OFF_SUB).assertExists()
        compose.onNodeWithTag("settings.ask.defaultPicker.anthropic").assertIsNotEnabled()
    }

    @Test
    fun `an account row is two controls, the name opening Manage and the switch only switching`() {
        settings.askEnabled = true
        show(coordinator(CountingPlatform(), keysWith(ProviderKind.OPENAI, ProviderKind.ANTHROPIC)))

        compose.onNodeWithTag("settings.ask.account.anthropic.manage").performClick()
        assertEquals(listOf(SettingsRoutes.askAiManage(ProviderKind.ANTHROPIC)), navigated)
        assertTrue("the switch did not move", settings.askProvidersOff.isEmpty())

        val manage = compose.onNodeWithTag("settings.ask.account.anthropic.manage").fetchSemanticsNode()
        assertFalse("the name is not the switch", manage.config.contains(SemanticsProperties.ToggleableState))
    }

    @Test
    fun `each way in is its own row, and its Add opens its own page, never the choice again`() {
        settings.askEnabled = true
        show(coordinator(CountingPlatform()))

        // The last, a middle one and the first, by where each leads.
        compose.onNodeWithTag("settings.ask.add.openAICompatible").performClick()
        compose.waitForIdle()
        compose.onNodeWithTag("settings.ask.add.anthropicKey").performClick()
        compose.waitForIdle()
        compose.onNodeWithTag("settings.ask.add.openaiKey").performClick()
        compose.waitForIdle()
        compose.onNodeWithTag("settings.ask.add.chatgpt").performClick()
        compose.waitForIdle()
        assertEquals(
            listOf(
                SettingsRoutes.ASK_AI_SERVER,
                SettingsRoutes.askAiKey(ProviderKind.ANTHROPIC),
                SettingsRoutes.askAiKey(ProviderKind.OPENAI),
                SettingsRoutes.ASK_AI_CHATGPT,
            ),
            navigated,
        )
        // None of them asked which way again (1.9.0 (73) did, from OpenAI's
        // Add, and listed Anthropic's key there).
        assertFalse(exists("screen.addAccount"))
        compose.onNodeWithText(AskAICopy.ADD_TITLE).assertDoesNotExist()
    }

    @Test
    fun `the add sheet, left for None yet, leads each of its four ways to its own page`() {
        val chosen = mutableListOf<String>()
        compose.setContent {
            IssaTheme(darkTheme = false) {
                com.benjaminissa.issareader.app.ui.settings.AddAIAccountContent(
                    onDismiss = { chosen += "dismiss" },
                    onChatGpt = { chosen += "chatgpt" },
                    onKey = { chosen += it.rawValue },
                    onServer = { chosen += "server" },
                )
            }
        }
        // The last, a middle one and the first, by identity.
        compose.onNodeWithTag("addAccount.openAICompatible").performScrollTo().performClick()
        compose.onNodeWithTag("addAccount.anthropicKey").performScrollTo().performClick()
        compose.onNodeWithTag("addAccount.openaiKey").performScrollTo().performClick()
        compose.onNodeWithTag("addAccount.chatgpt").performScrollTo().performClick()
        assertEquals(listOf("server", "anthropic", "openai", "chatgpt"), chosen)
    }

    @Test
    fun `a connected server is its row, named by its address and model, and opens its own Manage`() {
        settings.askEnabled = true
        val keys = AIKeys(TestTokens(), defaults)
        assertTrue(
            keys.registerOpenAiCompatible(
                "http://192.168.1.20:11434/v1/".toHttpUrl(), key = null,
                model = ProviderModel(id = "qwen3:32b", displayName = "qwen3:32b", contextSize = 32_768),
            ),
        )
        show(coordinator(CountingPlatform(), keys))

        assertFalse("the connected server is not offered again", exists("settings.ask.add.openAICompatible"))
        compose.onNode(hasTestTag("settings.ask.account.openai-compatible.manage") and hasText("192.168.1.20:11434 · qwen3:32b", substring = true))
            .assertExists()
        compose.onNodeWithTag("settings.ask.account.openai-compatible.manage").performClick()
        assertEquals(listOf(SettingsRoutes.askAiManage(ProviderKind.OPENAI_COMPATIBLE)), navigated)
        // Its switch is named in lower case, inside the sentence.
        compose.onNode(hasContentDescription("Use your AI server in Ask AI")).assertExists()
    }

    @Test
    fun `with an OpenAI key connected, ChatGPT stays offered, saying it replaces the key`() {
        settings.askEnabled = true
        val coordinator = coordinator(CountingPlatform(), keysWith(ProviderKind.OPENAI))
        coordinator.setDefaultAnswerer(com.benjaminissa.issareader.ask.AskAnswerer.OPENAI)
        show(coordinator)

        assertTrue("the key is the account", exists("settings.ask.account.openai.manage"))
        assertFalse("the connected key is offered again", exists("settings.ask.add.openaiKey"))
        compose.onNode(hasTestTag("settings.ask.add.chatgpt") and hasText(AskAICopy.REPLACES_KEY, substring = true)).assertExists()
        assertTrue(exists("settings.ask.add.anthropicKey"))
        // The default's badge is on the account's row, not on ChatGPT's Add.
        compose.onNode(hasTestTag("ask.badge.default") and hasAnyAncestor(hasTestTag("settings.ask.account.openai")), useUnmergedTree = true)
            .assertExists()
        compose.onNode(hasTestTag("ask.badge.default") and hasAnyAncestor(hasTestTag("settings.ask.add.chatgpt")), useUnmergedTree = true)
            .assertDoesNotExist()

        compose.onNodeWithTag("settings.ask.add.chatgpt").performClick()
        compose.waitForIdle()
        assertEquals(listOf(SettingsRoutes.ASK_AI_CHATGPT), navigated)
        assertFalse(exists("screen.addAccount"))
    }

    @Test
    fun `a ChatGPT sign-in no screen is showing is taken up as the page opens`() {
        settings.askEnabled = true
        val coordinator = coordinator(
            CountingPlatform(),
            chatGpt = ChatGptSignIn(browser = OpenAiSignInBrowser { _, _, _ -> awaitCancellation() }, catalog = { emptyList() }),
        )
        // As after the activity was rebuilt with the browser in front: the
        // sign-in is under way, and the screen that showed it has gone.
        coordinator.startChatGptSignIn()
        show(coordinator)
        assertEquals(listOf(SettingsRoutes.ASK_AI_CHATGPT), navigated)
        coordinator.abandonChatGptSignIn()
    }

    @Test
    fun `with no sign-in under way, opening the page goes nowhere`() {
        settings.askEnabled = true
        show(coordinator(CountingPlatform()))
        assertTrue(navigated.isEmpty())
    }

    @Test
    fun `on a phone without the system AI service, a key makes the switch usable and the key is the default`() {
        val platform = CountingPlatform().also { it.hasSystemService = false }
        val coordinator = coordinator(platform, keysWith(ProviderKind.ANTHROPIC))
        show(coordinator)

        masterSwitch.assertIsEnabled()
        compose.onNodeWithTag("settings.ask.toggle").performClick()
        compose.waitForIdle()
        assertTrue(settings.askEnabled)
        masterSwitch.assertIsOn()
        compose.onNodeWithText(AskAICopy.deviceUnavailableBand()).assertExists()
        compose.onNode(hasTestTag("settings.ask.defaultAnswerer") and hasText("Anthropic", substring = true)).assertExists()
        assertEquals(0, platform.calls)
        assertFalse(MlKitStartup.isStarted)
    }

    @Test
    fun `the Settings row says where questions start`() {
        val coordinator = coordinator(CountingPlatform(), keysWith(ProviderKind.OPENAI))
        assertEquals(AskAICopy.SETTINGS_SUB_OFF, AskAIPageState.settingsSubtitle(coordinator, noun = "phone"))
        settings.askEnabled = true
        assertEquals("Starts with This phone", AskAIPageState.settingsSubtitle(coordinator, noun = "phone"))
        coordinator.setDefaultAnswerer(com.benjaminissa.issareader.ask.AskAnswerer.OPENAI)
        assertEquals("Starts with OpenAI", AskAIPageState.settingsSubtitle(coordinator, noun = "phone"))

        val bare = coordinator(CountingPlatform())
        assertEquals("Answers on this phone · Add ChatGPT or Claude", AskAIPageState.settingsSubtitle(bare, noun = "phone"))
    }

    @Test
    fun `with every account switched off, None yet opens the picker that says why`() {
        // A key, switched off, on a phone without Gemini Nano: on, and nowhere to ask.
        val platform = CountingPlatform().also { it.hasSystemService = false }
        val coordinator = coordinator(platform, keysWith(ProviderKind.ANTHROPIC))
        coordinator.setEnabled(true)
        coordinator.setProvider(ProviderKind.ANTHROPIC, on = false)
        assertEquals(AskAICopy.DEFAULT_NONE, AskAIPageState.settingsSubtitle(coordinator, noun = "phone"))
        show(coordinator)
        compose.onNode(hasTestTag("settings.ask.defaultAnswerer") and hasText(AskAICopy.DEFAULT_NONE, substring = true)).assertExists()
        compose.onNodeWithText(AskAICopy.DEFAULT_NOTE).assertExists()
        compose.onNodeWithText(AskAICopy.defaultNoteNone()).assertDoesNotExist()
        compose.onNodeWithTag("settings.ask.defaultAnswerer").performClick()
        compose.onNodeWithTag("settings.ask.defaultPicker").assertExists()
        compose.onNodeWithText(AskAICopy.PICKER_OFF_SUB).assertExists()
        compose.onNodeWithText(AskAICopy.ADD_TITLE).assertDoesNotExist()
    }

    @Test
    fun `with nothing connected and nowhere to ask, None yet offers an account`() {
        // No AI service and no account: the stranded page, switched off.
        val platform = CountingPlatform().also { it.hasSystemService = false }
        val coordinator = coordinator(platform, AIKeys(TestTokens(), defaults))
        show(coordinator)
        compose.onNodeWithText(AskAICopy.defaultNoteNone()).assertExists()
        // Connecting one makes the switch the way on, not a reason it is off.
        assertTrue(coordinator.registerKey(ProviderKind.ANTHROPIC, "sk-ant-test-2", ProviderModel("m", "Model", 200_000)))
        compose.waitForIdle()
        masterSwitch.assertIsEnabled().assertIsOff()
        compose.onNodeWithText(AskAICopy.MASTER_OFF_NOTE).assertExists()
        compose.onNodeWithText(AskCopy.unsupported()).assertDoesNotExist()
    }

    @Test
    fun `opening Settings reads the keys again`() {
        val tokens = TestTokens()
        val keys = AIKeys(tokens, defaults)
        keys.register(ProviderKind.ANTHROPIC, "sk-ant-test-1", ProviderModel("m", "Model", 200_000))
        // The Keystore would not give the key back at launch.
        tokens.delete("anthropic")
        keys.refresh()
        settings.askEnabled = true
        val coordinator = coordinator(CountingPlatform(), keys)
        assertTrue(coordinator.keys.registered.isEmpty())
        tokens.write("sk-ant-test-1", "anthropic")
        compose.setContent {
            IssaTheme(darkTheme = false) { androidx.compose.foundation.lazy.LazyColumn { askAIRow(coordinator) { navigated += it } } }
        }
        compose.waitForIdle()
        assertEquals(listOf(ProviderKind.ANTHROPIC), coordinator.keys.registered)
        compose.onNodeWithText("Starts with This phone").assertExists()
    }

    @Test
    fun `while Gemini Nano downloads, the phone's card says so under its band`() {
        val platform = CountingPlatform(availability = AskAvailability.MODEL_DOWNLOADING)
        settings.askEnabled = true
        val coordinator = coordinator(platform)
        coordinator.checkAvailability()
        compose.waitUntil(5_000) { platform.availabilityCalls == 1 }
        show(coordinator)
        compose.onNodeWithText(AskCopy.stillDownloading()).assertExists()
        compose.onNodeWithText(AskAICopy.bandDevice()).assertExists()
    }

    /**
     * 1.13.0: with an account as the default the phone's model is not fetched,
     * and the card says so in place of "downloading". Choosing the phone in
     * the picker is what fetches it.
     */
    @Test
    fun `behind an account the phone's card says its model is not here, and choosing the phone downloads it`() {
        val platform = CountingPlatform(availability = AskAvailability.MODEL_DOWNLOADABLE, scriptedDownload = null)
        settings.askEnabled = true
        settings.askDefaultAnswerer = "openai"
        val coordinator = coordinator(platform, keysWith(ProviderKind.ANTHROPIC, ProviderKind.OPENAI))
        coordinator.checkAvailability()
        compose.waitUntil(5_000) { coordinator.availability == AskAvailability.MODEL_DOWNLOADABLE }
        show(coordinator)
        assertEquals(0, platform.downloadCalls)
        compose.onNode(hasText(AskCopy.notDownloaded()) and hasAnyAncestor(hasTestTag("settings.ask.card.device")), useUnmergedTree = true).assertExists()
        compose.onNodeWithText("downloading", substring = true).assertDoesNotExist()

        // Another account first: the phone's model is still not wanted.
        choosePlace("anthropic")
        assertEquals("anthropic", settings.askDefaultAnswerer)
        assertEquals(0, platform.downloadCalls)

        choosePlace("device")
        assertEquals("device", settings.askDefaultAnswerer)
        assertEquals(1, platform.downloadCalls)
        compose.onNodeWithText(AskCopy.downloading(null)).assertExists()
        compose.onNodeWithText(AskCopy.notDownloaded()).assertDoesNotExist()
    }

    /** Picks a place in the Default row's picker, and says OK. */
    private fun choosePlace(place: String) {
        compose.onNodeWithTag("settings.ask.defaultAnswerer").performClick()
        compose.waitForIdle()
        compose.onNodeWithTag("settings.ask.defaultPicker.$place").performClick()
        compose.onNodeWithTag("settings.ask.defaultPicker.ok", useUnmergedTree = true).performClick()
        compose.waitForIdle()
    }

    @Test
    fun `the disabled switch still reads in E-Ink mode`() {
        show(coordinator(CountingPlatform().also { it.hasSystemService = false }), eink = true)
        masterSwitch.assertIsNotEnabled()
        compose.onNodeWithText(AskAICopy.defaultNoteNone()).assertExists()
        compose.onNode(SemanticsMatcher.expectValue(SemanticsProperties.TestTag, "ask.band.warning"), useUnmergedTree = true).assertExists()
    }
}
