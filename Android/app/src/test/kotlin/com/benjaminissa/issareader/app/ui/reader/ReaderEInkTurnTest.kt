package com.benjaminissa.issareader.app.ui.reader

import androidx.activity.ComponentActivity
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.click
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.NoMotion
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import com.benjaminissa.issareader.render.PageTurnStyle
import com.benjaminissa.issareader.testing.Fixtures
import com.benjaminissa.issareader.ui.IssaTheme
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * E-Ink mode's promise to the page turn, kept by the reader itself.
 *
 * The mode's zero animation scale stops every animation in Compose but the
 * page turn's own frame loop, which reads its own clock. What keeps that loop
 * off a panel is the reader's wiring: `rememberReduceMotion` counts the mode
 * as Reduce Motion, and the turner adopts the style `PageTurn.effectiveStyle`
 * makes of that — None. `EInkSettingsTest` checks the rule; this checks that
 * the reader follows it, with Curl chosen, the style whose loop draws the most.
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w402dp-h874dp-xxhdpi")
class ReaderEInkTurnTest {
    // As E-Ink mode's activity has it: nothing in the composition animates
    // but what keeps a clock of its own.
    @get:Rule
    val compose = createAndroidComposeRule<ComponentActivity>(NoMotion)

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val openings = mutableListOf<ReaderOpening>()

    @After
    fun tearDown() {
        scope.cancel()
        openings.forEach { it.tearDown() }
    }

    /**
     * The turner tells the model to keep the chapters either side for every
     * style but None, which is the one mark its adopted style leaves outside
     * it; and a turn that started a motion keeps the test clock running until
     * the motion ends, as `EInkShellTest` measures a transition.
     */
    @Test
    fun `with Curl chosen, E-Ink mode turns the page in place, with nothing moving`() {
        val opening = ReaderOpening(Fixtures.epub("alice.epub").readBytes()).also { openings += it }
        val density = compose.activity.resources.displayMetrics.density
        val model = opening.model(scope, Dispatchers.Main, scale = density.toDouble())
        val defaults = InMemoryKeyValueStore().apply {
            putBoolean(SEEN_COACH_KEY, true)
            putBoolean(SEEN_NARRATION_TIP_KEY, true)
        }
        val settings = PlaybackSettings(InMemoryKeyValueStore()).apply {
            pageTurn = PageTurnStyle.CURL
            einkMode = true
        }
        compose.setContent {
            IssaTheme(darkTheme = false, eink = true) {
                ReaderView(
                    model, ReaderEnvironment(settings, testFonts, defaults, appScope = scope),
                    onClose = {}, insets = ReaderInsets.Edges(40.dp, 24.dp),
                )
            }
        }
        compose.waitUntil(30_000) { model.phase == ReaderModel.Phase.Ready }
        compose.waitForIdle()
        compose.runOnIdle { runBlocking { model.go(2) } }
        compose.waitForIdle()
        val keepsNeighbours = model.keepsNeighbours

        val page = compose.onNode(SemanticsMatcher("the page") { node ->
            node.config.getOrNull(SemanticsProperties.StateDescription)?.startsWith("Page ") == true
        })
        val start = compose.mainClock.currentTime
        // The right edge, where a tap turns forward.
        page.performTouchInput { click(Offset(width * 0.97f, centerY)) }
        compose.waitForIdle()
        val took = compose.mainClock.currentTime - start

        assertEquals("the edge tap turned the page", 1, model.pageIndex)
        assertTrue("the turn kept the test clock running for $took ms: something moved", took < INSTANT_MILLIS)
        assertFalse("the turner adopted Curl, which keeps the neighbouring chapters, not None", keepsNeighbours)
        assertEquals("and the reader's own choice is kept underneath", PageTurnStyle.CURL, settings.pageTurn)
    }

    private companion object {
        /** `EInkShellTest`'s bound for something that did not animate; a turn's motion is 300 ms at least. */
        const val INSTANT_MILLIS = 100L
    }
}
