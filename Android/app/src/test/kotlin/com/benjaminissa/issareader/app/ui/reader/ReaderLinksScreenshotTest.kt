package com.benjaminissa.issareader.app.ui.reader

import androidx.activity.ComponentActivity
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.app.reader.scrollBy
import com.benjaminissa.issareader.app.reader.scrollSettled
import com.benjaminissa.issareader.app.reader.visit
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import com.benjaminissa.issareader.render.PageLayout
import com.benjaminissa.issareader.render.ReaderStyle
import com.benjaminissa.issareader.render.ReaderTheme
import com.benjaminissa.issareader.ui.IssaTheme
import com.github.takahirom.roborazzi.captureRoboImage
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import org.robolectric.shadows.ShadowLooper
import java.util.concurrent.TimeUnit

/**
 * A footnote over the page and the way back from a linked place, for looking
 * at: each page colour that differs, E-Ink, the smallest phone and the largest,
 * a tablet, and the largest text. Written to `app/build/reader-shots/` when the
 * suite runs with `-Proborazzi.test.record=true`. The book is invented.
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w402dp-h874dp-xxhdpi")
class ReaderLinksScreenshotTest {
    @get:Rule
    val compose = createAndroidComposeRule<ComponentActivity>()

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val openings = mutableListOf<ReaderOpening>()

    @After
    fun tearDown() {
        scope.cancel()
        openings.forEach { it.tearDown() }
    }

    private fun show(
        theme: ReaderTheme = ReaderTheme.PAPER,
        eink: Boolean = false,
        fontScale: Float = 1f,
        fontSize: Double = ReaderStyle().fontSize,
        chapter: Int = LinkedBook.ONE,
        scrolls: Boolean = false,
        fillsScreen: Boolean = false,
    ): ReaderModel {
        val opening = ReaderOpening(LinkedBook.data(), title = "The Harbour Book").also { openings += it }
        val density = compose.activity.resources.displayMetrics.density
        val style = ReaderStyle(theme = theme, fontSize = fontSize, fillsScreen = fillsScreen)
        val model = opening.model(scope, Dispatchers.Main, style = style, scale = density.toDouble())
        val defaults = InMemoryKeyValueStore().apply {
            putBoolean(SEEN_COACH_KEY, true)
            putBoolean(SEEN_NARRATION_TIP_KEY, true)
        }
        val settings = PlaybackSettings(InMemoryKeyValueStore()).apply {
            readerStyle = style
            einkMode = eink
            pageLayout = if (scrolls) PageLayout.SCROLL else PageLayout.PAGES
        }
        compose.setContent {
            CompositionLocalProvider(LocalDensity provides Density(density, fontScale)) {
                IssaTheme(darkTheme = theme.isDark, eink = eink) {
                    ReaderView(model, ReaderEnvironment(settings, testFonts, defaults, appScope = scope), onClose = {}, insets = ReaderInsets.Edges(40.dp, 24.dp))
                }
            }
        }
        compose.waitUntil(30_000) { model.phase == ReaderModel.Phase.Ready }
        compose.waitForIdle()
        compose.runOnIdle { runBlocking { model.go(toChapter = chapter) } }
        compose.waitForIdle()
        return model
    }

    /** Waits with the main thread's own work running, some of which is put off for a moment on purpose. */
    private fun await(condition: () -> Boolean) {
        compose.waitUntil(5_000) {
            ShadowLooper.idleMainLooper(50, TimeUnit.MILLISECONDS)
            compose.waitForIdle()
            condition()
        }
        compose.waitForIdle()
    }

    private fun note(name: String, model: ReaderModel) {
        compose.runOnIdle { model.links.onPage().let { model.links.follow(it[minOf(1, it.lastIndex)].second) } }
        await { model.links.note != null }
        shot("note-$name")
    }

    private fun wayBack(name: String, model: ReaderModel) {
        compose.runOnIdle { runBlocking { model.visit(LinkedBook.THREE, "t20") } }
        shot("wayback-$name")
    }

    private fun shot(name: String) {
        compose.waitForIdle()
        compose.onRoot().captureRoboImage("build/reader-shots/links-$name.png")
    }

    /** A note over a page that scrolls, part of the way down it. */
    private fun scrolledNote(name: String, model: ReaderModel) {
        compose.runOnIdle {
            model.scrollBy(model.scroll.extent.furthest * 0.4)
            model.scrollSettled()
        }
        note("scroll-$name", model)
    }

    /** The way back at the end of a chapter that scrolls, beside what stands there: the last of the notes. */
    private fun scrolledWayBack(name: String, model: ReaderModel) {
        compose.runOnIdle { runBlocking { model.visit(LinkedBook.NOTES, "n${LinkedBook.PARAGRAPHS}", isNote = true) } }
        compose.mainClock.advanceTimeBy(1_000)
        shot("wayback-scroll-$name")
    }

    @Test fun scrolling() = scrolledNote("light", show(scrolls = true))
    @Test fun scrollingNight() = scrolledNote("night", show(theme = ReaderTheme.NIGHT, scrolls = true))
    @Test fun scrollingWayBack() = scrolledWayBack("light", show(scrolls = true))
    @Test fun scrollingWayBackNight() = scrolledWayBack("night", show(theme = ReaderTheme.NIGHT, scrolls = true))
    @Test fun scrollingWayBackFillingTheScreen() = scrolledWayBack("fills", show(scrolls = true, fillsScreen = true))

    @Test
    @Config(qualifiers = "w320dp-h640dp-xhdpi")
    fun scrollingWayBackSmallestLargestText() = scrolledWayBack("320-largest", show(fontScale = 2f, fontSize = 32.0, scrolls = true))

    @Test fun light() = note("light", show())
    @Test fun night() = note("night", show(theme = ReaderTheme.NIGHT))
    @Test fun sepia() = note("sepia", show(theme = ReaderTheme.SEPIA))
    @Test fun eink() = note("eink", show(eink = true))

    @Test
    @Config(qualifiers = "w320dp-h640dp-xhdpi")
    fun smallest() = note("320", show())

    @Test
    @Config(qualifiers = "w320dp-h640dp-xhdpi")
    fun smallestLargestText() = note("320-largest", show(fontScale = 2f, fontSize = 32.0))

    @Test
    @Config(qualifiers = "w320dp-h640dp-xhdpi")
    fun smallestEinkLargestText() = note("320-eink-largest", show(eink = true, fontScale = 2f, fontSize = 32.0))

    @Test
    @Config(qualifiers = "w480dp-h1040dp-xxhdpi")
    fun largest() = note("480", show())

    @Test
    @Config(qualifiers = "w840dp-h400dp-xhdpi")
    fun onItsSide() = note("side", show())

    @Test
    @Config(qualifiers = "w900dp-h1200dp-xhdpi")
    fun tablet() = note("tablet", show())

    @Test fun page() { show(chapter = LinkedBook.TWO); shot("page") }
    @Test fun pageEink() { show(chapter = LinkedBook.TWO, eink = true); shot("page-eink") }

    @Test fun back() = wayBack("light", show())
    @Test fun backNight() = wayBack("night", show(theme = ReaderTheme.NIGHT))
    @Test fun backEink() = wayBack("eink", show(eink = true))

    @Test
    @Config(qualifiers = "w320dp-h640dp-xhdpi")
    fun backSmallest() = wayBack("320-largest", show(fontScale = 2f))
}
