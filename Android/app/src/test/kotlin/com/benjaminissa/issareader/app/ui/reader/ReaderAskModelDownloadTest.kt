package com.benjaminissa.issareader.app.ui.reader

import android.os.Looper
import androidx.activity.ComponentActivity
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.TestTokens
import com.benjaminissa.issareader.app.ask.AIKeys
import com.benjaminissa.issareader.app.ask.AskCopy
import com.benjaminissa.issareader.app.ask.AskCoordinator
import com.benjaminissa.issareader.app.ask.AskHarness
import com.benjaminissa.issareader.app.ask.CountingPlatform
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.app.model.SignOutCentre
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.ask.AskAnswerer
import com.benjaminissa.issareader.ask.AskAvailability
import com.benjaminissa.issareader.ask.AskIndexStore
import com.benjaminissa.issareader.ask.ProviderKind
import com.benjaminissa.issareader.ask.ProviderModel
import com.benjaminissa.issareader.ask.ScriptedAnswerModel
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import com.benjaminissa.issareader.testing.Fixtures
import com.benjaminissa.issareader.ui.IssaTheme
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * The Ask sheet over a real book, on a phone whose model could be downloaded
 * and has not been, for a reader whose questions go to an account (1.13.0).
 * Opening the sheet, and picking an account in it, download nothing. Picking
 * the phone does, and the caption under the picker says so. The rule is
 * `AskModelDownloadTest`'s; this is that the sheet follows it.
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w402dp-h874dp-xxhdpi")
class ReaderAskModelDownloadTest {
    @get:Rule
    val compose = createAndroidComposeRule<ComponentActivity>()

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val directory = AskHarness.temporaryDirectory()
    private val openings = mutableListOf<ReaderOpening>()
    private val tokens = TestTokens()
    private val platform = CountingPlatform(
        availability = AskAvailability.MODEL_DOWNLOADABLE, model = ScriptedAnswerModel(emptyList()), scriptedDownload = null,
    )
    private var coordinator: AskCoordinator? = null

    @After
    fun tearDown() {
        coordinator?.close()
        scope.cancel()
        openings.forEach { it.tearDown() }
        directory.deleteRecursively()
    }

    @Test
    fun `the sheet downloads the phone's model only when the phone is picked`() {
        val ask = show(default = ProviderKind.OPENAI)
        openSheet { exists("ask.answerer") }
        assertEquals(AskAnswerer.OPENAI, ask.defaultAnswerer)
        assertEquals("opening the sheet at an account", 0, platform.downloadCalls)

        // The last of the three, by identity.
        pick("anthropic")
        assertEquals("another account", 0, platform.downloadCalls)
        assertFalse(says("downloading"))

        pick("device")
        assertEquals("the phone", 1, platform.downloadCalls)
        assertTrue("the caption under the picker", says(AskCopy.downloading(null)))
        assertEquals("their default is as it was", AskAnswerer.OPENAI, ask.defaultAnswerer)
    }

    /**
     * The chosen account does not read back, and nothing else is connected:
     * the sheet has only the phone to ask, and no picker to choose it in.
     */
    @Test
    fun `the sheet downloads it where the phone is all there is to ask`() {
        val ask = show(default = ProviderKind.OPENAI, readable = false)
        assertEquals("not as the app opens", 0, platform.downloadCalls)
        openSheet { platform.downloadCalls > 0 }
        assertEquals(1, platform.downloadCalls)
        assertEquals(AskCopy.sheetStillDownloading(), ask.sheetNotice)
        assertTrue(says(AskCopy.sheetStillDownloading()))
    }

    // Support

    /** The reader over Alice, with two accounts connected and [default] chosen, and the phone asked what it can do. */
    private fun show(default: ProviderKind, readable: Boolean = true): AskCoordinator {
        val defaults = InMemoryKeyValueStore().apply {
            putBoolean(SEEN_COACH_KEY, true)
            putBoolean(SEEN_NARRATION_TIP_KEY, true)
        }
        val keys = AIKeys(tokens, defaults)
        for (kind in listOf(ProviderKind.OPENAI, ProviderKind.ANTHROPIC)) {
            keys.register(kind, "sk-test-${kind.rawValue}", ProviderModel(id = "model-${kind.rawValue}", displayName = "Model", contextSize = 200_000))
        }
        if (!readable) {
            for (kind in listOf(ProviderKind.OPENAI, ProviderKind.ANTHROPIC)) tokens.delete(kind.rawValue)
            keys.refresh()
        }
        val settings = PlaybackSettings(InMemoryKeyValueStore(), SignOutCentre()).apply {
            askEnabled = true
            askDefaultAnswerer = default.rawValue
        }
        val ask = AskCoordinator(
            settings = settings,
            platform = platform,
            defaults = defaults,
            scope = scope,
            store = AskIndexStore(directory),
            centre = SignOutCentre(),
            keys = keys,
        ).also { coordinator = it }
        ask.checkAvailability()

        val opening = ReaderOpening(Fixtures.epub("alice.epub").readBytes()).also { openings += it }
        val model = opening.model(scope, Dispatchers.Main, scale = compose.activity.resources.displayMetrics.density.toDouble())
        compose.setContent {
            IssaTheme(darkTheme = false) {
                ReaderView(
                    model, ReaderEnvironment(settings, testFonts, defaults, appScope = scope, ask = ask),
                    onClose = {},
                    insets = ReaderInsets.Edges(40.dp, 24.dp),
                )
            }
        }
        waitFor("the book to open") { model.phase == ReaderModel.Phase.Ready }
        waitFor("the phone to have been asked") { ask.availability == AskAvailability.MODEL_DOWNLOADABLE }
        return ask
    }

    /** The sparkle's sheet, once it has asked the phone again and [ready] says it has got as far as the test needs. */
    private fun openSheet(ready: () -> Boolean) {
        val checks = platform.availabilityCalls
        compose.onNodeWithTag("reader.ask").performClick()
        waitFor("the sheet") { platform.availabilityCalls > checks && ready() }
        repeat(4) { settle() }
    }

    private fun pick(place: String) {
        compose.onNodeWithTag("ask.answerer").performClick()
        waitFor("the menu") { exists("ask.answerer.$place") }
        compose.onNodeWithTag("ask.answerer.$place").performClick()
        repeat(2) { settle() }
    }

    private fun exists(tag: String): Boolean = compose.onAllNodes(hasTestTag(tag), useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty()

    private fun says(text: String): Boolean =
        compose.onAllNodes(hasText(text, substring = true), useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty()

    private fun settle() {
        compose.mainClock.advanceTimeBy(500)
        compose.waitForIdle()
        shadowOf(Looper.getMainLooper()).idle()
    }

    private fun waitFor(what: String, condition: () -> Boolean) {
        val deadline = System.nanoTime() + 60_000_000_000
        while (true) {
            shadowOf(Looper.getMainLooper()).idle()
            compose.waitForIdle()
            if (condition()) return
            check(System.nanoTime() < deadline) { "timed out waiting for $what" }
            Thread.sleep(10)
        }
    }
}
