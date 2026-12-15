package com.benjaminissa.issareader.app.ui.reader

import android.os.Looper
import androidx.activity.ComponentActivity
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assert
import androidx.compose.ui.test.assertTextEquals
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performImeAction
import androidx.compose.ui.test.performTextClearance
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.TestEpub
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import com.benjaminissa.issareader.render.ReaderStyle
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
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * The footer's readout as a toggle, and Contents' Go to page, driven as a
 * finger and TalkBack would. Android's own: the Swift PR's views have no
 * suite. Two of the review's findings are held here — a readout that offers
 * nothing to tap where a tap would change nothing (5), and a failed Go to
 * page that TalkBack is told about (6).
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w402dp-h874dp-xxhdpi")
class BookPagesViewTest {
    @get:Rule
    val compose = createAndroidComposeRule<ComponentActivity>()

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val openings = mutableListOf<ReaderOpening>()

    @After
    fun tearDown() {
        scope.cancel()
        openings.forEach { it.tearDown() }
    }

    private fun paragraphs(prefix: String, count: Int = 40): String = (0 until count).joinToString("") { index ->
        "<p>Sentence $index of the $prefix chapter, long enough to take a line or two of the page.</p>"
    }

    private val estimatedBook: ByteArray
        get() = TestEpub.data(
            chapters = listOf(
                TestEpub.Chapter("one", "One", paragraphs("a")),
                TestEpub.Chapter("two", "Two", paragraphs("b")),
            ),
        )

    private fun model(epub: ByteArray): ReaderModel {
        val opening = ReaderOpening(epub).also { openings += it }
        return opening.model(scope, Dispatchers.Main, scale = compose.activity.resources.displayMetrics.density.toDouble())
    }

    /** The whole reader, as `ReaderViewTest` shows it, over settings the test reads back. */
    private fun showReader(epub: ByteArray, settings: PlaybackSettings): ReaderModel {
        val model = model(epub)
        val defaults = InMemoryKeyValueStore().apply {
            putBoolean(SEEN_COACH_KEY, true)
            putBoolean(SEEN_NARRATION_TIP_KEY, true)
        }
        compose.setContent {
            IssaTheme(darkTheme = false) {
                ReaderView(
                    model, ReaderEnvironment(settings, testFonts, defaults, appScope = scope),
                    onClose = {},
                    insets = ReaderInsets.Edges(40.dp, 24.dp),
                )
            }
        }
        compose.waitUntil(30_000) { model.phase == ReaderModel.Phase.Ready }
        compose.waitForIdle()
        return model
    }

    @Test
    fun `a tap on the readout shows the book page, without laying the chapter out again`() {
        val settings = PlaybackSettings(InMemoryKeyValueStore())
        val model = showReader(estimatedBook, settings)
        compose.waitUntil(30_000) { model.bookPages != null }
        compose.waitForIdle()
        val revision = model.layoutRevision
        val readout = compose.onNodeWithTag("reader.progress")
        readout.assert(SemanticsMatcher("offers book page") { node ->
            node.config.getOrNull(SemanticsActions.OnClick)?.label == "Shows book page"
        })
        readout.assert(SemanticsMatcher.expectValue(SemanticsProperties.ContentDescription, listOf(model.spokenProgressToggle)))

        readout.performClick()
        compose.waitUntil(5_000) { model.style.progressDisplay == ReaderStyle.ProgressDisplay.BOOK_PAGE }
        compose.waitForIdle()
        assertEquals(ReaderStyle.ProgressDisplay.BOOK_PAGE, settings.readerStyle.progressDisplay)
        assertEquals("1 / ${model.bookPages?.totalPages}", model.progressText)
        assertEquals("the page was not laid out again", revision, model.layoutRevision)
        compose.onNodeWithTag("reader.progress").assert(SemanticsMatcher("offers percentage") { node ->
            node.config.getOrNull(SemanticsActions.OnClick)?.label == "Shows book percentage"
        })
    }

    /** Finding 5: where a tap would change nothing, there is nothing to tap, and the setting stays. */
    @Test
    fun `a book with no pages offers no tap, and a tap leaves the setting alone`() {
        val settings = PlaybackSettings(InMemoryKeyValueStore()).apply {
            readerStyle = ReaderStyle(progressDisplay = ReaderStyle.ProgressDisplay.BOOK_PAGE)
        }
        val model = showReader(
            TestEpub.data(chapters = listOf(TestEpub.Chapter("one", "One", "<p>A page of a comic, with only this caption on it.</p>"))),
            settings,
        )
        compose.mainClock.advanceTimeBy(500)
        compose.waitForIdle()
        assertEquals(null, model.bookPages)
        val readout = compose.onNodeWithTag("reader.progress")
        readout.assert(SemanticsMatcher.keyNotDefined(SemanticsActions.OnClick))
        readout.performClick()
        compose.waitForIdle()
        assertEquals(ReaderStyle.ProgressDisplay.BOOK_PAGE, settings.readerStyle.progressDisplay)
    }

    /**
     * The Android review's finding 3: Contents opens at half height, and a
     * keyboard rising for Go to page covered the field at the sheet's top.
     * The sheet grows to its full height when the field takes the focus, so
     * the field and Go sit at the top of the screen, above where a keyboard
     * rises. The keyboard itself is not drawn here: that it clears it is for
     * an emulator to show.
     */
    @Test
    fun `Contents grows to its full height when Go to page takes the focus`() {
        val chapters = (1..30).map { TestEpub.Chapter("c$it", "Chapter $it", paragraphs("c$it", 10)) }
        val model = model(TestEpub.data(chapters = chapters))
        val defaults = InMemoryKeyValueStore().apply {
            putBoolean(SEEN_COACH_KEY, true)
            putBoolean(SEEN_NARRATION_TIP_KEY, true)
        }
        // Asked for once the book is open, as `ReaderScreenshotTest` asks for its sheets.
        val presented = mutableStateOf<ReaderSheetKind?>(null)
        compose.setContent {
            IssaTheme(darkTheme = false) {
                ReaderView(
                    model, ReaderEnvironment(PlaybackSettings(InMemoryKeyValueStore()), testFonts, defaults, appScope = scope),
                    onClose = {},
                    insets = ReaderInsets.Edges(40.dp, 24.dp),
                    presentSheet = presented.value,
                )
            }
        }
        compose.waitUntil(30_000) { model.phase == ReaderModel.Phase.Ready && model.bookPages != null }
        compose.waitForIdle()
        presented.value = ReaderSheetKind.CONTENTS
        // The sheet is a window of its own, attached as the main looper runs.
        fun settle(condition: () -> Boolean = { true }) {
            val deadline = System.currentTimeMillis() + 10_000
            while (true) {
                compose.mainClock.advanceTimeBy(500)
                compose.waitForIdle()
                shadowOf(Looper.getMainLooper()).idle()
                if (condition() || System.currentTimeMillis() > deadline) break
                Thread.sleep(25)
            }
        }
        fun field() = compose.onAllNodesWithTag("contents.goToPage.field", useUnmergedTree = true)
        settle { field().fetchSemanticsNodes().isNotEmpty() }
        settle()
        val screen = compose.activity.resources.displayMetrics.heightPixels.toFloat()
        fun fieldTop(): Float = field().fetchSemanticsNodes().single().positionOnScreen.y
        assertTrue("half height: the field starts below the middle (${fieldTop()} of $screen)", fieldTop() > screen / 2)

        compose.onNodeWithTag("contents.goToPage.field", useUnmergedTree = true).performClick()
        settle { fieldTop() < screen / 4 }
        assertTrue("full height: the field is near the top (${fieldTop()} of $screen)", fieldTop() < screen / 4)
        compose.onNodeWithTag("contents.goToPage.submit", useUnmergedTree = true).assertExists()
    }

    /** Contents' Go to page, with what TalkBack is told. */
    private fun showContents(epub: ByteArray, said: MutableList<String>, dismissed: IntArray): ReaderModel {
        val model = model(epub)
        compose.setContent {
            LaunchedEffect(Unit) { model.open(testPageSize) }
            IssaTheme(darkTheme = false) {
                ChapterListView(model, onSelect = { _, _ -> }, onDismiss = { dismissed[0] += 1 }, announce = { said += it })
            }
        }
        compose.waitUntil(30_000) { model.phase == ReaderModel.Phase.Ready && model.bookPages != null }
        compose.waitForIdle()
        return model
    }

    /**
     * Finding 6: a page the book does not have is said aloud, not only shown.
     * Swift set the footer's text and nothing else, so with focus on Go a
     * TalkBack user could not tell a failure from a jump still under way.
     */
    @Test
    fun `a failed Go to page is announced, and a page that exists closes the sheet`() {
        val said = mutableListOf<String>()
        val dismissed = intArrayOf(0)
        val model = showContents(estimatedBook, said, dismissed)
        val total = checkNotNull(model.bookPages).totalPages
        compose.onNodeWithTag("contents.goToPage.field")
            .assert(SemanticsMatcher.expectValue(SemanticsProperties.ContentDescription, listOf(GoToPageCopy.placeholder(1, total))))
        compose.onNodeWithTag("contents.goToPage.footer").assertTextEquals(GoToPageCopy.ESTIMATED)

        compose.onNodeWithTag("contents.goToPage.field").performTextInput("999")
        compose.onNodeWithTag("contents.goToPage.submit").performClick()
        compose.waitUntil(5_000) { said.isNotEmpty() }
        assertEquals(listOf(GoToPageCopy.NO_MATCH), said)
        assertEquals("the sheet stays", 0, dismissed[0])
        compose.onNodeWithTag("contents.goToPage.footer").assertTextEquals(GoToPageCopy.NO_MATCH)

        // Typing again takes the failure down.
        compose.onNodeWithTag("contents.goToPage.field").performTextClearance()
        compose.onNodeWithTag("contents.goToPage.field").performTextInput("2")
        compose.onNodeWithTag("contents.goToPage.footer").assertTextEquals(GoToPageCopy.ESTIMATED)
        compose.onNodeWithTag("contents.goToPage.field").performImeAction()
        compose.waitUntil(5_000) { dismissed[0] == 1 }
        assertEquals("nothing more was said", 1, said.size)
        assertTrue(model.progressText.isNotEmpty())
    }

    /** A book whose print pages are numbered 601 to 640, as a second volume's are. */
    private val laterVolume: ByteArray
        get() {
            val body = (601..640).joinToString("") { "<p><span id=\"p$it\"/>Page $it of the later volume, long enough to take a line or two.</p>" }
            val list = (601..640).joinToString("") { "<li><a href=\"one.xhtml#p$it\">$it</a></li>" }
            return TestEpub.data(
                chapters = listOf(TestEpub.Chapter("one", "One", body)),
                navExtra = "<nav epub:type=\"page-list\"><ol>$list</ol></nav>",
            )
        }

    /**
     * The Android review's finding 17: a volume numbered from 601 offered
     * "Go to page (1–640)", and every page it named below 601 was "No
     * matching page". The field offers the book's own range.
     */
    @Test
    fun `Go to page offers the book's own range`() {
        val said = mutableListOf<String>()
        val dismissed = intArrayOf(0)
        val model = showContents(laterVolume, said, dismissed)
        val pages = checkNotNull(model.bookPages)
        assertEquals(601, pages.firstPage)
        compose.onNodeWithTag("contents.goToPage.field")
            .assert(SemanticsMatcher.expectValue(SemanticsProperties.ContentDescription, listOf("Go to page (601–640)")))
    }

    @Test
    fun `Go does nothing while the field is empty`() {
        val said = mutableListOf<String>()
        val dismissed = intArrayOf(0)
        showContents(estimatedBook, said, dismissed)
        compose.onNodeWithTag("contents.goToPage.submit").assert(SemanticsMatcher.keyIsDefined(SemanticsProperties.Disabled))
        compose.onNodeWithTag("contents.goToPage.submit").performClick()
        compose.waitForIdle()
        assertEquals(0, dismissed[0])
        assertTrue(said.isEmpty())
    }
}
