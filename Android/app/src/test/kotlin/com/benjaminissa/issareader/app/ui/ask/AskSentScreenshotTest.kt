package com.benjaminissa.issareader.app.ui.ask

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.unit.Density
import com.benjaminissa.issareader.app.TestTokens
import com.benjaminissa.issareader.app.ask.AIKeys
import com.benjaminissa.issareader.app.ask.AskAICopy
import com.benjaminissa.issareader.app.ask.AskCoordinator
import com.benjaminissa.issareader.app.ask.AskDefaults
import com.benjaminissa.issareader.app.ask.AskHarness
import com.benjaminissa.issareader.app.ask.CountingPlatform
import com.benjaminissa.issareader.app.ask.SearchModelRow
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.app.model.SignOutCentre
import com.benjaminissa.issareader.app.ui.fixture.PageDrag
import com.benjaminissa.issareader.app.ui.settings.ProviderKeyEntry
import com.benjaminissa.issareader.ask.AskAnswerer
import com.benjaminissa.issareader.ask.AskIndexStore
import com.benjaminissa.issareader.ask.AskSuggestions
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
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * What 1.11.0 (79) added to say what is sent, photographed where it is
 * tightest: a 360 dp phone, at the reader's text size and at twice it, the
 * largest Android offers. The band's three labels on the accounts' card and
 * on the Ask sheet, "What is sent when you ask" from its heading to its last
 * row a screen at a time, and a key's consent. For reading by eye: the labels
 * wrap, nothing is cut off, and the section reads as sentences. Written to
 * `app/build/askai-shots/`, beside [AskAIScreenshotTest]'s.
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w360dp-h800dp-xxhdpi")
class AskSentScreenshotTest {
    @get:Rule val compose = createComposeRule()

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
    private val directory = AskHarness.temporaryDirectory()
    private val defaults = InMemoryKeyValueStore()
    private val settings = PlaybackSettings(defaults, SignOutCentre()).also { it.askEnabled = true }
    private val listed = CompletableDeferred<List<ProviderModel>>()

    private val opus = ProviderModel("claude-opus-5-5", "Claude Opus 5.5", 1_000_000, supportsEffort = true)
    private val sonnet = ProviderModel("claude-sonnet-5-5", "Claude Sonnet 5.5", 1_000_000)
    private val haiku = ProviderModel("claude-haiku-5-5", "Claude Haiku 5.5", 200_000)

    private val coordinator = AskCoordinator(
        settings = settings,
        platform = CountingPlatform(),
        defaults = defaults,
        scope = scope,
        store = AskIndexStore(directory),
        centre = SignOutCentre(),
        keys = AIKeys(TestTokens(), defaults),
        catalog = { _, _, _ -> listed.await() },
    )

    @After
    fun tearDown() {
        coordinator.close()
        settings.close()
        scope.cancel()
        directory.deleteRecursively()
    }

    private fun show(fontScale: Float, content: @Composable () -> Unit) {
        compose.setContent {
            val density = LocalDensity.current
            CompositionLocalProvider(LocalAskMotion provides false, LocalDensity provides Density(density.density, fontScale)) {
                IssaTheme(darkTheme = false) {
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

    private fun exists(tag: String) = compose.onAllNodes(hasTestTag(tag), useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty()

    // The page

    /** Set up, on a phone that answers and hears: every row the section has. */
    private val setUp = AskAIPageState(
        switchOn = true,
        defaultPlace = "OpenAI",
        device = DeviceCardModel(available = true, isDefault = false),
        accounts = listOf(
            AccountRowModel(AccountMethod.CHATGPT, AskAICopy.accountSubChatGpt("GPT-6.2 Sol"), connected = true, isDefault = true),
            AccountRowModel(AccountMethod.OPENAI_KEY, AskAICopy.REPLACES_CHATGPT, connected = false),
            AccountRowModel(AccountMethod.ANTHROPIC_KEY, AskAICopy.accountSubKey("Claude Opus 5.5"), connected = true, isOn = false),
        ),
        searchModel = SearchModelRow(EmbeddingModelState.Ready, "164.6 MB"),
        noun = "phone",
        voiceOffered = true,
    )

    /**
     * The accounts' card from its top, for its band, then the section from
     * its heading, and again from each row the screen before did not hold
     * whole: `<name>-1` is its top and the last its end.
     */
    private fun page(fontScale: Float, name: String) {
        show(fontScale) { AskAISettingsContent(setUp, AskAIPageActions(), onBack = {}) }
        val drag = PageDrag(compose, "screen.askAI")
        drag.bringToTop(hasTestTag("settings.ask.card.accounts"))
        assertTrue(exists("ask.band.provider"))
        capture("$name-band")

        drag.bringToTop(hasTestTag("settings.ask.sent.header"))
        assertTrue("the section that says what is sent is missing", exists("settings.ask.sent.header"))
        var screens = 1
        capture("$name-$screens")
        for (fact in AskSentFact.entries) {
            val row = hasTestTag("settings.ask.sent.${fact.tag}")
            if (drag.isInView(row)) continue
            drag.bringToTop(row)
            assertTrue("no ${fact.tag} row under What is sent", exists("settings.ask.sent.${fact.tag}"))
            screens += 1
            capture("$name-$screens")
        }
        assertTrue("the section does not end on what is never sent", drag.isInView(hasTestTag("settings.ask.sent.neverSent")))
    }

    @Test fun sent360() = page(fontScale = 1f, "askai-sent-360")

    @Test fun sentLargeText360() = page(fontScale = 2f, "askai-sent-large-360")

    // The Ask sheet's band, with the series on offer

    private fun sheet(fontScale: Float, name: String) {
        show(fontScale) {
            AskSheetContent(
                notice = null,
                isReady = true,
                job = null,
                chips = AskSuggestions.chips(listOf("Alice", "White Rabbit")),
                question = "What does the Queen want?",
                onQuestionChange = {},
                isStillOpening = false,
                actions = AskSheetActions(),
                focusesField = false,
                answererChoice = AskAnswererChoice(
                    choices = listOf(AskAnswerer.OPENAI, AskAnswerer.DEVICE),
                    chosen = AskAnswerer.OPENAI,
                    default = AskAnswerer.OPENAI,
                    title = { AskDefaults.choiceTitle(it, if (it == AskAnswerer.OPENAI) "GPT-6.2 Sol" else null, noun = "phone") },
                    band = AskDisclosure.caption(AskAnswerer.OPENAI, chatGptPlan = true, noun = "phone"),
                    onChoose = {},
                    noun = "phone",
                ),
                series = AskSeriesView(
                    buttonTitle = "Ask Books 1–3",
                    caption = "Series searches Books 1–2 and sends excerpts from them alongside this book up to here.",
                ),
            )
        }
        // The sheet opens on its foot. At the larger text the band is above
        // what one screen holds, and is brought back into it.
        compose.onNodeWithTag("ask.answerer.caption").performScrollTo()
        capture(name)
    }

    @Test fun sheetBand360() = sheet(fontScale = 1f, "askai-sent-sheet-360")

    @Test fun sheetBandLargeText360() = sheet(fontScale = 2f, "askai-sent-sheet-large-360")

    // A consent

    /** A key's model page, where Agree and Add Key stands under what it agrees to. */
    private fun keyConsent(fontScale: Float, name: String) {
        show(fontScale) { ProviderKeyEntry(ProviderKind.ANTHROPIC, coordinator, onBack = {}, onDone = {}) }
        compose.onNodeWithTag("aiKey.field").performTextInput("sk-ant-test-1")
        compose.onNodeWithTag("aiKey.check").performClick()
        listed.complete(listOf(opus, sonnet, haiku))
        compose.waitUntil(5_000) { exists("aiKey.agree") }
        capture(name)
    }

    @Test @Config(qualifiers = "w360dp-h1000dp-xxhdpi")
    fun keyConsent360() = keyConsent(fontScale = 1f, "askai-sent-key-consent-360")

    @Test @Config(qualifiers = "w360dp-h1800dp-xxhdpi")
    fun keyConsentLargeText360() = keyConsent(fontScale = 2f, "askai-sent-key-consent-large-360")
}
