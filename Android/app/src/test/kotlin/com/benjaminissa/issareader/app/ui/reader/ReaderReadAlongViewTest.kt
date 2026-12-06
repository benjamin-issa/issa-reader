package com.benjaminissa.issareader.app.ui.reader

import androidx.activity.ComponentActivity
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toPixelMap
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.assertTextEquals
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.click
import androidx.compose.ui.test.getBoundsInRoot
import androidx.compose.ui.test.isPopup
import androidx.compose.ui.test.isRoot
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.height
import androidx.compose.ui.unit.width
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import com.benjaminissa.issareader.core.download.ReadAlongOffer
import com.benjaminissa.issareader.core.download.ReadAlongTipPolicy
import com.benjaminissa.issareader.render.ReaderChrome
import com.benjaminissa.issareader.render.ReaderStyle
import com.benjaminissa.issareader.render.ReaderTheme
import com.benjaminissa.issareader.testing.Fixtures
import com.benjaminissa.issareader.ui.IssaTheme
import com.benjaminissa.issareader.ui.color
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import kotlin.math.cos
import kotlin.math.roundToInt
import kotlin.math.sin

/**
 * The read-along's row, ring and tip as the reader's screen draws them, and
 * the taps that bring the tip up, driven as a finger would.
 *
 * The offer is staged (`ReaderModel.stagedReadAlongOffer`): what the app makes
 * of a real download is `ReadAlongInReaderTest`'s, and this is what the screen
 * makes of an offer.
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w402dp-h874dp-xxhdpi")
class ReaderReadAlongViewTest {
    @get:Rule
    val compose = createAndroidComposeRule<ComponentActivity>()

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val openings = mutableListOf<ReaderOpening>()
    private val defaults = InMemoryKeyValueStore().apply {
        putBoolean(SEEN_COACH_KEY, true)
        putBoolean(SEEN_NARRATION_TIP_KEY, true)
    }

    @After
    fun tearDown() {
        scope.cancel()
        openings.forEach { it.tearDown() }
    }

    private fun show(offer: ReadAlongOffer?, prepare: suspend (ReaderModel) -> Unit = {}): ReaderModel {
        val opening = ReaderOpening(Fixtures.epub("alice.epub").readBytes()).also { openings += it }
        val density = compose.activity.resources.displayMetrics.density.toDouble()
        val model = opening.model(scope, Dispatchers.Main, style = ReaderStyle(), scale = density)
        val settings = PlaybackSettings(InMemoryKeyValueStore())
        compose.setContent {
            IssaTheme(darkTheme = false) {
                ReaderView(
                    model, ReaderEnvironment(settings, testFonts, defaults, appScope = scope),
                    onClose = {}, insets = ReaderInsets.Edges(INSET_TOP.dp, 24.dp),
                )
            }
        }
        compose.waitUntil(30_000) { model.phase == ReaderModel.Phase.Ready }
        compose.waitForIdle()
        compose.runOnIdle {
            runBlocking {
                model.go(2)
                model.stagedReadAlongOffer = offer
                prepare(model)
            }
        }
        compose.waitForIdle()
        return model
    }

    private val density: Float get() = compose.activity.resources.displayMetrics.density

    /** A spot in the middle of the page's width, [y] dp down it, in pixels from the window's top-left. */
    private fun spot(y: Float): Offset = Offset(201f * density, (INSET_TOP + ReaderChrome.BAR_HEIGHT.toFloat() + y) * density)

    /**
     * Taps one spot of the page, one tap after another, as fast as a finger
     * trying a double tap and then once more.
     */
    private fun tap(times: Int, y: Float = 300f) {
        compose.onAllNodes(isRoot())[0].performTouchInput { repeat(times) { click(spot(y)) } }
        compose.waitForIdle()
    }

    private fun description(tag: String): String? =
        compose.onNodeWithTag(tag).fetchSemanticsNode().config.getOrNull(SemanticsProperties.ContentDescription)?.joinToString()

    // The row

    @Test
    fun `a book with nothing on offer keeps its Contents button`() {
        show(offer = null)
        compose.onNodeWithTag("reader.contents").assertExists()
        compose.onNodeWithTag("reader.more").assertDoesNotExist()
    }

    @Test
    fun `an offer gives the bar its menu, with the read-along's row and its size directly under Contents`() {
        show(available)
        compose.onNodeWithTag("reader.contents").assertDoesNotExist()
        assertEquals("More", description("reader.more"))
        compose.onNodeWithTag("reader.readAlongRing").assertDoesNotExist()

        compose.onNodeWithTag("reader.more").performClick()
        compose.waitForIdle()

        compose.onNodeWithText("Download Read-Along").assertExists()
        compose.onNodeWithText("312 MB").assertExists()
        val contents = compose.onNodeWithTag("reader.menu.contents").getBoundsInRoot()
        val row = compose.onNodeWithTag("reader.readAlong").getBoundsInRoot()
        assertTrue("the read-along's row is not under Contents", row.top >= contents.bottom - 1.dp)
        assertTrue("with a second line the row is taller than Contents", row.height > contents.height)

        // Chosen, the menu closes.
        compose.onNodeWithTag("reader.readAlong").performClick()
        compose.waitForIdle()
        compose.onNodeWithTag("reader.readAlong").assertDoesNotExist()
    }

    @Test
    fun `once it is on the device the row switches to it`() {
        show(ReadAlongOffer.Ready)
        compose.onNodeWithTag("reader.more").performClick()
        compose.waitForIdle()
        compose.onNodeWithText("Switch to Read-Along").assertExists()
    }

    // The ring

    /**
     * Colour cannot be asserted from the semantics tree, so the ring's is
     * read off the screen: the accent where the download has got to, and the
     * page's ink at 14 % where it has not.
     */
    @Test
    fun `while it downloads the menu button says so, is ringed in the accent as far as it has got, and the row cancels`() {
        show(downloading)
        assertEquals("More. Read-along downloading, 42 percent", description("reader.more"))

        val ring = compose.onNodeWithTag("reader.readAlongRing").captureToImage().toPixelMap()
        val radius = ReadAlongMetrics.ringRadius.value * density
        fun at(degrees: Double): Color {
            val angle = Math.toRadians(degrees)
            return ring[(ring.width / 2f + radius * sin(angle)).roundToInt(), (ring.height / 2f - radius * cos(angle)).roundToInt()]
        }
        val accent = ReaderTheme.PAPER.accent.color
        val ground = ring[2, 2]
        // 42 % is 151 degrees round from twelve o'clock.
        for (degrees in listOf(20.0, 90.0, 140.0)) {
            assertEquals("the ring is not the accent at $degrees degrees", accent, at(degrees))
        }
        for (degrees in listOf(180.0, 270.0, 340.0)) {
            val track = at(degrees)
            assertNotEquals("the ring runs past the download at $degrees degrees", accent, track)
            assertNotEquals("no track at $degrees degrees", ground, track)
            assertTrue("the track is not the page's ink, faint: $track", track.red < ground.red && track.red > 0.75f)
        }

        compose.onNodeWithTag("reader.more").performClick()
        compose.waitForIdle()
        compose.onNodeWithText("Cancel Download").assertExists()
        compose.onNodeWithText("Read-along · 42% of 312 MB").assertExists()
    }

    // The tip

    @Test
    fun `three taps on one spot bring up the tip and the bar it points at, and closing it starts an hour's quiet`() {
        val model = show(available) { it.toggleChrome() }
        assertFalse(model.chromeVisible)

        // Two taps are a double tap tried once: the bars come and go, as they always did.
        tap(2)
        assertFalse(model.showsReadAlongTip)
        assertFalse(model.chromeVisible)
        compose.onNodeWithTag("reader.readAlongTip").assertDoesNotExist()

        // Three, on a spot of their own.
        tap(3, y = 480f)

        assertTrue("three taps on one spot did not bring up the tip", model.showsReadAlongTip)
        assertTrue("the tip points at the bar's menu button, and the bar is away", model.chromeVisible)
        compose.onNodeWithTag("reader.readAlongTip").assertExists()
        compose.onNodeWithText("Listen with the read-along").assertExists()
        compose.onNodeWithText("Only the ebook is on this device. Download the read-along to hear this book read aloud.").assertExists()
        compose.onNodeWithTag("reader.readAlongTip.download").assertTextEquals("Download · 312 MB")
        assertEquals("Close", description("reader.readAlongTip.close"))

        // The card hangs under the menu button, 12 from the window's right edge.
        val card = compose.onNodeWithTag("reader.readAlongTip").getBoundsInRoot()
        assertEquals(308.dp, card.width)

        compose.onNodeWithTag("reader.readAlongTip.close").performClick()
        compose.waitForIdle()

        assertFalse(model.showsReadAlongTip)
        compose.onNodeWithTag("reader.readAlongTip").assertDoesNotExist()
        val dismissedAt = defaults.getString(ReadAlongTipPolicy.DISMISSED_AT_KEY)?.toDoubleOrNull()
        assertTrue("closing the tip did not start its quiet hour: $dismissedAt", dismissedAt != null && dismissedAt > 1_700_000_000)

        // Inside the hour more tapping does nothing special: the bars toggle.
        val before = model.chromeVisible
        tap(3)
        assertFalse(model.showsReadAlongTip)
        assertNotEquals("the taps no longer toggled the bars", before, model.chromeVisible)
        // And the row works the whole time.
        if (!model.chromeVisible) compose.runOnIdle { model.showChrome() }
        compose.onNodeWithTag("reader.more").performClick()
        compose.waitForIdle()
        compose.onNodeWithText("Download Read-Along").assertExists()
    }

    @Test
    fun `a tap beside the tip closes it, and its Download takes it down too`() {
        val model = show(available)
        compose.runOnIdle { model.presentReadAlongTip() }
        compose.waitForIdle()
        compose.onNodeWithTag("reader.readAlongTip").assertExists()

        // In the tip's own window, below the card.
        compose.onNode(isPopup()).performTouchInput { click(Offset(width / 2f, height - 6f)) }
        compose.waitForIdle()
        assertFalse("a tap outside the card left the tip up", model.showsReadAlongTip)
        compose.onNodeWithTag("reader.readAlongTip").assertDoesNotExist()

        compose.runOnIdle { model.presentReadAlongTip() }
        compose.waitForIdle()
        // A tap on the card's own words is not one outside it.
        compose.onNodeWithText("Listen with the read-along").performClick()
        compose.waitForIdle()
        assertTrue(model.showsReadAlongTip)

        compose.onNodeWithTag("reader.readAlongTip.download").performClick()
        compose.waitForIdle()
        assertFalse(model.showsReadAlongTip)
        compose.onNodeWithTag("reader.readAlongTip").assertDoesNotExist()
    }

    @Test
    fun `the tip goes when there is no longer a download to ask for`() {
        val model = show(available)
        compose.runOnIdle { model.presentReadAlongTip() }
        compose.waitForIdle()
        compose.onNodeWithTag("reader.readAlongTip").assertExists()

        // Started from the book's own screen meanwhile.
        compose.runOnIdle { model.stagedReadAlongOffer = downloading }
        compose.waitForIdle()
        assertFalse("the tip stayed up over a download already running", model.showsReadAlongTip)
        compose.onNodeWithTag("reader.readAlongTip").assertDoesNotExist()
        compose.onNodeWithTag("reader.readAlongRing").assertExists()
    }

    // The notice

    @Test
    fun `when the download finishes the page says so, with Listen beside the words`() {
        val model = show(downloading)
        // On the test's own clock, so the notice's eight seconds pass only when told to.
        compose.mainClock.autoAdvance = false
        compose.runOnIdle {
            model.stagedReadAlongOffer = ReadAlongOffer.Ready
            Snapshot.sendApplyNotifications()
        }
        compose.mainClock.advanceTimeBy(600)

        compose.onNodeWithText("Read-along ready").assertExists()
        compose.onNodeWithTag("reader.notice.action").assertTextEquals("Listen")
        val button = compose.onNodeWithTag("reader.notice.action").getBoundsInRoot()
        assertTrue("Listen is not tall enough to reach: ${button.height}", button.height >= 48.dp)
        compose.onNodeWithTag("reader.readAlongRing").assertDoesNotExist()
        // Still there after the five seconds a plain notice gets.
        compose.mainClock.advanceTimeBy(5_000)
        compose.onNodeWithTag("reader.notice.action").assertExists()

        compose.onNodeWithTag("reader.notice.action").performClick()
        compose.mainClock.autoAdvance = true
        compose.waitUntil(30_000) { model.chapterNotice == null && model.phase == ReaderModel.Phase.Ready }
        assertNull(model.chapterNotice)
    }

    private companion object {
        const val INSET_TOP = 40f
        val available = ReadAlongOffer.Available(312_000_000)
        val downloading = ReadAlongOffer.Downloading(0.42, 131_040_000, 312_000_000)
    }
}
