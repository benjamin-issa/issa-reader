package com.benjaminissa.issareader.app.ui.reader

import android.os.Looper
import androidx.activity.ComponentActivity
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.ask.AskCoordinator
import com.benjaminissa.issareader.app.ask.AskHarness
import com.benjaminissa.issareader.app.ask.CountingPlatform
import com.benjaminissa.issareader.app.ask.FakeDownloads
import com.benjaminissa.issareader.app.ask.FakeSearchModel
import com.benjaminissa.issareader.app.ask.HeldEmbedder
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.app.model.SignOutCentre
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.ask.AskIndexStore
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import com.benjaminissa.issareader.testing.Fixtures
import com.benjaminissa.issareader.ui.IssaTheme
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.util.concurrent.TimeUnit
import kotlin.coroutines.EmptyCoroutineContext

/**
 * The mark beside the reader's sparkle while the open book is caught up for
 * the search model: drawn once catch-up has run for a while, said in words
 * to a screen reader, and costing the bar nothing — at 360 dp, the narrowest
 * phone, where E-Ink mode's wider squares leave the row four points to spare.
 *
 * The model under it waits where it would be working, so catch-up is still
 * running when the screen is looked at.
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w360dp-h800dp-xxhdpi")
class ReaderIndexingMarkTest {
    @get:Rule
    val compose = createAndroidComposeRule<ComponentActivity>()

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val directory = AskHarness.temporaryDirectory()
    private val openings = mutableListOf<ReaderOpening>()
    private val held = HeldEmbedder()
    private var coordinator: AskCoordinator? = null

    @After
    fun tearDown() {
        held.releaseAll()
        coordinator?.close()
        scope.cancel()
        openings.forEach { it.tearDown() }
        directory.deleteRecursively()
    }

    private fun show(eink: Boolean): Pair<ReaderModel, AskCoordinator> {
        val defaults = InMemoryKeyValueStore().apply {
            putBoolean(SEEN_COACH_KEY, true)
            putBoolean(SEEN_NARRATION_TIP_KEY, true)
        }
        val settings = PlaybackSettings(InMemoryKeyValueStore(), SignOutCentre()).apply {
            askEnabled = true
            einkMode = eink
        }
        val searchModel = FakeSearchModel(installed = true, embedder = held)
        val ask = AskCoordinator(
            settings = settings,
            platform = CountingPlatform(),
            defaults = defaults,
            scope = scope,
            store = AskIndexStore(directory),
            centre = SignOutCentre(),
            searchModel = searchModel,
            searchModelDownloads = FakeDownloads(searchModel),
            embeddingBatchContext = { EmptyCoroutineContext },
        ).also { coordinator = it }
        ask.checkAvailability()

        val opening = ReaderOpening(Fixtures.epub("alice.epub").readBytes()).also { openings += it }
        val model = opening.model(scope, Dispatchers.Main, scale = compose.activity.resources.displayMetrics.density.toDouble())
        compose.setContent {
            IssaTheme(darkTheme = false, eink = eink) {
                ReaderView(
                    model, ReaderEnvironment(settings, testFonts, defaults, appScope = scope, ask = ask),
                    onClose = {},
                    insets = ReaderInsets.Edges(40.dp, 24.dp),
                )
            }
        }
        waitFor("the book to open") { model.phase == ReaderModel.Phase.Ready }
        waitFor("the phone to say it can answer") { ask.isReady }
        return model to ask
    }

    /** The main thread run until [condition] holds: its queue, and whatever comes back to it from other threads. */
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

    private fun marks() = compose.onAllNodes(hasTestTag("reader.ask.indexing")).fetchSemanticsNodes().size

    private fun bounds(tag: String): Rect = compose.onNodeWithTag(tag).fetchSemanticsNode().boundsInRoot

    /** The bar's tools, by where each one is. */
    private fun bar(): Map<String, Rect> = listOf("reader.ask", "reader.find", "reader.marks", "reader.contents").associateWith(::bounds)

    /**
     * Moves the main thread's clock past the mark's wait and sees it drawn.
     * How long that wait is, to the millisecond, is `EmbeddingSchedulerTest`'s
     * to hold it to, on a clock nothing else moves; this one is the screen's.
     */
    private fun theMarkShows() {
        shadowOf(Looper.getMainLooper()).idleFor(450, TimeUnit.MILLISECONDS)
        waitFor("the mark") { marks() == 1 }
    }

    private fun theMarkComesAndGoes(eink: Boolean) {
        val (model, ask) = show(eink)
        val uuid = model.book.uuid
        val before = bar()
        assertEquals("the book the reader opened is the one indexed", true, ask.isIndexingInBackground(uuid))

        // Catch-up has reached the model, and waits there; the mark follows
        // once it has run for long enough.
        waitFor("catch-up to reach the model") { held.begun.get() > 0 }
        theMarkShows()

        // Said in words, and not a second button over the sparkle.
        val mark = compose.onNodeWithContentDescription("Indexing book for search").fetchSemanticsNode()
        assertNull(mark.config.getOrNull(SemanticsActions.OnClick))
        assertNotNull(compose.onNodeWithTag("reader.ask").fetchSemanticsNode().config.getOrNull(SemanticsActions.OnClick))

        // Nothing in the bar moved for it, and nothing was folded into a menu.
        assertEquals(before, bar())
        compose.onNodeWithTag("reader.more").assertDoesNotExist()
        // It stands between Back and the sparkle's glyph, over neither.
        val density = compose.activity.resources.displayMetrics.density
        val back = compose.onNodeWithContentDescription("Back to the book").fetchSemanticsNode().boundsInRoot
        val sparkle = before.getValue("reader.ask")
        val glyphLeft = sparkle.center.x - 12 * density
        assertTrue("over the Back button: ${mark.boundsInRoot} against $back", mark.boundsInRoot.left >= back.right - 0.5f)
        assertTrue("over the sparkle: ${mark.boundsInRoot} against a glyph from $glyphLeft", mark.boundsInRoot.right <= glyphLeft + 0.5f)
        assertEquals(12 * density, mark.boundsInRoot.width, 0.5f)

        // Leaving the book takes it away, with the batch that was running.
        compose.runOnIdle { ask.readerClosed(uuid) }
        compose.waitForIdle()
        assertEquals(0, marks())
        waitFor("the batch to be stopped") { held.cancelled.get() >= 1 }
    }

    @Test
    fun `the mark shows beside the sparkle while the book is caught up, and moves nothing`() = theMarkComesAndGoes(eink = false)

    /** Forty-eight-point squares: seven of them and the margins leave 4 dp of a 360 dp bar. */
    @Test
    fun `in E-Ink mode the mark stands in the sparkle's own margin, and still moves nothing`() = theMarkComesAndGoes(eink = true)

    @Test
    fun `switching Ask off takes the mark and the sparkle away together`() {
        val (model, ask) = show(eink = false)
        waitFor("catch-up to reach the model") { held.begun.get() > 0 }
        theMarkShows()

        compose.runOnIdle { ask.setEnabled(false) }
        compose.waitForIdle()
        assertEquals(0, marks())
        compose.onNodeWithTag("reader.ask").assertDoesNotExist()
        assertEquals(false, ask.isIndexingInBackground(model.book.uuid))
    }
}
