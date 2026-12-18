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
import androidx.compose.ui.unit.Density
import com.benjaminissa.issareader.app.ask.SearchModelRow
import com.benjaminissa.issareader.app.ui.fixture.PageDrag
import com.benjaminissa.issareader.ask.android.EmbeddingModelState
import com.benjaminissa.issareader.ui.IssaTheme
import com.benjaminissa.issareader.ui.Palette
import com.github.takahirom.roborazzi.ExperimentalRoborazziApi
import com.github.takahirom.roborazzi.captureScreenRoboImage
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * What 1.12.1 added to Ask AI's page, photographed for reading by eye on a
 * 360 dp phone, at the reader's text size and at twice it: "Ask across a
 * series" and its note under Book extras, the search model's card waiting
 * for Wi-Fi and ready with why it is there, and the question put when an
 * account is turned on away from Wi-Fi. Written to `app/build/askai-shots/`.
 */
@OptIn(ExperimentalRoborazziApi::class)
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w360dp-h800dp-xxhdpi")
class AskSeriesModelScreenshotTest {
    @get:Rule val compose = createComposeRule()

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

    private fun state(row: SearchModelRow, question: Boolean = false) = AskAIPageState(
        switchOn = true,
        defaultPlace = "Anthropic",
        device = DeviceCardModel(available = true, isDefault = false),
        searchModel = row,
        noun = "phone",
        searchModelQuestion = question,
    )

    private fun page(fontScale: Float, name: String, row: SearchModelRow) {
        show(fontScale) { AskAISettingsContent(state(row), AskAIPageActions(), onBack = {}) }
        val drag = PageDrag(compose, "screen.askAI")
        drag.bringToTop(hasTestTag("settings.ask.skipParatext"))
        assertTrue(exists("settings.ask.series"))
        capture("$name-series")
        drag.bringToTop(hasTestTag(if (row.state is EmbeddingModelState.Ready) "settings.ask.searchModel.ready" else "settings.ask.searchModel.downloading"))
        capture("$name-model")
    }

    @Test fun waiting360() = page(1f, "askai-1121-waiting-360", SearchModelRow(EmbeddingModelState.Downloading(0.3), "164.6 MB", waiting = true))

    @Test fun waitingLarge360() = page(2f, "askai-1121-waiting-large-360", SearchModelRow(EmbeddingModelState.Downloading(0.3), "164.6 MB", waiting = true))

    @Test fun ready360() = page(1f, "askai-1121-ready-360", SearchModelRow(EmbeddingModelState.Ready, "164.6 MB"))

    @Test fun readyLarge360() = page(2f, "askai-1121-ready-large-360", SearchModelRow(EmbeddingModelState.Ready, "164.6 MB"))

    @Test
    fun question360() {
        show(1f) { AskAISettingsContent(state(SearchModelRow(EmbeddingModelState.NotInstalled, "164.6 MB"), question = true), AskAIPageActions(), onBack = {}) }
        assertTrue(exists("settings.ask.searchModel.question.wait"))
        capture("askai-1121-question-360")
    }
}
