package com.benjaminissa.issareader.app.ui.reader

import android.os.Looper
import androidx.activity.ComponentActivity
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.SheetValue
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.platform.ViewRootForTest
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.longClick
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.unit.dp
import androidx.core.graphics.Insets
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import com.benjaminissa.issareader.app.ask.AskCoordinator
import com.benjaminissa.issareader.app.ask.AskHarness
import com.benjaminissa.issareader.app.ask.AskJob
import com.benjaminissa.issareader.app.ask.CountingPlatform
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.app.model.SignOutCentre
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.app.ui.ask.AskSheetDetent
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
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * The Ask sheet's height: half the screen, and the whole of it while the
 * keyboard is up or once an answer has outgrown the half. Android's own: on
 * the iPhone the system moves the sheet to its large detent. The October port
 * only lifted the body's height cap, so the sheet stayed resting at half
 * height, with the field under the keyboard and a long answer cut off at the
 * foot of the screen.
 *
 * Robolectric draws no keyboard. The keyboard test hands the sheet's window
 * the insets a keyboard would bring, which is what the sheet reads; how the
 * sheet moves as a real one rises is for an emulator to show.
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w402dp-h874dp-xxhdpi")
class ReaderAskSheetDetentTest {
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

    // The rule

    @OptIn(ExperimentalMaterial3Api::class)
    @Test
    fun `the keyboard or a tall answer makes the sheet large, and only a half sheet at rest is opened`() {
        assertEquals(AskSheetDetent.MEDIUM, AskSheetDetent.of(answerIsTall = false, keyboardIsUp = false))
        assertEquals("the keyboard", AskSheetDetent.LARGE, AskSheetDetent.of(answerIsTall = false, keyboardIsUp = true))
        assertEquals("a tall answer", AskSheetDetent.LARGE, AskSheetDetent.of(answerIsTall = true, keyboardIsUp = false))
        assertEquals(AskSheetDetent.LARGE, AskSheetDetent.of(answerIsTall = true, keyboardIsUp = true))

        assertTrue("a half sheet is opened", AskSheetDetent.LARGE.opens(SheetValue.PartiallyExpanded))
        assertFalse("an open one is left", AskSheetDetent.LARGE.opens(SheetValue.Expanded))
        assertFalse("one going away is not brought back", AskSheetDetent.LARGE.opens(SheetValue.Hidden))
        assertFalse("a medium detent opens nothing", AskSheetDetent.MEDIUM.opens(SheetValue.PartiallyExpanded))
    }

    // The sheet

    @Test
    fun `a long answer opens the sheet to its full height, with its question at the top`() {
        val phone = ScriptedAnswerModel(listOf(ScriptedAnswerModel.Turn.answer(LONG_ANSWER)))
        val (model, ask) = show(phone)
        openSheet()
        assertTrue("half height first (${headerTop()} of $screen)", headerTop() > screen * 0.4f)

        compose.onNodeWithTag("ask.field").performTextInput("What did Alice follow?")
        compose.onNodeWithTag("ask.send").performClick()
        waitFor("the answer") { ask.job(model.book.uuid)?.state?.isAnswered == true }
        val answer = (ask.job(model.book.uuid)?.state as AskJob.State.Answered).answer
        assertTrue("answered, not withheld: ${answer.text}", answer.text.startsWith("A white rabbit ran past, and this is line 1 of part 1") && !answer.notYetRevealed)
        settle { headerTop() < screen / 4 }

        // The whole sheet on the screen: its top near the screen's, the field
        // at its foot still in view. Before, it rested at half height, the
        // answer and the field below the screen.
        assertTrue("full height (${headerTop()} of $screen)", headerTop() < screen / 4)
        assertTrue("the field on the screen (${bottom(node("ask.field"))} of $screen)", bottom(node("ask.field")) <= screen)

        // And read from its first line: growing does not leave the view on the answer's end.
        val conversation = node("ask.conversation")
        val range = conversation.config[SemanticsProperties.VerticalScrollAxisRange]
        assertTrue("the answer is longer than the sheet", range.maxValue() > 0f)
        assertTrue("not scrolled to its end (${range.value()} of ${range.maxValue()})", range.value() < range.maxValue())
        val questionTop = node("ask.turn.latest").positionOnScreen.y
        assertEquals("the question at the top of the conversation", conversation.positionOnScreen.y, questionTop, 2f)
    }

    @Test
    fun `the keyboard opens the sheet to its full height with the field above it, and the page comes back when it goes`() {
        val phone = ScriptedAnswerModel(emptyList())
        show(phone)
        openSheet()
        compose.onNodeWithTag("ask.field").performClick()
        settle()
        assertEquals(true, node("ask.field").config.getOrElse(SemanticsProperties.Focused) { false })
        // A hardware keyboard: the field has the focus and nothing rises.
        assertTrue("half height with no keyboard on the screen (${headerTop()} of $screen)", headerTop() > screen * 0.4f)

        val keyboardHeight = (screen * 0.37f).toInt()
        settle(each = { keyboard(keyboardHeight) }) { headerTop() < screen / 4 }
        assertTrue("full height (${headerTop()} of $screen)", headerTop() < screen / 4)
        val keyboardTop = screen - keyboardHeight
        assertTrue("the field above the keyboard (${bottom(node("ask.field"))}, keyboard at $keyboardTop)", bottom(node("ask.field")) <= keyboardTop)
        assertTrue("the title too (${headerTop()})", headerTop() >= 0f)

        settle(each = { keyboard(null) }) { headerTop() > screen / 3 }
        assertTrue("half height again, the page in view (${headerTop()} of $screen)", headerTop() > screen / 3)
        assertTrue("the field on the screen (${bottom(node("ask.field"))} of $screen)", bottom(node("ask.field")) <= screen)
    }

    @Test
    fun `over a selection, the selected text and the field stay above the keyboard`() {
        val (model, _) = show(ScriptedAnswerModel(emptyList()))
        compose.onRoot().performTouchInput { longClick(page(150f, 150f), durationMillis = 600) }
        waitFor("a selection") { model.selection != null }
        compose.onNodeWithTag("reader.selection.ask").performClick()
        waitFor("the sheet, with the selected text over the field") { exists("ask.highlight.strip") }
        settle()

        val keyboardHeight = (screen * 0.37f).toInt()
        settle(each = { keyboard(keyboardHeight) }) { headerTop() < screen / 4 }
        val keyboardTop = screen - keyboardHeight
        val strip = node("ask.highlight.strip")
        assertTrue("the selected text on the screen (${strip.positionOnScreen.y})", strip.positionOnScreen.y >= 0f)
        assertTrue("the selected text above the keyboard (${bottom(strip)}, keyboard at $keyboardTop)", bottom(strip) <= keyboardTop)
        assertTrue("the field above the keyboard (${bottom(node("ask.field"))}, keyboard at $keyboardTop)", bottom(node("ask.field")) <= keyboardTop)
    }

    // Support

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

    /** The sparkle's sheet, come to rest. */
    private fun openSheet() {
        compose.onNodeWithTag("reader.ask").performClick()
        waitFor("the sheet") { exists("ask.field") }
        settle()
    }

    private val screen: Float get() = compose.activity.resources.displayMetrics.heightPixels.toFloat()

    private val density: Float get() = compose.activity.resources.displayMetrics.density

    /** A point on the page, in dp from its top left. */
    private fun page(x: Float, y: Float) = Offset(x * density, (INSET_TOP + ReaderChrome.BAR_HEIGHT.toFloat() + y) * density)

    private fun exists(tag: String): Boolean = compose.onAllNodes(hasTestTag(tag), useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty()

    private fun node(tag: String): SemanticsNode = compose.onAllNodes(hasTestTag(tag), useUnmergedTree = true).fetchSemanticsNodes().single()

    private fun bottom(node: SemanticsNode): Float = node.positionOnScreen.y + node.size.height

    /** Where the sheet's title is: its top, near the sheet's. */
    private fun headerTop(): Float =
        compose.onAllNodes(hasText("Ask about this book"), useUnmergedTree = true).fetchSemanticsNodes().single().positionOnScreen.y

    /**
     * The insets a keyboard [height] pixels tall brings to the sheet's own
     * window, or those of none: what Robolectric, which draws no keyboard,
     * leaves out.
     */
    private fun keyboard(height: Int?) {
        val view = (node("ask.field").root as ViewRootForTest).view
        val insets = WindowInsetsCompat.Builder()
            .setInsets(WindowInsetsCompat.Type.ime(), Insets.of(0, 0, 0, height ?: 0))
            .setVisible(WindowInsetsCompat.Type.ime(), height != null)
            .build()
        compose.runOnUiThread { ViewCompat.dispatchApplyWindowInsets(view, insets) }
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

    /**
     * The sheet's animations run out, until [condition] or ten seconds: the
     * sheet is a window of its own. [each] runs before every step, the last
     * one too.
     */
    private fun settle(each: () -> Unit = {}, condition: () -> Boolean = { true }) {
        fun step() {
            each()
            compose.mainClock.advanceTimeBy(500)
            compose.waitForIdle()
            shadowOf(Looper.getMainLooper()).idle()
        }
        val deadline = System.currentTimeMillis() + 10_000
        while (true) {
            step()
            if (condition() || System.currentTimeMillis() > deadline) break
            Thread.sleep(25)
        }
        // And once more, for whatever the last frame started.
        step()
    }

    private companion object {
        const val INSET_TOP = 40f

        /**
         * An answer of six paragraphs, taller than the whole sheet. Written for
         * the test, with no capitalised word the answer's spoiler guard would
         * hold it back for.
         */
        val LONG_ANSWER: String = (1..6).joinToString("\n\n") { part ->
            (1..6).joinToString(" ") { line -> "A white rabbit ran past, and this is line $line of part $part of a long answer, there to run on past the foot of a half-height sheet." }
        } + "\nSources: 1"
    }
}
