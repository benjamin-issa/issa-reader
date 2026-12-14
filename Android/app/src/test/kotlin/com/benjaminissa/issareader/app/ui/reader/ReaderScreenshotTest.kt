package com.benjaminissa.issareader.app.ui.reader

import androidx.activity.ComponentActivity
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.Modifier
import com.benjaminissa.issareader.app.reader.PageSize
import com.benjaminissa.issareader.render.EInkNarrationMark
import com.benjaminissa.issareader.render.PageCurl
import com.benjaminissa.issareader.render.PageTurnStyle
import com.benjaminissa.issareader.ui.color
import kotlin.math.abs
import kotlin.math.floor
import kotlin.math.hypot
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.graphics.toPixelMap
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.unit.dp
import androidx.compose.runtime.mutableStateOf
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.core.download.ReadAlongOffer
import com.benjaminissa.issareader.core.model.Annotation
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import com.benjaminissa.issareader.render.ReaderChrome
import com.benjaminissa.issareader.render.ReaderStyle
import com.benjaminissa.issareader.render.android.PageDrawing
import com.benjaminissa.issareader.render.ReaderTheme
import com.benjaminissa.issareader.testing.Fixtures
import com.benjaminissa.issareader.ui.EInk
import com.benjaminissa.issareader.ui.IssaTheme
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
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * The reader as the phone draws it, for comparing by eye with the iPhone's
 * (`docs/screenshots/ios-05`, `-06`, `-09`, `-14`, `-15`, `-16`, `-18`).
 * Written to `app/build/reader-shots/`.
 *
 * The status bar and the gesture handle are not drawn by Robolectric, so the
 * insets a phone of this size has are stated: 40 dp above, 24 below.
 */
@OptIn(ExperimentalRoborazziApi::class)
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w402dp-h874dp-xxhdpi")
class ReaderScreenshotTest {
    @get:Rule
    val compose = createAndroidComposeRule<ComponentActivity>()

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val openings = mutableListOf<ReaderOpening>()

    @After
    fun tearDown() {
        scope.cancel()
        openings.forEach { it.tearDown() }
    }

    private class Shown(val model: ReaderModel, val settings: PlaybackSettings)

    private fun show(
        fixture: java.io.File,
        theme: ReaderTheme = ReaderTheme.PAPER,
        narrated: Boolean = false,
        coach: Boolean = false,
        sheet: ReaderSheetKind? = null,
        eink: EInkNarrationMark? = null,
        fillsScreen: Boolean = false,
        fill: ReaderChrome.FillEdges? = null,
        verticalMargin: Double? = null,
        prepare: suspend (ReaderModel) -> Unit = {},
    ): Shown {
        val opening = ReaderOpening(fixture.readBytes(), narrated = narrated, title = "Alice's Adventures in Wonderland").also { openings += it }
        val density = compose.activity.resources.displayMetrics.density.toDouble()
        val model = opening.model(scope, Dispatchers.Main, scale = density)
        val defaults = InMemoryKeyValueStore()
        if (!coach) {
            defaults.putBoolean(SEEN_COACH_KEY, true)
            defaults.putBoolean(SEEN_NARRATION_TIP_KEY, true)
        }
        val settings = PlaybackSettings(InMemoryKeyValueStore())
        settings.readerStyle = ReaderStyle(theme = theme, fillsScreen = fillsScreen, verticalMargin = verticalMargin)
        if (eink != null) {
            settings.einkMode = true
            settings.einkNarrationMark = eink
        }
        val environment = ReaderEnvironment(settings, testFonts, defaults, appScope = scope)
        val presented = mutableStateOf<ReaderSheetKind?>(null)
        compose.setContent {
            IssaTheme(darkTheme = false, eink = eink != null) {
                ReaderView(
                    model, environment, onClose = {},
                    insets = ReaderInsets.Edges(40.dp, 24.dp, fill),
                    presentSheet = presented.value,
                )
            }
        }
        try {
            compose.waitUntil(30_000) { model.phase == ReaderModel.Phase.Ready || model.phase is ReaderModel.Phase.Failed }
        } catch (e: Throwable) {
            throw AssertionError("still ${model.phase}", e)
        }
        check(model.phase == ReaderModel.Phase.Ready) { "the book did not open: ${model.phase}" }
        compose.waitForIdle()
        // On the main thread, where the model lives, in one go.
        compose.runOnIdle { runBlocking { prepare(model) } }
        compose.waitForIdle()
        presented.value = sheet
        compose.waitForIdle()
        return Shown(model, settings)
    }

    private fun alice() = Fixtures.epub("alice.epub")

    private fun shot(name: String) {
        compose.waitForIdle()
        compose.onRoot().captureRoboImage("build/reader-shots/$name.png")
    }

    private fun screen(name: String) {
        compose.waitForIdle()
        captureScreenRoboImage("build/reader-shots/$name.png")
    }

    @Test
    fun paperOpening() {
        show(alice())
        shot("reader-paper")
    }

    @Test
    fun paperProse() {
        show(alice()) { model ->
            // The first chapter of the story, a page in.
            model.go(2)
            model.nextPage()
        }
        shot("reader-paper-prose")
    }

    @Test
    fun chromeHidden() {
        show(alice()) { model ->
            model.go(2)
            model.toggleChrome()
        }
        shot("reader-chrome-hidden")
    }

    /** The setting on, the chrome showing: the top bar and the footer drawn over the text, which runs under them. */
    @Test
    fun fillsScreenLight() {
        show(alice(), fillsScreen = true) { model -> model.go(2) }
        shot("reader-fills-screen-light")
    }

    /** The same, on a phone that lets the text reach into the status bar and the gesture band, with its own top and bottom. */
    @Test
    fun fillsScreenReachingIntoTheEdges() {
        val fill = ReaderChrome.FillEdges(sensorClearance = 22.0, indicatorClearance = 10.0, cornerRadius = 40.0)
        show(alice(), fillsScreen = true, fill = fill, verticalMargin = 12.0) { model -> model.go(2) }
        shot("reader-fills-screen-reach-light")
    }

    @Test
    fun fillsScreenEink() {
        show(alice(), eink = EInkNarrationMark.UNDERLINE, fillsScreen = true) { model -> model.go(2) }
        shot("reader-fills-screen-eink")
    }

    @Test
    fun night() {
        show(alice(), theme = ReaderTheme.NIGHT) { model -> model.go(2) }
        shot("reader-night")
    }

    @Test
    fun illustration() {
        show(alice()) { model -> model.go(0) }
        shot("reader-illustration")
    }

    // The read-along, offered from inside an ebook. The iPhone's are the
    // sweep's `readerReadAlongRow`, `readerReadAlongTip`, `readerReadAlongRing`
    // and `readerReadAlongCancel`. A menu and the tip are windows of their own,
    // so those are pictures of the screen.

    /** An ebook whose read-along is on the server: the offer staged, as the sweep's fixture stages it. */
    private fun showOffer(
        offer: ReadAlongOffer,
        theme: ReaderTheme = ReaderTheme.PAPER,
        eink: EInkNarrationMark? = null,
        tip: Boolean = false,
    ): Shown = show(alice(), theme = theme, eink = eink) { model ->
        model.go(2)
        model.stagedReadAlongOffer = offer
        if (tip) model.presentReadAlongTip()
    }

    private val readAlongAvailable = ReadAlongOffer.Available(312_000_000)
    private val readAlongDownloading = ReadAlongOffer.Downloading(0.42, 131_040_000, 312_000_000)

    /** The menu's row, under Contents: "Download Read-Along", with the size under it. */
    @Test
    fun readAlongRow() {
        showOffer(readAlongAvailable)
        compose.onNodeWithTag("reader.more").performClick()
        screen("reader-readalong-row")
    }

    /** The tip, hanging from the menu button: the headphones, the two sentences, "Download · 312 MB" and its close button. */
    @Test
    fun readAlongTip() {
        showOffer(readAlongAvailable, tip = true)
        screen("reader-readalong-tip")
    }

    /** The same on the narrowest phone the sweep draws, where the card has 12 dp either side to spare. */
    @Test
    @Config(qualifiers = "w360dp-h800dp-xxhdpi")
    fun readAlongTipNarrow() {
        showOffer(readAlongAvailable, tip = true)
        screen("reader-readalong-tip-360")
    }

    /** On a dark page the tip takes the page's own surface and inks. */
    @Test
    fun readAlongTipNight() {
        showOffer(readAlongAvailable, theme = ReaderTheme.NIGHT, tip = true)
        screen("reader-readalong-tip-night")
    }

    /** E-Ink mode: outlines for the tints and the shadow, black for the button. */
    @Test
    fun readAlongTipEink() {
        showOffer(readAlongAvailable, eink = EInkNarrationMark.UNDERLINE, tip = true)
        screen("reader-readalong-tip-eink")
    }

    /** 42 % of a download: the ring around the menu button. */
    @Test
    fun readAlongRing() {
        showOffer(readAlongDownloading)
        shot("reader-readalong-ring")
    }

    @Test
    fun readAlongRingEink() {
        showOffer(readAlongDownloading, eink = EInkNarrationMark.UNDERLINE)
        shot("reader-readalong-ring-eink")
    }

    /** And the row while it downloads: "Cancel Download", with how far it has got. */
    @Test
    fun readAlongCancel() {
        showOffer(readAlongDownloading)
        compose.onNodeWithTag("reader.more").performClick()
        screen("reader-readalong-cancel")
    }

    /** The download finished with the ebook still open: the notice, and Listen beside its words. */
    @Test
    fun readAlongListenNotice() {
        val shown = showOffer(readAlongDownloading)
        // On the test's own clock, so the notice's eight seconds do not pass
        // while the picture is being taken.
        compose.mainClock.autoAdvance = false
        compose.runOnIdle {
            shown.model.stagedReadAlongOffer = ReadAlongOffer.Ready
            Snapshot.sendApplyNotifications()
        }
        // Long enough for the notice to have faded in.
        compose.mainClock.advanceTimeBy(600)
        compose.onNodeWithTag("reader.notice.action").assertExists()
        shot("reader-readalong-listen")
    }

    @Test
    fun readAlongHighlight() {
        show(Fixtures.playback("readalong.epub"), narrated = true, prepare = ::narrateASentence)
        shot("reader-readalong")
    }

    private suspend fun narrateASentence(model: ReaderModel) {
        val fragments = model.layout?.fragmentRanges?.keys?.toList().orEmpty()
        val href = model.epubPackage?.spine?.get(model.chapterIndex)?.href ?: return
        val target = fragments.getOrNull(1) ?: fragments.firstOrNull() ?: return
        while (model.readalong == null) kotlinx.coroutines.delay(10)
        model.readalong?.seekToFragment(target, href)
    }

    @Test
    fun einkUnderline() = einkMark(EInkNarrationMark.UNDERLINE)

    @Test
    fun einkOutline() = einkMark(EInkNarrationMark.OUTLINE)

    @Test
    fun einkInverted() = einkMark(EInkNarrationMark.INVERTED)

    private fun einkMark(mark: EInkNarrationMark) {
        show(Fixtures.playback("readalong.epub"), narrated = true, eink = mark, prepare = ::narrateASentence)
        shot("reader-eink-${mark.rawValue}")
    }

    /** The page on E-Ink's white, whatever the reader chose, with that choice kept. */
    @Test
    fun einkOverNight() {
        val shown = show(alice(), theme = ReaderTheme.NIGHT, eink = EInkNarrationMark.UNDERLINE) { model -> model.go(2) }
        assertEquals(ReaderTheme.EINK, shown.model.style.theme)
        assertEquals(ReaderTheme.NIGHT, shown.settings.readerStyle.theme)
        shot("reader-eink-prose")
    }

    /** On an actual page, and the marks each treated: stored highlight, narration and selection on one page. */
    @Test
    fun einkMarksOnOnePage() {
        val shown = show(Fixtures.playback("readalong.epub"), narrated = true, eink = EInkNarrationMark.OUTLINE) { model ->
            narrateASentence(model)
            val page = model.currentPage ?: return@show
            val layout = model.layout ?: return@show
            val fragments = layout.fragmentRanges.entries.sortedBy { it.value.location }
            val first = layout.rects(fragments[0].value, page).first()
            model.beginSelection(first.x + first.width / 2, first.y + first.height / 2)
            model.annotate(Annotation.Kind.HIGHLIGHT, Annotation.Tint.MOSS)
            val third = layout.rects(fragments[2].value, page).first()
            model.beginSelection(third.x + third.width / 2, third.y + third.height / 2)
        }
        compose.waitForIdle()
        val treatments = shown.model.currentSnapshot()?.marks()?.map { it.treatment }
        assertEquals(
            listOf(PageDrawing.Treatment.DASHED_UNDERLINE, PageDrawing.Treatment.OUTLINE, PageDrawing.Treatment.INVERTED),
            treatments,
        )
        shot("reader-eink-marks")
    }

    @Test
    fun marksOffAreFills() {
        val shown = show(Fixtures.playback("readalong.epub"), narrated = true, prepare = ::narrateASentence)
        compose.waitForIdle()
        assertEquals(listOf(PageDrawing.Treatment.FILL), shown.model.currentSnapshot()?.marks()?.map { it.treatment })
    }

    /** Changing the mark redraws the page: a snapshot that ignored it would keep the old one up. */
    @Test
    fun aChangedMarkIsANewSnapshot() {
        val shown = show(Fixtures.playback("readalong.epub"), narrated = true, eink = EInkNarrationMark.UNDERLINE, prepare = ::narrateASentence)
        compose.waitForIdle()
        val before = compose.runOnIdle { shown.model.currentSnapshot() }
        compose.runOnIdle {
            shown.settings.einkNarrationMark = EInkNarrationMark.INVERTED
            Snapshot.sendApplyNotifications()
        }
        compose.waitUntil(5_000) { shown.model.narrationMark == EInkNarrationMark.INVERTED }
        compose.waitForIdle()
        val after = compose.runOnIdle { shown.model.currentSnapshot() }
        assertNotEquals(before, after)
        assertEquals(PageDrawing.Treatment.INVERTED, after?.marks()?.single()?.treatment)
    }

    /** A bar's glyph answers a press, as a row does, though its ripple is off. */
    @Test
    fun einkGlyphInverts() {
        show(alice(), eink = EInkNarrationMark.UNDERLINE)
        val glyph = compose.onNodeWithContentDescription("Find in book")
        fun corner() = glyph.captureToImage().toPixelMap()[2, 2]
        assertEquals(Color.White, corner())
        glyph.performTouchInput { down(center) }
        compose.mainClock.advanceTimeBy(200)
        assertEquals("the press showed nothing", Color.Black, corner())
    }

    /** One way to highlight, for TalkBack as for the eye, on a page that has no tints. */
    @Test
    fun einkHasOneHighlightAction() {
        show(alice(), eink = EInkNarrationMark.UNDERLINE) { model -> model.go(2) }
        val labels = compose.onAllNodes(SemanticsMatcher.keyIsDefined(SemanticsActions.CustomActions)).fetchSemanticsNodes()
            .flatMap { node -> node.config[SemanticsActions.CustomActions].map { it.label } }
        assertEquals(listOf("Highlight page"), labels.filter { it.startsWith("Highlight") })
    }

    /** The first frame the view gets: what `ReaderScreen` does before it hands the model over. */
    @Test
    fun aModelFollowsThePageBeforeItIsDrawn() {
        val opening = ReaderOpening(alice().readBytes(), title = "Alice's Adventures in Wonderland").also { openings += it }
        val model = opening.model(scope, Dispatchers.Main, scale = 1.0)
        val settings = PlaybackSettings(InMemoryKeyValueStore())
        settings.einkMode = true
        settings.einkNarrationMark = EInkNarrationMark.OUTLINE
        assertEquals("the fixture has to start somewhere else", ReaderTheme.PAPER, model.style.theme)
        model.followPage(settings)
        assertEquals(ReaderTheme.EINK, model.style.theme)
        assertEquals(EInkNarrationMark.OUTLINE, model.narrationMark)
    }

    /** The bars' controls, with the chrome up, on a narrated book. */
    @Test
    fun einkTargets() {
        show(Fixtures.playback("readalong.epub"), narrated = true, eink = EInkNarrationMark.UNDERLINE)
        compose.waitForIdle()
        val floor = EInk.target.value * compose.density.density - 0.5f
        val small = compose.onAllNodes(hasClickAction()).fetchSemanticsNodes()
            .filter { minOf(it.size.width, it.size.height) < floor }
        assertTrue("targets under 48 dp: " + small.map { "${it.config} at ${it.size}" }, small.isEmpty())
    }

    @Test
    fun einkChromeHidden() {
        show(alice(), eink = EInkNarrationMark.UNDERLINE) { model ->
            model.go(2)
            model.toggleChrome()
        }
        shot("reader-eink-chrome-hidden")
    }

    @Test
    fun einkCoach() {
        show(alice(), coach = true, eink = EInkNarrationMark.UNDERLINE) { model -> model.go(2) }
        shot("reader-eink-coach")
    }

    @Test
    fun einkContents() {
        show(alice(), sheet = ReaderSheetKind.CONTENTS, eink = EInkNarrationMark.UNDERLINE)
        screen("reader-eink-contents")
    }

    @Test
    fun einkTypography() {
        show(alice(), sheet = ReaderSheetKind.TYPOGRAPHY, eink = EInkNarrationMark.UNDERLINE)
        screen("reader-eink-typography")
    }

    @Test
    fun selection() {
        show(Fixtures.playback("readalong.epub"), narrated = true) { model ->
            while (model.readalong == null) kotlinx.coroutines.delay(10)
            val page = model.currentPage ?: return@show
            val layout = model.layout ?: return@show
            // A stored highlight on the first sentence, and the third selected.
            val fragments = layout.fragmentRanges.entries.sortedBy { it.value.location }
            val first = layout.rects(fragments[0].value, page).first()
            model.beginSelection(first.x + first.width / 2, first.y + first.height / 2)
            model.annotate(Annotation.Kind.HIGHLIGHT, Annotation.Tint.MOSS)
            val third = layout.rects(fragments[2].value, page).first()
            model.beginSelection(third.x + third.width / 2, third.y + third.height / 2)
        }
        shot("reader-selection")
    }

    @Test
    fun marksSheet() {
        show(alice(), sheet = ReaderSheetKind.MARKS) { model ->
            model.go(2)
            model.toggleBookmark()
        }
        screen("reader-marks")
    }

    @Test
    fun coach() {
        show(alice(), coach = true)
        shot("reader-coach")
    }

    @Test
    fun typographySheet() {
        show(alice(), sheet = ReaderSheetKind.TYPOGRAPHY)
        screen("reader-aa-sheet")
    }

    /** The Aa sheet at half height over the page, with the margins drawn as bands after a preset. */
    @Test
    fun marginBands() {
        show(alice(), sheet = ReaderSheetKind.TYPOGRAPHY) { model -> model.go(2) }
        compose.onNodeWithTag("typography.margins.wide").performClick()
        screen("reader-margin-bands")
    }

    /** The same on an E Ink page: a hatch and a solid edge, nothing translucent. */
    @Test
    fun einkMarginBands() {
        show(alice(), sheet = ReaderSheetKind.TYPOGRAPHY, eink = EInkNarrationMark.UNDERLINE) { model -> model.go(2) }
        compose.onNodeWithTag("typography.margins.wide").performClick()
        screen("reader-eink-margin-bands")
    }

    @Test
    fun contentsSheet() {
        show(alice(), sheet = ReaderSheetKind.CONTENTS) { model -> model.go(2) }
        screen("reader-contents")
    }

    /** A book whose file has gone: the failure, in the page's own colours. */
    @Test
    fun failed() {
        val opening = ReaderOpening(alice().readBytes()).also { openings += it }
        opening.files.epub.delete()
        val model = opening.model(scope, Dispatchers.IO)
        val settings = PlaybackSettings(InMemoryKeyValueStore()).apply { readerStyle = ReaderStyle(theme = ReaderTheme.SEPIA) }
        compose.setContent {
            IssaTheme(darkTheme = false) {
                ReaderView(
                    model, ReaderEnvironment(settings, testFonts, InMemoryKeyValueStore(), appScope = scope),
                    onClose = {}, insets = ReaderInsets.Edges(40.dp, 24.dp),
                )
            }
        }
        compose.waitUntil(30_000) { model.phase is ReaderModel.Phase.Failed }
        shot("reader-failed")
    }

    /** The highlighter sample Settings shows, on a light and a dark page, in the page's own block. */
    @Test
    fun highlightSample() {
        compose.setContent {
            IssaTheme(darkTheme = false) {
                androidx.compose.foundation.layout.Column(
                    Modifier.background(com.benjaminissa.issareader.ui.Palette.paper).padding(16.dp),
                    verticalArrangement = androidx.compose.foundation.layout.Arrangement.spacedBy(16.dp),
                ) {
                    for (theme in ReaderTheme.offered) {
                        HighlightSample(theme, theme.highlightColor(null).color, fontFamily = null)
                    }
                }
            }
        }
        shot("highlight-sample")
    }

    @Test
    fun slideMidTurn() {
        midTurn(PageTurnStyle.SLIDE, "reader-turn-slide")
    }

    @Test
    fun coverMidTurn() {
        midTurn(PageTurnStyle.COVER, "reader-turn-cover")
    }

    /**
     * The curl Android draws, 40 % of the way through a tap's turn: the page
     * folding over by its bottom corner, the next page beneath it. Colour is
     * not in the accessibility tree, so the pixels are read: the back of the
     * page is washed in the paper's colour, the page beneath shows its own
     * paper, and the crease casts a shadow on it.
     */
    @Test
    fun curlMidTurn() {
        assertCurlDrawn(midTurn(PageTurnStyle.CURL, "reader-turn-curl"))
    }

    /** The same on a dark page: the wash is the night's paper, not a light sheet. */
    @Test
    fun curlMidTurnNight() {
        assertCurlDrawn(midTurn(PageTurnStyle.CURL, "reader-turn-curl-night", ReaderTheme.NIGHT))
    }

    /** At rest a curl draws the page exactly as a slide or a cover does: the style shows only while a page turns. */
    @Test
    fun curlAtRestIsThePage() {
        val track = showTrack()
        fun drawn(style: PageTurnStyle): android.graphics.Bitmap {
            compose.runOnIdle {
                track.turner.width = 402.0
                track.turner.adopt(style)
            }
            repeat(2) { compose.mainClock.advanceTimeByFrame() }
            return compose.onRoot().captureToImage().asAndroidBitmap()
        }
        val curl = drawn(PageTurnStyle.CURL)
        val slide = drawn(PageTurnStyle.SLIDE)
        val cover = drawn(PageTurnStyle.COVER)
        assertTrue("a curl at rest is not the page a slide shows", curl.sameAs(slide))
        assertTrue(curl.sameAs(cover))
    }

    /** The page track on its own, with a turner on a clock the test holds. */
    private class Track(
        val model: ReaderModel,
        val turner: PageTurner,
        val clock: DoubleArray,
        val theme: ReaderTheme,
        val density: Float,
    )

    private fun showTrack(theme: ReaderTheme = ReaderTheme.PAPER): Track {
        val opening = ReaderOpening(alice().readBytes()).also { openings += it }
        val density = compose.activity.resources.displayMetrics.density
        val model = opening.model(scope, Dispatchers.IO, style = ReaderStyle(theme = theme), scale = density.toDouble())
        val pageWidth = 402.dp - TRACK_MARGIN * 2
        runBlocking {
            model.open(PageSize(floor(pageWidth.value * density.toDouble()), floor(TRACK_PAGE_HEIGHT.value * density.toDouble())))
            model.go(2)
        }
        model.setReaderVisible(true)
        val clock = doubleArrayOf(1000.0)
        lateinit var turner: PageTurner
        compose.mainClock.autoAdvance = false
        compose.setContent {
            IssaTheme(darkTheme = false) {
                val turnScope = rememberCoroutineScope()
                turner = remember { PageTurner(model, turnScope) { clock[0] } }
                Box(Modifier.fillMaxSize().background(theme.background.color)) {
                    PageTrackView(
                        model, turner, pageWidth, TRACK_PAGE_HEIGHT,
                        PageInsets(0.dp, TRACK_MARGIN, TRACK_MARGIN, TRACK_MARGIN),
                        Modifier.padding(top = TRACK_TOP),
                    )
                }
            }
        }
        compose.mainClock.advanceTimeByFrame()
        return Track(model, turner, clock, theme, density)
    }

    /**
     * A tap's turn caught 40 % of the way through, on the turner's own clock:
     * the page it left and the page it is turning to, both on screen.
     */
    private fun midTurn(style: PageTurnStyle, name: String, theme: ReaderTheme = ReaderTheme.PAPER): Track {
        val track = showTrack(theme)
        val turner = track.turner
        compose.runOnIdle {
            turner.width = 402.0
            turner.adopt(style)
            turner.requestTurn(forward = true)
        }
        repeat(3) { compose.mainClock.advanceTimeByFrame() }
        check(track.model.pageIndex == 1) { "the turn was not made" }
        track.clock[0] += turner.timing.duration * 0.4
        repeat(2) { compose.mainClock.advanceTimeByFrame() }
        compose.onRoot().captureRoboImage("build/reader-shots/$name.png")
        return track
    }

    /**
     * Reads the curl back off the screen where [PageCurl] says its parts are:
     * the flap, the page beneath clear of the crease, and the page beneath
     * just beside it.
     */
    private fun assertCurlDrawn(track: Track) {
        val pixels = compose.onRoot().captureToImage().toPixelMap()
        val density = track.density.toDouble()
        val width = 402 * density
        val pageHeight = TRACK_PAGE_HEIGHT.value * density
        val height = (TRACK_PAGE_HEIGHT + TRACK_MARGIN).value * density
        val margin = TRACK_MARGIN.value * density
        val top = TRACK_TOP.value * density
        val hold = track.turner.curlHold
        val scene = checkNotNull(track.turner.scene) { "the page is not mid-turn" }
        val shape = PageCurl.shape(width, height, track.turner.progress(track.clock[0]), scene.direction, hold.corner, hold.lift * density)
        val fold = checkNotNull(shape.fold) { "nothing has folded" }
        assertTrue("a tap's curl is 40 % of the way through: ${shape.progress}", shape.progress in 0.3..0.4)
        val paper = track.theme.background.color
        val ink = track.theme.text.color
        fun at(point: PageCurl.Point) = pixels[point.x.toInt(), (point.y + top).toInt()]
        fun distance(a: Color, b: Color) = maxOf(abs(a.red - b.red), abs(a.green - b.green), abs(a.blue - b.blue))
        fun along(point: PageCurl.Point) = (point.x - fold.middle.x) * fold.normal.x + (point.y - fold.middle.y) * fold.normal.y

        // The back of the page: every point of the flap whose front is in
        // the text, well inside the flap's edges. Its ink shows through only
        // faintly, so nothing there is near the ink's colour — and it is not
        // bare paper either.
        val inset = 6.0
        val back = buildList {
            var y = inset
            while (y < height) {
                var x = inset
                while (x < width) {
                    val point = PageCurl.Point(x, y)
                    val front = shape.reflection.map(point)
                    if (inside(shape.flap, point, inset) && front.x in margin + inset..width - margin - inset && front.y in inset..pageHeight - inset) add(point)
                    x += 6
                }
                y += 6
            }
        }
        assertTrue("the flap has room to read: ${back.size}", back.size > 200)
        val inkStrength = distance(ink, paper)
        val strongest = back.maxOf { distance(at(it), paper) }
        assertTrue("the ink on the back of the page shows through at $strongest against the ink's $inkStrength", strongest < inkStrength / 2)
        assertTrue("the back of the page is bare paper", back.any { distance(at(it), paper) > 2f / 255 })

        // The page beneath, in its own margin and clear of the crease's
        // shadow: its paper, untouched.
        val clear = PageCurl.Point(width - margin / 2, height / 2)
        assertTrue(inside(shape.turned, clear, 0.0))
        assertTrue(along(clear) > (PageCurl.FOLD_SHADOW_WIDTH + 4) * density)
        assertTrue("the page beneath shows ${at(clear)}, not its paper $paper", distance(at(clear), paper) <= 2f / 255)

        // The page beneath just beside the crease, in the bottom margin where
        // there is no text: in the crease's shadow.
        val y = height - margin / 2
        val crossing = fold.start.x + (y - fold.start.y) * (fold.end.x - fold.start.x) / (fold.end.y - fold.start.y)
        val beside = PageCurl.Point(crossing + fold.normal.x * 4 * density, y + fold.normal.y * 4 * density)
        assertTrue(inside(shape.turned, beside, 0.0))
        val shaded = at(beside)
        assertTrue(
            "beside the crease the page beneath is $shaded, no darker than its paper $paper",
            shaded.red < paper.red - 1.5f / 255 && shaded.green < paper.green - 1.5f / 255 && shaded.blue < paper.blue - 1.5f / 255,
        )
    }

    /** Whether [point] is inside the convex [polygon], at least [by] from each of its edges. */
    private fun inside(polygon: List<PageCurl.Point>, point: PageCurl.Point, by: Double): Boolean {
        if (polygon.size < 3) return false
        var sign = 0.0
        for (i in polygon.indices) {
            val a = polygon[i]
            val b = polygon[(i + 1) % polygon.size]
            val length = hypot(b.x - a.x, b.y - a.y)
            val cross = ((b.x - a.x) * (point.y - a.y) - (b.y - a.y) * (point.x - a.x)) / length
            if (sign == 0.0) sign = if (cross >= 0) 1.0 else -1.0
            if (cross * sign < by) return false
        }
        return true
    }

    private companion object {
        val TRACK_MARGIN = 24.dp
        val TRACK_PAGE_HEIGHT = 600.dp
        val TRACK_TOP = 84.dp
    }
}
