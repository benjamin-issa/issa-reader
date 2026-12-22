package com.benjaminissa.issareader.app.ui.reader

import androidx.activity.ComponentActivity
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.click
import androidx.compose.ui.test.doubleClick
import androidx.compose.ui.test.getBoundsInRoot
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performCustomAccessibilityActionWithLabel
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.swipeDown
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.app.reader.isVisiting
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import com.benjaminissa.issareader.epub.BookLink
import com.benjaminissa.issareader.render.ReaderChrome
import com.benjaminissa.issareader.render.ReaderStyle
import com.benjaminissa.issareader.ui.IssaTheme
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import org.robolectric.shadows.ShadowLooper
import java.util.concurrent.TimeUnit

/**
 * The book's links on the reader's own screen: the note's panel over the page,
 * the way back from a linked place, and what the back gesture closes first.
 */
@OptIn(ExperimentalTestApi::class)
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w402dp-h874dp-xxhdpi")
class ReaderLinksViewTest {
    @get:Rule
    val compose = createAndroidComposeRule<ComponentActivity>()

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val openings = mutableListOf<ReaderOpening>()
    private var closed = 0
    private lateinit var settings: PlaybackSettings

    @After
    fun tearDown() {
        scope.cancel()
        openings.forEach { it.tearDown() }
    }

    /** The page on screen, whichever laying out of it this is. */
    private val ReaderModel.at: Pair<Int, Int> get() = chapterIndex to pageIndex

    private val density: Float get() = compose.activity.resources.displayMetrics.density

    private fun show(chapter: Int = LinkedBook.ONE, page: Int = 1, eink: Boolean = false, style: ReaderStyle = ReaderStyle(), fontScale: Float = 1f, narrated: Boolean = false): ReaderModel {
        val opening = ReaderOpening(LinkedBook.data(), narrated = narrated).also { openings += it }
        val model = opening.model(scope, Dispatchers.Main, style = style, scale = density.toDouble())
        val defaults = InMemoryKeyValueStore().apply {
            putBoolean(SEEN_COACH_KEY, true)
            putBoolean(SEEN_NARRATION_TIP_KEY, true)
        }
        settings = PlaybackSettings(InMemoryKeyValueStore()).apply {
            readerStyle = style
            einkMode = eink
        }
        compose.setContent {
            CompositionLocalProvider(LocalDensity provides Density(density, fontScale)) {
                IssaTheme(darkTheme = false, eink = eink) {
                    ReaderView(
                        model, ReaderEnvironment(settings, testFonts, defaults, appScope = scope),
                        onClose = { closed += 1 },
                        insets = ReaderInsets.Edges(INSET_TOP.dp, INSET_BOTTOM.dp),
                    )
                }
            }
        }
        compose.waitUntil(30_000) { model.phase == ReaderModel.Phase.Ready }
        compose.waitForIdle()
        compose.runOnIdle {
            runBlocking { model.go(toChapter = chapter) }
            model.pageIndex = page
        }
        compose.waitForIdle()
        return model
    }

    /** Taps where a link's words are on the screen. */
    private fun tapLink(model: ReaderModel, index: Int) {
        val at = whereIs(model, index)
        tap(at.x, at.y)
    }

    private fun whereIs(model: ReaderModel, index: Int): Offset =
        compose.runOnIdle {
            val layout = checkNotNull(model.layout)
            val link = model.links.onPage()[index].second
            val placement = PagePlacement(Density(density), pageWidth = (layout.pageWidth / density).dp, margin = model.style.pageMargin.dp)
            placement.viewRects(link.range, layout, model.shownPages).last().center
        }

    /** Taps a point of the page area, in dp. */
    private fun tap(x: Float, y: Float) {
        compose.onRoot().performTouchInput { click(Offset(x * density, (INSET_TOP + ReaderChrome.BAR_HEIGHT.toFloat() + y) * density)) }
        compose.mainClock.advanceTimeBy(400)
        compose.waitForIdle()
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

    private fun back() {
        compose.runOnUiThread { compose.activity.onBackPressedDispatcher.onBackPressed() }
        compose.waitForIdle()
    }

    private fun shown(tag: String): Boolean = compose.onAllNodesWithTag(tag, useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty()

    private fun awaitNote(model: ReaderModel) {
        await { model.links.note != null }
        assertTrue(shown("reader.note"))
    }

    private fun spokenNote(): String =
        compose.onNodeWithTag("reader.note.text").fetchSemanticsNode().config.getOrNull(SemanticsProperties.ContentDescription).orEmpty().joinToString(" ")

    @Test
    fun `a tapped number opens its note over the foot of the page, and Close puts it away`() {
        val model = show()
        val here = model.currentPage
        val last = model.links.onPage().lastIndex
        // The first few are above the panel; the middle one, and one near the top.
        for (index in listOf(last / 2, 0)) {
            val number = model.links.onPage()[index].first.removePrefix("Note ").toInt()
            tapLink(model, index)
            awaitNote(model)

            assertTrue(spokenNote(), LinkedBook.note(number) in spokenNote())
            assertEquals("the page moved under the note", here, model.currentPage)
            val panel = compose.onNodeWithTag("reader.note").getBoundsInRoot()
            val root = compose.onRoot().getBoundsInRoot()
            assertEquals("not at the foot of the window", root.bottom.value, panel.bottom.value, 1f)
            assertTrue("over more than half of the page", (panel.bottom - panel.top) <= (root.bottom - root.top) * 0.5f + 1.dp)

            compose.onNodeWithTag("reader.note.close").performClick()
            compose.waitForIdle()
            assertNull(model.links.note)
            assertFalse("the panel is still there", shown("reader.note"))
        }
    }

    /** A tap on a link waits to see whether it is the first of two, which are for the voice. */
    @Test
    fun `in a read-along two taps on a number read its sentence, and one opens the note`() {
        val model = show(narrated = true)
        val at = whereIs(model, 1)
        compose.onRoot().performTouchInput {
            doubleClick(Offset(at.x * density, (INSET_TOP + ReaderChrome.BAR_HEIGHT.toFloat() + at.y) * density))
        }
        await { model.readalong?.activeEntry != null }
        assertNull(model.links.note)
        compose.runOnIdle { model.readalong?.player?.pause() }

        tapLink(model, 1)
        awaitNote(model)
    }

    @Test
    fun `swiping the panel down closes it, and so does the first tap on the page`() {
        val model = show()
        val here = model.currentPage
        tapLink(model, 1)
        awaitNote(model)
        compose.onNodeWithTag("reader.note").performTouchInput { swipeDown() }
        compose.waitForIdle()
        assertNull(model.links.note)
        assertFalse(shown("reader.note"))

        tapLink(model, 1)
        awaitNote(model)
        val chrome = model.chromeVisible
        // The right-hand strip, where any other tap turns the page.
        tap(395f, 80f)
        assertNull(model.links.note)
        assertEquals(here, model.currentPage)
        assertEquals(chrome, model.chromeVisible)
    }

    @Test
    fun `back closes the note, then goes back to the page, then closes the book`() {
        val model = show(LinkedBook.TWO, page = 0)
        val here = model.at
        tapLink(model, 0)
        await { model.chapterIndex == LinkedBook.THREE }
        assertTrue(model.isVisiting)

        back()
        await { !model.isVisiting }
        assertEquals(here, model.at)
        assertEquals("the book closed from a linked place", 0, closed)

        tapLink(model, model.links.onPage().lastIndex)
        awaitNote(model)
        back()
        await { model.links.note == null }
        assertEquals("the book closed from under a note", 0, closed)

        back()
        assertEquals(1, closed)
    }

    @Test
    fun `Go to note leads there, and the way back says where it goes`() {
        val model = show(style = ReaderStyle(progressDisplay = ReaderStyle.ProgressDisplay.CHAPTER_PAGE))
        val here = model.at
        compose.runOnIdle { model.toggleChrome() }
        assertFalse(model.chromeVisible)
        tapLink(model, 1)
        awaitNote(model)
        compose.onNodeWithTag("reader.note.goTo").performClick()
        await { model.chapterIndex == LinkedBook.NOTES }

        assertFalse(shown("reader.note"))
        assertFalse("the controls came back by themselves", model.chromeVisible)
        compose.onNodeWithText("Back to page ${here.second + 1}").assertExists()
        compose.onNodeWithTag("reader.wayBack").performClick()
        await { model.at == here }
        assertFalse(shown("reader.wayBack"))
    }

    @Test
    fun `a note with no page of its own offers nowhere to go`() {
        val model = show(LinkedBook.TWO, page = 0)
        tapLink(model, model.links.onPage().lastIndex)
        awaitNote(model)
        assertTrue(shown("reader.note.close"))
        assertFalse(shown("reader.note.goTo"))
    }

    @Test
    fun `the way back comes and goes with the controls, and never over a selection`() {
        val model = show(LinkedBook.TWO, page = 0)
        compose.runOnIdle { model.toggleChrome() }
        tapLink(model, 0)
        await { model.isVisiting }
        assertTrue("nothing says how to get back", shown("reader.wayBack"))

        compose.runOnIdle { runBlocking { model.nextPage() } }
        compose.waitForIdle()
        assertFalse(shown("reader.wayBack"))
        compose.runOnIdle { model.toggleChrome() }
        compose.waitForIdle()
        assertTrue(shown("reader.wayBack"))

        compose.runOnIdle {
            val layout = checkNotNull(model.layout)
            val rect = layout.rects(checkNotNull(model.currentPage).characterRange, checkNotNull(model.currentPage)).first()
            model.beginSelection(rect.x + rect.width / 2, rect.y + rect.height / 2)
        }
        compose.waitForIdle()
        assertFalse(shown("reader.wayBack"))
        assertTrue(shown("reader.selectionMenu"))
    }

    @Test
    fun `a sheet over the page puts the note away`() {
        val model = show()
        tapLink(model, 1)
        awaitNote(model)
        compose.onNodeWithTag("reader.find").performClick()
        compose.waitForIdle()
        assertNull(model.links.note)
        assertTrue(model.links.isCovered)
    }

    @Test
    fun `TalkBack finds the page's links among its actions, and the last leads where it says`() {
        val model = show()
        val names = compose.onNodeWithTag("reader.page").fetchSemanticsNode().config
            .getOrNull(SemanticsActions.CustomActions).orEmpty().map { it.label }
        val links = model.links.onPage().map { it.first }
        assertTrue(links.size >= 3)
        assertEquals("before the page's own", links, names.take(links.size))
        for (index in listOf(links.size / 2, links.lastIndex)) {
            compose.onNodeWithTag("reader.page").performCustomAccessibilityActionWithLabel(links[index])
            awaitNote(model)
            assertEquals(links[index], "Note ${model.links.note?.note?.marker}")
            compose.runOnIdle { model.links.closeNote() }
            compose.waitForIdle()
        }
    }

    /** Compose stops the app at a thirty-third action on one view. */
    @Test
    fun `a page of an index offers TalkBack as many links as it can hold, and still its own actions`() {
        val model = show(LinkedBook.INDEX, page = 0)
        assertTrue("the fixture's page has too few", model.links.onPage().size > 32)
        val names = compose.onNodeWithTag("reader.page").fetchSemanticsNode().config
            .getOrNull(SemanticsActions.CustomActions).orEmpty().map { it.label }
        assertTrue("${names.size}", names.size < 32)
        assertTrue("Next page" in names)
    }

    @Test
    fun `TalkBack is offered the way back`() {
        val model = show(LinkedBook.TWO, page = 0)
        val here = model.at
        compose.onNodeWithTag("reader.page").performCustomAccessibilityActionWithLabel("Link: the third chapter")
        await { model.isVisiting }
        compose.onNodeWithTag("reader.page").performCustomAccessibilityActionWithLabel(checkNotNull(model.wayBack).title)
        await { model.at == here }
    }

    @Test
    fun `the switch in Settings takes the links off the open page, and puts them back`() {
        val model = show()
        val here = model.at
        compose.runOnIdle { settings.followsLinks = false }
        await { model.layout?.links?.isEmpty() == true }
        assertEquals(here, model.at)
        compose.runOnIdle { settings.followsLinks = true }
        await { model.links.onPage().isNotEmpty() }
        assertEquals(here, model.at)
    }

    @Test
    fun `on an E Ink screen the panel is simply there, and simply gone`() {
        val model = show(eink = true)
        tapLink(model, 1)
        awaitNote(model)
        val top = compose.onNodeWithTag("reader.note").getBoundsInRoot().top
        assertTrue("it is still on its way", top < compose.onRoot().getBoundsInRoot().bottom - 100.dp)
        compose.onNodeWithTag("reader.note.close").performClick()
        compose.waitForIdle()
        assertFalse(shown("reader.note"))
    }

    /** Unfolded, or a tablet: the panel keeps to a width a line can be read at. */
    @Test
    @Config(qualifiers = "w900dp-h1000dp-xhdpi")
    fun `on a wide window the panel is no wider than a page`() {
        val model = show(page = 0)
        tapLink(model, 1)
        awaitNote(model)
        val panel = compose.onNodeWithTag("reader.note").getBoundsInRoot()
        val root = compose.onRoot().getBoundsInRoot()
        assertTrue("${panel.right - panel.left}", panel.right - panel.left <= 641.dp)
        assertEquals("it stands in the middle", (root.left + root.right).value, (panel.left + panel.right).value, 2f)
    }

    /** The narrowest phone at the largest text: both buttons whole, and some of the note. */
    @Test
    @Config(qualifiers = "w320dp-h640dp-xhdpi")
    fun `the panel fits the smallest phone at the largest text`() {
        val model = show(page = 0, fontScale = 2f)
        compose.runOnIdle { model.links.follow(model.links.onPage().first().second) }
        awaitNote(model)
        val panel = compose.onNodeWithTag("reader.note").getBoundsInRoot()
        for (tag in listOf("reader.note.close", "reader.note.goTo")) {
            val button = compose.onNodeWithTag(tag).getBoundsInRoot()
            assertTrue("$tag runs off the side", button.left >= panel.left && button.right <= panel.right)
            assertTrue("$tag is too small to press", button.bottom - button.top >= 40.dp)
        }
        val text = compose.onNodeWithTag("reader.note.text").getBoundsInRoot()
        assertTrue("nothing of the note can be seen", panel.bottom - text.top >= 60.dp)
    }

    @Test
    fun `a web link goes to the hook the screen installed`() {
        val model = show(LinkedBook.TWO, page = 0)
        assertNotNull("the screen gives links nowhere to open", model.links.openOutside)
        val opened = mutableListOf<BookLink>()
        compose.runOnIdle { model.links.openOutside = { opened += it } }
        tapLink(model, 1)
        assertEquals(listOf<BookLink>(BookLink.Web("https://example.org/harbour?lamp=1")), opened)
    }

    private companion object {
        const val INSET_TOP = 40
        const val INSET_BOTTOM = 24
    }
}
