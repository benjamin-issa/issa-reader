package com.benjaminissa.issareader.app.ui.reader

import androidx.activity.ComponentActivity
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.swipe
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import com.benjaminissa.issareader.testing.Fixtures
import com.benjaminissa.issareader.ui.IssaTheme
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * The Aa sheet on a Boox Palma (1.14.0). It stops at half height and a swipe
 * does not grow it, so every row has to be reachable by scrolling within that
 * half. It was laid out at its full height with the lower half off the
 * screen: a list short enough to fit the full height, as E-Ink mode's is,
 * then had nothing to scroll, and its last rows could not be reached at all.
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [30], qualifiers = "w412dp-h824dp-xhdpi")
class HeldSheetTest {
    @get:Rule
    val compose = createAndroidComposeRule<ComponentActivity>()

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val openings = mutableListOf<ReaderOpening>()
    private val settings = PlaybackSettings(InMemoryKeyValueStore())

    @After
    fun tearDown() {
        scope.cancel()
        openings.forEach { it.tearDown() }
    }

    private val windowHeight get() = compose.activity.window.decorView.height.toFloat()

    /** Opens a book, then its Aa sheet, and waits for the sheet to settle. */
    private fun openAa(eink: Boolean): ReaderModel {
        val opening = ReaderOpening(Fixtures.epub("alice.epub").readBytes(), title = "Alice's Adventures in Wonderland").also { openings += it }
        val model = opening.model(scope, Dispatchers.Main, scale = compose.activity.resources.displayMetrics.density.toDouble())
        val defaults = InMemoryKeyValueStore().apply {
            putBoolean(SEEN_COACH_KEY, true)
            putBoolean(SEEN_NARRATION_TIP_KEY, true)
        }
        settings.einkMode = eink
        val presented = mutableStateOf<ReaderSheetKind?>(null)
        compose.setContent {
            IssaTheme(darkTheme = false, eink = eink) {
                ReaderView(
                    model, ReaderEnvironment(settings, testFonts, defaults, appScope = scope),
                    onClose = {},
                    insets = ReaderInsets.Edges(24.dp, 0.dp),
                    presentSheet = presented.value,
                )
            }
        }
        compose.waitUntil(30_000) { model.phase == ReaderModel.Phase.Ready }
        presented.value = ReaderSheetKind.TYPOGRAPHY
        compose.waitUntil(10_000) { nodes("sheet.handle").isNotEmpty() }
        compose.waitForIdle()
        return model
    }

    private fun nodes(tag: String): List<SemanticsNode> = compose.onAllNodes(hasTestTag(tag), useUnmergedTree = true).fetchSemanticsNodes()

    private fun top(tag: String): Float = nodes(tag).single().positionOnScreen.y

    /** Swipes up through the middle of the sheet's part of the screen, as a finger on its rows does. */
    private fun scrollRows() = repeat(4) {
        compose.onNodeWithTag("typography.rows").performTouchInput {
            swipe(Offset(centerX, height * 0.8f), Offset(centerX, height * 0.2f), durationMillis = 200)
        }
        compose.waitForIdle()
    }

    /** The last switch in the list is on the screen after a scroll, and pressing it is what changes. */
    private fun reachesTheLastRow(eink: Boolean) {
        val model = openAa(eink)
        val opensAt = top("sheet.handle")
        assertTrue("the sheet leaves the page in view above it: $opensAt of $windowHeight", opensAt > windowHeight * 0.4f)

        scrollRows()

        val row = nodes("typography.fillsScreen").single()
        val bottom = row.positionOnScreen.y + row.size.height
        assertTrue("the last switch ends at $bottom, below the screen's $windowHeight", bottom <= windowHeight)
        assertEquals("a swipe over the rows does not grow the sheet", opensAt, top("sheet.handle"), 1f)

        val before = settings.style(model.book.uuid).fillsScreen
        compose.onNodeWithTag("typography.fillsScreen").performClick()
        compose.waitForIdle()
        assertEquals(!before, settings.style(model.book.uuid).fillsScreen)
    }

    @Test
    fun `every row can be reached on a Palma`() = reachesTheLastRow(eink = false)

    @Test
    fun `every row can be reached on a Palma in E-Ink mode`() = reachesTheLastRow(eink = true)

    @Test
    fun `the handle pulls the sheet to its full height and back`() {
        openAa(eink = true)
        val half = top("sheet.handle")
        dragHandle(by = -300f)
        val full = top("sheet.handle")
        assertTrue("pulled up from $half, the sheet stands at $full", full < windowHeight * 0.15f)
        dragHandle(by = 300f)
        assertEquals("pulled down once, it is back at half", half, top("sheet.handle"), 1f)
        dragHandle(by = 300f)
        compose.waitUntil(5_000) { nodes("sheet.handle").isEmpty() }
    }

    @Test
    fun `TalkBack grows and closes the sheet from its handle`() {
        openAa(eink = false)
        val half = top("sheet.handle")
        compose.onNodeWithTag("sheet.handle").performSemanticsAction(SemanticsActions.Expand)
        compose.waitForIdle()
        assertTrue(top("sheet.handle") < half)
        compose.onNodeWithTag("sheet.handle").performSemanticsAction(SemanticsActions.Collapse)
        compose.waitForIdle()
        assertEquals(half, top("sheet.handle"), 1f)
        compose.onNodeWithTag("sheet.handle").performSemanticsAction(SemanticsActions.Dismiss)
        compose.waitUntil(5_000) { nodes("sheet.handle").isEmpty() }
    }

    private fun dragHandle(by: Float) {
        compose.onNodeWithTag("sheet.handle").performTouchInput {
            swipe(center, Offset(centerX, centerY + by), durationMillis = 200)
        }
        compose.waitForIdle()
    }
}
