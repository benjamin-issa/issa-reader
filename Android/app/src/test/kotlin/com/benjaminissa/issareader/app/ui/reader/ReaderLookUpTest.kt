package com.benjaminissa.issareader.app.ui.reader

import androidx.activity.ComponentActivity
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.getBoundsInRoot
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onChildren
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.SilentAudio
import com.benjaminissa.issareader.app.TestEpub
import com.benjaminissa.issareader.app.lookup.EnglishDictionary
import com.benjaminissa.issareader.app.lookup.dictionary
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.app.reader.isVisiting
import com.benjaminissa.issareader.app.reader.lookUpTerm
import com.benjaminissa.issareader.app.reader.narrowSelection
import com.benjaminissa.issareader.app.reader.scrollBy
import com.benjaminissa.issareader.app.reader.scrollSettled
import com.benjaminissa.issareader.app.reader.visit
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import com.benjaminissa.issareader.render.PageLayout
import com.benjaminissa.issareader.render.ReaderChrome
import com.benjaminissa.issareader.render.TextRange
import com.benjaminissa.issareader.ui.IssaTheme
import com.github.takahirom.roborazzi.captureRoboImage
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

/**
 * Look Up from the page: a press selects the whole sentence, and it is the word
 * under the finger that is looked up.
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w402dp-h874dp-xxhdpi")
class ReaderLookUpTest {
    @get:Rule
    val compose = createAndroidComposeRule<ComponentActivity>()

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val openings = mutableListOf<ReaderOpening>()
    private lateinit var settings: PlaybackSettings

    @After
    fun tearDown() {
        scope.cancel()
        openings.forEach { it.tearDown() }
    }

    private val sentence = "The rabbit ran along the harbour wall towards the lighthouse"

    private fun show(
        eink: Boolean = false,
        narrated: Boolean = false,
        fontScale: Float = 1f,
        dictionary: EnglishDictionary? = dictionary(),
        language: String = "en",
        pageLayout: PageLayout = PageLayout.PAGES,
    ): ReaderModel {
        val ids = (0 until 40).map { "s$it" }
        val chapters = listOf("one", "two").map { name ->
            TestEpub.Chapter(name, name, ids.joinToString("") { "<p><span id=\"$it\">$sentence.</span></p>" }, narrated = if (narrated) ids else emptyList())
        }
        val opening = ReaderOpening(TestEpub.data(chapters = chapters, audio = SilentAudio.wav(90), language = language), narrated = narrated)
            .also { openings += it }
        val density = compose.activity.resources.displayMetrics.density.toDouble()
        val model = opening.model(scope, Dispatchers.Main, scale = density)
        val defaults = InMemoryKeyValueStore().apply {
            putBoolean(SEEN_COACH_KEY, true)
            putBoolean(SEEN_NARRATION_TIP_KEY, true)
        }
        settings = PlaybackSettings(InMemoryKeyValueStore()).apply {
            einkMode = eink
            this.pageLayout = pageLayout
        }
        compose.setContent {
            CompositionLocalProvider(LocalDensity provides Density(density.toFloat(), fontScale)) {
                IssaTheme(darkTheme = false, eink = eink) {
                    ReaderView(
                        model, ReaderEnvironment(settings, testFonts, defaults, appScope = scope, dictionary = dictionary),
                        onClose = {},
                        insets = ReaderInsets.Edges(40.dp, 24.dp),
                    )
                }
            }
        }
        compose.waitUntil(30_000) { model.phase == ReaderModel.Phase.Ready }
        compose.waitForIdle()
        return model
    }

    /** Holds a finger on a word of a sentence on the page. */
    private fun press(model: ReaderModel, id: String, word: String) = compose.runOnIdle {
        val layout = checkNotNull(model.layout)
        val start = checkNotNull(layout.fragmentRange(id)).location + sentence.indexOf(word)
        val rect = layout.rects(TextRange(start, word.length), checkNotNull(model.currentPage)).first()
        model.beginSelection(rect.x + rect.width / 2, rect.y + rect.height / 2)
    }

    private fun selected(model: ReaderModel): String? = compose.runOnIdle { model.selectedText }

    private fun shown(tag: String): Boolean = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()

    /** A word in the middle of a sentence in the middle of the page, and the last word of the last whole one. */
    private fun presses(model: ReaderModel): List<Pair<String, String>> {
        val layout = checkNotNull(model.layout)
        val page = checkNotNull(model.currentPage)
        val whole = (0 until 40).map { "s$it" }.filter { checkNotNull(layout.fragmentRange(it)).end <= page.characterRange.end }
        return listOf(whole[whole.size / 2] to "harbour", whole.last() to "lighthouse")
    }

    @Test
    fun `the word pressed is looked up, never the sentence it selected`() {
        val model = show()
        for ((id, word) in presses(model)) {
            press(model, id, word)
            assertTrue("a press selects the sentence, as it did", checkNotNull(selected(model)).startsWith(sentence))
            val term = compose.runOnIdle { checkNotNull(model.lookUpTerm) }
            assertEquals(word, term.unanswered.text)
            assertEquals(listOf(word), term.candidates.map { it.text })

            compose.onNodeWithTag("reader.selection.lookUp").performClick()
            compose.waitUntil(5_000) { selected(model) == word }
            compose.waitForIdle()

            assertTrue("$word: the sheet is not up", shown("screen.lookUp"))
            compose.onNodeWithTag("lookUp.senses").onChildren().fetchSemanticsNodes()
                .first().config.getOrNull(SemanticsProperties.Text).orEmpty().single().text.let { assertEquals(word, it) }
            compose.onNode(hasText("Done")).performClick()
            compose.waitUntil(5_000) { !shown("screen.lookUp") }
            compose.runOnIdle { model.clearSelection() }
        }
    }

    /** By a real finger, since where the words are under it is what scrolling changes. */
    @Test
    fun `on a page that scrolls, with the top line cut in half, it is still the word under the finger`() {
        val model = show(pageLayout = PageLayout.SCROLL)
        compose.runOnIdle {
            val layout = checkNotNull(model.layout)
            val line = layout.lines.first { it.top > model.scroll.extent.viewport / 2 }
            model.scrollBy((line.top + line.bottom) / 2)
            model.scrollSettled()
        }
        compose.mainClock.advanceTimeBy(1_000)
        compose.waitForIdle()
        val density = compose.activity.resources.displayMetrics.density
        val top = model.scroll.top
        for ((id, word) in presses(model)) {
            val at = compose.runOnIdle {
                val layout = checkNotNull(model.layout)
                val start = checkNotNull(layout.fragmentRange(id)).location + sentence.indexOf(word)
                val rect = layout.rects(TextRange(start, word.length), checkNotNull(model.page(facing = false))).first()
                Offset(
                    ((402 * density - layout.pageWidth) / 2 + rect.x + rect.width / 2).toFloat(),
                    ((40 + ReaderChrome.BAR_HEIGHT) * density + rect.y + rect.height / 2).toFloat(),
                )
            }
            compose.onRoot().performTouchInput {
                down(at)
                advanceEventTime(600)
                up()
            }
            compose.waitForIdle()
            assertTrue("$id, $word: ${selected(model)}", checkNotNull(selected(model)).startsWith(sentence))
            compose.onNodeWithTag("reader.selection.lookUp").performClick()
            compose.waitUntil(5_000) { selected(model) == word }
            compose.waitForIdle()
            assertTrue("$word: the sheet is not up", shown("screen.lookUp"))
            assertEquals("the page moved", top, model.scroll.top, 0.0)
            compose.onNode(hasText("Done")).performClick()
            compose.waitUntil(5_000) { !shown("screen.lookUp") }
            compose.runOnIdle { model.clearSelection() }
            compose.mainClock.advanceTimeBy(1_000)
        }
    }

    /**
     * No dictionary here knows a French book's words, so the sheet can only say
     * what was asked and hand it on. "harbour wall" stands for "pomme de terre":
     * a phrase the reader drew is one thing, and its first word another.
     */
    @Test
    fun `a phrase the reader drew is looked up whole, and one chosen for them is not`() {
        val model = show(language = "fr")
        val (id, word) = presses(model).first()
        fun lookedUp(expected: String) {
            compose.waitForIdle()
            compose.onNodeWithTag("reader.selection.lookUp").performClick()
            compose.waitUntil(5_000) { selected(model) == expected }
            compose.onNode(hasText("Done")).performClick()
            compose.waitUntil(5_000) { !shown("screen.lookUp") }
        }
        press(model, id, word)
        compose.runOnIdle {
            assertFalse(model.selectionIsDrawn)
            val layout = checkNotNull(model.layout)
            val start = checkNotNull(layout.fragmentRange(id)).location + sentence.indexOf("wall")
            val rect = layout.rects(TextRange(start, 4), checkNotNull(model.currentPage)).first()
            model.extendSelection(rect.x + rect.width / 2, rect.y + rect.height / 2)
            assertEquals("harbour wall", model.selectedText)
            assertTrue(model.selectionIsDrawn)
        }
        lookedUp("harbour wall")

        press(model, id, word)
        compose.runOnIdle { assertFalse(model.selectionIsDrawn) }
        lookedUp(word)
    }

    @Test
    fun `narrowing never reaches past what was selected`() {
        val model = show()
        val (id, word) = presses(model).first()
        press(model, id, word)
        val whole = compose.runOnIdle { checkNotNull(model.selection) }
        compose.runOnIdle {
            model.narrowSelection(TextRange(whole.location - 1, 4))
            assertEquals(whole, model.selection)
            model.narrowSelection(TextRange(whole.end - 2, 4))
            assertEquals(whole, model.selection)
            model.narrowSelection(TextRange(whole.location, 0))
            assertEquals(whole, model.selection)
            model.narrowSelection(TextRange(whole.location + 4, 6))
            assertEquals("rabbit", model.selectedText)
        }
    }

    @Test
    fun `at a linked place a word can still be looked up`() {
        val model = show()
        compose.runOnIdle { runBlocking { model.visit(1, "s3") } }
        compose.waitForIdle()
        assertTrue(model.isVisiting)
        press(model, "s3", "lighthouse")
        compose.onNodeWithTag("reader.selection.lookUp").performClick()
        compose.waitUntil(5_000) { selected(model) == "lighthouse" }
        assertTrue(model.isVisiting)
    }

    @Test
    fun `switched off, or with no dictionary, it is not offered`() {
        val model = show()
        val (id, word) = presses(model).first()
        press(model, id, word)
        compose.waitForIdle()
        assertTrue(shown("reader.selection.lookUp"))
        compose.runOnIdle { settings.showsLookUp = false }
        compose.waitForIdle()
        assertFalse(shown("reader.selection.lookUp"))
        assertTrue("the rest of the menu stays", shown("reader.selectionMenu"))
    }

    @Test
    fun `an app with no dictionary does not offer it`() {
        val model = show(dictionary = null)
        val (id, word) = presses(model).first()
        press(model, id, word)
        compose.waitForIdle()
        assertTrue(shown("reader.selectionMenu"))
        assertFalse(shown("reader.selection.lookUp"))
    }

    @Test
    fun `nothing selected is nothing to look up`() {
        val model = show()
        assertNull(compose.runOnIdle { model.lookUpTerm })
        assertNotNull(model.layout)
    }

    /** For looking at, in `app/build/reader-shots/`, when the suite runs with `-Proborazzi.test.record=true`. */
    private fun shot(name: String) = compose.onRoot().captureRoboImage("build/reader-shots/lookup-$name.png")

    private fun assertCapsuleFits(model: ReaderModel, name: String) {
        val (id, word) = presses(model).first()
        press(model, id, word)
        compose.waitForIdle()
        shot(name)
        val capsule = compose.onNodeWithTag("reader.selectionMenu").getBoundsInRoot()
        val root = compose.onRoot().getBoundsInRoot()
        assertTrue("${capsule.left} to ${capsule.right}", capsule.left >= root.left && capsule.right <= root.right)
        val count = compose.onNodeWithTag("reader.selectionMenu").onChildren().fetchSemanticsNodes().size
        assertEquals("Copy, Highlight, Look Up, Play and Done", 5, count)
        val done = compose.onNode(androidx.compose.ui.test.hasContentDescription("Done")).getBoundsInRoot()
        // Ask is the sixth where it is offered: there has to be room for it.
        val target = done.right - done.left
        assertTrue("no room for Ask beside the rest", (capsule.right - capsule.left) + target + 4.dp <= root.right - root.left)
    }

    @Test
    @Config(qualifiers = "w320dp-h640dp-xhdpi")
    fun `the capsule fits the narrowest phone`() = assertCapsuleFits(show(narrated = true), "capsule-320")

    @Test
    @Config(qualifiers = "w320dp-h640dp-xhdpi")
    fun `and the narrowest E Ink one, whose targets are larger`() = assertCapsuleFits(show(eink = true, narrated = true), "capsule-320-eink")

    @Test
    @Config(qualifiers = "w320dp-h640dp-xhdpi")
    fun `and with the largest text`() = assertCapsuleFits(show(eink = true, narrated = true, fontScale = 2f), "capsule-320-eink-largest")
}
