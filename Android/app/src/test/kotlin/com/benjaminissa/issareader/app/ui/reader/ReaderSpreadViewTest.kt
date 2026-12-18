package com.benjaminissa.issareader.app.ui.reader

import androidx.activity.ComponentActivity
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.toPixelMap
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.click
import androidx.compose.ui.test.doubleClick
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.longClick
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.app.ui.shell.FoldedDisplay
import com.benjaminissa.issareader.app.ui.shell.LocalAdaptiveSignals
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import com.benjaminissa.issareader.render.AdaptiveLayout
import com.benjaminissa.issareader.render.PageTurnStyle
import com.benjaminissa.issareader.render.ReaderChrome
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
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * The reader on a foldable's inner display, open flat with its hinge down the
 * middle (1.12.1): a Galaxy Z Fold 6's 707 by 823, where the Standard margin
 * makes two 305-dp pages, 24 dp clear of the hinge each side. Driven as a
 * finger would: the outer strips turn both pages, a held finger and a double
 * tap reach the page they are on, and every style turns at once.
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w707dp-h823dp-xxhdpi")
class ReaderSpreadViewTest {
    @get:Rule
    val compose = createAndroidComposeRule<ComponentActivity>()

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val openings = mutableListOf<ReaderOpening>()
    private var shownSettings: PlaybackSettings? = null

    @After
    fun tearDown() {
        scope.cancel()
        openings.forEach { it.tearDown() }
    }

    private val density: Float get() = compose.activity.resources.displayMetrics.density

    /** The spread's numbers at the Standard margin, as `ReaderLayoutTest` has them. */
    private val leftX = 24.5f
    private val rightX = 377.5f
    private val pageWidth = 305f

    /**
     * A read-along of forty sentences, one to a paragraph: several pages at a
     * spread's width, which the read-along fixture's one page is not.
     */
    private fun narratedBook(): ByteArray {
        val ids = (0 until 40).map { "s$it" }
        val body = ids.joinToString("") { id ->
            "<p><span id=\"$id\">Sentence ${id.drop(1)} of the chapter, long enough to take a line or two of the page.</span></p>"
        }
        return com.benjaminissa.issareader.app.TestEpub.data(
            title = "A Read-Along",
            chapters = listOf(com.benjaminissa.issareader.app.TestEpub.Chapter("one", "One", body, narrated = ids)),
            audio = com.benjaminissa.issareader.app.SilentAudio.wav(60),
        )
    }

    private fun show(
        fixture: java.io.File = Fixtures.epub("alice.epub"),
        narrated: Boolean = false,
        epub: ByteArray? = null,
        turn: PageTurnStyle = PageTurnStyle.SLIDE,
        folded: Boolean = true,
        prepare: suspend (ReaderModel) -> Unit = {},
    ): ReaderModel {
        val opening = ReaderOpening(epub ?: fixture.readBytes(), narrated = narrated).also { openings += it }
        val model = opening.model(scope, Dispatchers.Main, style = ReaderStyle(), scale = density.toDouble())
        val defaults = InMemoryKeyValueStore().apply {
            putBoolean(SEEN_COACH_KEY, true)
            putBoolean(SEEN_NARRATION_TIP_KEY, true)
        }
        val settings = PlaybackSettings(InMemoryKeyValueStore()).apply { pageTurn = turn }
        shownSettings = settings
        compose.setContent {
            IssaTheme(darkTheme = false) {
                val reader = @androidx.compose.runtime.Composable {
                    ReaderView(
                        model, ReaderEnvironment(settings, testFonts, defaults, appScope = scope),
                        onClose = {},
                        insets = ReaderInsets.Edges(INSET_TOP.dp, INSET_BOTTOM.dp),
                    )
                }
                if (folded) {
                    FoldedDisplay { reader() }
                } else {
                    CompositionLocalProvider(LocalAdaptiveSignals provides AdaptiveLayout.Signals.NONE) { reader() }
                }
            }
        }
        compose.waitUntil(30_000) { model.phase == ReaderModel.Phase.Ready }
        compose.waitForIdle()
        compose.runOnIdle { runBlocking { prepare(model) } }
        compose.waitForIdle()
        return model
    }

    /** A point on the page, in dp from the window's left and from the top of the text. */
    private fun page(x: Float, y: Float = 300f) = Offset(x * density, (INSET_TOP + ReaderChrome.BAR_HEIGHT.toFloat() + y) * density)

    private fun tap(x: Float, y: Float = 300f) {
        compose.onRoot().performTouchInput { click(page(x, y)) }
        compose.mainClock.advanceTimeBy(400)
        compose.waitForIdle()
    }

    /** How much of a stretch of the spread, in dp across it, is ink: the share of its pixels darker than half grey. */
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

    @Test
    fun `the inner display open flat shows two pages, and neither is blank`() {
        val model = show { it.go(2) }
        assertEquals(2, model.pagesShown)
        val facing = checkNotNull(model.facingPage)
        assertEquals(model.pageIndex + 1, facing.index)
        assertTrue("one page, not a spread", compose.onAllNodesWithTag("reader.page", useUnmergedTree = true).fetchSemanticsNodes().isEmpty())
        val image = compose.onNodeWithTag("reader.spread", useUnmergedTree = true).captureToImage()
        assertEquals("the spread is the window's width", 707f * density, image.width.toFloat(), density)
        val left = ink(image, leftX, leftX + pageWidth)
        val right = ink(image, rightX, rightX + pageWidth)
        assertTrue("the left page is blank ($left)", left > 0.01)
        assertTrue("the right page is blank ($right)", right > 0.01)
        // And the hinge keeps clear of both.
        assertEquals(0.0, ink(image, leftX + pageWidth + 2, rightX - 2), 0.0)
    }

    @Test
    fun `the outer strips turn both pages, forward and back`() {
        val model = show { it.go(2) }
        tap(695f)
        compose.waitUntil(5_000) { model.pageIndex == 2 }
        assertEquals(3, model.facingPage?.index)
        tap(12f)
        compose.waitUntil(5_000) { model.pageIndex == 0 }
        // The middle, beside the hinge on either side, is the chrome's.
        tap(330f)
        assertFalse(model.chromeVisible)
        tap(380f)
        assertTrue(model.chromeVisible)
        assertEquals(0, model.pageIndex)
    }

    /** By identity: a held finger selects on the page it is held on, the left page's text or the right's. */
    @Test
    fun `holding a finger selects on the page it is on, left or right`() {
        val model = show { it.go(2) }
        val left = model.currentPage!!
        val right = model.facingPage!!

        compose.onRoot().performTouchInput { longClick(page(rightX + 120f, 150f), durationMillis = 600) }
        compose.waitForIdle()
        val onRight = checkNotNull(model.selection) { "nothing selected on the right page" }
        assertTrue("the right page's words", onRight.intersection(right.characterRange).length > 0)
        assertEquals("none of the left page's", 0, onRight.intersection(left.characterRange).length)
        tap(380f)

        compose.onRoot().performTouchInput { longClick(page(leftX + 120f, 150f), durationMillis = 600) }
        compose.waitForIdle()
        val onLeft = checkNotNull(model.selection) { "nothing selected on the left page" }
        assertTrue("the left page's words", onLeft.intersection(left.characterRange).length > 0)
        assertEquals("none of the right page's", 0, onLeft.intersection(right.characterRange).length)
    }

    /** By identity: the sentence a double tap plays is the one under the finger on the right page. */
    @Test
    fun `a double tap on the right page plays a sentence of the right page`() {
        val model = show(narrated = true, epub = narratedBook())
        compose.waitUntil(10_000) { model.readalong != null }
        val right = checkNotNull(model.facingPage) { "the read-along has to run to a second page" }
        compose.onRoot().performTouchInput { doubleClick(page(rightX + 120f, 120f)) }
        compose.waitUntil(5_000) { model.activeFragmentId != null }
        val fragment = model.activeFragmentId!!
        assertEquals("the sentence is the right page's", right.index, model.layout?.pageContainingFragment(fragment)?.index)
        model.readalong?.player?.pause()
    }

    /** Slide, Cover and Curl move one page across the width of one; a spread is two, and changes at once. */
    @Test
    fun `every style turns a spread at once, without the page track`() {
        val model = show { it.go(2) }
        for ((turned, style) in PageTurnStyle.entries.withIndex()) {
            shownSettings!!.pageTurn = style
            compose.waitForIdle()
            tap(695f)
            compose.waitUntil(5_000) { model.pageIndex == 2 * (turned + 1) }
            assertTrue("$style drew the page track", compose.onAllNodesWithTag("reader.page", useUnmergedTree = true).fetchSemanticsNodes().isEmpty())
            assertTrue("$style lost the spread", compose.onAllNodesWithTag("reader.spread", useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty())
        }
    }

    /** TalkBack reads the spread as one page, both pages' words, and says which two it is. */
    @Test
    fun `TalkBack hears both pages`() {
        val model = show { it.go(2) }
        val node = compose.onNodeWithTag("reader.spread", useUnmergedTree = true).fetchSemanticsNode()
        val said = node.config.getOrNull(SemanticsProperties.ContentDescription)?.joinToString("") ?: ""
        val layout = model.layout!!
        assertTrue(said.startsWith(layout.spokenText(model.currentPage!!)))
        assertTrue(said.endsWith(layout.spokenText(model.facingPage!!)))
        val place = node.config.getOrNull(SemanticsProperties.StateDescription) ?: ""
        assertTrue(place, place.startsWith("Pages ${model.pageIndex + 1} and ${model.pageIndex + 2} of "))
    }

    /** A window this size with no hinge — a tablet's — is one page, as it always was. */
    @Test
    fun `the same window with no hinge keeps one page`() {
        val model = show(folded = false) { it.go(2) }
        assertEquals(1, model.pagesShown)
        assertTrue(compose.onAllNodesWithTag("reader.page", useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty())
        assertTrue(compose.onAllNodesWithTag("reader.spread", useUnmergedTree = true).fetchSemanticsNodes().isEmpty())
        tap(695f)
        compose.waitUntil(5_000) { model.pageIndex == 1 }
    }

    private companion object {
        const val INSET_TOP = 40f
        const val INSET_BOTTOM = 24f
    }
}
