package com.benjaminissa.issareader.app.ui.reader

import android.os.Looper
import android.provider.Settings
import androidx.activity.ComponentActivity
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.hapticfeedback.HapticFeedback
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.TouchInjectionScope
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertTextEquals
import androidx.compose.ui.test.click
import androidx.compose.ui.test.getBoundsInRoot
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performCustomAccessibilityActionWithLabel
import androidx.compose.ui.test.performKeyInput
import androidx.compose.ui.test.performMouseInput
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.pressKey
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.app.reader.scrollBy
import com.benjaminissa.issareader.app.reader.scrollSettled
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import com.benjaminissa.issareader.render.ChapterPull
import com.benjaminissa.issareader.render.PageLayout
import com.benjaminissa.issareader.render.ReaderChrome
import com.benjaminissa.issareader.render.ReaderStyle
import com.benjaminissa.issareader.ui.IssaTheme
import kotlinx.coroutines.CoroutineDispatcher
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
import kotlin.coroutines.CoroutineContext

/**
 * A chapter that scrolls, driven as a finger would. What matters most is what
 * does not happen: nothing but a pull from a page at rest at its end, held and
 * let go, or the button there, may ever put the reader in another chapter.
 */
@OptIn(ExperimentalTestApi::class)
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w402dp-h874dp-xxhdpi")
class ReaderScrollViewTest {
    @get:Rule
    val compose = createAndroidComposeRule<ComponentActivity>()

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val openings = mutableListOf<ReaderOpening>()
    private val haptics = ArrayList<HapticFeedbackType>()
    private val settings = PlaybackSettings(InMemoryKeyValueStore()).apply {
        pageLayout = PageLayout.SCROLL
        readerStyle = ReaderStyle()
    }

    /** What the system keeps for itself under the page, which a test may change as a fold does. */
    private var insetBottom by mutableIntStateOf(INSET_BOTTOM)
    private val realClock = ScrollingPage.clock

    @Before
    fun setUp() {
        // The fingers here move in the test's time, so the rests between them do too.
        ScrollingPage.clock = { compose.mainClock.currentTime / 1000.0 }
    }

    @After
    fun tearDown() {
        ScrollingPage.clock = realClock
        scope.cancel()
        openings.forEach { it.tearDown() }
    }

    private fun prose(name: String, paragraphs: Int = 40) = "<h1>$name</h1>" + (0 until paragraphs).joinToString("") {
        "<p>Paragraph $it of $name, set down at some length so that it takes a few lines, and so that no two places in it read alike.</p>"
    }

    private fun chapter(n: Int, body: String = prose("chapter $n")) = TestEpub.Chapter("ch$n", "Chapter $n", body)

    private fun show(
        chapters: List<TestEpub.Chapter> = (1..3).map { chapter(it) },
        io: CoroutineDispatcher = Dispatchers.Main,
        seenCoach: Boolean = true,
        prepare: suspend (ReaderModel) -> Unit = {},
    ): ReaderModel {
        val opening = ReaderOpening(TestEpub.data(chapters)).also { openings += it }
        val model = opening.model(scope, io, scale = density.toDouble())
        val defaults = InMemoryKeyValueStore().apply {
            putBoolean(SEEN_COACH_KEY, seenCoach)
            putBoolean(SEEN_NARRATION_TIP_KEY, true)
        }
        val hand = object : HapticFeedback {
            override fun performHapticFeedback(hapticFeedbackType: HapticFeedbackType) {
                haptics += hapticFeedbackType
            }
        }
        compose.setContent {
            CompositionLocalProvider(LocalHapticFeedback provides hand) {
                IssaTheme(darkTheme = false) {
                    ReaderView(
                        model, ReaderEnvironment(settings, testFonts, defaults, appScope = scope),
                        onClose = {}, insets = ReaderInsets.Edges(INSET_TOP.dp, insetBottom.dp),
                    )
                }
            }
        }
        compose.waitUntil(30_000) { model.phase == ReaderModel.Phase.Ready }
        compose.waitForIdle()
        compose.runOnIdle { runBlocking { prepare(model) } }
        compose.waitForIdle()
        assertTrue(model.scrolls)
        rest()
        return model
    }

    private val density: Float get() = compose.activity.resources.displayMetrics.density

    /** A point on the page, in dp from its top left. */
    private fun page(x: Float, y: Float) = Offset(x * density, (INSET_TOP + ReaderChrome.BAR_HEIGHT.toFloat() + y) * density)

    private fun touch(block: TouchInjectionScope.() -> Unit) = compose.onRoot().performTouchInput(block)

    /** Long enough for the page to count as still. */
    private fun rest(millis: Long = 1_000) {
        // First whatever was just asked for, or the rest would be before it.
        compose.waitForIdle()
        compose.mainClock.advanceTimeBy(millis)
        compose.waitForIdle()
    }

    /**
     * Waits for something other threads and the main one have to do between
     * them. `waitUntil` sleeps on the main thread here, and never lets it do its half.
     */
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

    /** A finger drawn [by] dp up the screen (down, for a negative one) and still there. */
    private fun drag(by: Float, from: Float = if (by > 0) 560f else 120f, steps: Int = 12) = touch {
        down(page(200f, from))
        repeat(steps) { moveBy(Offset(0f, -by * density / steps), delayMillis = 24) }
    }

    private fun lift(after: Long = 200) = touch {
        advanceEventTime(after)
        up()
    }

    /** Stands the reader at the end of the chapter on screen, or at its start. */
    private fun toEnd(model: ReaderModel, start: Boolean = false) {
        compose.runOnIdle {
            model.scrollBy(if (start) -1e9 else 1e9)
            model.scrollSettled()
        }
        rest()
    }

    private val far = ChapterPull.DISTANCE.toFloat() + 60

    @Test
    fun `a finger scrolls the chapter by what it moves, and a flick goes on after it`() {
        val model = show()
        drag(200f)
        compose.waitForIdle()
        val dragged = model.scroll.top / density
        // Less the little that says it is a drag.
        assertTrue("$dragged", dragged > 170 && dragged <= 200)
        lift()
        rest()
        assertEquals("let go at rest it stays", dragged, model.scroll.top / density, 1.0)
        assertFalse(model.scroll.isMoving)

        touch {
            down(page(200f, 560f))
            repeat(6) { moveBy(Offset(0f, -40f * density), delayMillis = 8) }
            up()
        }
        rest(4_000)
        assertTrue("it coasted", model.scroll.top / density > dragged + 300)
        assertEquals(0, model.chapterIndex)
    }

    @Test
    fun `flung at the end of the chapter, again and again, it stays in it`() {
        val model = show()
        repeat(40) {
            touch {
                down(page(200f, 600f))
                repeat(8) { moveBy(Offset(0f, -60f * density), delayMillis = 8) }
                up()
            }
            // The next before the page has been still a moment.
            compose.mainClock.advanceTimeBy(120)
        }
        rest(3_000)
        assertTrue(model.scroll.extent.isAtEnd(model.scroll.top))
        assertEquals(0, model.chapterIndex)
        assertTrue("and nothing said otherwise", haptics.isEmpty())
    }

    @Test
    fun `a drag that arrives at the end, however long it is held, only stops there`() {
        val model = show()
        toEnd(model)
        compose.runOnIdle { model.scrollBy(-60.0 * density) }
        rest()
        drag(500f, from = 640f, steps = 30)
        lift(after = 900)
        rest()
        assertTrue(model.scroll.extent.isAtEnd(model.scroll.top))
        assertEquals(0, model.chapterIndex)
        assertTrue(haptics.isEmpty())
    }

    @Test
    fun `pulled from rest at the end and let go, the next chapter comes, at its top, with one tap`() {
        val model = show()
        toEnd(model)
        compose.onNodeWithTag("reader.scroll.next").assertIsDisplayed()
        drag(far)
        compose.waitForIdle()
        assertEquals("not before it is let go", 0, model.chapterIndex)
        assertEquals(listOf(HapticFeedbackType.GestureThresholdActivate), haptics)
        lift()
        rest()
        assertEquals(1, model.chapterIndex)
        assertEquals(0.0, model.scroll.top, 0.0)
        assertEquals(1, haptics.size)
    }

    @Test
    fun `the last chapter but one goes to the last, and that one goes nowhere`() {
        val model = show { it.go(toChapter = 1) }
        toEnd(model)
        drag(far)
        lift()
        rest()
        assertEquals(2, model.chapterIndex)
        toEnd(model)
        haptics.clear()
        drag(far)
        lift()
        rest()
        assertEquals(2, model.chapterIndex)
        assertTrue(haptics.isEmpty())
        compose.onNodeWithTag("reader.scroll.end").assertIsDisplayed()
    }

    @Test
    fun `pulled down from the top it goes back, to the end of the chapter before, and the first has none`() {
        val model = show { it.go(toChapter = 1) }
        drag(-far)
        compose.waitForIdle()
        assertEquals(1, haptics.size)
        lift()
        rest()
        assertEquals(0, model.chapterIndex)
        assertTrue(model.scroll.extent.isAtEnd(model.scroll.top))
        toEnd(model, start = true)
        haptics.clear()
        drag(-far)
        lift()
        rest()
        assertEquals(0, model.chapterIndex)
        assertTrue(haptics.isEmpty())
    }

    @Test
    fun `let go early, or eased back, it springs back`() {
        val model = show()
        toEnd(model)
        val top = model.scroll.top
        drag(100f)
        lift()
        rest()
        assertEquals(0, model.chapterIndex)
        assertEquals(top, model.scroll.top, 0.0)

        drag(far)
        assertEquals(1, haptics.size)
        touch { repeat(8) { moveBy(Offset(0f, 20f * density), delayMillis = 24) } }
        lift()
        rest()
        assertEquals(0, model.chapterIndex)
        assertEquals("the chapter itself never moved", top, model.scroll.top, 0.0)
    }

    @Test
    fun `a finger put down while the page follows the voice has the page from there`() {
        val model = show()
        compose.mainClock.autoAdvance = false
        compose.runOnUiThread {
            runBlocking { model.go(toChapter = 0, charOffset = checkNotNull(model.layout).text.indexOf("Paragraph 6 "), marking = 5) }
            model.scroll.glide = 200.0 * density
        }
        frames(12) { model.scroll.glide < 200 * density }
        val gliding = model.scroll.glide
        assertTrue("$gliding", gliding > 0 && gliding < 200 * density)
        compose.runOnUiThread { model.scrollBy(10.0) }
        val top = model.scroll.drawnTop
        repeat(30) {
            compose.mainClock.advanceTimeByFrame()
            assertEquals("the glide went on under the finger", top, model.scroll.drawnTop)
        }
        compose.mainClock.autoAdvance = true
    }

    /**
     * Goes on by up to [most] frames, and stops at the one where [until] is so.
     * For a test that holds the clock: what was written outside a frame is only
     * heard of once it has been given out, which nothing else here does in time.
     */
    private fun frames(most: Int, until: () -> Boolean) {
        repeat(most) {
            if (until()) return
            Snapshot.sendApplyNotifications()
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            compose.mainClock.advanceTimeByFrame()
        }
    }

    /** Long enough for whatever other threads and the main one have between them to be done with. */
    private fun giveTime() = repeat(150) {
        compose.waitForIdle()
        compose.mainClock.advanceTimeByFrame()
        Shadows.shadowOf(Looper.getMainLooper()).idle()
        Thread.sleep(2)
    }

    @Test
    fun `scrolling back while the next chapter is still being made ready calls it off`() {
        val files = SlowFiles()
        val model = show(io = files)
        compose.runOnIdle {
            model.dropNeighbours()
            files.isHeld = true
            model.prefetchNeighbours()
        }
        toEnd(model)
        drag(far)
        lift()
        compose.mainClock.advanceTimeBy(1_000)
        compose.onNodeWithTag("reader.scroll.waiting").assertExists()
        drag(-200f)
        lift()
        compose.waitForIdle()
        compose.onNodeWithTag("reader.scroll.waiting").assertDoesNotExist()
        compose.runOnIdle { files.isHeld = false }
        giveTime()
        assertEquals("the chapter came in under the reader's finger", 0, model.chapterIndex)
        // And the page can still be pulled.
        toEnd(model)
        drag(far)
        lift()
        await { model.chapterIndex == 1 }
    }

    /** The voice crossing into the next chapter as the reader asks for it: one of them turns, and not both. */
    @Test
    fun `asked for as the voice opens it, the next chapter is not gone past`() {
        val model = show()
        toEnd(model)
        val press = compose.onNodeWithTag("reader.scroll.next").fetchSemanticsNode().config[SemanticsActions.OnClick].action
        compose.runOnIdle {
            checkNotNull(press)()
            runBlocking { model.go(toChapter = 1) }
        }
        giveTime()
        assertEquals(1, model.chapterIndex)
    }

    @Test
    fun `the chapter after the one that is coming is not laid out until it has come`() {
        val model = show(chapters = (1..4).map { chapter(it) })
        toEnd(model)
        compose.mainClock.autoAdvance = false
        val press = compose.onNodeWithTag("reader.scroll.next").fetchSemanticsNode().config[SemanticsActions.OnClick].action
        compose.runOnUiThread { checkNotNull(press)() }
        frames(200) { model.chapterIndex == 1 }
        assertEquals(1, model.chapterIndex)
        repeat(8) {
            frames(1) { false }
            assertNull("laid out in the frames of the turn", model.neighbours[true]?.takeIf { it.origin == 1 })
        }
        compose.mainClock.autoAdvance = true
        await { model.neighbours[true]?.origin == 1 }
    }

    /** Its foot may be on screen at once, and would say "Keep reading" there until it is known what is next. */
    @Test
    fun `a chapter gone to from a list has the next one got ready at once`() {
        val model = show()
        compose.mainClock.autoAdvance = false
        compose.runOnUiThread { runBlocking { model.go(toChapter = 1) } }
        // Well inside the quarter of a second a pull has to wait.
        frames(10) { model.neighbours[true]?.origin == 1 }
        assertEquals(1, model.neighbours[true]?.origin)
        compose.mainClock.autoAdvance = true
    }

    /** What a system gesture, a call or the notification shade does to a finger. It ends in the scroll as a lift does. */
    @Test
    fun `a touch the system takes away springs back, however far it was pulled`() {
        val model = show()
        toEnd(model)
        drag(far)
        assertEquals("it would have counted", 1, haptics.size)
        touch {
            advanceEventTime(400)
            cancel()
        }
        rest()
        assertEquals(0, model.chapterIndex)
        assertTrue(model.scroll.extent.isAtEnd(model.scroll.top))
        // And the next one, meant, still does.
        drag(far)
        lift()
        rest()
        assertEquals(1, model.chapterIndex)
    }

    @Test
    fun `a second finger is not a pull`() {
        val model = show()
        toEnd(model)
        drag(far)
        touch {
            down(1, page(100f, 300f))
            advanceEventTime(200)
            up(1)
            advanceEventTime(200)
            up(0)
        }
        rest()
        assertEquals(0, model.chapterIndex)
    }

    @Test
    fun `a wheel turned at the end goes nowhere`() {
        val model = show()
        toEnd(model)
        // A press of the mouse there first, which holds nothing.
        compose.onRoot().performMouseInput {
            moveTo(page(200f, 300f))
            press()
            release()
            repeat(40) {
                scroll(6f)
                advanceEventTime(16)
            }
        }
        rest()
        assertEquals(0, model.chapterIndex)
        assertTrue(haptics.isEmpty())
    }

    @Test
    fun `the button at the end goes on, and so does TalkBack's action, but its scroll stops there`() {
        val model = show()
        val scroll = { compose.onNodeWithTag("reader.scroll").fetchSemanticsNode().config }
        val range = scroll()[SemanticsProperties.VerticalScrollAxisRange]
        assertEquals(0f, range.value(), 0f)
        assertEquals(model.scroll.extent.furthest.toFloat(), range.maxValue(), 0f)

        val first = model.spokenPageText
        assertTrue(compose.runOnIdle { scroll()[SemanticsActions.ScrollBy].action!!.invoke(0f, 500f) })
        rest()
        assertTrue(model.scroll.top > 0)
        assertFalse("other words are read out", first == model.spokenPageText)

        toEnd(model)
        assertFalse(compose.runOnIdle { scroll()[SemanticsActions.ScrollBy].action!!.invoke(0f, 500f) })
        assertFalse(compose.runOnIdle { scroll()[SemanticsActions.OnClick].action!!.invoke() })
        rest()
        assertEquals(0, model.chapterIndex)

        compose.onNodeWithTag("reader.scroll.next").performClick()
        rest()
        assertEquals(1, model.chapterIndex)
        assertTrue("a press of it is not a tap on the page", model.chromeVisible)
        compose.onNodeWithTag("reader.scroll").performCustomAccessibilityActionWithLabel(ScrollCopy.PREVIOUS)
        rest()
        assertEquals(0, model.chapterIndex)
    }

    @Test
    fun `a tap anywhere shows and hides the controls, and one that stops the page does only that`() {
        val model = show()
        val top = model.scroll.top
        for ((x, visible) in listOf(12f to false, 200f to true, 390f to false, 200f to true)) {
            touch { click(page(x, 300f)) }
            rest()
            assertEquals("at $x", visible, model.chromeVisible)
        }
        assertEquals(top, model.scroll.top, 0.0)

        // By hand, or the page would be let come to rest before every touch.
        compose.mainClock.autoAdvance = false
        fun flick() = touch {
            down(page(200f, 600f))
            repeat(6) { moveBy(Offset(0f, -16f * density), delayMillis = 8) }
            up()
        }
        flick()
        compose.mainClock.advanceTimeBy(96)
        val before = model.scroll.top
        compose.mainClock.advanceTimeBy(32)
        val going = model.scroll.top
        assertTrue("on its way, from $before to $going", going > before + 1 && !model.scroll.extent.isAtEnd(going))
        touch { click(page(200f, 300f)) }
        compose.mainClock.advanceTimeBy(48)
        val stopped = model.scroll.top
        compose.mainClock.advanceTimeBy(1_500)
        assertEquals("it stopped", stopped, model.scroll.top, 1.0)
        assertTrue("and that was all", model.chromeVisible)
        compose.mainClock.autoAdvance = true
        rest()
        touch { click(page(200f, 300f)) }
        rest()
        assertFalse("and the next tap is a tap", model.chromeVisible)
    }

    @Test
    fun `a held finger selects, and drawing it out does not scroll`() {
        val model = show()
        touch {
            down(page(120f, 200f))
            advanceEventTime(500)
            moveBy(Offset(0f, 1f))
        }
        compose.waitForIdle()
        val held = assertNotNull(model.selection).let { model.selection!! }
        touch {
            repeat(10) { moveBy(Offset(0f, 20f * density), delayMillis = 24) }
            up()
        }
        rest()
        assertEquals(0.0, model.scroll.top, 0.0)
        assertTrue(checkNotNull(model.selection).length > held.length)
        touch { click(page(200f, 100f)) }
        rest()
        assertNull("a tap lets go of it", model.selection)
        assertTrue(model.chromeVisible)
    }

    @Test
    fun `Page Down, Page Up and Space go a screen at a time, and stop at the end`() {
        val model = show()
        val keys = compose.onRoot()
        keys.performKeyInput { pressKey(Key.PageDown) }
        rest()
        val one = model.scroll.top
        val screen = model.scroll.extent.viewport
        assertTrue("$one of $screen", one > screen * 0.8 && one < screen)
        keys.performKeyInput { pressKey(Key.Spacebar) }
        rest()
        assertTrue(model.scroll.top > one)
        keys.performKeyInput { pressKey(Key.PageUp) }
        rest()
        assertTrue(model.scroll.top < one + screen * 0.2)
        repeat(60) {
            keys.performKeyInput { pressKey(Key.PageDown) }
            rest(400)
        }
        assertTrue(model.scroll.extent.isAtEnd(model.scroll.top))
        assertEquals(0, model.chapterIndex)
    }

    @Test
    fun `a chapter shorter than the screen is pulled either way, and named for what comes after an empty one`() {
        val model = show(
            listOf(chapter(1), chapter(2, "<p>A few words and no more.</p>"), chapter(3, "<p> </p>"), chapter(4)),
        ) { it.go(toChapter = 1) }
        assertEquals(0.0, model.scroll.extent.furthest, 0.0)
        val foot = compose.onNodeWithTag("reader.scroll.next")
        foot.assertIsDisplayed()
        await { compose.onAllNodesWithTag("reader.scroll.next").fetchSemanticsNodes().single().config[SemanticsProperties.Text].any { it.text == "Chapter 4" } }
        drag(-far)
        lift()
        rest()
        assertEquals(0, model.chapterIndex)
        compose.runOnIdle { runBlocking { model.go(toChapter = 1) } }
        rest()
        drag(far)
        lift()
        // Stepping over the empty one lays out the chapter past it, in a real thread's time.
        await { model.chapterIndex == 3 }
        rest()
    }

    @Test
    fun `the button is as tall as a finger needs, below the last line`() {
        val model = show()
        toEnd(model)
        val bounds = compose.onNodeWithTag("reader.scroll.next").getBoundsInRoot()
        assertTrue("${bounds.bottom - bounds.top}", (bounds.bottom - bounds.top).value >= 47.5f)
        val lastLine = (model.layout!!.contentHeight - model.scroll.top) / density + INSET_TOP + ReaderChrome.BAR_HEIGHT
        assertTrue(bounds.top.value >= lastLine)
    }

    /** The book's files, which a test may keep the reader waiting for. */
    private class SlowFiles : CoroutineDispatcher() {
        private val waiting = ArrayList<Pair<CoroutineContext, Runnable>>()
        var isHeld = false
            set(value) {
                field = value
                if (value) return
                val due = waiting.toList()
                waiting.clear()
                for ((context, block) in due) Dispatchers.Main.dispatch(context, block)
            }

        override fun dispatch(context: CoroutineContext, block: Runnable) {
            if (isHeld) waiting += context to block else Dispatchers.Main.dispatch(context, block)
        }
    }

    @Test
    fun `the layout changed with the book open keeps the line, there and back`() {
        val model = show()
        drag(400f)
        lift()
        rest()
        val (top, line) = model.scroll.top to model.scroll.anchor
        assertTrue(line > 0)
        for (turn in 1..3) {
            compose.runOnIdle { settings.pageLayout = PageLayout.PAGES }
            await { !model.scrolls }
            rest()
            compose.onNodeWithTag("reader.scroll").assertDoesNotExist()
            assertTrue("on the page that has it", model.currentPage!!.characterRange.contains(line))
            compose.runOnIdle { settings.pageLayout = PageLayout.SCROLL }
            await { model.scrolls }
            rest()
            assertEquals("time $turn", line, model.scroll.anchor)
            assertEquals("time $turn", top, model.scroll.top, model.layout!!.lines.first().let { it.bottom - it.top })
        }
        compose.runOnIdle { settings.einkMode = true }
        await { !model.scrolls }
        assertTrue("and an E Ink screen has pages", model.currentPage!!.characterRange.contains(line))
    }

    @Test
    fun `the guide speaks of scrolling, where a tap turns nothing`() {
        show(seenCoach = false)
        compose.onNodeWithContentDescription(CoachCopy.SPOKEN_SCROLL, substring = true).assertExists()
        compose.onNodeWithContentDescription(CoachCopy.SPOKEN_ZONES, substring = true).assertDoesNotExist()
    }

    @Test
    fun `a next chapter that is not ready is waited for, at the end, and then comes`() {
        val files = SlowFiles()
        val model = show(io = files)
        compose.runOnIdle {
            model.dropNeighbours()
            files.isHeld = true
            model.prefetchNeighbours()
        }
        toEnd(model)
        compose.onNodeWithTag("reader.scroll.waiting").assertDoesNotExist()
        drag(far)
        lift()
        compose.mainClock.advanceTimeBy(1_000)
        assertEquals(0, model.chapterIndex)
        compose.onNodeWithTag("reader.scroll.waiting").assertExists()
        // Asked for once, however often it is asked for.
        drag(far)
        lift()
        compose.runOnIdle { files.isHeld = false }
        await { model.chapterIndex == 1 }
        rest()
        assertEquals(1, model.chapterIndex)
        assertEquals(0.0, model.scroll.top, 0.0)
        compose.onNodeWithTag("reader.scroll.waiting").assertDoesNotExist()
    }

    @Test
    fun `a next chapter that cannot be opened springs back and says so, and can be tried again`() {
        val model = show(listOf(chapter(1), chapter(2, "<p>A <b>broken chapter</p>")))
        toEnd(model)
        val stood = compose.onNodeWithTag("reader.scroll.next").getBoundsInRoot()
        repeat(2) {
            haptics.clear()
            drag(far)
            assertEquals(1, haptics.size)
            lift()
            rest()
            assertEquals(0, model.chapterIndex)
            assertNotNull(model.chapterNotice)
            assertEquals(stood.top.value, compose.onNodeWithTag("reader.scroll.next").getBoundsInRoot().top.value, 0.5f)
            assertTrue(model.scroll.extent.isAtEnd(model.scroll.top))
        }
    }

    @Test
    fun `a next chapter with this one's name, or none, is only more to read`() {
        val model = show(listOf(chapter(1), chapter(2).copy(title = "Chapter 1"), chapter(3)))
        toEnd(model)
        compose.onNodeWithTag("reader.scroll.next").assertTextEquals(ScrollCopy.NEXT_UNNAMED)
        compose.runOnIdle { runBlocking { model.go(toChapter = 1) } }
        toEnd(model)
        compose.onNodeWithTag("reader.scroll.next").assertTextEquals(ScrollCopy.NEXT, "Chapter 3")
    }

    @Test
    fun `with motion removed the page is still drawn by the finger, and the next chapter still comes`() {
        Settings.Global.putFloat(compose.activity.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 0f)
        try {
            val model = show()
            toEnd(model)
            val stood = compose.onNodeWithTag("reader.scroll.next").getBoundsInRoot().top
            drag(far)
            assertTrue(compose.onNodeWithTag("reader.scroll.next").getBoundsInRoot().top < stood - 20.dp)
            assertEquals(1, haptics.size)
            lift()
            rest()
            assertEquals(1, model.chapterIndex)
            assertEquals(0.0, model.scroll.top, 0.0)
        } finally {
            Settings.Global.putFloat(compose.activity.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f)
        }
    }

    /** A fold, a rotation and a window drawn wider are all this: the page under the finger is laid out again. */
    @Test
    fun `a pull does not outlive the page it began on`() {
        val model = show()
        toEnd(model)
        drag(far)
        val height = model.scroll.extent.viewport
        val anchor = model.scroll.anchor
        compose.runOnIdle { insetBottom = 160 }
        await { model.scroll.extent.viewport != height }
        rest()
        lift()
        rest()
        assertEquals(0, model.chapterIndex)
        assertEquals("and the line at the top is the one that was", anchor, model.scroll.anchor)
    }

    private companion object {
        const val INSET_TOP = 40
        const val INSET_BOTTOM = 24
    }
}
