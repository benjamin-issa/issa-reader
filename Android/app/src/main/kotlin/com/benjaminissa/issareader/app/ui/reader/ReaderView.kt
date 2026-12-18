package com.benjaminissa.issareader.app.ui.reader

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.view.View
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.Indication
import androidx.compose.foundation.LocalIndication
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsIgnoringVisibility
import androidx.compose.foundation.layout.systemBarsIgnoringVisibility
import androidx.compose.foundation.layout.tappableElementIgnoringVisibility
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.material3.ripple
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.dropShadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.shadow.Shadow
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.boundsInWindow
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.ScrollAxisRange
import androidx.compose.ui.semantics.horizontalScrollAxisRange
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.pageDown
import androidx.compose.ui.semantics.pageLeft
import androidx.compose.ui.semantics.pageRight
import androidx.compose.ui.semantics.pageUp
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.scrollBy
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.DpOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.DialogProperties
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.lifecycle.compose.LifecycleResumeEffect
import com.benjaminissa.issareader.app.ask.AskAICopy
import com.benjaminissa.issareader.app.ask.AskCoordinator
import com.benjaminissa.issareader.app.ask.askHighlight
import com.benjaminissa.issareader.app.ask.idleSelectionHighlight
import com.benjaminissa.issareader.app.local.LocalLibrary
import com.benjaminissa.issareader.app.model.AppModel
import com.benjaminissa.issareader.app.model.Clipboard
import com.benjaminissa.issareader.app.model.CustomFonts
import com.benjaminissa.issareader.app.model.FontImport
import com.benjaminissa.issareader.app.model.NowPlayingController
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.app.reader.PageSize
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.app.reader.ReaderOverflow
import com.benjaminissa.issareader.app.reader.TopBarFit
import com.benjaminissa.issareader.app.ui.ask.AskPillState
import com.benjaminissa.issareader.app.ui.ask.AskSheet
import com.benjaminissa.issareader.app.ui.ask.AskSparkle
import com.benjaminissa.issareader.app.ui.ask.AskStatusBadge
import com.benjaminissa.issareader.app.ui.ask.IndexingMark
import com.benjaminissa.issareader.app.ui.ask.IndexingMarkSize
import com.benjaminissa.issareader.app.ui.ask.pillState
import com.benjaminissa.issareader.app.ui.ask.showsBadge
import com.benjaminissa.issareader.app.ui.settings.ReadingSettings
import com.benjaminissa.issareader.app.ui.settings.dialogButtonColor
import com.benjaminissa.issareader.ask.AskHighlight
import com.benjaminissa.issareader.core.KeyValueStore
import com.benjaminissa.issareader.core.model.Annotation
import com.benjaminissa.issareader.core.model.ByteCountText
import com.benjaminissa.issareader.playback.PlaybackAction
import com.benjaminissa.issareader.app.ui.shell.LocalAdaptiveSignals
import com.benjaminissa.issareader.render.AdaptiveLayout
import com.benjaminissa.issareader.render.PageTurn
import com.benjaminissa.issareader.render.PageTurnStyle
import com.benjaminissa.issareader.render.ReaderChrome
import com.benjaminissa.issareader.render.ReaderLayout
import com.benjaminissa.issareader.render.ReaderStyle
import com.benjaminissa.issareader.render.ReaderTapZone
import com.benjaminissa.issareader.render.ReaderTheme
import com.benjaminissa.issareader.render.android.ReaderFonts
import com.benjaminissa.issareader.ui.DialogTextButton
import com.benjaminissa.issareader.ui.EInk
import com.benjaminissa.issareader.ui.PaperAlertDialog
import com.benjaminissa.issareader.ui.PaperMenu
import com.benjaminissa.issareader.ui.ProgressBar
import com.benjaminissa.issareader.ui.WaitingIndicator
import com.benjaminissa.issareader.ui.WrappingText
import com.benjaminissa.issareader.ui.Metrics
import com.benjaminissa.issareader.ui.Palette
import com.benjaminissa.issareader.ui.SkipGlyph
import com.benjaminissa.issareader.ui.Symbols
import com.benjaminissa.issareader.ui.SystemText
import com.benjaminissa.issareader.ui.Typography
import com.benjaminissa.issareader.ui.color
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.launch
import kotlin.math.abs
import kotlin.math.floor

/**
 * What the reader needs from the app beyond its book.
 *
 * @param appScope outlives the screen: the save as it closes, and the release
 *   after, run there.
 * @param app the app's model, for the downloads, the audiobook that may be
 *   playing this book, and the release once the screen has gone. Absent in a
 *   screen built for a test.
 * @param defaults where the first-run guide remembers it has been seen.
 * @param fontImport "Add a font…" in the Aa sheet, and the faces it has
 *   imported: the app's one, which Settings shares. A screen built for a test
 *   gets its own, over [fonts].
 */
class ReaderEnvironment(
    val settings: PlaybackSettings,
    val fonts: ReaderFonts,
    val defaults: KeyValueStore,
    val appScope: CoroutineScope,
    val app: AppModel? = null,
    val nowPlaying: NowPlayingController? = null,
    val ask: AskCoordinator? = null,
    val fontImport: FontImport = FontImport(CustomFonts(fonts), contentResolver = null),
    /** The reader's own books, which a series may run through as well as the server's. */
    val local: LocalLibrary? = null,
)

/** The sheets the reader presents, one at a time. */
enum class ReaderSheetKind { CONTENTS, SEARCH, MARKS, TYPOGRAPHY, ASK }

/** The first-run guide's flags, the iPhone's keys. */
internal const val SEEN_COACH_KEY = "issa.hasSeenReaderCoach"
internal const val SEEN_NARRATION_TIP_KEY = "issa.hasSeenNarrationTip"

/**
 * The reading surface, full screen.
 *
 * A page is drawn straight from the chapter's existing layout, so turning a
 * page translates geometry rather than laying anything out again. The top bar
 * and the footer are drawn over reserved bands rather than beside the page, so
 * showing and hiding them never changes the page's size; the system bars hide
 * with them and come back with a swipe from the edge.
 *
 * @param insets the device's unsafe edges; measured from the window when
 *   null, which is every case but a test's.
 * @param onOpenPlayer the full player — the scrubber, the rate and the sleep
 *   timer — which is another screen's.
 * @param presentSheet a sheet to show, asked for from outside the screen.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun ReaderView(
    model: ReaderModel,
    environment: ReaderEnvironment,
    onClose: () -> Unit,
    onOpenPlayer: () -> Unit = {},
    insets: ReaderInsets.Edges? = null,
    presentSheet: ReaderSheetKind? = null,
) {
    val settings = environment.settings
    val view = LocalView.current
    val context = LocalContext.current
    val density = LocalDensity.current
    val scope = rememberCoroutineScope()
    val turner = remember(model) { PageTurner(model, scope) }
    var sheet by remember { mutableStateOf<ReaderSheetKind?>(null) }
    // Text selected on the page to ask about, held while the Ask sheet is up:
    // attached to the next question sent from it, and gone with the sheet.
    var attached by remember { mutableStateOf<AskHighlight?>(null) }
    val reduceMotion = rememberReduceMotion()
    val theme = model.style.theme
    val uuid = model.book.uuid

    // Opens Ask, with [highlight] attached to the next question and taken
    // off the page. Never at the cost of an answer: one being worked out, or
    // one waiting to be read, is what the sheet opens on, and the passage
    // waits for the reader's next question. Swift threw that answer away
    // here (the 11 Dec review of PR #27, finding 1).
    fun openAsk(highlight: AskHighlight?) {
        if (highlight != null) {
            attached = highlight
            model.clearSelection()
        }
        sheet = ReaderSheetKind.ASK
    }

    // A sheet asked for. Ask, from the sparkle, the voice launch or a
    // keyboard shortcut, takes the reader's own selection along unless an
    // answer is being worked out or waiting to be read.
    fun present(kind: ReaderSheetKind) {
        if (kind == ReaderSheetKind.ASK) openAsk(environment.ask?.let { model.idleSelectionHighlight(it.job(uuid)) }) else sheet = kind
    }

    // A sheet asked for from outside: a keyboard shortcut, or a test.
    LaunchedEffect(presentSheet) { presentSheet?.let(::present) }
    // Whether the Aa sheet's margin control is being adjusted; the page draws
    // its margins as bands while it is.
    val marginPreview = remember(model) { MarginPreview(scope) }
    // A tapped answer opens its book's reader with the answer's sheet up.
    environment.ask?.let { ask ->
        LaunchedEffect(ask.reopenRequest, uuid) { if (ask.takeReopenRequest(uuid)) sheet = ReaderSheetKind.ASK }
        // The search model indexes the book that is open, up to the chapter
        // the reader is in and never past it: told as the book becomes ready
        // (or is come back to, kept open by its narration) and for every
        // chapter turned, and told when the reader leaves. Whether it is
        // indexed at all is the coordinator's to decide, each time.
        val ready = model.phase == ReaderModel.Phase.Ready
        LaunchedEffect(ask, model, ready, model.chapterIndex) { if (ready) ask.readerShowing(model) }
        DisposableEffect(ask, model) { onDispose { ask.readerClosed(uuid) } }
    }

    // Puts the settings, this book's own departures from them, and the face
    // found inside the book together into the style the page is set in.
    // Followed rather than assigned once: a re-resolve, so this book's own
    // settings survive a change of default.
    fun applyStyle() = model.followPage(settings)
    LaunchedEffect(model) {
        snapshotFlow { settings.pageStyle(uuid) to settings.einkNarrationMark }.collect { applyStyle() }
    }

    // The back gesture closes the book, as the iPhone's swipe from the edge
    // dismisses its cover. A sheet takes the gesture first.
    BackHandler(enabled = sheet == null) { onClose() }
    // And the question about a newer place before either: back is Stay Here,
    // never closing the book. Registered after the reader's own, so it is
    // asked first; the dialog's window takes the gesture itself while it has
    // the focus, and answers the same way.
    val latestPlaceOffer = model.latestPlaceOffer
    BackHandler(enabled = latestPlaceOffer != null) {
        latestPlaceOffer?.let { model.answerLatestPlace(it, goThere = false) }
    }

    // Visibility is the whole screen's: the app learns which book is on screen
    // — which is what holds the display awake — while it is still opening.
    DisposableEffect(model) {
        // Where the read-along tip's quiet hour is kept, beside the guide's flags.
        model.readAlongTipStore = environment.defaults
        model.setReaderVisible(true)
        onDispose {
            model.setReaderVisible(false)
            environment.appScope.launch { model.saveProgress() }
            // Released only if nothing is playing it, and a turn later, so the
            // release does not land inside the update that closed this screen.
            environment.app?.let { app -> environment.appScope.launch { app.readerDidClose(model) } }
        }
    }

    ImmersiveBars(view, chromeVisible = model.chromeVisible, theme = theme)

    // The guide's flags, read once and written when it is dismissed.
    var seenCoach by remember { mutableStateOf(environment.defaults.getBoolean(SEEN_COACH_KEY)) }
    var seenTip by remember { mutableStateOf(environment.defaults.getBoolean(SEEN_NARRATION_TIP_KEY)) }
    val showsZones = !seenCoach
    val showsTip = model.hasNarration && !seenTip
    val coachShowing = model.phase == ReaderModel.Phase.Ready && (showsZones || showsTip)

    // The setting *and* the device: the sparkle shows only where Ask can run.
    val showsAsk = environment.ask?.isOffered == true

    // Ask, opened already listening: what holding the sparkle does, where the
    // phone has a recogniser of its own. The sheet takes the request up as it
    // opens.
    val askByVoice: (() -> Unit)? = environment.ask?.takeIf { showsAsk && it.voice.isAvailable }?.let { ask ->
        {
            ask.voice.requestLaunch(uuid)
            present(ReaderSheetKind.ASK)
        }
    }

    BoxWithConstraints(
        Modifier
            .fillMaxSize()
            .background(theme.background.color),
    ) {
        // The whole window, not what the bars leave of it: the page is laid
        // out against edges that do not move when the bars hide. Read again
        // on a real change — a rotation, a split screen, or the window's
        // insets arriving after a cold start straight into a book — and
        // never on a chrome toggle, which these do not see.
        val barsTop = WindowInsets.systemBarsIgnoringVisibility.getTop(density)
        val barsBottom = WindowInsets.systemBarsIgnoringVisibility.getBottom(density)
        val cutoutTop = WindowInsets.displayCutout.getTop(density)
        // Also what the page may reach into when it fills the screen: the
        // navigation mode, the cutout and the orientation decide that.
        val navBottom = WindowInsets.navigationBarsIgnoringVisibility.getBottom(density)
        val tappableBottom = WindowInsets.tappableElementIgnoringVisibility.getBottom(density)
        val orientation = LocalConfiguration.current.orientation
        val edges = insets ?: remember(maxWidth, maxHeight, barsTop, barsBottom, cutoutTop, navBottom, tappableBottom, orientation) {
            ReaderInsets.current(view)
        }
        // The book's title under the footer: in the navigation band where it
        // fits, and where it does not, in a row of its own that the page gives
        // up — kept whether or not the chrome shows, like the bars' reserves.
        val titlePlacement = bookTitlePlacement(settings.showsBookTitle)
        val titleRow = if (titlePlacement == ReaderChrome.BookTitlePlacement.ROW) ReaderChrome.BOOK_TITLE_ROW.dp else 0.dp
        // With the page filling the screen the row is not the page's to give
        // up: the caption is drawn over the text, and only while it shows.
        val fillsScreen = model.style.fillsScreen
        val reservedTitleRow = if (fillsScreen) 0.dp else titleRow
        val chrome = ReaderChrome(
            edges.top.value.toDouble(),
            (edges.bottom + reservedTitleRow).value.toDouble(),
            model.style.pageMargin,
            barHeight = readerBarHeight.value.toDouble(),
            fillsScreen = fillsScreen,
            verticalMargin = model.style.effectiveVerticalMargin,
            fillEdges = edges.fill,
        )
        // What a filled page leaves of the window's own edges. The bars,
        // the footer and the caption stay at the real edges; only the text
        // reaches past them, and only by what the chrome's reserve says.
        val clearTop = chrome.clearTop.dp
        val clearBottom = chrome.clearBottom.dp
        val size = chrome.pageSize(maxWidth.value.toDouble(), maxHeight.value.toDouble())
        // Two pages either side of a foldable's hinge, where the window has
        // one and room for two good pages (1.12.1); one page everywhere else.
        // Each page of a spread is as tall as the one page would be, and as
        // wide as the spread allows.
        val signals = LocalAdaptiveSignals.current
        val window = AdaptiveLayout.Size(maxWidth.value.toDouble(), maxHeight.value.toDouble())
        val readerLayout = ReaderLayout.resolve(
            signals,
            window,
            AdaptiveLayout.Insets(top = edges.top.value.toDouble(), bottom = edges.bottom.value.toDouble()),
            model.style.pageMargin,
        )
        val spread = readerLayout.spread
        val windowWidth = maxWidth
        val pageWidth = spread?.pageWidth?.dp ?: size.width.dp
        val pageHeight = size.height.dp
        // The model lays out in pixels, whole ones, so the page's text never
        // runs a fraction past the canvas it is drawn on.
        val pagePixels = with(density) { PageSize(floor(pageWidth.toPx().toDouble()), floor(pageHeight.toPx().toDouble())) }

        // Keyed on the page size rather than the window's, so the insets and
        // the window arriving in either order lay the chapter out once; and
        // on the pages shown, set before the chapter is laid out, so the
        // first page drawn is already a spread where there is room for one.
        LaunchedEffect(pagePixels, readerLayout.pagesShown) {
            model.pagesShown = readerLayout.pagesShown
            model.downloadHost = environment.app
            // Fixed into the read-along coordinator by open(), so set first.
            model.preferredRate = settings.playbackRate
            model.preferredVolumeTrim = settings.volumeTrim(uuid)
            applyStyle()
            when (model.phase) {
                // Re-entering while downloading is safe and necessary: the
                // wait for the transfer lived in this effect, which a size
                // change cancels.
                is ReaderModel.Phase.Loading, is ReaderModel.Phase.Downloading -> model.open(pagePixels)
                ReaderModel.Phase.Ready -> model.resize(pagePixels)
                // The retry button is the way out of a failure.
                is ReaderModel.Phase.Failed -> Unit
            }
        }

        // Propped open like a laptop, on a narrated book: the sentence above
        // the fold and the player below it, over the page, which keeps its
        // place (1.12.1). Under the top bar, which stays the way out.
        val tableFold = if (model.hasNarration && model.phase == ReaderModel.Phase.Ready) ReaderLayout.tableFold(signals, window) else null

        Box(
            Modifier
                .fillMaxSize()
                .padding(top = clearTop, bottom = clearBottom)
                // Under the coach, or under the table pose, the page and its
                // footer are hidden: TalkBack must not find them, or turn a
                // page no one can see.
                .then(if (coachShowing || tableFold != null) Modifier.clearAndSetSemantics {} else Modifier),
            contentAlignment = Alignment.Center,
        ) {
            when (val phase = model.phase) {
                is ReaderModel.Phase.Loading -> Column(
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(Metrics.spacing12),
                ) {
                    if (!theme.isEInk) CircularProgressIndicator(color = theme.textTertiary.color, strokeWidth = 2.5.dp, modifier = Modifier.size(24.dp))
                    Text(phase.message, style = Typography.footnote, color = theme.textTertiary.color)
                }
                is ReaderModel.Phase.Downloading -> DownloadingView(model, theme, phase.received, phase.total)
                is ReaderModel.Phase.Failed -> FailedView(theme, phase.reason) {
                    scope.launch { model.retryOpen(pagePixels) }
                }
                ReaderModel.Phase.Ready -> PageContent(
                    model, environment, turner, pageWidth, pageHeight,
                    spread = spread,
                    windowWidth = windowWidth,
                    // Down to the window's real edge, which the text may have reached past.
                    footerLift = if (fillsScreen) titleRow + (edges.bottom - clearBottom) else 0.dp,
                    topLift = if (fillsScreen) edges.top - clearTop else 0.dp,
                    verticalMargin = model.style.effectiveVerticalMargin.dp,
                    reduceMotion = reduceMotion,
                    marginPreview = marginPreview,
                    onSheet = ::present,
                    onOpenPlayer = onOpenPlayer,
                    // Ask in the selection menu: about the selection itself,
                    // a Find-in-Book hit's included.
                    onAskAbout = if (showsAsk) ({ openAsk(model.askHighlight()) }) else null,
                )
            }
        }

        if (tableFold != null) {
            ReaderTablePose(
                model, environment, tableFold,
                top = edges.top + readerBarHeight,
                play = {
                    val app = environment.app
                    if (app != null) app.togglePlaybackForThisBook(model) else model.togglePlayback()
                },
            )
        }

        // The sparkle's state for this book: working, an answer waiting, or nothing.
        val ask = environment.ask
        val askState = if (showsAsk && ask != null) ask.pillState(uuid) else AskPillState.IDLE

        TopBar(
            model, edges.top,
            showsAsk = showsAsk,
            askState = askState,
            indexing = showsAsk && ask != null && ask.isIndexing(uuid),
            onClose = onClose,
            onSheet = ::present,
            onAskByVoice = askByVoice,
            stopNarrationEnabled = model.hasNarrationMarker && environment.app?.isHandingOffToReader(model.book.uuid) != true,
            // On the app's scope, not the screen's: a stop that writes an
            // audiobook's position first must not be cut off halfway by the
            // reader closing during the write.
            onStopNarration = {
                val app = environment.app
                if (app != null) app.stopNarrationSoon(model) else scope.launch { model.clearNarration() }
            },
            modifier = Modifier
                .align(Alignment.TopCenter)
                .then(if (coachShowing) Modifier.clearAndSetSemantics {} else Modifier),
        )

        // The sparkle that stays while the chrome is away. Reading with the
        // bars hidden is the ordinary case, and it is exactly when a reader
        // who closed the sheet is waiting: without this the only sign the app
        // is working goes with the top bar. Inside the notch, like the bar it
        // stands in for.
        AnimatedVisibility(
            visible = !model.chromeVisible && ask != null && ask.showsBadge(uuid),
            enter = fadeIn(tween(200)),
            exit = fadeOut(tween(200)),
            modifier = Modifier
                .align(Alignment.TopEnd)
                .padding(top = edges.top + Metrics.spacing8, end = Metrics.spacing16),
        ) {
            AskStatusBadge(
                theme,
                askState,
                Modifier
                    .clip(CircleShape)
                    .clickable(role = Role.Button) { sheet = ReaderSheetKind.ASK }
                    .testTag("reader.askBadge"),
            )
        }

        BookTitleCaption(model, titlePlacement, band = edges.bottom, row = titleRow, overPage = fillsScreen, Modifier.align(Alignment.BottomCenter))

        if (coachShowing) {
            ReaderCoachOverlay(
                theme = theme,
                showsZones = showsZones,
                showsNarrationTip = showsTip,
                reduceMotion = reduceMotion,
                onDismiss = {
                    // Only what was actually shown is marked seen, so a plain
                    // book's first open does not spend the narrated tip.
                    if (showsZones) {
                        seenCoach = true
                        environment.defaults.putBoolean(SEEN_COACH_KEY, true)
                    }
                    if (showsTip) {
                        seenTip = true
                        environment.defaults.putBoolean(SEEN_NARRATION_TIP_KEY, true)
                    }
                },
            )
        }
    }

    when (sheet) {
        ReaderSheetKind.CONTENTS -> ReaderSheet(onDismiss = { sheet = null }, halfHeight = true, hasTextField = true) { dismiss ->
            ChapterListView(model, onSelect = { index, fragment -> scope.launch { model.go(index, fragment) } }, onDismiss = dismiss)
        }
        ReaderSheetKind.SEARCH -> ReaderSheet(onDismiss = { sheet = null }) { dismiss ->
            BookSearchView(
                model,
                // The matched text itself, not the whole excerpt: the jump
                // sizes the selection on what it is handed.
                onOpen = { hit -> scope.launch { model.go(hit, hit.matchedText) } },
                onDismiss = dismiss,
            )
        }
        ReaderSheetKind.MARKS -> ReaderSheet(onDismiss = { sheet = null }, halfHeight = true) { dismiss ->
            AnnotationsView(model, onOpen = { annotation -> scope.launch { model.go(annotation) } }, onDismiss = dismiss)
        }
        ReaderSheetKind.TYPOGRAPHY -> ReaderSheet(
            onDismiss = {
                sheet = null
                marginPreview.reset()
            },
            // Half height on a phone held upright, so the page the margins are
            // being set on stays in view above the sheet. A wide window keeps
            // the full sheet it had: there the page is beside it or out of reach.
            halfHeight = TypographySheet.opensHalfHeight(
                LocalConfiguration.current.screenWidthDp,
                LocalConfiguration.current.screenHeightDp,
            ),
            // Undimmed: grey over the page hid the margin bands this sheet
            // draws on it, which are the reason it stops halfway.
            dimsBehind = false,
            // And held there: the Margins row is near the bottom, and the
            // swipe that reached it grew the sheet over the page first.
            holdsItsHeight = true,
        ) { dismiss ->
            BookTypographyView(
                book = model.book,
                settings = settings,
                fontImport = environment.fontImport,
                publisherFamily = model.style.publisherFamily,
                publisherNote = model.publisherFontDescription,
                onChange = ::applyStyle,
                onDone = dismiss,
                marginPreview = marginPreview,
            )
        }
        ReaderSheetKind.ASK -> {
            val ask = environment.ask
            if (ask != null) {
                AskSheet(
                    model = model,
                    coordinator = ask,
                    app = environment.app,
                    local = environment.local,
                    appScope = environment.appScope,
                    highlight = attached,
                    onHighlightChange = { attached = it },
                ) {
                    sheet = null
                    attached = null
                }
            } else {
                LaunchedEffect(Unit) { sheet = null }
            }
        }
        null -> Unit
    }

    // Another device has read further in this book: asked before this page
    // is written over it. Over everything, sheets included.
    latestPlaceOffer?.let { offer ->
        LatestPlaceDialog(offer.message) { goThere -> model.answerLatestPlace(offer, goThere) }
    }
}

/**
 * The question when another device has read further in this book. Put away
 * by back, it is Stay Here, which writes nothing: the reader's next turn is
 * what makes this page the newest. A tap outside it does nothing, as on the
 * iPhone: it comes up while the reader may be tapping to turn the page, and a
 * turn's tap taken for Stay Here would let the next turn write over the
 * newer place.
 */
@Composable
private fun LatestPlaceDialog(message: String, onAnswer: (goThere: Boolean) -> Unit) {
    val button = SystemText.subheadline.copy(fontWeight = FontWeight.SemiBold)
    PaperAlertDialog(
        onDismissRequest = { onAnswer(false) },
        properties = DialogProperties(dismissOnClickOutside = false),
        title = { Text(ReaderModel.LATEST_PLACE_TITLE, style = SystemText.title3, color = Palette.ink) },
        text = {
            Text(
                message,
                style = SystemText.subheadline,
                color = Palette.inkSecondary,
                modifier = Modifier.testTag("reader.latestPlace.message"),
            )
        },
        confirmButton = {
            DialogTextButton(onClick = { onAnswer(true) }) {
                Text(
                    ReaderModel.LATEST_PLACE_GO_THERE,
                    style = button,
                    color = dialogButtonColor(destructive = false),
                    modifier = Modifier.testTag("reader.latestPlace.goThere"),
                )
            }
        },
        dismissButton = {
            DialogTextButton(onClick = { onAnswer(false) }) {
                Text(
                    ReaderModel.LATEST_PLACE_STAY_HERE,
                    style = button,
                    color = dialogButtonColor(destructive = false),
                    modifier = Modifier.testTag("reader.latestPlace.stayHere"),
                )
            }
        },
    )
}

/** The page, its gestures, the selection's capsule and the footer: everything that exists once the book is open. */
@Composable
private fun PageContent(
    model: ReaderModel,
    environment: ReaderEnvironment,
    turner: PageTurner,
    pageWidth: Dp,
    pageHeight: Dp,
    spread: ReaderLayout.Spread?,
    windowWidth: Dp,
    footerLift: Dp,
    topLift: Dp,
    verticalMargin: Dp,
    reduceMotion: Boolean,
    marginPreview: MarginPreview,
    onSheet: (ReaderSheetKind) -> Unit,
    onOpenPlayer: () -> Unit,
    onAskAbout: (() -> Unit)? = null,
) {
    val settings = environment.settings
    val view = LocalView.current
    val context = LocalContext.current
    val density = LocalDensity.current
    val scope = rememberCoroutineScope()
    val margin = model.style.pageMargin.dp
    val fillsScreen = model.style.fillsScreen
    // Each page carries its margins with it, so a turning page takes the whole
    // width of the reader across rather than being cut by a margin that stays
    // put. No top margin: the top bar's reserve stands in for it.
    val pageInsets = PageInsets(top = 0.dp, leading = margin, bottom = if (fillsScreen) verticalMargin else margin, trailing = margin)
    SideEffect {
        turner.width = (if (spread != null) windowWidth else pageWidth + margin * 2).value.toDouble()
        turner.height = (pageHeight + pageInsets.top + pageInsets.bottom).value.toDouble()
    }

    // Anything but the turner's own turn moving the page — narration, a
    // jump — shows it where it now is, at once.
    LaunchedEffect(model, turner) {
        snapshotFlow { model.pageKey }.drop(1).collect { turner.modelKeyChanged(it) }
    }
    // Turning the page dismisses a selection left behind on the old one, the
    // way scrolling does anywhere else — but only one left behind: a search
    // landing sets the page and its found text's selection together. Also on
    // a chapter change, which can land on the same page number.
    LaunchedEffect(model) {
        snapshotFlow { model.pageIndex to model.chapterIndex }.drop(1).collect { model.clearSelectionIfStale() }
    }
    // A spread changes at once, whatever was chosen: a turn moves one page
    // across the width of one, and a spread is two.
    val effective = PageTurn.effectiveStyle(settings.pageTurn, reduceMotion, spread = spread != null)
    LaunchedEffect(turner, effective) { turner.adopt(effective) }
    // Land on the page being spoken, if the book carried on while the reader
    // was elsewhere in the app.
    LaunchedEffect(model) { model.syncToNarration() }
    // From whichever store this book's marks are kept in.
    LaunchedEffect(model) { model.loadAnnotations(model.loadStoredAnnotations?.invoke() ?: emptyList()) }

    /**
     * A point in the padded page's coordinates, in the canvas's own pixels,
     * and which page of a spread it is on: in a spread, the canvas is
     * whichever page the point is beside, the right one past the hinge.
     */
    fun canvasPoint(at: Offset): CanvasPoint = with(density) {
        val y = at.y.dp.toPx().toDouble()
        if (spread == null) {
            CanvasPoint((at.x.dp - margin).toPx().toDouble(), y, facing = false)
        } else {
            val facing = at.x >= spread.divider
            val origin = if (facing) spread.rightX else spread.leftX
            CanvasPoint((at.x - origin).toFloat().dp.toPx().toDouble(), y, facing)
        }
    }

    // Whether this touch moved the page: a quick, slightly sloppy tap can
    // travel far enough to be a drag and lift fast enough to be a throw; it
    // has turned the page already and must not turn it again as a tap.
    val touch = remember { TouchState() }
    val handler = object : PageGestures {
        override val doubleTapEnabled: Boolean get() = model.hasNarration && model.style.tapToPlay

        override fun touchBegan() {
            touch.movedPage = false
        }

        override fun moved(startX: Float, translationX: Float, startY: Float, translationY: Float): Boolean {
            // Starting to move the page lets go of a selection, as a swipe
            // always has.
            if (turner.dragChanged(startX.toDouble(), translationX.toDouble(), startY.toDouble(), translationY.toDouble())) {
                touch.movedPage = true
                if (model.selection != null) model.clearSelection()
                return true
            }
            return false
        }

        override fun longPressed(at: Offset): Boolean {
            // Selecting on a page still sliding would select what is under
            // the finger now, which is not where the words will be.
            turner.finish()
            val point = canvasPoint(at)
            model.beginSelection(point.x, point.y, point.facing)
            // Claimed only if there was text under it: a long press on an
            // illustration or a margin leaves the finger free to turn the page.
            val selecting = model.selection != null
            if (selecting) turner.dragCancelled()
            return selecting
        }

        override fun selectionMoved(to: Offset) {
            val point = canvasPoint(to)
            model.extendSelection(point.x, point.y, point.facing)
        }

        override fun lifted(startX: Float, translationX: Float, startY: Float, translationY: Float, velocityX: Float, selecting: Boolean) {
            // A press-and-drag that was adjusting a selection is not a turn.
            if (selecting) {
                turner.dragCancelled()
                return
            }
            // Slide, Cover and Curl: where the page lands is the turner's.
            if (turner.style != PageTurnStyle.INSTANT) {
                turner.dragEnded(velocityX.toDouble(), translationY.toDouble())
                return
            }
            val direction = PageTurn.liftOffSwipe(startX.toDouble(), translationX.toDouble()) ?: return
            // Clear a selection and turn the page in one motion.
            if (model.selection != null) model.clearSelection()
            turner.requestTurn(direction == PageTurn.Direction.FORWARD)
        }

        override fun cancelled() {
            turner.dragCancelled()
        }

        override fun tapped(at: Offset) {
            if (touch.movedPage) return
            // A tap with something selected dismisses it, and does nothing more.
            if (model.selection != null) {
                model.clearSelection()
                return
            }
            // A spread's edges are the whole width's: back on the far left,
            // forward on the far right, the chrome between.
            val zoneWidth = if (spread != null) windowWidth - margin * 2 else pageWidth
            when (ReaderTapZone.of(at.x.toDouble(), zoneWidth.value.toDouble(), margin.value.toDouble())) {
                ReaderTapZone.BACK -> turner.requestTurn(forward = false)
                ReaderTapZone.FORWARD -> turner.requestTurn(forward = true)
                // The third of a burst of taps on an ebook whose read-along
                // is a download away is answered with the tip; every other
                // tap here is the toggle it was.
                ReaderTapZone.MIDDLE -> if (model.middleTapAsksForReadAlong(at.x.toDouble(), at.y.toDouble())) {
                    model.presentReadAlongTip()
                } else {
                    model.toggleChrome()
                }
            }
        }

        override fun doubleTapped(at: Offset) {
            // The sentence under the finger, on a page at rest.
            turner.finish()
            model.clearSelection()
            val point = canvasPoint(at)
            scope.launch { model.playSentence(point.x, point.y, point.facing) }
        }
    }

    fun turnForAccessibility(forward: Boolean) {
        turner.requestTurn(forward, carriesNarration = true) {
            @Suppress("DEPRECATION")
            view.announceForAccessibility(model.spokenPagePosition)
        }
    }

    Box(Modifier.fillMaxSize()) {
        Column(Modifier.fillMaxSize()) {
            // The top bar's reserve, held whether or not the chrome is showing,
            // exactly as the footer holds its own — so toggling can never
            // re-paginate. It stands in for the page's top margin; with the
            // page filling the screen nothing stands in, so the margin is spent.
            Spacer(Modifier.height(if (fillsScreen) verticalMargin else readerBarHeight))
            Box(Modifier.pageGestures(handler)) {
                val accessibility = Modifier.pageAccessibility(
                    model, ::turnForAccessibility,
                    copyPage = { Clipboard.copy(context, model.spokenPageText) },
                    playPage = { scope.launch { model.playFirstSentenceOnPage() } },
                )
                if (spread != null) {
                    // Two pages, mirrored around the hinge rather than the
                    // window: placed in window coordinates, which this is.
                    ReaderSpreadView(
                        model, pageWidth, pageHeight,
                        leftX = spread.leftX.dp, rightX = spread.rightX.dp, width = windowWidth,
                        bottom = pageInsets.bottom,
                        modifier = Modifier.testTag("reader.spread").then(accessibility),
                    )
                } else {
                    PageTrackView(
                        model, turner, pageWidth, pageHeight, pageInsets,
                        modifier = Modifier.testTag("reader.page").then(accessibility),
                    )
                }
                // The margins, drawn while the Aa sheet's control is moving them.
                MarginBandsOverlay(marginPreview, margin, reduceMotion, Modifier.matchParentSize(), spread = spread)
                if (model.selection != null) {
                    // With the page filling the screen the footer is drawn over its bottom: lift the
                    // menu clear of it, or the footer takes the menu's taps.
                    val clearOfFooter = if (fillsScreen && model.chromeVisible) readerBarHeight + footerLift else 0.dp
                    SelectionMenu(
                        model,
                        Modifier.align(Alignment.BottomCenter).padding(bottom = Metrics.spacing24 + clearOfFooter).testTag("reader.selectionMenu"),
                        onAsk = onAskAbout,
                    )
                }
            }
            if (!fillsScreen) Footer(model, environment, onSheet = onSheet, onOpenPlayer = onOpenPlayer)
        }
        // Over the last lines, and only while the controls show: a footer
        // that stayed composed while hidden would swallow every tap, swipe
        // and selection that began on them.
        if (fillsScreen && model.chromeVisible) {
            Footer(
                model, environment, onSheet = onSheet, onOpenPlayer = onOpenPlayer,
                modifier = Modifier
                    .align(Alignment.BottomCenter)
                    .padding(bottom = footerLift)
                    .background(model.style.theme.ground(0.94).color)
                    .testTag("reader.footer"),
            )
        }
        // A chapter that would not open, said over the page it left in place,
        // below the top bar's reserve; and narration that stopped because the
        // audio stopped responding, under it.
        Column(
            Modifier
                .align(Alignment.TopCenter)
                .padding(top = topLift + readerBarHeight + Metrics.spacing12, start = Metrics.spacing24, end = Metrics.spacing24),
            verticalArrangement = Arrangement.spacedBy(Metrics.spacing8),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            ChapterNoticeBanner(model)
            val app = environment.app
            val listening = app?.listening
            val narration = if (listening != null && app.listeningBook?.uuid == model.book.uuid) listening.player else model.readalong?.player
            NarrationStoppedBanner(model, narration)
        }
    }
}

/**
 * The book's title under the footer, where [placement] puts it.
 *
 * In the navigation band where it fits, as on the iPhone: the page is already
 * padded by [band] and [ReaderChrome] already counts it, so a line set there
 * takes nothing from the page. Where the band cannot hold it — three-button
 * navigation, a gesture bar too short to clear its handle, or no navigation
 * bar at all, as on a Boox phone — in a [row] of its own just above the band,
 * which the page has already given up. Either way no chrome toggle can
 * re-paginate the chapter: the place is kept, and only the words come and go
 * with the chrome.
 *
 * Centred, at 55% of the page's ink, one line, not tappable, and held to the
 * default type size so it keeps to its line and clear of the gesture handle.
 */
@Composable
private fun BookTitleCaption(
    model: ReaderModel,
    placement: ReaderChrome.BookTitlePlacement,
    band: Dp,
    row: Dp,
    overPage: Boolean,
    modifier: Modifier = Modifier,
) {
    if (placement == ReaderChrome.BookTitlePlacement.NONE || !model.chromeVisible) return
    val density = LocalDensity.current
    val inRow = placement == ReaderChrome.BookTitlePlacement.ROW
    CompositionLocalProvider(LocalDensity provides Density(density.density, fontScale = 1f)) {
        Text(
            model.book.title,
            style = Typography.caption,
            color = model.style.theme.textTertiary.color,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            textAlign = TextAlign.Center,
            modifier = modifier
                .padding(bottom = if (inRow) band else 0.dp)
                // Over the text rather than in a row the page gave up: the row, or the band the
                // filled page may now reach into. ground() is opaque in E-Ink mode.
                .then(if (overPage) Modifier.background(model.style.theme.ground(0.94).color) else Modifier)
                .fillMaxWidth()
                .height(if (inRow) row else band)
                .padding(horizontal = model.style.pageMargin.dp)
                .testTag("reader.bookTitle"),
        )
    }
}

/**
 * Where this window puts the book's title: [ReaderChrome.bookTitlePlacement]
 * on its navigation insets. Phones only, as on the iPhone: a tablet offers no
 * switch for it, so it must not draw a title nobody can turn off.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun bookTitlePlacement(setting: Boolean): ReaderChrome.BookTitlePlacement {
    val density = LocalDensity.current
    val navBar = with(density) { WindowInsets.navigationBarsIgnoringVisibility.getBottom(density).toDp().value.toDouble() }
    val tappable = with(density) { WindowInsets.tappableElementIgnoringVisibility.getBottom(density).toDp().value.toDouble() }
    val phone = ReadingSettings.offersBookTitle(LocalConfiguration.current.smallestScreenWidthDp)
    return ReaderChrome.bookTitlePlacement(setting && phone, navBar, tappable)
}

/** A point on a page, in its canvas's pixels, and whether it is on the right page of a spread. */
private data class CanvasPoint(val x: Double, val y: Double, val facing: Boolean)

private class TouchState {
    var movedPage = false
}

/**
 * What TalkBack makes of a drawn page: the whole accessible surface of the
 * reader, since a canvas is a picture. Activation turns forward rather than
 * starting narration at the page's centre; every other action is named.
 */
private fun Modifier.pageAccessibility(
    model: ReaderModel,
    turn: (Boolean) -> Unit,
    copyPage: () -> Unit,
    playPage: () -> Unit,
): Modifier = clearAndSetSemantics {
    contentDescription = model.spokenPageText
    stateDescription = model.spokenPagePosition
    onClick {
        turn(true)
        true
    }
    // What people try in every other paged app: TalkBack's scroll forward
    // and back, and its page actions. Towards the top or the leading edge is
    // back; anything else is forward. The range says only that both ways are
    // open; where the book ends, the turn itself goes nowhere.
    horizontalScrollAxisRange = ScrollAxisRange(value = { 1f }, maxValue = { 2f })
    scrollBy { x, y ->
        turn(if (x != 0f) x > 0 else y > 0)
        true
    }
    pageLeft {
        turn(false)
        true
    }
    pageUp {
        turn(false)
        true
    }
    pageRight {
        turn(true)
        true
    }
    pageDown {
        turn(true)
        true
    }
    customActions = buildList {
        add(CustomAccessibilityAction("Next page") { turn(true); true })
        add(CustomAccessibilityAction("Previous page") { turn(false); true })
        // Named for what it will actually do, since it is a toggle.
        add(CustomAccessibilityAction(if (model.isPageBookmarked) "Remove bookmark" else "Bookmark this page") { model.toggleBookmark(); true })
        add(CustomAccessibilityAction("Copy page") { copyPage(); true })
        if (model.hasNarration) add(CustomAccessibilityAction("Play from this page") { playPage(); true })
        // Selection is made with a long press and a drag, which TalkBack
        // consumes — so highlighting, and playing a sentence, are otherwise
        // unreachable. These act on the top of the page.
        if (model.style.theme.isEInk) {
            add(CustomAccessibilityAction("Highlight page") { model.annotatePage(EInkHighlightTint); true })
        } else {
            for (tint in Annotation.Tint.entries) {
                add(CustomAccessibilityAction("Highlight page in ${tint.title}") { model.annotatePage(tint); true })
            }
        }
    }
}

/** The tint a highlight made on an E Ink page is stored with, for the devices that can show it. */
private val EInkHighlightTint = Annotation.Tint.entries.first()

/**
 * What to do with the selected text. Copy first, because that is what a
 * selection is usually for. On the page's own surface, not a system one: the
 * reader's theme has nothing to do with the device's.
 *
 * @param onAsk Ask about the selection (PR #27), where Ask is offered.
 */
@Composable
private fun SelectionMenu(model: ReaderModel, modifier: Modifier = Modifier, onAsk: (() -> Unit)? = null) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val theme = model.style.theme
    var tints by remember { mutableStateOf(false) }
    Row(
        modifier
            .then(if (theme.isEInk) Modifier else Modifier.dropShadow(CircleShape, Shadow(radius = 12.dp, color = Color.Black.copy(alpha = 0.15f), offset = DpOffset(0.dp, 4.dp))))
            .background(theme.background.color, CircleShape)
            .border(if (theme.isEInk) EInk.outline else 1.dp, theme.ink(0.15).color, CircleShape)
            .padding(horizontal = Metrics.spacing8, vertical = Metrics.spacing4),
        horizontalArrangement = Arrangement.spacedBy(Metrics.spacing4),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        MenuGlyph(Symbols.docOnDoc, "Copy", theme) {
            model.selectedText?.let { Clipboard.copy(context, it) }
            model.clearSelection()
        }
        Box {
            MenuGlyph(Symbols.highlighter, "Highlight", theme) {
                // A page that can't show a tint has none to offer: one action.
                if (theme.isEInk) model.annotate(Annotation.Kind.HIGHLIGHT, EInkHighlightTint) else tints = true
            }
            PaperMenu(expanded = tints, onDismissRequest = { tints = false }) {
                for (tint in Annotation.Tint.entries) {
                    DropdownMenuItem(
                        text = { Text(tint.title, style = SystemText.body, color = Palette.ink) },
                        // A filled circle in the tint with a 0.5 dp ring at 50% grey (alpha 0.6),
                        // as the iPhone draws it, so Slate does not vanish on a dark menu.
                        trailingIcon = {
                            Box(
                                Modifier
                                    .size(18.dp)
                                    .background(ReaderPalette.color(tint), CircleShape)
                                    .border(0.5.dp, Color(0.5f, 0.5f, 0.5f, 0.6f), CircleShape)
                                    .testTag("reader.swatch.${tint.name}"),
                            )
                        },
                        onClick = {
                            tints = false
                            model.annotate(Annotation.Kind.HIGHLIGHT, tint)
                        },
                    )
                }
            }
        }
        if (model.hasNarration) {
            MenuGlyph(Symbols.playCircle, "Play", theme) {
                scope.launch {
                    model.playSelection()
                    model.clearSelection()
                }
            }
        }
        if (onAsk != null) MenuGlyph(Symbols.sparkles, "Ask", theme, tag = "reader.selection.ask", onClick = onAsk)
        MenuGlyph(Symbols.xmark, "Done", theme) { model.clearSelection() }
    }
}

@Composable
private fun MenuGlyph(icon: Int, label: String, theme: ReaderTheme, tag: String? = null, onClick: () -> Unit) {
    Box(
        Modifier
            .then(if (tag != null) Modifier.testTag(tag) else Modifier)
            .size(if (theme.isEInk) EInk.target else 40.dp)
            .clickable(
                interactionSource = remember { MutableInteractionSource() },
                indication = glyphIndication(20.dp),
                role = Role.Button,
                onClickLabel = null,
                onClick = onClick,
            )
            .semantics { contentDescription = label },
        contentAlignment = Alignment.Center,
    ) {
        Icon(painterResource(icon), contentDescription = null, tint = theme.text.color, modifier = Modifier.size(22.dp))
    }
}

/**
 * The reader's own top bar, floating over the page: back, and the book's
 * tools. In the page's own colour, not a system surface, and reaching the top
 * of the window behind the status bar. Faded with the chrome, and untappable
 * while it is gone.
 */
@Composable
private fun TopBar(
    model: ReaderModel,
    top: Dp,
    showsAsk: Boolean,
    askState: AskPillState,
    indexing: Boolean,
    onClose: () -> Unit,
    onSheet: (ReaderSheetKind) -> Unit,
    onAskByVoice: (() -> Unit)?,
    stopNarrationEnabled: Boolean,
    onStopNarration: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val theme = model.style.theme
    val visible = model.chromeVisible
    val alpha by animateFloatAsState(if (visible) 1f else 0f, tween(200), label = "chrome")
    if (alpha == 0f && !visible) return
    var menu by remember { mutableStateOf(false) }
    // The fullest row that fits: on any phone that is all of it, and the
    // folded rows are for a narrow window.
    val fit = TopBarFit.fitting(
        LocalConfiguration.current.screenWidthDp.toFloat(), showsAsk,
        glyphDp = barGlyphWidth.value, paddingDp = 20f,
    )
    val overflow = ReaderOverflow.of(
        foldsFind = !fit.showsFind, foldsMarks = !fit.showsMarks,
        hasNarration = model.hasNarration, offersReadAlong = model.offersReadAlong,
    )
    Row(
        modifier
            .fillMaxWidth()
            .graphicsLayer { this.alpha = alpha }
            .background(theme.ground(0.94).color)
            .padding(top = top)
            .height(readerBarHeight)
            .padding(horizontal = 10.dp)
            .then(if (visible) Modifier else Modifier.clearAndSetSemantics {}),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        // Larger than its neighbours: Material's chevron sits small in its
        // box, where the iPhone's is a full-height stroke.
        BarGlyph(Symbols.chevronLeft, "Back to the book", theme, enabled = visible, iconSize = 32.dp, onClick = onClose)
        Spacer(Modifier.weight(1f))
        if (showsAsk) {
            Box(contentAlignment = Alignment.CenterStart) {
                // The sparkle says its state with the glyph: a pulse while an
                // answer is being worked out, the accent's dot when one waits.
                // A tap opens Ask to type; a long press opens it listening.
                // To TalkBack the long press is an action by name, as the
                // iPhone's is, and its hint is worded from that name.
                BarGlyph(
                    Symbols.sparkles, askState.label, theme, enabled = visible, modifier = Modifier.testTag("reader.ask"),
                    glyph = {
                        Box(Modifier.clearAndSetSemantics {}) {
                            AskSparkle(askState, tint = theme.text.color, dot = theme.accent.color)
                        }
                    },
                    onLongClick = onAskByVoice,
                    onLongClickLabel = AskAICopy.VOICE_ACTION_LABEL,
                ) {
                    onSheet(ReaderSheetKind.ASK)
                }
                // The book being caught up for the search model: a mark
                // beside the sparkle, drawn over the bar and given no width
                // of its own, so nothing in the row moves or folds for it.
                // It stands in the margin the sparkle's square has around
                // its glyph, and no further left than the row has to spare.
                if (indexing) {
                    IndexingMark(
                        theme,
                        Modifier
                            .offset(x = (barGlyphWidth - 24.dp) / 2 - IndexingMarkSize - 1.dp)
                            .testTag("reader.ask.indexing"),
                    )
                }
            }
        }
        if (fit.showsFind) {
            BarGlyph(
                Symbols.magnifyingglass, "Find in book", theme, enabled = visible,
                modifier = Modifier.testTag("reader.find"),
            ) { onSheet(ReaderSheetKind.SEARCH) }
        }
        BarGlyph(Symbols.textformatSize, "Text options for this book", theme, enabled = visible) { onSheet(ReaderSheetKind.TYPOGRAPHY) }
        if (fit.showsMarks) {
            BarGlyph(
                Symbols.bookmarkSquare, "Bookmarks and highlights", theme, enabled = visible,
                modifier = Modifier.testTag("reader.marks"),
            ) { onSheet(ReaderSheetKind.MARKS) }
        }
        BarGlyph(
            if (model.isPageBookmarked) Symbols.bookmarkFill else Symbols.bookmark,
            if (model.isPageBookmarked) "Remove bookmark" else "Bookmark this page",
            theme, enabled = visible,
        ) { model.toggleBookmark() }
        when (overflow) {
            ReaderOverflow.ContentsButton -> BarGlyph(
                Symbols.listBullet, "Contents", theme, enabled = visible,
                modifier = Modifier.testTag("reader.contents"),
            ) { onSheet(ReaderSheetKind.CONTENTS) }
            is ReaderOverflow.Menu -> Box {
                MoreGlyph(model, theme, enabled = visible) { menu = true }
                PaperMenu(expanded = menu, onDismissRequest = { menu = false }) {
                    for (row in overflow.rows) {
                        val (title, icon) = when (row) {
                            ReaderOverflow.Row.FIND -> "Find in book" to Symbols.magnifyingglass
                            ReaderOverflow.Row.MARKS -> "Marks" to Symbols.bookmarkSquare
                            ReaderOverflow.Row.CONTENTS -> "Contents" to Symbols.listBullet
                            ReaderOverflow.Row.STOP_NARRATION -> "Stop Narration" to Symbols.stopCircle
                            // A composable of its own: its words follow a
                            // download, and are its own to be recomposed for.
                            ReaderOverflow.Row.READ_ALONG -> {
                                ReadAlongMenuRow(model) { menu = false }
                                continue
                            }
                        }
                        // Stop Narration is always in a narrated book's menu,
                        // greyed while nothing is lit and during a hand-off.
                        val enabled = row != ReaderOverflow.Row.STOP_NARRATION || stopNarrationEnabled
                        val tint = if (enabled) Palette.ink else Palette.inkTertiary
                        DropdownMenuItem(
                            text = { Text(title, style = SystemText.body, color = tint) },
                            trailingIcon = { Icon(painterResource(icon), contentDescription = null, tint = tint) },
                            enabled = enabled,
                            modifier = Modifier.testTag("reader.menu.${row.name.lowercase()}"),
                            onClick = {
                                menu = false
                                when (row) {
                                    ReaderOverflow.Row.FIND -> onSheet(ReaderSheetKind.SEARCH)
                                    ReaderOverflow.Row.MARKS -> onSheet(ReaderSheetKind.MARKS)
                                    ReaderOverflow.Row.CONTENTS -> onSheet(ReaderSheetKind.CONTENTS)
                                    ReaderOverflow.Row.STOP_NARRATION -> onStopNarration()
                                    ReaderOverflow.Row.READ_ALONG -> Unit
                                }
                            },
                        )
                    }
                }
            }
        }
    }
}

/**
 * The ellipsis button, with the ring around it while the read-along downloads
 * and the tip hanging from it.
 *
 * Its own composable, so that the ring, and what TalkBack calls the button
 * while the ring is drawn, are redrawn for the download's progress without
 * the bar they stand in.
 */
@Composable
private fun MoreGlyph(model: ReaderModel, theme: ReaderTheme, enabled: Boolean, onClick: () -> Unit) {
    val offer = model.readAlongOffer
    // Where the button stands in the window, for the tip that hangs from it.
    var frame by remember { mutableStateOf<Rect?>(null) }
    Box(Modifier.onGloballyPositioned { frame = it.boundsInWindow() }) {
        BarGlyph(
            // The glyph's own name, and the ring's in words while it is drawn.
            Symbols.ellipsisCircle, offer.spokenProgress?.let { "More. $it" } ?: "More", theme,
            enabled = enabled, modifier = Modifier.testTag("reader.more"), onClick = onClick,
        )
        offer.ringFraction?.let { ReadAlongRing(it, theme, Modifier.matchParentSize()) }
        frame?.let { if (model.showsReadAlongTip) ReadAlongTip(model, it) }
    }
}

/** What a glyph on the page's bars shows when pressed: a ripple around it, or E-Ink mode's press, since its ripples are off. */
@Composable
private fun glyphIndication(radius: Dp): Indication =
    if (Palette.isEInk) LocalIndication.current else ripple(bounded = false, radius = radius)

/** How wide each of the top bar's squares is. */
private val barGlyphWidth: Dp
    @Composable @ReadOnlyComposable get() = if (Palette.isEInk) EInk.target else 38.dp

/** How tall the top bar and the footer are. */
private val readerBarHeight: Dp
    @Composable @ReadOnlyComposable get() = (if (Palette.isEInk) ReaderChrome.EINK_BAR_HEIGHT else ReaderChrome.BAR_HEIGHT).dp

@Composable
private fun BarGlyph(
    icon: Int,
    label: String,
    theme: ReaderTheme,
    enabled: Boolean,
    iconSize: Dp = 24.dp,
    modifier: Modifier = Modifier,
    glyph: (@Composable () -> Unit)? = null,
    onLongClick: (() -> Unit)? = null,
    onLongClickLabel: String? = null,
    onClick: () -> Unit,
) {
    Box(
        modifier
            .size(width = barGlyphWidth, height = readerBarHeight)
            .combinedClickable(
                interactionSource = remember { MutableInteractionSource() },
                indication = glyphIndication(20.dp),
                enabled = enabled,
                role = Role.Button,
                onLongClickLabel = onLongClickLabel.takeIf { onLongClick != null },
                onLongClick = onLongClick,
                onClick = onClick,
            )
            .semantics {
                contentDescription = label
                // A screen reader's own menu of actions, where a press cannot be held.
                if (onLongClick != null && onLongClickLabel != null && enabled) {
                    customActions = listOf(
                        CustomAccessibilityAction(onLongClickLabel) {
                            onLongClick()
                            true
                        },
                    )
                }
            },
        contentAlignment = Alignment.Center,
    ) {
        if (glyph != null) {
            glyph()
        } else {
            Icon(painterResource(icon), contentDescription = null, tint = theme.text.color, modifier = Modifier.size(iconSize))
        }
    }
}

/**
 * The strip below the page.
 *
 * Its height is reserved whether or not the controls are showing, so toggling
 * the chrome never changes the page size. What the strip *contains* is
 * conditional; its height never is. A swipe up anywhere on it opens the full
 * player, as well as the waveform.
 */
@Composable
private fun Footer(
    model: ReaderModel,
    environment: ReaderEnvironment,
    onSheet: (ReaderSheetKind) -> Unit,
    onOpenPlayer: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val theme = model.style.theme
    // E-Ink mode's targets take the width the gaps had, or the chapter's name goes.
    val gap = if (theme.isEInk) Metrics.spacing4 else Metrics.spacing12
    val scope = rememberCoroutineScope()
    val settings = environment.settings
    val app = environment.app
    // Whatever is actually playing *this book*: the reader's narration, or
    // the audiobook engine — which Android Auto drives — when it has the book.
    val readalongChanges = remember(model.readalong) { model.readalong?.player?.changes ?: MutableStateFlow(0L) }
    readalongChanges.collectAsState().value
    val listening = app?.listening
    val listeningChanges = remember(listening) { listening?.player?.changes ?: MutableStateFlow(0L) }
    listeningChanges.collectAsState().value
    val ownsListening = listening != null && app.listeningBook?.uuid == model.book.uuid
    val bookIsPlaying = if (ownsListening) listening.player.isPlaying else model.isPlaying

    suspend fun togglePlaybackForThisBook() {
        if (app != null) app.togglePlaybackForThisBook(model) else model.togglePlayback()
    }

    Row(
        modifier
            .fillMaxWidth()
            .height(readerBarHeight)
            .pointerInput(model) {
                // Swipe up on the strip to open the player. The whole bar is
                // the target; past the distance the buttons' taps are let go.
                val distance = 24.dp.toPx()
                awaitEachGesture {
                    val down = awaitFirstDown(requireUnconsumed = false)
                    var opened = false
                    while (true) {
                        val change = awaitPointerEvent().changes.firstOrNull { it.id == down.id } ?: break
                        val dy = change.position.y - down.position.y
                        if (abs(dy) > distance || abs(change.position.x - down.position.x) > distance) change.consume()
                        if (!change.pressed) {
                            if (!opened && model.hasNarration && dy < -distance) {
                                opened = true
                                onOpenPlayer()
                            }
                            break
                        }
                    }
                }
            }
            .padding(horizontal = model.style.pageMargin.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(gap),
    ) {
        if (!model.chromeVisible) return@Row
        if (model.hasNarration) {
            // Toggles narration in place, reflecting whatever is actually
            // playing this book.
            Box(
                Modifier
                    .size(if (theme.isEInk) EInk.target else 32.dp)
                    .clickable(
                        interactionSource = remember { MutableInteractionSource() },
                        indication = glyphIndication(20.dp),
                        role = Role.Button,
                    ) { scope.launch { togglePlaybackForThisBook() } }
                    .semantics {
                        contentDescription = if (bookIsPlaying) "Pause narration" else "Play narration"
                        // TalkBack has no swipe up, so it reaches the player
                        // through a named action as well as the waveform.
                        customActions = listOf(CustomAccessibilityAction("Open player") { onOpenPlayer(); true })
                    },
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    painterResource(if (bookIsPlaying) Symbols.pauseCircleFill else Symbols.playCircleFill),
                    contentDescription = null,
                    tint = theme.accent.color,
                    modifier = Modifier.size(if (theme.isEInk) 44.dp else 31.dp),
                )
            }
            FooterGlyph("Open player", onOpenPlayer) {
                Icon(painterResource(Symbols.waveform), contentDescription = null, tint = theme.ink(0.55).color, modifier = Modifier.size(22.dp))
            }
        }
        Row(
            Modifier.weight(1f),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(gap),
        ) {
            Row(
                Modifier
                    .weight(1f, fill = false)
                    .heightIn(min = if (theme.isEInk) EInk.target else 0.dp)
                    .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null, role = Role.Button) {
                        onSheet(ReaderSheetKind.CONTENTS)
                    }
                    .padding(vertical = Metrics.spacing8),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(Metrics.spacing4),
            ) {
                val ink = theme.ink(0.55).color
                Icon(painterResource(Symbols.listBullet), contentDescription = null, tint = ink, modifier = Modifier.size(17.dp))
                Text(model.chapterTitle, style = Typography.caption, color = ink, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            if (model.hasNarration) {
                // Same seconds, same glyphs as the full player and the mini
                // bar; the only way to move the page *with* the audio.
                val map = settings.commandMap
                for ((forward, seconds) in listOf(false to map.skipBackwardInterval, true to map.skipForwardInterval)) {
                    val label = if (forward) "Skip forward" else "Skip back"
                    FooterGlyph("$label ${seconds.toInt()} seconds", onClick = {
                        scope.launch {
                            model.readalong?.perform(if (forward) PlaybackAction.SKIP_FORWARD else PlaybackAction.SKIP_BACKWARD, map)
                            environment.nowPlaying?.publish()
                        }
                    }) {
                        SkipGlyph(forward = forward, size = 22.dp, seconds = seconds.toInt(), tint = theme.ink(0.55).color)
                    }
                }
            }
        }
        // Inside the chrome: hiding everything hides everything.
        val progress = model.progressText
        if (progress.isNotEmpty()) {
            ProgressReadout(model, progress, onToggle = { display ->
                settings.readerStyle = settings.readerStyle.copy(progressDisplay = display)
            })
        }
    }
}

/**
 * The footer's progress readout. A tap flips it between the book's percentage
 * and its page (and from the chapter's page to the percentage) — where that
 * would show something different: on a screen with no book page the two read
 * the same, and the readout stays the plain text it was, with nothing to tap
 * and nothing for TalkBack, since the page already says where the reader is.
 */
@Composable
private fun ProgressReadout(model: ReaderModel, progress: String, onToggle: (ReaderStyle.ProgressDisplay) -> Unit) {
    val theme = model.style.theme
    val text: @Composable () -> Unit = {
        Text(
            progress,
            style = Typography.caption.copy(fontFeatureSettings = "tnum"),
            color = theme.ink(0.55).color,
            maxLines = 1,
        )
    }
    val toggle = model.progressToggle
    if (toggle == null) {
        // The page already says where the reader is, in words; this would
        // follow it as "3 slash 12".
        Box(Modifier.testTag("reader.progress").clearAndSetSemantics {}) { text() }
        return
    }
    val hint = if (toggle == ReaderStyle.ProgressDisplay.BOOK_PAGE) "Shows book page" else "Shows book percentage"
    Box(
        Modifier
            .testTag("reader.progress")
            .clearAndSetSemantics {
                contentDescription = model.spokenProgressToggle
                role = Role.Button
                onClick(label = hint) {
                    onToggle(toggle)
                    true
                }
            }
            .heightIn(min = if (theme.isEInk) EInk.target else 0.dp)
            // 48 wide, Android's minimum and E-Ink mode's target, where the
            // iPhone's readout is 44: "0%" alone is narrower than a finger.
            .widthIn(min = 48.dp)
            .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) { onToggle(toggle) }
            .padding(vertical = Metrics.spacing8),
        contentAlignment = Alignment.CenterEnd,
    ) { text() }
}

@Composable
private fun FooterGlyph(label: String, onClick: () -> Unit, content: @Composable () -> Unit) {
    Box(
        Modifier
            .size(if (Palette.isEInk) EInk.target else 28.dp)
            .clickable(
                interactionSource = remember { MutableInteractionSource() },
                indication = glyphIndication(18.dp),
                role = Role.Button,
                onClick = onClick,
            )
            .semantics { contentDescription = label },
        contentAlignment = Alignment.Center,
    ) { content() }
}

/**
 * What a book looks like while it is still arriving: real bytes and a way
 * out, rather than a bare spinner indistinguishable from a hang.
 */
@Composable
private fun DownloadingView(model: ReaderModel, theme: ReaderTheme, received: Long, total: Long) {
    Column(
        Modifier.padding(Metrics.spacing32),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(Metrics.spacing16),
    ) {
        WrappingText(model.book.title, style = Typography.title, color = theme.text.color, textAlign = TextAlign.Center)
        val numbers = Typography.caption.copy(fontFeatureSettings = "tnum")
        if (total > 0) {
            if (theme.isEInk) {
                ProgressBar(received.toDouble() / total, Modifier.widthIn(max = 280.dp).fillMaxWidth())
            } else {
                LinearProgressIndicator(
                    progress = { (received.toDouble() / total).toFloat().coerceIn(0f, 1f) },
                    color = theme.accent.color,
                    trackColor = theme.text.withAlpha(0.12).color,
                    drawStopIndicator = {},
                    modifier = Modifier.widthIn(max = 280.dp).fillMaxWidth(),
                )
            }
            Text("${ByteCountText.text(received)} of ${ByteCountText.text(total)}", style = numbers, color = theme.textTertiary.color)
        } else {
            // No length: an indeterminate spinner is honest, where a bar
            // pinned at zero looks exactly like a stall.
            WaitingIndicator(color = theme.textTertiary.color, strokeWidth = 2.5.dp, size = 24.dp)
            Text(if (received > 0) ByteCountText.text(received) else "Starting…", style = numbers, color = theme.textTertiary.color)
        }
        Text(
            "Cancel",
            style = Typography.callout,
            color = theme.textSecondary.color,
            modifier = Modifier
                .clickable(role = Role.Button) { model.cancelDownload() }
                .padding(Metrics.spacing8),
        )
    }
}

/** Coloured from the page's own theme, not the system's: a system-coloured view here is white on cream for anyone reading Paper in dark theme. */
@Composable
private fun FailedView(theme: ReaderTheme, reason: String, onRetry: () -> Unit) {
    Column(
        Modifier.padding(Metrics.spacing32),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(Metrics.spacing12),
    ) {
        Icon(painterResource(Symbols.bookClosed), contentDescription = null, tint = theme.ink(0.45).color, modifier = Modifier.size(40.dp))
        Text("Couldn't open this book", style = Typography.headline, color = theme.text.color)
        Text(reason, style = Typography.footnote, color = theme.ink(0.7).color, textAlign = TextAlign.Center)
        Text(
            "Try Again",
            style = Typography.callout.copy(fontWeight = FontWeight.SemiBold),
            color = theme.accent.color,
            modifier = Modifier
                .clickable(role = Role.Button, onClick = onRetry)
                .padding(Metrics.spacing8),
        )
    }
}

/**
 * The status and navigation bars, hidden with the reader's chrome and shown
 * with it — the iPhone hides its status bar and home indicator together — and
 * their icons drawn for the page's colour, not the system's. Hidden, they come
 * back for a moment with a swipe from the edge. Put back as they were when
 * the reader closes.
 *
 * Said again whenever the window changes size. A fold, an unfold or a turn no
 * longer recreates the activity (1.12.1), and the system can bring the bars
 * back with the new window: said once, they stayed over a page whose chrome
 * was hidden.
 */
@Composable
private fun ImmersiveBars(view: View, chromeVisible: Boolean, theme: ReaderTheme) {
    val configuration = LocalConfiguration.current
    val window = configuration.screenWidthDp to configuration.screenHeightDp
    val activityWindow = remember(view) { view.context.findActivity()?.window } ?: return
    val controller = remember(activityWindow) { WindowCompat.getInsetsController(activityWindow, view) }
    DisposableEffect(controller) {
        val lightStatus = controller.isAppearanceLightStatusBars
        val lightNavigation = controller.isAppearanceLightNavigationBars
        val behavior = controller.systemBarsBehavior
        controller.systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        onDispose {
            controller.show(WindowInsetsCompat.Type.systemBars())
            controller.isAppearanceLightStatusBars = lightStatus
            controller.isAppearanceLightNavigationBars = lightNavigation
            controller.systemBarsBehavior = behavior
        }
    }
    LaunchedEffect(controller, chromeVisible, window) {
        if (chromeVisible) {
            controller.show(WindowInsetsCompat.Type.systemBars())
        } else {
            controller.hide(WindowInsetsCompat.Type.systemBars())
        }
    }
    SideEffect {
        controller.isAppearanceLightStatusBars = !theme.isDark
        controller.isAppearanceLightNavigationBars = !theme.isDark
    }
}

private tailrec fun Context.findActivity(): Activity? = when (this) {
    is Activity -> this
    is ContextWrapper -> baseContext.findActivity()
    else -> null
}

/**
 * Sets the model's page from the settings. `publisherFamily` is carried across
 * by hand: it is discovered while opening and belongs to the book.
 */
internal fun ReaderModel.followPage(settings: PlaybackSettings) {
    style = settings.pageStyle(book.uuid).copy(publisherFamily = style.publisherFamily)
    narrationMark = settings.einkNarrationMark
}

/**
 * Whether animation is off: the system has removed it, which is Android's
 * Reduce Motion, or E-Ink mode has. Read again whenever the reader comes back
 * to the front, since that is where the system's setting is changed.
 */
@Composable
internal fun rememberReduceMotion(): Boolean {
    val context = LocalContext.current
    fun read(): Boolean = ReadingSettings.animationsRemoved(context)
    var reduced by remember { mutableStateOf(read()) }
    LifecycleResumeEffect(Unit) {
        reduced = read()
        onPauseOrDispose {}
    }
    return reduced || Palette.isEInk
}
