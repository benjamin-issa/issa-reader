package com.benjaminissa.issareader.app.ui.reader

import android.graphics.Bitmap
import androidx.activity.ComponentActivity
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.app.reader.scrollBy
import com.benjaminissa.issareader.app.reader.scrollSettled
import com.benjaminissa.issareader.app.reader.scrollWindow
import com.benjaminissa.issareader.app.ui.SettingsFixture
import com.benjaminissa.issareader.app.ui.settings.ReadingSettingsScreen
import com.benjaminissa.issareader.app.ui.shell.LocalAppEnvironment
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import com.benjaminissa.issareader.core.model.Annotation
import com.benjaminissa.issareader.render.PageLayout
import com.benjaminissa.issareader.render.ReaderStyle
import com.benjaminissa.issareader.render.ReaderTheme
import com.benjaminissa.issareader.render.android.PageDrawing
import com.benjaminissa.issareader.testing.Fixtures
import com.benjaminissa.issareader.ui.IssaTheme
import com.benjaminissa.issareader.ui.color
import com.github.takahirom.roborazzi.ExperimentalRoborazziApi
import com.github.takahirom.roborazzi.captureRoboImage
import com.github.takahirom.roborazzi.captureScreenRoboImage
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import kotlin.math.abs
import kotlin.math.ceil

/**
 * A chapter that scrolls, as the phone draws it: the pictures to look at, in
 * `app/build/reader-shots/`, and the one thing about them a test can see that
 * an eye can miss, a line where two pieces of the chapter meet.
 */
@OptIn(ExperimentalRoborazziApi::class)
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w402dp-h874dp-xxhdpi")
class ReaderScrollScreenshotTest {
    @get:Rule
    val compose = createAndroidComposeRule<ComponentActivity>()

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val openings = mutableListOf<ReaderOpening>()
    private val realClock = ScrollingPage.clock

    @Before
    fun setUp() {
        ScrollingPage.clock = { compose.mainClock.currentTime / 1000.0 }
    }

    @After
    fun tearDown() {
        ScrollingPage.clock = realClock
        scope.cancel()
        openings.forEach { it.tearDown() }
    }

    private val density: Float get() = compose.activity.resources.displayMetrics.density

    private fun show(theme: ReaderTheme = ReaderTheme.PAPER, style: ReaderStyle = ReaderStyle(theme = theme), chapter: Int = 2, seenCoach: Boolean = true): ReaderModel {
        val opening = ReaderOpening(Fixtures.epub("alice.epub").readBytes(), title = "Alice's Adventures in Wonderland").also { openings += it }
        val model = opening.model(scope, Dispatchers.Main, scale = density.toDouble())
        val defaults = InMemoryKeyValueStore().apply {
            putBoolean(SEEN_COACH_KEY, seenCoach)
            putBoolean(SEEN_NARRATION_TIP_KEY, true)
        }
        val settings = PlaybackSettings(InMemoryKeyValueStore()).apply {
            pageLayout = PageLayout.SCROLL
            readerStyle = style
        }
        compose.setContent {
            IssaTheme(darkTheme = theme.isDark) {
                ReaderView(model, ReaderEnvironment(settings, testFonts, defaults, appScope = scope), onClose = {}, insets = ReaderInsets.Edges(40.dp, 24.dp, null))
            }
        }
        compose.waitUntil(30_000) { model.phase == ReaderModel.Phase.Ready }
        compose.waitForIdle()
        compose.runOnIdle { runBlocking { model.go(toChapter = chapter) } }
        rest()
        return model
    }

    private fun rest() {
        compose.waitForIdle()
        compose.mainClock.advanceTimeBy(1_000)
        compose.waitForIdle()
    }

    private fun scroll(model: ReaderModel, by: Double) {
        compose.runOnIdle {
            model.scrollBy(by)
            model.scrollSettled()
        }
        rest()
    }

    private fun shot(name: String) {
        compose.waitForIdle()
        compose.onRoot().captureRoboImage("build/reader-shots/scroll-$name.png")
    }

    /** A finger drawn [by] dp up from near the foot of the page, or down from near its top, and still there. */
    private fun pull(by: Float) = compose.onRoot().performTouchInput {
        down(Offset(centerX, if (by > 0) height * 0.7f else height * 0.2f))
        repeat(16) { moveBy(Offset(0f, -by * density / 16), delayMillis = 24) }
    }

    @Test
    fun light() {
        val model = show()
        shot("top")
        scroll(model, 1000.0 * density)
        shot("middle")
        scroll(model, 1e9)
        shot("end")
        pull(90f)
        shot("pulling")
        compose.onRoot().performTouchInput { repeat(8) { moveBy(Offset(0f, -14f * density), delayMillis = 24) } }
        shot("armed")
    }

    @Test
    fun back() {
        show()
        pull(-90f)
        shot("back-pulling")
        compose.onRoot().performTouchInput { repeat(8) { moveBy(Offset(0f, 14f * density), delayMillis = 24) } }
        shot("back-armed")
    }

    @Test
    fun night() {
        val model = show(ReaderTheme.NIGHT)
        scroll(model, 1e9)
        pull(220f)
        shot("night-armed")
    }

    @Test
    @Config(qualifiers = "w320dp-h568dp-xhdpi")
    fun smallest() = ends("smallest")

    @Test
    @Config(qualifiers = "w448dp-h998dp-xxhdpi")
    fun largest() = ends("largest")

    @Test
    @Config(qualifiers = "w1280dp-h800dp-xhdpi")
    fun tablet() = ends("tablet")

    @Test
    @Config(qualifiers = "w402dp-h874dp-xxhdpi", fontScale = 2f)
    fun largestText() = ends("largest-text", ReaderStyle(fontSize = 34.0))

    /** The text under the bars, which stand on what is behind them. */
    @Test
    fun fillsTheScreen() = ends("fills-screen", ReaderStyle(fillsScreen = true))

    @Test
    fun fillsTheScreenAtNight() = ends("fills-screen-night", ReaderStyle(theme = ReaderTheme.NIGHT, fillsScreen = true), ReaderTheme.NIGHT)

    private fun ends(name: String, style: ReaderStyle = ReaderStyle(), theme: ReaderTheme = ReaderTheme.PAPER) {
        val model = show(theme, style)
        scroll(model, 600.0 * density)
        shot("$name-middle")
        scroll(model, 1e9)
        pull(220f)
        shot("$name-armed")
    }

    @Test
    fun coach() {
        show(seenCoach = false)
        shot("coach")
    }

    /** The Aa sheet, with the layout under the page colour it is also one of for every book. */
    @Test
    fun typography() {
        show()
        compose.onNodeWithContentDescription("Text options for this book").performClick()
        rest()
        captureScreenRoboImage("build/reader-shots/scroll-typography.png")
    }

    @Test
    @Config(qualifiers = "w402dp-h1960dp-xxhdpi")
    fun settings() {
        val fixture = SettingsFixture().withLibrary().withLocalBooks()
        try {
            fixture.settings.pageLayout = PageLayout.SCROLL
            compose.setContent {
                IssaTheme(darkTheme = false) {
                    CompositionLocalProvider(LocalAppEnvironment provides fixture.environment) {
                        ReadingSettingsScreen(fixture.settings, onBack = {}, onOpenLicences = {}, reduceMotion = false)
                    }
                }
            }
            shot("settings")
        } finally {
            fixture.close()
        }
    }

    /** With the chapter under way: the old one going up, the next coming from below. */
    @Test
    fun between() {
        val model = show()
        scroll(model, 1e9)
        pull(220f)
        compose.mainClock.autoAdvance = false
        compose.onRoot().performTouchInput {
            advanceEventTime(200)
            up()
        }
        compose.mainClock.advanceTimeBy(140)
        compose.onRoot().captureRoboImage("build/reader-shots/scroll-between.png")
        compose.mainClock.autoAdvance = true
        rest()
        assertEquals(3, model.chapterIndex)
    }

    /**
     * What the pieces come to on screen is what the same stretch of the chapter
     * drawn in one go would be, to the pixel: words, a highlight and a
     * selection running over the join.
     */
    @Test
    fun `where two pieces meet there is nothing to see`() {
        val model = show()
        val seam = checkNotNull(model.layout).pages[2]
        compose.runOnIdle {
            runBlocking {
                model.go(toChapter = 2, charOffset = seam.characterRange.location - 160, marking = 330)
                checkNotNull(model.annotate(Annotation.Kind.HIGHLIGHT))
                model.go(toChapter = 2, charOffset = seam.characterRange.location - 60, marking = 90)
            }
        }
        scroll(model, seam.yOffset - 300.0 * density - model.scroll.top)
        // Nothing over the page but the page.
        compose.runOnIdle { model.toggleChrome() }
        rest()
        shot("seam")
        val drawn = compose.onNodeWithTag("reader.scroll").captureToImage().asAndroidBitmap().copy(Bitmap.Config.ARGB_8888, false)
        // On the whole pixel the chapter stands on.
        val window = checkNotNull(model.scrollWindow).copy(yOffset = model.scroll.drawnTop.toDouble())
        val whole = Bitmap.createBitmap(drawn.width, drawn.height, Bitmap.Config.ARGB_8888)
        val canvas = android.graphics.Canvas(whole)
        canvas.drawColor(model.style.theme.background.color.toArgb())
        canvas.translate(model.style.pageMargin.toFloat() * density, 0f)
        val layout = checkNotNull(model.layout)
        val snapshot = model.snapshot(layout, window)
        PageDrawing.draw(canvas, layout, window, snapshot.marks(), theme = null, style = snapshot.highlightStyle)

        // The lines either side of the join, and not the ones cut by the view's own edges.
        val join = seam.yOffset.toInt() - model.scroll.drawnTop
        var differing = 0
        // The width of the column, which is all a page draws in either layout.
        val left = ceil(model.style.pageMargin * density).toInt()
        for (y in join - 260 until join + 260) for (x in left until drawn.width - left) {
            if (apart(drawn.getPixel(x, y), whole.getPixel(x, y)) > 24) differing += 1
        }
        if (differing >= 40) saved(drawn, whole)
        assertTrue("$differing pixels differ either side of the join at $join", differing < 40)
    }

    /** What to look at when it fails. */
    private fun saved(vararg pictures: Bitmap) = pictures.forEachIndexed { index, picture ->
        java.io.File("build/reader-shots/scroll-seam-$index.png").apply { parentFile?.mkdirs() }.outputStream().use {
            picture.compress(Bitmap.CompressFormat.PNG, 100, it)
        }
    }

    private fun apart(a: Int, b: Int): Int =
        maxOf(abs((a shr 16 and 255) - (b shr 16 and 255)), abs((a shr 8 and 255) - (b shr 8 and 255)), abs((a and 255) - (b and 255)))
}
