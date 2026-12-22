package com.benjaminissa.issareader.app.ui.reader

import androidx.activity.ComponentActivity
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.toPixelMap
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.app.ui.shell.FoldedDisplay
import com.benjaminissa.issareader.app.ui.shell.LocalAdaptiveSignals
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import com.benjaminissa.issareader.render.AdaptiveLayout
import com.benjaminissa.issareader.render.ReaderStyle
import com.benjaminissa.issareader.testing.Fixtures
import com.benjaminissa.issareader.ui.IssaTheme
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * Folding a foldable shut and opening it again, mid-chapter, three times over
 * (1.12.1): the reader keeps its place — the same words on screen — and every
 * page it shows is full. The Android twin of the hand check the iPhone Duo's
 * inner display gets in Device Hub, which found the blank page and the walk
 * back to the top of the chapter that shipped in 1.6.0.
 *
 * Begun past the chapter's first spread, since from there a lost place cannot
 * show. The window and the hinge arrive one after the other, as they do on a
 * phone — the new size first, with the old display's fold still published for
 * it, then the fold this display has — so each round lays the chapter out
 * several times, and the stale fold is dropped on the way.
 *
 * In one composition throughout: a fold is the activity's own to handle
 * (`MainActivityConfigChangesTest`), so the model is never opened again.
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w707dp-h905dp-xxhdpi")
class FoldPlaceTest {
    @get:Rule
    val compose = createAndroidComposeRule<ComponentActivity>()

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private var opening: ReaderOpening? = null

    @After
    fun tearDown() {
        scope.cancel()
        opening?.tearDown()
    }

    private val density: Float get() = compose.activity.resources.displayMetrics.density

    /** A Galaxy Z Fold 6: its inner display, and its cover. */
    private data class Display(val width: Dp, val height: Dp)
    private val inner = Display(707.dp, 823.dp)
    private val cover = Display(369.dp, 905.dp)

    private fun size(display: Display) = AdaptiveLayout.Size(display.width.value.toDouble(), display.height.value.toDouble())

    private var display by mutableStateOf(inner)
    private var signals by mutableStateOf(AdaptiveLayout.Signals.NONE)

    /** How much of a stretch of an image, in dp across it, is ink. */
    private fun ink(image: ImageBitmap, fromX: Float, toX: Float): Double {
        val pixels = image.toPixelMap()
        var dark = 0
        var all = 0
        for (x in (fromX * density).toInt() until minOf((toX * density).toInt(), image.width)) {
            for (y in 0 until image.height step 2) {
                val colour = pixels[x, y]
                if ((colour.red + colour.green + colour.blue) / 3 < 0.5f) dark += 1
                all += 1
            }
        }
        return if (all == 0) 0.0 else dark.toDouble() / all
    }

    private fun settle() {
        compose.mainClock.advanceTimeBy(500)
        compose.waitForIdle()
    }

    /** The words at the top of the left page, as the fold walk reads them: its first 40 characters. */
    private fun firstWords(model: ReaderModel): String =
        model.layout!!.spokenText(model.currentPage!!).take(40)

    @Test
    fun `folding and unfolding three times past the first spread keeps the place, and every page is full`() {
        val opened = ReaderOpening(Fixtures.epub("alice.epub").readBytes()).also { opening = it }
        val model = opened.model(scope, Dispatchers.Main, style = ReaderStyle(), scale = density.toDouble())
        val defaults = InMemoryKeyValueStore().apply {
            putBoolean(SEEN_COACH_KEY, true)
            putBoolean(SEEN_NARRATION_TIP_KEY, true)
        }
        val settings = PlaybackSettings(InMemoryKeyValueStore())
        signals = FoldedDisplay.signals(size(inner))
        compose.setContent {
            IssaTheme(darkTheme = false) {
                Box(Modifier.size(display.width, display.height)) {
                    CompositionLocalProvider(LocalAdaptiveSignals provides signals) {
                        ReaderView(
                            model, ReaderEnvironment(settings, testFonts, defaults, appScope = scope),
                            onClose = {},
                            insets = ReaderInsets.Edges(40.dp, 24.dp),
                        )
                    }
                }
            }
        }
        compose.waitUntil(30_000) { model.phase == ReaderModel.Phase.Ready }
        settle()
        assertEquals(2, model.pagesShown)
        // Past the chapter's first spread: the third spread of chapter two.
        compose.runOnIdle { runBlocking { model.go(2) } }
        settle()
        repeat(2) { compose.runOnIdle { runBlocking { model.nextPage() } } }
        settle()
        assertEquals(4, model.pageIndex)
        val chapter = model.chapterIndex
        val anchor = model.currentPage!!.characterRange.location
        val words = firstWords(model)

        repeat(3) { round ->
            val name = "round ${round + 1}"
            // Shut: the cover's window first, the inner display's fold still
            // published, then the cover's word, which is no fold at all.
            display = cover
            settle()
            signals = AdaptiveLayout.Signals.of(size(cover))
            settle()
            assertEquals("$name, shut: one page", 1, model.pagesShown)
            assertNull(model.facingPage)
            assertTrue("$name, shut: the words are on the page", anchor in model.currentPage!!.characterRange)
            assertTrue("$name, shut: the page is blank", ink(compose.onNodeWithTag("reader.page", useUnmergedTree = true).captureToImage(), 24f, 345f) > 0.01)

            // Open: the inner display's window, with no fold yet, then its hinge.
            display = inner
            settle()
            signals = FoldedDisplay.signals(size(inner))
            settle()
            assertEquals("$name, open: two pages", 2, model.pagesShown)
            assertTrue(compose.onAllNodesWithTag("reader.spread", useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty())
            assertEquals("$name: the chapter", chapter, model.chapterIndex)
            assertEquals("$name: the place", anchor, model.currentPage!!.characterRange.location)
            assertEquals("$name: the words at the top", words, firstWords(model))
            val spread = compose.onNodeWithTag("reader.spread", useUnmergedTree = true).captureToImage()
            assertTrue("$name, open: the left page is blank", ink(spread, 24.5f, 329.5f) > 0.01)
            assertTrue("$name, open: the right page is blank", ink(spread, 377.5f, 682.5f) > 0.01)
        }
        assertSame("never opened again", ReaderModel.Phase.Ready, model.phase)
    }

    /**
     * A fold lays the chapter out more than once, and the last of them can keep
     * the page number while changing every word on it. The page was drawn again
     * and TalkBack was left with the words of the layout before, for as long as
     * the reader stayed there (1.13.0, found by the fold walk).
     */
    @Test
    fun `a reflow that keeps the page number is read aloud and counted as it is drawn`() {
        val opened = ReaderOpening(Fixtures.epub("alice.epub").readBytes()).also { opening = it }
        val style = ReaderStyle(progressDisplay = ReaderStyle.ProgressDisplay.CHAPTER_PAGE)
        val model = opened.model(scope, Dispatchers.Main, style = style, scale = density.toDouble())
        val defaults = InMemoryKeyValueStore().apply {
            putBoolean(SEEN_COACH_KEY, true)
            putBoolean(SEEN_NARRATION_TIP_KEY, true)
        }
        val settings = PlaybackSettings(InMemoryKeyValueStore()).apply { readerStyle = style }
        display = cover
        compose.setContent {
            IssaTheme(darkTheme = false) {
                Box(Modifier.size(display.width, display.height)) {
                    ReaderView(
                        model, ReaderEnvironment(settings, testFonts, defaults, appScope = scope),
                        onClose = {},
                        insets = ReaderInsets.Edges(40.dp, 24.dp),
                    )
                }
            }
        }
        compose.waitUntil(30_000) { model.phase == ReaderModel.Phase.Ready }
        settle()
        compose.runOnIdle { runBlocking { model.go(2) } }
        settle()
        val page = model.pageIndex
        val count = model.pageCount
        val words = model.spokenPageText
        assertEquals(words, spoken("reader.page"))
        assertEquals("Page ${page + 1} of $count", spoken("reader.progress"))

        // The window's own last word, after the size the screen was composed at.
        compose.runOnIdle { runBlocking { model.resize(model.pageSize.copy(height = model.pageSize.height / 2)) } }
        settle()
        assertEquals("the page number is kept", page, model.pageIndex)
        assertTrue("the chapter has more pages", model.pageCount > count)
        assertTrue("the page holds fewer words", model.spokenPageText.length < words.length)
        assertEquals("what TalkBack reads is what is drawn", model.spokenPageText, spoken("reader.page"))
        assertEquals("the footer counts the pages there are", "Page ${page + 1} of ${model.pageCount}", spoken("reader.progress"))
    }

    /** What TalkBack is given to say, under a tag. */
    private fun spoken(tag: String): String = compose.onNodeWithTag(tag, useUnmergedTree = true)
        .fetchSemanticsNode().config[SemanticsProperties.ContentDescription].single()
}
