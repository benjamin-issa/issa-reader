package com.benjaminissa.issareader.app.ui.reader

import androidx.activity.ComponentActivity
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.click
import androidx.compose.ui.test.doubleClick
import androidx.compose.ui.test.getBoundsInRoot
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.longClick
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.ScriptedBackend
import com.benjaminissa.issareader.app.model.AppModel
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.app.testApp
import com.benjaminissa.issareader.app.ui.player.PlayerText
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.app.ui.shell.FoldedDisplay
import com.benjaminissa.issareader.app.ui.shell.LocalAdaptiveSignals
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import com.benjaminissa.issareader.core.download.BookContentService
import com.benjaminissa.issareader.core.model.AudiobookManifest
import com.benjaminissa.issareader.playback.AudioPlayer
import com.benjaminissa.issareader.playback.AudiobookCoordinator
import com.benjaminissa.issareader.render.AdaptiveLayout
import com.benjaminissa.issareader.render.PageRect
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
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * A foldable turned and propped open like a laptop, on a narrated book
 * (1.12.1): the sentence being read above the fold, the player in a row below
 * it, over the page, which keeps its place. A Galaxy Z Fold 6's inner display
 * turned: 823 by 707, its hinge across the middle.
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w823dp-h707dp-xxhdpi")
class TablePoseTest {
    @get:Rule
    val compose = createAndroidComposeRule<ComponentActivity>()

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val openings = mutableListOf<ReaderOpening>()

    @After
    fun tearDown() {
        scope.cancel()
        openings.forEach { it.tearDown() }
    }

    private val window = AdaptiveLayout.Size(823.0, 707.0)
    private var signals by mutableStateOf(AdaptiveLayout.Signals.NONE)

    /** A read-along of forty sentences, one to a paragraph. */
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

    private fun show(epub: ByteArray, narrated: Boolean, halfOpened: Boolean = true, app: AppModel? = null): ReaderModel {
        val opening = ReaderOpening(epub, narrated = narrated).also { openings += it }
        val density = compose.activity.resources.displayMetrics.density.toDouble()
        val model = opening.model(scope, Dispatchers.Main, style = ReaderStyle(), scale = density)
        val defaults = InMemoryKeyValueStore().apply {
            putBoolean(SEEN_COACH_KEY, true)
            putBoolean(SEEN_NARRATION_TIP_KEY, true)
        }
        val settings = PlaybackSettings(InMemoryKeyValueStore())
        signals = FoldedDisplay.signals(window, halfOpened = halfOpened, across = true)
        compose.setContent {
            IssaTheme(darkTheme = false) {
                CompositionLocalProvider(LocalAdaptiveSignals provides signals) {
                    ReaderView(
                        model, ReaderEnvironment(settings, testFonts, defaults, appScope = scope, app = app),
                        onClose = {},
                        insets = ReaderInsets.Edges(24.dp, 24.dp),
                    )
                }
            }
        }
        compose.waitUntil(30_000) { model.phase == ReaderModel.Phase.Ready }
        compose.waitForIdle()
        return model
    }

    private fun shows(tag: String): Boolean =
        compose.onAllNodesWithTag(tag, useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty()

    @Test
    fun `propped open on a narrated book, the passage is above the fold and the player below`() {
        show(narratedBook(), narrated = true)
        assertTrue("no table pose", shows("reader.tablePose"))
        val passage = compose.onNodeWithTag("reader.narratedPassage", useUnmergedTree = true).getBoundsInRoot()
        val player = compose.onNodeWithTag("player.landscape", useUnmergedTree = true).getBoundsInRoot()
        // The hinge has no width: the fold is the line at half the height.
        assertTrue("the passage runs past the fold (${passage.bottom})", passage.bottom.value <= 353.5f + 0.5f)
        assertTrue("the player starts above the fold (${player.top})", player.top.value >= 353.5f - 0.5f)
        assertTrue(shows("player.playPause"))
    }

    /** By identity: the passage is the paragraph of the sentence the voice is on, not the page's first. */
    @Test
    fun `the passage is the paragraph the voice is in`() {
        val model = show(narratedBook(), narrated = true)
        compose.waitUntil(10_000) { model.readalong != null }
        val layout = model.layout!!
        val timeline = model.timeline!!
        // A sentence that is not the chapter's first, so the passage cannot be right by accident.
        val entry = timeline.entries.filter { layout.fragmentRange(it.fragmentId) != null }.let { it[it.size / 2] }
        compose.runOnIdle { runBlocking { model.resumeNarration(entry, playing = false) } }
        compose.waitForIdle()
        val range = layout.fragmentRange(entry.fragmentId)!!
        val sentence = layout.text.substring(range.location, range.end).trim()
        val passage = model.narratedPassage!!
        assertTrue("the passage holds the voice's sentence", passage.text.contains(sentence))
        assertEquals(sentence, passage.text.substring(passage.sentence.location, passage.sentence.end).trim())
        // Merged, as TalkBack hears it: the chapter's name and the paragraph.
        val said = compose.onNodeWithTag("reader.narratedPassage").fetchSemanticsNode()
            .config.getOrNull(SemanticsProperties.Text)?.joinToString(" ") { it.text } ?: ""
        assertTrue("the screen shows it", said.contains(sentence))
    }

    /** The voice reads one chapter and the reader has gone to look at another. */
    @Test
    fun `with the voice in another chapter, Press play is said only while it is paused`() {
        val ids = (0 until 12).map { "s$it" }
        fun body(of: String) = ids.joinToString("") { "<p><span id=\"$it\">$of ${it.drop(1)} is long enough to take a line or two of the page.</span></p>" }
        val model = show(
            com.benjaminissa.issareader.app.TestEpub.data(
                title = "A Read-Along",
                chapters = listOf("one", "two").map { com.benjaminissa.issareader.app.TestEpub.Chapter(it, it, body("Sentence of $it"), narrated = ids) },
                audio = com.benjaminissa.issareader.app.SilentAudio.wav(60),
            ),
            narrated = true,
        )
        compose.waitUntil(10_000) { model.readalong != null }
        val entry = checkNotNull(model.timeline).entries.first { it.textHref == checkNotNull(model.epubPackage).spine[1].href }
        fun said() = compose.onNodeWithTag("reader.narratedPassage").fetchSemanticsNode()
            .config.getOrNull(SemanticsProperties.Text)?.joinToString(" ") { it.text } ?: ""
        compose.runOnIdle {
            runBlocking {
                model.resumeNarration(entry, playing = true)
                model.go(toChapter = 0)
            }
        }
        compose.waitForIdle()
        assertTrue(model.isPlaying)
        assertEquals(0, model.chapterIndex)
        assertFalse(said(), said().contains("Press play"))
        compose.runOnIdle { checkNotNull(model.readalong).player.pause() }
        compose.waitForIdle()
        assertTrue(said(), said().contains("Press play"))
    }

    @Test
    fun `open flat, or on a book with no narration, there is no table pose`() {
        val narrated = show(narratedBook(), narrated = true, halfOpened = false)
        assertTrue("flat is the page", !shows("reader.tablePose"))
        // Bent again, it comes; flat again, it goes, and the page is where it was.
        val page = narrated.pageIndex
        signals = FoldedDisplay.signals(window, halfOpened = true, across = true)
        compose.waitForIdle()
        assertTrue(shows("reader.tablePose"))
        signals = FoldedDisplay.signals(window, halfOpened = false, across = true)
        compose.waitForIdle()
        assertTrue(!shows("reader.tablePose"))
        assertEquals(page, narrated.pageIndex)
    }

    /**
     * Propped open with a hinge 24 dp wide, as some foldables report theirs,
     * so the fold is a band a finger can land on.
     */
    private fun wideHinge(): AdaptiveLayout.Signals =
        AdaptiveLayout.Signals.of(window, listOf(AdaptiveLayout.Region(PageRect(0.0, 341.5, 823.0, 24.0), isActive = true)))

    private fun at(x: Dp, y: Dp): Offset = with(compose.density) { Offset(x.toPx(), y.toPx()) }

    /**
     * The page is still there under the pose, keeping its place, and nothing
     * may reach it: where the pose has no control of its own — the fold,
     * the strip beside the player, the gap between two of its buttons — a
     * tap turns no page and brings no tools, a long press selects nothing
     * and a double tap starts no voice.
     */
    @Test
    fun `in the table pose a touch on the fold, beside the player or between its buttons leaves the hidden page alone`() {
        val model = show(narratedBook(), narrated = true)
        signals = wideHinge()
        compose.waitForIdle()
        assertTrue("no table pose", shows("reader.tablePose"))
        compose.waitUntil(10_000) { model.readalong != null }
        val page = model.pageIndex
        val chrome = model.chromeVisible
        val player = compose.onNodeWithTag("player.landscape", useUnmergedTree = true).getBoundsInRoot()
        val play = compose.onNodeWithTag("player.playPause", useUnmergedTree = true).getBoundsInRoot()
        val spots = listOf(
            // Where the page's right edge turns it forward.
            "the fold" to at(823.dp * 0.85f, 353.5.dp),
            "the strip beside the player" to at(player.right - 12.dp, (player.top + player.bottom) / 2),
            "the gap before Play" to at(play.left - 16.dp, (play.top + play.bottom) / 2),
        )
        for ((name, spot) in spots) {
            compose.onRoot().performTouchInput { click(spot) }
            compose.waitForIdle()
            assertEquals("$name: a tap turned the hidden page", page, model.pageIndex)
            assertEquals("$name: a tap toggled the tools", chrome, model.chromeVisible)
            compose.onRoot().performTouchInput { longClick(spot) }
            compose.waitForIdle()
            assertNull("$name: a long press selected hidden text", model.selection)
            compose.onRoot().performTouchInput { doubleClick(spot) }
            compose.waitForIdle()
            assertFalse("$name: a double tap started the voice", model.readalong?.player?.isPlaying == true)
            assertEquals("$name: a double tap moved the page", page, model.pageIndex)
        }
        // The passage's own tap still brings the tools back.
        compose.onNodeWithTag("reader.narratedPassage", useUnmergedTree = true).performTouchInput { click() }
        compose.waitForIdle()
        assertEquals(!chrome, model.chromeVisible)
    }

    /** In the tree TalkBack reads: the merged one, where a cleared node's children are gone. */
    private fun heard(tag: String): Boolean = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()

    /** TalkBack must not find, or turn, a page no one can see. */
    @Test
    fun `the hidden page and its footer are out of the semantics tree while the pose is up`() {
        show(narratedBook(), narrated = true)
        assertTrue(shows("reader.tablePose"))
        assertFalse("TalkBack can reach the hidden page", heard("reader.page"))
        assertFalse("TalkBack can reach the hidden footer", heard("reader.progress"))
        assertTrue("the passage is read instead", heard("reader.narratedPassage"))
        signals = FoldedDisplay.signals(window, halfOpened = false, across = true)
        compose.waitForIdle()
        assertTrue("open flat, the page is back", heard("reader.page"))
        assertTrue("and its footer", heard("reader.progress"))
    }

    /**
     * A flip phone half-folded, a Galaxy Z Flip or a Razr: the fold across a
     * window about 411 dp wide, where the player's row would not fit. It
     * keeps the reader it has today (Android's own rule; iPhone Duo folds
     * like a book).
     */
    @Test
    @Config(qualifiers = "w411dp-h1005dp-xxhdpi")
    fun `a flip phone half-folded keeps the ordinary reader`() {
        show(narratedBook(), narrated = true, halfOpened = false)
        val flip = AdaptiveLayout.Size(411.0, 1005.0)
        signals = AdaptiveLayout.Signals.of(flip, listOf(AdaptiveLayout.Region(PageRect(0.0, 502.5, 411.0, 0.0), isActive = true)))
        compose.waitForIdle()
        assertFalse("a flip phone got the table pose", shows("reader.tablePose"))
        assertTrue(shows("reader.page"))
    }

    /**
     * While the audiobook engine holds the reader's book, a hand-off to the
     * reader skipped or still under way, it is what plays: the table pose's
     * player shows it and acts on it, as the player sheet does, and not the
     * reader's idle read-along.
     */
    @Test
    fun `with the audiobook engine holding the book, the table pose's player is that engine's`() {
        val app = testApp(scope)
        val model = show(narratedBook(), narrated = true, app = app)
        assertTrue(shows("reader.tablePose"))
        // Three tracks of 1,000 seconds: what is left reads in the engine's
        // minutes, the whole book's or the first track's, never the
        // read-along's one.
        val engineTimes = listOf("-" + PlayerText.timeText(3_000.0), "-" + PlayerText.timeText(1_000.0))
        fun showsEngine(): Boolean = engineTimes.any { time ->
            compose.onAllNodes(hasText(time) and hasAnyAncestor(hasTestTag("player.landscape")), useUnmergedTree = true)
                .fetchSemanticsNodes().isNotEmpty()
        }
        assertFalse("the reader's own read-along was not what showed", showsEngine())

        val coordinator = AudiobookCoordinator(
            manifest = AudiobookManifest(
                metadata = AudiobookManifest.Metadata(title = mapOf("und" to "A Read-Along")),
                readingOrder = (0 until 3).map { AudiobookManifest.Track(href = "t$it.mp3", type = "audio/mpeg", duration = 1_000.0) },
            ),
            // A source nothing can open: the player only has to draw it.
            source = AudiobookCoordinator.Source.Local(java.io.File(System.getProperty("java.io.tmpdir"), "missing-${model.book.uuid}.mp3")),
            player = AudioPlayer(ScriptedBackend()),
            scope = scope,
        )
        compose.runOnIdle { app.installListening(coordinator, model.book, BookContentService.Format.AUDIOBOOK) }
        compose.waitForIdle()
        assertTrue("the table pose's player still shows the reader's idle read-along", showsEngine())
    }

    @Test
    fun `a book with no narration keeps its page in the table pose`() {
        show(Fixtures.epub("alice.epub").readBytes(), narrated = false)
        assertTrue(!shows("reader.tablePose"))
        assertTrue(shows("reader.page"))
    }
}
