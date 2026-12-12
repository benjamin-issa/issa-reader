package com.benjaminissa.issareader.app.ui.reader

import android.os.Looper
import androidx.activity.ComponentActivity
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.longClick
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.ask.AskCoordinator
import com.benjaminissa.issareader.app.ask.AskHarness
import com.benjaminissa.issareader.app.ask.AskJob
import com.benjaminissa.issareader.app.ask.CountingPlatform
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.app.model.SignOutCentre
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.ask.AskFailure
import com.benjaminissa.issareader.ask.AskIndexStore
import com.benjaminissa.issareader.ask.ScriptedAnswerModel
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import com.benjaminissa.issareader.render.ReaderChrome
import com.benjaminissa.issareader.testing.Fixtures
import com.benjaminissa.issareader.ui.IssaTheme
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * Highlight-to-Ask from the page: the selection menu's Ask, the sparkle's,
 * and what they do to an answer already there. Android's own: Swift's suite
 * has no view test of it, and the behaviour over a running answer is where
 * the port departs from Swift (the 11 Dec review of PR #27, findings 1, 10
 * and 11).
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w402dp-h874dp-xxhdpi")
class ReaderAskHighlightTest {
    @get:Rule
    val compose = createAndroidComposeRule<ComponentActivity>()

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val directory = AskHarness.temporaryDirectory()
    private val openings = mutableListOf<ReaderOpening>()
    private var coordinator: AskCoordinator? = null

    @After
    fun tearDown() {
        coordinator?.close()
        scope.cancel()
        openings.forEach { it.tearDown() }
        directory.deleteRecursively()
    }

    /** The reader at Chapter I of Alice, with Ask on and Gemini Nano answering as [phone] says. */
    private fun show(phone: ScriptedAnswerModel): Pair<ReaderModel, AskCoordinator> {
        val defaults = InMemoryKeyValueStore().apply {
            putBoolean(SEEN_COACH_KEY, true)
            putBoolean(SEEN_NARRATION_TIP_KEY, true)
        }
        val settings = PlaybackSettings(InMemoryKeyValueStore(), SignOutCentre()).apply { askEnabled = true }
        val ask = AskCoordinator(
            settings = settings,
            platform = CountingPlatform(model = phone),
            defaults = defaults,
            scope = scope,
            store = AskIndexStore(directory),
            centre = SignOutCentre(),
        ).also { coordinator = it }
        ask.checkAvailability()

        val opening = ReaderOpening(Fixtures.epub("alice.epub").readBytes()).also { openings += it }
        val model = opening.model(scope, Dispatchers.Main, scale = density.toDouble())
        compose.setContent {
            IssaTheme(darkTheme = false) {
                ReaderView(
                    model, ReaderEnvironment(settings, testFonts, defaults, appScope = scope, ask = ask),
                    onClose = {},
                    insets = ReaderInsets.Edges(INSET_TOP.dp, 24.dp),
                )
            }
        }
        waitFor("the book to open") { model.phase == ReaderModel.Phase.Ready }
        waitFor("the phone to say it can answer") { ask.isReady }
        compose.runOnIdle { scope.launch { model.go(2) } }
        waitFor("Chapter I") { model.chapterIndex == 2 && model.currentPageText.isNotBlank() }
        return model to ask
    }

    private val density: Float get() = compose.activity.resources.displayMetrics.density

    private fun page(x: Float, y: Float) = Offset(x * density, (INSET_TOP + ReaderChrome.BAR_HEIGHT.toFloat() + y) * density)

    /** A press held on the page's text: the reader's own selection. */
    private fun select(model: ReaderModel) {
        compose.onRoot().performTouchInput { longClick(page(150f, 150f), durationMillis = 600) }
        waitFor("a selection") { model.selection != null }
        assertTrue(model.hasUserSelection)
    }

    /** Read from the unmerged tree: the question's bubble merges what is inside it, tags and all. */
    private fun exists(tag: String): Boolean = compose.onAllNodes(hasTestTag(tag), useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty()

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

    /** A turn that stops after its first words until released: an answer being worked out. */
    private val holding = ScriptedAnswerModel.Turn(partials = listOf("Alice followed"), holdsAfterPartials = 1)

    @Test
    fun `Ask in the selection menu opens on the answer being worked out and keeps the passage for the next question`() {
        val phone = ScriptedAnswerModel(listOf(holding, ScriptedAnswerModel.Turn.answer("A white rabbit.\nSources: 1")))
        val (model, ask) = show(phone)
        val uuid = model.book.uuid

        // A question still being worked out, the sheet closed on it.
        val running = checkNotNull(compose.runOnIdle { ask.ask("What did Alice follow?", model) })
        waitFor("the answer to start") { running.partial.isNotEmpty() }

        select(model)
        val selected = checkNotNull(model.selectedText)
        compose.onNodeWithTag("reader.selection.ask").performClick()
        waitFor("the sheet, with the passage over the field") { exists("ask.highlight.strip") }

        // The running answer is what the sheet opens on, and it is still running.
        assertSame("the answer was not thrown away", running, ask.job(uuid))
        assertTrue(running.state.isWorking)
        assertTrue(running.task?.isActive == true)
        assertTrue("the answer is on screen", exists("ask.turn.latest"))
        assertNull("the passage left the page for the sheet", model.selection)

        // It finishes, and the passage goes with the next question.
        phone.release()
        waitFor("the answer") { running.state.isAnswered }
        assertTrue("still attached", exists("ask.highlight.strip"))
        compose.onNodeWithTag("ask.field").performTextInput("Who is this?")
        compose.onNodeWithTag("ask.send").performClick()
        waitFor("the new question") { ask.job(uuid) !== running }
        val asked = checkNotNull(ask.job(uuid))
        assertEquals("Who is this?", asked.question)
        assertEquals(selected, asked.highlight?.text)
        assertEquals(2, asked.highlight?.spineIndex)
        waitFor("its answer") { asked.state.isAnswered }
        assertTrue(phone.received.last().prompt.contains("<highlight>\n$selected\n</highlight>"))
        assertFalse("sent, it is off the field", exists("ask.highlight.strip"))
        assertTrue("and quoted in the question", exists("ask.question.highlighted"))
    }

    @Test
    fun `cancelling a first question about a passage puts the passage back over the field`() {
        val phone = ScriptedAnswerModel(listOf(holding))
        val (model, ask) = show(phone)

        select(model)
        val selected = checkNotNull(model.selectedText)
        compose.onNodeWithTag("reader.selection.ask").performClick()
        waitFor("the sheet") { exists("ask.highlight.strip") }
        compose.onNodeWithTag("ask.field").performTextInput("Who is this?")
        compose.onNodeWithTag("ask.send").performClick()
        waitFor("the question") { ask.job(model.book.uuid)?.partial?.isNotEmpty() == true }
        assertFalse(exists("ask.highlight.strip"))

        compose.onNodeWithTag("ask.cancel").performClick()
        waitFor("the passage back") { exists("ask.highlight.strip") }
        assertNull(ask.job(model.book.uuid))
        compose.onNodeWithTag("ask.field").performTextInput("What does it mean?")
        compose.onNodeWithTag("ask.send").performClick()
        waitFor("the question again") { ask.job(model.book.uuid) != null }
        assertEquals(selected, ask.job(model.book.uuid)?.highlight?.text)
        phone.release()
    }

    @Test
    fun `the sparkle takes the reader's selection over a question that failed, and leaves it over one being worked out`() {
        val phone = ScriptedAnswerModel(
            listOf(ScriptedAnswerModel.Turn(failure = AskFailure.Other("Couldn't answer.")), holding),
        )
        val (model, ask) = show(phone)
        val uuid = model.book.uuid

        val failed = checkNotNull(compose.runOnIdle { ask.ask("What did Alice follow?", model) })
        waitFor("the failure") { failed.state is AskJob.State.Failed }
        select(model)
        compose.onNodeWithTag("reader.ask").performClick()
        waitFor("the sheet, with the selection over the field") { exists("ask.highlight.strip") }
        assertSame("the failure is still there to try again", failed, ask.job(uuid))
        assertNull(model.selection)
        compose.runOnIdle { ask.sheetDismissed(uuid) }
    }

    @Test
    fun `the sparkle over an answer being worked out leaves the selection on the page`() {
        val phone = ScriptedAnswerModel(listOf(holding))
        val (model, ask) = show(phone)

        val running = checkNotNull(compose.runOnIdle { ask.ask("What did Alice follow?", model) })
        waitFor("the answer to start") { running.partial.isNotEmpty() }
        select(model)
        compose.onNodeWithTag("reader.ask").performClick()
        waitFor("the sheet") { exists("ask.turn.latest") }
        assertFalse(exists("ask.highlight.strip"))
        assertNotNull("the selection is still the page's", model.selection)
        assertSame(running, ask.job(model.book.uuid))
        phone.release()
    }

    private companion object {
        const val INSET_TOP = 40f
    }
}
