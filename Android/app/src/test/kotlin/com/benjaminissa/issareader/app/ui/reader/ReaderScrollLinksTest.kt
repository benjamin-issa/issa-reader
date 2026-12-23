package com.benjaminissa.issareader.app.ui.reader

import android.os.Looper
import androidx.activity.ComponentActivity
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.hapticfeedback.HapticFeedback
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.click
import androidx.compose.ui.test.getBoundsInRoot
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performCustomAccessibilityActionWithLabel
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.app.reader.isVisiting
import com.benjaminissa.issareader.app.reader.scrollBy
import com.benjaminissa.issareader.app.reader.scrollSettled
import com.benjaminissa.issareader.app.reader.visit
import com.benjaminissa.issareader.app.reader.wayBackTitle
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import com.benjaminissa.issareader.render.PageLayout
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
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * The book's links on a page that scrolls, by touch: what a finger lands on
 * when the top line is half gone, what an open note does to the page behind
 * it, and the way back beside what stands at the end of a chapter.
 */
@OptIn(ExperimentalTestApi::class)
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w402dp-h874dp-xxhdpi")
class ReaderScrollLinksTest {
    @get:Rule
    val compose = createAndroidComposeRule<ComponentActivity>()

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val openings = mutableListOf<ReaderOpening>()
    private val haptics = ArrayList<HapticFeedbackType>()
    private val settings = PlaybackSettings(InMemoryKeyValueStore()).apply {
        pageLayout = PageLayout.SCROLL
        readerStyle = ReaderStyle()
    }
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

    private fun show(chapter: Int, fontScale: Float = 1f): ReaderModel {
        val opening = ReaderOpening(LinkedBook.data()).also { openings += it }
        val model = opening.model(scope, Dispatchers.Main, scale = density.toDouble())
        val defaults = InMemoryKeyValueStore().apply {
            putBoolean(SEEN_COACH_KEY, true)
            putBoolean(SEEN_NARRATION_TIP_KEY, true)
        }
        val hand = object : HapticFeedback {
            override fun performHapticFeedback(hapticFeedbackType: HapticFeedbackType) {
                haptics += hapticFeedbackType
            }
        }
        compose.setContent {
            CompositionLocalProvider(LocalHapticFeedback provides hand, LocalDensity provides Density(density, fontScale)) {
                IssaTheme(darkTheme = false) {
                    ReaderView(
                        model, ReaderEnvironment(settings, testFonts, defaults, appScope = scope),
                        onClose = {}, insets = ReaderInsets.Edges(INSET_TOP.dp, INSET_BOTTOM.dp),
                    )
                }
            }
        }
        compose.waitUntil(30_000) { model.phase == ReaderModel.Phase.Ready }
        compose.waitForIdle()
        compose.runOnIdle { runBlocking { model.go(toChapter = chapter) } }
        rest()
        assertTrue(model.scrolls)
        return model
    }

    private fun rest(millis: Long = 1_000) {
        compose.waitForIdle()
        compose.mainClock.advanceTimeBy(millis)
        compose.waitForIdle()
    }

    private fun await(condition: () -> Boolean) {
        repeat(500) {
            if (condition()) return
            compose.waitForIdle()
            compose.mainClock.advanceTimeByFrame()
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            Thread.sleep(2)
        }
        assertTrue("it never came to that", condition())
    }

    private fun shown(tag: String): Boolean = compose.onAllNodesWithTag(tag, useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty()

    private fun page(x: Float, y: Float) = Offset(x * density, (INSET_TOP + ReaderChrome.BAR_HEIGHT.toFloat() + y) * density)

    /** Stands the page with its top line cut in half, about [part] of the way down the chapter. */
    private fun cutTheTopLine(model: ReaderModel, part: Double) {
        compose.runOnIdle {
            val layout = checkNotNull(model.layout)
            val wanted = model.scroll.extent.furthest * part
            val line = layout.lines.first { it.top >= wanted }
            model.scrollBy((line.top + line.bottom) / 2 - model.scroll.top)
            model.scrollSettled()
            assertTrue("no line is cut", layout.lines.any { it.top < model.scroll.top - 2 && it.bottom > model.scroll.top + 2 })
        }
        rest()
    }

    /** Taps [beside] dp to the right of the end of a link's words. */
    private fun tapLink(model: ReaderModel, index: Int, beside: Float = 0f) {
        val at = compose.runOnIdle {
            val layout = checkNotNull(model.layout)
            val link = model.links.onPage()[index].second
            val width = (layout.pageWidth / density).dp
            val placement = PagePlacement(Density(density), width, margin = (WIDTH.dp - width) / 2)
            placement.viewRects(link.range, layout, listOf(checkNotNull(model.page(facing = false)))).last()
        }
        compose.onRoot().performTouchInput { click(page(if (beside == 0f) at.center.x else at.right + beside, at.center.y)) }
        rest(400)
    }

    private fun actions(): List<String> = compose.onNodeWithTag("reader.scroll").fetchSemanticsNode().config
        .getOrNull(SemanticsActions.CustomActions).orEmpty().map { it.label }

    private fun drag(by: Float, from: Float) = compose.onRoot().performTouchInput {
        down(page(200f, from))
        repeat(12) { moveBy(Offset(0f, -by * density / 12), delayMillis = 24) }
    }

    private fun lift() {
        compose.onRoot().performTouchInput {
            advanceEventTime(200)
            up()
        }
        rest()
    }

    @Test
    fun `a number tapped, or just beside, opens its own note with the top line cut, and the page stays`() {
        val model = show(LinkedBook.ONE)
        cutTheTopLine(model, 0.4)
        val top = model.scroll.top
        val last = model.links.onPage().lastIndex
        assertTrue(last >= 4)
        for (index in listOf(last / 2, last)) {
            for (beside in listOf(0f, 16f)) {
                val name = model.links.onPage()[index].first
                tapLink(model, index, beside)
                await { model.links.note != null }
                assertEquals("$beside dp beside", name, "Note ${model.links.note?.note?.marker}")
                assertTrue(shown("reader.note"))
                assertEquals("the page moved under the note", top, model.scroll.top, 0.0)
                compose.onNodeWithTag("reader.note.close").performClick()
                await { !shown("reader.note") }
                assertEquals(top, model.scroll.top, 0.0)
            }
        }
        // No tap turns a scrolling page, so none of it asks for a truer aim.
        for (x in listOf(2f, 200f, 400f)) assertFalse(NoEdges.turnsPage(Offset(x, 300f)))
    }

    @Test
    fun `a link leads to its own place, and Back to the line that was left, by the button and by TalkBack`() {
        val model = show(LinkedBook.NOTES)
        // Past the two notes with a link of another kind in them.
        cutTheTopLine(model, 0.9)
        val last = model.links.onPage().lastIndex
        val anchor = model.scroll.anchor
        for (index in listOf(last / 2, last)) {
            val number = checkNotNull(model.layout).let { it.text.substring(model.links.onPage()[index].second.range.location).takeWhile(Char::isDigit) }
            // A finger, and the action TalkBack has for the same link.
            for (byAction in listOf(false, true)) {
                val name = model.links.onPage()[index].first
                assertTrue(name in actions())
                if (byAction) compose.onNodeWithTag("reader.scroll").performCustomAccessibilityActionWithLabel(name) else tapLink(model, index)
                await { model.isVisiting }
                rest()
                assertEquals(LinkedBook.ONE, model.chapterIndex)
                assertTrue("not in view: r$number", model.links.onPage().any { it.first == "Note $number" })
                assertEquals("the place went along", checkNotNull(model.epubPackage).spine[LinkedBook.NOTES].href, model.placeToSave()?.locator?.href)

                val back = checkNotNull(model.wayBackTitle)
                assertTrue(shown("reader.wayBack"))
                assertEquals("the way back is not the first thing TalkBack offers", back, actions().first())
                if (byAction) compose.onNodeWithTag("reader.scroll").performCustomAccessibilityActionWithLabel(back) else compose.onNodeWithTag("reader.wayBack").performClick()
                await { !model.isVisiting }
                rest()
                assertEquals(LinkedBook.NOTES, model.chapterIndex)
                assertEquals(anchor, model.scroll.anchor)
                assertFalse(shown("reader.wayBack"))
            }
        }
    }

    @Test
    fun `the way back stays on show while the reader looks further down, with the controls away`() {
        val model = show(LinkedBook.TWO)
        compose.runOnIdle { model.toggleChrome() }
        tapLink(model, 0)
        await { model.isVisiting }
        rest()
        drag(120f, from = 500f)
        lift()
        assertTrue(model.isVisiting)
        assertFalse(model.chromeVisible)
        assertTrue(shown("reader.wayBack"))
    }

    @Test
    fun `a finger that scrolls the page puts the note away, and a tap there does only that`() {
        val model = show(LinkedBook.ONE)
        cutTheTopLine(model, 0.4)
        val top = model.scroll.top
        tapLink(model, 1)
        await { model.links.note != null }
        val chrome = model.chromeVisible
        compose.onRoot().performTouchInput { click(page(200f, 60f)) }
        rest()
        assertNull(model.links.note)
        assertEquals(chrome, model.chromeVisible)
        assertEquals(top, model.scroll.top, 0.0)

        tapLink(model, 1)
        await { model.links.note != null }
        drag(80f, from = 300f)
        lift()
        assertNull(model.links.note)
        assertTrue(model.scroll.top > top)
    }

    @Test
    fun `behind an open note the end of a chapter cannot be pulled, nor its button pressed`() {
        val model = show(LinkedBook.ONE)
        compose.runOnIdle {
            model.scrollBy(1e9)
            model.scrollSettled()
        }
        rest()
        compose.runOnIdle { model.links.follow(model.links.onPage()[1].second) }
        await { model.links.note != null }
        rest()
        drag(230f, from = 320f)
        lift()
        assertEquals(LinkedBook.ONE, model.chapterIndex)
        assertTrue(haptics.isEmpty())
        assertNotNull("the page has not moved, so the note is still about it", model.links.note)

        compose.onNodeWithTag("reader.scroll.next").fetchSemanticsNode().config[SemanticsActions.OnClick].let { action ->
            compose.runOnUiThread { action.action!!.invoke() }
        }
        rest()
        assertNull(model.links.note)
        assertEquals(LinkedBook.ONE, model.chapterIndex)

        // And with it gone the same finger goes on.
        drag(230f, from = 560f)
        assertEquals(1, haptics.size)
        lift()
        assertEquals(LinkedBook.TWO, model.chapterIndex)
    }

    @Test
    fun `the layout changed at a linked place, or under a note, keeps both and the place`() {
        val model = show(LinkedBook.NOTES)
        // Past the two notes with a link of another kind in them.
        cutTheTopLine(model, 0.9)
        val anchor = model.scroll.anchor
        tapLink(model, 2)
        await { model.isVisiting }
        for (now in listOf(PageLayout.PAGES, PageLayout.SCROLL)) {
            compose.runOnIdle { settings.pageLayout = now }
            await { model.scrolls == (now == PageLayout.SCROLL) }
            rest()
            assertTrue(model.isVisiting)
            assertTrue(shown("reader.wayBack"))
            assertEquals(checkNotNull(model.epubPackage).spine[LinkedBook.NOTES].href, model.placeToSave()?.locator?.href)
        }
        compose.onNodeWithTag("reader.wayBack").performClick()
        await { !model.isVisiting }
        rest()
        assertEquals(anchor, model.scroll.anchor)

        compose.runOnIdle { runBlocking { model.go(toChapter = LinkedBook.ONE) } }
        rest()
        cutTheTopLine(model, 0.5)
        val line = model.scroll.anchor
        tapLink(model, 1)
        await { model.links.note != null }
        val note = model.links.note
        for (now in listOf(PageLayout.PAGES, PageLayout.SCROLL)) {
            compose.runOnIdle { settings.pageLayout = now }
            await { model.scrolls == (now == PageLayout.SCROLL) }
            rest()
            assertEquals(note, model.links.note)
            assertTrue(shown("reader.note"))
            assertTrue(line in checkNotNull(model.currentPage).characterRange)
        }
        assertEquals(line, model.scroll.anchor)
    }

    /** Compose stops the app at a thirty-third action on one view. */
    @Test
    fun `a chapter of links offers TalkBack as many as it can hold, and its own actions, with a way back besides`() {
        val model = show(LinkedBook.ONE)
        compose.runOnIdle { runBlocking { model.visit(LinkedBook.INDEX, null) } }
        rest()
        assertTrue("the fixture's page has too few", model.links.onPage().size > 32)
        val names = actions()
        assertTrue("${names.size}", names.size <= 32)
        assertEquals(model.wayBackTitle, names.first())
        assertTrue(ScrollCopy.PREVIOUS in names)
    }

    private fun assertWayBackClearOfTheEnd(fontScale: Float) {
        val model = show(LinkedBook.ONE, fontScale)
        // The last note: where most of a book's notes are looked at from is the end of a chapter.
        compose.runOnIdle { runBlocking { model.visit(LinkedBook.NOTES, "n${LinkedBook.PARAGRAPHS}", isNote = true) } }
        rest()
        assertTrue(model.scroll.extent.isAtEnd(model.scroll.top))
        val next = compose.onNodeWithTag("reader.scroll.next").getBoundsInRoot()
        val back = compose.onNodeWithTag("reader.wayBack").getBoundsInRoot()
        assertTrue("Back begins at ${back.top}, over the button that ends at ${next.bottom}", next.bottom <= back.top)
        assertTrue("${next.bottom - next.top}", (next.bottom - next.top).value >= 47.5f)
    }

    @Test
    fun `at the end of a chapter the way back is not over the next one's button`() = assertWayBackClearOfTheEnd(1f)

    @Test
    @Config(qualifiers = "w320dp-h640dp-xhdpi")
    fun `nor on the narrowest phone at the largest text`() = assertWayBackClearOfTheEnd(2f)

    private companion object {
        const val INSET_TOP = 40
        const val INSET_BOTTOM = 24
        const val WIDTH = 402
    }
}
