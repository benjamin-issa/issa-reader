package com.benjaminissa.issareader.app.ui.ask

import android.Manifest
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.core.EaseInOut
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.StartOffset
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.isImeVisible
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.BottomSheetDefaults
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.SheetValue
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEvent
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isShiftPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.constrainHeight
import androidx.compose.ui.unit.constrainWidth
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.ask.AskAICopy
import com.benjaminissa.issareader.app.ask.AskCoordinator
import com.benjaminissa.issareader.app.ask.AskDefaults
import com.benjaminissa.issareader.app.ask.AskDevice
import com.benjaminissa.issareader.app.ask.AskJob
import com.benjaminissa.issareader.app.ask.AskSeriesDownloadPhase
import com.benjaminissa.issareader.app.ask.AskSeriesResolution
import com.benjaminissa.issareader.app.ask.AskVoiceFailure
import com.benjaminissa.issareader.app.ask.AskVoiceSession
import com.benjaminissa.issareader.app.ask.AskVoiceText
import com.benjaminissa.issareader.app.ask.askBookSource
import com.benjaminissa.issareader.app.ask.askBoundary
import com.benjaminissa.issareader.app.local.LocalLibrary
import com.benjaminissa.issareader.app.model.AppModel
import com.benjaminissa.issareader.app.model.Clipboard
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.app.ui.local.isAccessibilityTextSize
import com.benjaminissa.issareader.ask.AskAnswer
import com.benjaminissa.issareader.ask.AskAnswerer
import com.benjaminissa.issareader.ask.AskFailure
import com.benjaminissa.issareader.ask.AskHighlight
import com.benjaminissa.issareader.ask.AskScope
import com.benjaminissa.issareader.ask.AskSource
import com.benjaminissa.issareader.ask.AskSuggestions
import com.benjaminissa.issareader.ask.AskVoiceAlternative
import com.benjaminissa.issareader.ask.Passage
import com.benjaminissa.issareader.core.Session
import com.benjaminissa.issareader.ui.BetaPill
import com.benjaminissa.issareader.ui.EInk
import com.benjaminissa.issareader.ui.Metrics
import com.benjaminissa.issareader.ui.Palette
import com.benjaminissa.issareader.ui.PaperMenu
import com.benjaminissa.issareader.ui.PaperSheet
import com.benjaminissa.issareader.ui.Symbols
import com.benjaminissa.issareader.ui.Typography
import com.benjaminissa.issareader.ui.WaitingIndicator
import com.benjaminissa.issareader.ui.einkOutline
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.UUID
import kotlin.math.roundToInt

/**
 * A conversation about the book on screen, nothing kept: the sheet the
 * reader's sparkle opens, with the app's [AskCoordinator] from the reader's
 * environment. [onDismiss] is called once, however the sheet goes.
 *
 * A messages screen (1.10.0): the conversation scrolls above, newest against
 * the field, and the field and Send are pinned at the foot. A reader's own
 * provider takes follow-ups; Gemini Nano answers one question at a time, and
 * the field then starts a new one. One sheet rather than a screen per state,
 * because they are one thought: the reader asks, waits, reads, and either asks
 * again or closes.
 *
 * Done always dismisses, and a working job carries on behind it — which is the
 * point of the whole job model, and the reason the footer says so in words.
 *
 * Material's bottom sheet in the palette, half the screen high first so the
 * page the question is about stays visible behind it, growing to the full
 * height only when an answer genuinely needs the room or the keyboard is up —
 * the iPhone's medium and large detents ([AskSheetDetent]).
 *
 * @param app the reader's library and its downloads, which the earlier books
 *   of a series are found in and fetched through; null in a screen built
 *   without one, where a series is never offered.
 * @param local the reader's own books, which a series may run through too.
 * @param appScope where a download the reader starts here runs, so closing
 *   the sheet does not stop it.
 * @param highlight text the reader selected on the page and asked about,
 *   held by the reader screen while the sheet is up: attached to the next
 *   question sent from here, whatever is on screen, and shown above the field
 *   until then. [onHighlightChange] takes it off, when it is sent or removed.
 */
@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
fun AskSheet(
    model: ReaderModel,
    coordinator: AskCoordinator,
    app: AppModel? = null,
    local: LocalLibrary? = null,
    appScope: CoroutineScope? = null,
    highlight: AskHighlight? = null,
    onHighlightChange: (AskHighlight?) -> Unit = {},
    onDismiss: () -> Unit,
) {
    val uuid = model.book.uuid
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = false)
    val scope = rememberCoroutineScope()
    // Whether an answer has outgrown the half sheet: measured, as the iPhone's is.
    var answerIsTall by remember(uuid) { mutableStateOf(false) }
    var closed by remember(uuid) { mutableStateOf(false) }
    // A name for this presentation, so a voice turn belongs to the sheet that started it.
    val sheetId = remember(uuid) { UUID.randomUUID() }

    fun close() {
        if (closed) return
        closed = true
        coordinator.sheetDismissed(uuid, sheetId)
        onDismiss()
    }

    fun dismiss() {
        scope.launch { sheetState.hide() }.invokeOnCompletion { close() }
    }

    // Gone from the screen without its own close: the activity rebuilt as
    // the phone turns, which brings no sheet back (the reader holds it in a
    // plain `remember`), or the reader taken down under it. The voice turn
    // ends as a close ends it — the microphone let go, the narration it held
    // given back, a permission still being asked for withdrawn — because no
    // later sheet can end it: each has a name of its own, and a turn answers
    // only to the sheet that started it.
    DisposableEffect(uuid) {
        onDispose {
            if (!closed) {
                closed = true
                coordinator.sheetDismissed(uuid, sheetId)
            }
        }
    }

    // The permission to notify, put the first time a question is asked: the
    // coordinator decides when, and only a screen can ask.
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {
        coordinator.notificationPermissionAsked()
    }
    val wantsPermission = coordinator.wantsNotificationPermission
    LaunchedEffect(wantsPermission) {
        if (!wantsPermission) return@LaunchedEffect
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            permission.launch(Manifest.permission.POST_NOTIFICATIONS)
        } else {
            coordinator.notificationPermissionAsked()
        }
    }

    // The microphone, asked for the first time the reader taps it: the voice
    // turn decides when, and only a screen can ask. Put once for each ask,
    // however often the screen is rebuilt while the system's question is up.
    val microphone = coordinator.microphonePermission
    var microphoneAsked by rememberSaveable(uuid) { mutableStateOf(false) }
    val microphoneLauncher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        microphoneAsked = false
        microphone?.answered(granted)
    }
    val asksForMicrophone = microphone?.isAsking == true
    LaunchedEffect(asksForMicrophone) {
        if (!asksForMicrophone) {
            microphoneAsked = false
            return@LaunchedEffect
        }
        if (microphoneAsked) return@LaunchedEffect
        microphoneAsked = true
        microphoneLauncher.launch(Manifest.permission.RECORD_AUDIO)
    }

    PaperSheet(
        onDismissRequest = ::close,
        sheetState = sheetState,
        contentColor = Palette.ink,
        dragHandle = { SheetGrabber() },
    ) {
        // Read here, inside the sheet: it is a window of its own, and the
        // keyboard's insets arrive in it rather than in the reader's. A
        // hardware keyboard raises nothing on the screen, and the half sheet
        // stays as it is.
        val detent = AskSheetDetent.of(answerIsTall = answerIsTall, keyboardIsUp = WindowInsets.isImeVisible)
        // The iPhone's sheet goes to its large detent when asked. Material's
        // does not: the October port only lifted the body's height cap, so
        // the sheet stayed at half height, a long answer cut off at the foot
        // of the screen and the field under the keyboard. Once for each
        // change, so a reader who drags it back down is left there.
        LaunchedEffect(detent) {
            if (detent != AskSheetDetent.LARGE) return@LaunchedEffect
            // At rest first: the sheet may still be rising as the keyboard does.
            val resting = snapshotFlow { sheetState.currentValue.takeIf { it == sheetState.targetValue } }
                .filterNotNull()
                .first { it != SheetValue.Hidden }
            if (detent.opens(resting)) sheetState.expand()
        }
        AskSheetBody(
            model = model,
            coordinator = coordinator,
            sheetId = sheetId,
            app = app,
            local = local,
            appScope = appScope ?: scope,
            highlight = highlight,
            onHighlightChange = onHighlightChange,
            height = if (detent == AskSheetDetent.LARGE) null else LocalConfiguration.current.screenHeightDp.dp * MEDIUM_FRACTION,
            onContentHeight = { height ->
                // A little slack: the detent is about whether the answer fits,
                // not about the last two points of a footer.
                if (height > LARGE_THRESHOLD) answerIsTall = true
            },
            onDone = ::dismiss,
            onOpenSource = { passage ->
                // The reader is leaving for the page, so narration the voice
                // paused stays paused: closing the sheet would otherwise
                // start it again.
                coordinator.voice.sheetClosed(uuid, sheetId, resumingPlayback = false)
                // A departure rather than a detour: closing discards the
                // answer, so the passage is read out before the sheet goes.
                dismiss()
                coordinator.openInTheBook(model, passage)
            },
        )
    }
}

/** The iPhone's medium detent: half the screen. */
private const val MEDIUM_FRACTION = 0.5f

/** Taller than this and an answer opens the sheet to its full height. */
private val LARGE_THRESHOLD = 300.dp

/**
 * The sheet's height: the iPhone's medium and large detents.
 *
 * Android's own: on the iPhone the system takes a medium sheet to its large
 * detent when the keyboard shows, and the reader screen asks for it when an
 * answer is tall (`askDetent`). Material's sheet does neither by itself.
 */
internal enum class AskSheetDetent {
    /** Half the screen, the page the question is about still in view above it. */
    MEDIUM,

    /** The whole height. */
    LARGE,
    ;

    /**
     * Whether a sheet at rest at [resting] is opened to its full height: from
     * half height only. One already open is left, and one going away is not
     * brought back.
     */
    @OptIn(ExperimentalMaterial3Api::class)
    fun opens(resting: SheetValue): Boolean = this == LARGE && resting == SheetValue.PartiallyExpanded

    companion object {
        /**
         * Large while the keyboard is up, since at half height it rises over
         * the field and the passage above it, and once an answer has
         * outgrown the half sheet, since it is otherwise cut off at the
         * screen's foot. Back to half height when the keyboard goes, unless
         * the answer needs the room: the page stays in view while one is
         * worked out.
         *
         * @param keyboardIsUp whether a keyboard is on the screen. A hardware
         *   keyboard is not, and leaves a half sheet at half height.
         */
        fun of(answerIsTall: Boolean, keyboardIsUp: Boolean): AskSheetDetent =
            if (answerIsTall || keyboardIsUp) LARGE else MEDIUM
    }
}

/** The sheet's own state, between the coordinator and the drawing. */
@Composable
private fun AskSheetBody(
    model: ReaderModel,
    coordinator: AskCoordinator,
    sheetId: UUID,
    app: AppModel?,
    local: LocalLibrary?,
    appScope: CoroutineScope,
    highlight: AskHighlight?,
    onHighlightChange: (AskHighlight?) -> Unit,
    height: Dp?,
    onContentHeight: (Dp) -> Unit,
    onDone: () -> Unit,
    onOpenSource: (Passage) -> Unit,
) {
    val uuid = model.book.uuid
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val focusManager = LocalFocusManager.current
    val voice = coordinator.voice
    var question by rememberSaveable(uuid) { mutableStateOf("") }
    // The names the reader has met, read once as a voice turn starts: the
    // same read leans the recogniser towards them and, when the turn ends,
    // says which of its other readings is worth offering as a correction.
    var voiceReadNames by remember(uuid) { mutableStateOf<List<String>>(emptyList()) }
    // The earlier books of this book's series: what the library holds, the
    // volumes opened from it, and the work that opens them.
    var seriesResolution by remember(uuid) { mutableStateOf(AskSeriesResolution.empty) }
    var seriesVolumes by remember(uuid) { mutableStateOf<List<AskScope.Volume>>(emptyList()) }
    val seriesLoad = remember(uuid) { arrayOfNulls<Job>(1) }
    val seriesDownload = remember(uuid) { arrayOfNulls<Job>(1) }
    var chips by remember(uuid) { mutableStateOf(AskSuggestions.chips(emptyList())) }
    // Whether the last Send arrived before the book had finished laying out.
    var isStillOpening by remember(uuid) { mutableStateOf(false) }
    // Where this question goes. Starts at the reader's default for every new
    // question, so choosing a provider once never quietly sends the next one
    // there too. Only ever more than the phone once a key is registered.
    val choice = remember(uuid) { AskChoice() }
    val resetChoice = {
        choice.startOver(coordinator.defaultAnswerer ?: AskAnswerer.DEVICE)
        coordinator.questionGoesTo(choice.answerer)
    }
    // Ask AI's page, over the book, from the menu or the set-up prompt. Kept
    // across the activity being rebuilt, as its own stack is; a ChatGPT
    // sign-in it lost track of anyway is taken up when the page next opens.
    var showingSettings by rememberSaveable(uuid) { mutableStateOf(false) }

    // The places this question could go, the default first: only those that
    // are on. Empty only where nothing can answer, and the sheet then says so.
    val default = coordinator.defaultAnswerer
    val choices = AskDefaults.defaultFirst(coordinator.offeredAnswerers, default)
    val chosen = if (choices.isEmpty()) null else if (choice.answerer in choices) choice.answerer else default ?: choices.first()
    val job = coordinator.job(uuid)
    val mode = ComposerMode.of(job, choices)
    val voiceTarget = if (mode == ComposerMode.FOLLOW_UP) AskVoiceSession.Target.FOLLOW_UP else AskVoiceSession.Target.COMPOSE

    // Finds the earlier whole-number books of the series that are on the
    // phone, opens their EPUBs' directories off the main thread, and starts
    // their indexes warming — only with Ask on, "Ask across a series" on
    // (1.12.1) and one of the reader's own providers offered: a reader with
    // Ask off, the series switch off, or the phone's model alone, pays for no
    // file read and no embedding of an earlier volume, and is offered no
    // series button, caption or card.
    fun refreshSeries() {
        seriesLoad[0]?.cancel()
        val resolved = if (coordinator.isEnabled && coordinator.askSeries && coordinator.offeredAnswerers.any { it != AskAnswerer.DEVICE }) {
            AskSeriesResolution.resolve(model.book, app, local)
        } else {
            AskSeriesResolution.empty
        }
        if (resolved.isEmpty) {
            seriesResolution = resolved
            seriesVolumes = emptyList()
            seriesLoad[0] = null
            coordinator.prepareEarlierVolumes(emptyList(), uuid)
            return
        }
        seriesLoad[0] = scope.launch {
            val opened = withContext(Dispatchers.IO) { resolved.openVolumes() }
            ensureActive()
            seriesVolumes = opened.volumes
            seriesResolution = resolved.dropping(opened.failedNumbers)
            coordinator.prepareEarlierVolumes(opened.volumes.map { it.source }, uuid)
        }
    }

    fun startVoiceCapture(target: AskVoiceSession.Target) {
        if (ComposerMode.of(coordinator.job(uuid), choices) == ComposerMode.WAITING) return
        focusManager.clearFocus()
        voiceReadNames = emptyList()
        val source = model.askBookSource()
        val boundary = model.askBoundary(reaching = highlight)
        voice.start(
            bookUuid = uuid,
            sheetId = sheetId,
            target = target,
            existingText = question,
            hintsProvider = hints@{
                // After the earlier books' EPUBs have been opened, if they
                // are being, so a tap on the microphone and a long press on
                // the sparkle both get the whole series' names.
                seriesLoad[0]?.join()
                val resolvedSource = source ?: model.askBookSource() ?: return@hints emptyList()
                val resolvedBoundary = boundary ?: model.askBoundary(reaching = highlight) ?: return@hints emptyList()
                // The conversation's own scope once there is one; otherwise
                // the one a series question asked now would have.
                val conversation = coordinator.job(uuid)?.seriesScope?.takeIf { it.isSeries }
                val vocabulary = coordinator.voiceVocabulary(
                    resolvedSource, resolvedBoundary,
                    conversation ?: seriesResolution.scope(resolvedSource, resolvedBoundary, seriesVolumes),
                )
                voiceReadNames = vocabulary.allReadNames
                vocabulary.hints
            },
            pausing = model.readalong?.player,
        ) { updated -> question = updated }
    }

    // Keyed on whether the book has finished opening. The sparkle can open
    // this sheet while the book is still laying out, when there is no file to
    // warm up from, and a warm-up keyed on nothing ran once, found nothing,
    // and was never run again.
    LaunchedEffect(uuid, model.epubPackage != null) {
        // A key that would not read at launch counts once it reads.
        coordinator.refreshKeys()
        // Before the availability check: a notification delivered while Ask
        // was on must not be left in the shade after it is turned off.
        coordinator.reopened(uuid)
        // Availability can have changed since it was last read — the model may
        // have finished downloading — and this is the moment the copy has to
        // be right. Read only while Ask is on.
        coordinator.checkAvailability()?.join()
        // The default as it now stands — unless the reader has already picked:
        // a check, or the book finishing opening, landing after their pick
        // must not move the question somewhere they did not choose.
        if (coordinator.job(uuid) == null) {
            choice.offerDefault(coordinator.defaultAnswerer ?: AskAnswerer.DEVICE)
            // Where the question stands, said once the default is known: a
            // choice nobody has made yet is the phone's too, and the phone
            // fetches its model for a question that goes there.
            coordinator.questionGoesTo(choice.answerer)
        }
        // The index is built and the chips found wherever something can
        // answer. Nothing in this is a request to a provider: only Gemini Nano
        // is ever warmed (`AskCoordinator.prepare`).
        if (!coordinator.canAsk) return@LaunchedEffect
        coordinator.prepare(model)
        refreshSeries()
        // A long press on the sparkle opened this to listen.
        if (voice.consumePendingLaunch(uuid)) startVoiceCapture(voiceTarget)
        chips = coordinator.suggestions(model)
    }

    // The same, asked for with the sheet already up.
    val pendingLaunch = voice.pendingLaunchBookUuid
    LaunchedEffect(pendingLaunch) {
        if (pendingLaunch != uuid || !coordinator.canAsk) return@LaunchedEffect
        if (voice.consumePendingLaunch(uuid)) startVoiceCapture(voiceTarget)
    }

    // The earlier books are resolved again whenever a book lands on the phone
    // or leaves it, and whenever the places a question can go change.
    LaunchedEffect(uuid) {
        snapshotFlow { listOf(app?.downloadsRevision, app?.downloadedUuids?.size, coordinator.offeredAnswerers, coordinator.askSeries, app?.seriesHiddenUuids) }
            .drop(1)
            .collect { if (coordinator.canAsk) refreshSeries() }
    }
    DisposableEffect(uuid) {
        onDispose {
            seriesLoad[0]?.cancel()
            seriesLoad[0] = null
        }
    }

    // Typing over a notice is the reader moving on from it.
    LaunchedEffect(uuid) {
        snapshotFlow { question }.drop(1).collect { voice.clearNotice(uuid, sheetId) }
    }

    // A tick as the microphone opens: the reader may be looking at the page, not the sheet.
    val haptics = LocalHapticFeedback.current
    val micReady = voice.micReadyPulse
    LaunchedEffect(micReady) {
        if (micReady > 0 && voice.isListening(voiceTarget, uuid, sheetId)) haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove)
    }

    val answererChoice = if (chosen == null) {
        null
    } else {
        AskAnswererChoice(
            choices = choices,
            chosen = chosen,
            default = default,
            title = { AskDefaults.choiceTitle(it, coordinator.providerModelName(it)) },
            band = AskDisclosure.caption(
                chosen,
                chatGptPlan = coordinator.usesChatGptPlan(chosen),
                serverHost = if (chosen == AskAnswerer.OPENAI_COMPATIBLE) coordinator.serverHost else null,
            ),
            // Gemini Nano chosen while it cannot answer yet says why, rather
            // than the question going somewhere the reader did not pick.
            notice = if (chosen == AskAnswerer.DEVICE) coordinator.deviceNotice else null,
            onChoose = {
                choice.pick(it)
                coordinator.questionGoesTo(it, picked = true)
            },
            onOpenSettings = { showingSettings = true },
        )
    }

    // Sends a question to [place] as a new conversation, or says why it could
    // not be sent: a book still laying out has no position or file yet, and a
    // question dropped then vanished with no message. The question is kept,
    // because the fix is to send it again a moment later.
    //
    // The place is read once, here, and the coordinator asks at exactly it: a
    // series question's scope is built from the same file and boundary the
    // answer will be bounded by.
    //
    // A passage attached from the page goes with it, whatever the question
    // is — a first one, or one asked over an answer still on screen — and the
    // boundary reaches it on the page on screen. Sent, it comes off the field.
    fun askAt(text: String, place: AskAnswerer, includeSeries: Boolean = false): Boolean {
        val asked = text.trim()
        if (asked.isEmpty()) return false
        // Gemini Nano, chosen while it cannot answer yet: the caption already
        // says why, and the question stays in the field.
        if (place == AskAnswerer.DEVICE && coordinator.deviceNotice != null) return false
        val attached = highlight
        val source = model.askBookSource()
        val boundary = model.askBoundary(reaching = attached)
        val sent = if (source == null || boundary == null) {
            null
        } else {
            coordinator.ask(
                asked, source, boundary, place,
                seriesScope = if (includeSeries) seriesResolution.scope(source, boundary, seriesVolumes) else null,
                highlight = attached,
            )
        }
        if (sent == null) {
            isStillOpening = true
            return false
        }
        isStillOpening = false
        question = ""
        if (attached != null) onHighlightChange(null)
        return true
    }

    // The job's question again, from where the reader is now and with the
    // earlier books and the passage it was asked with — the passage only as
    // far as where the reader is now reaches (the coordinator cuts it there).
    fun askAgain(failed: AskJob) {
        val source = model.askBookSource() ?: return
        val boundary = model.askBoundary(reaching = failed.highlight) ?: return
        coordinator.ask(
            failed.question, source, boundary, failed.answerer, seriesScope = failed.seriesScope?.withCurrent(source, boundary),
            highlight = failed.highlight,
        )
    }

    // The series half of a new question: its own send button where an earlier
    // book is open on the phone and one of the reader's providers is chosen
    // (the phone's own model answers about one book), and the card for the
    // earlier books that are not here yet.
    val showsSeriesSend = seriesVolumes.isNotEmpty() && !seriesResolution.isEmpty && chosen != null && chosen != AskAnswerer.DEVICE
    val downloadStates = app?.downloads?.states?.collectAsState()?.value?.let(app::visibleDownloadStates)
    val signedIn = app?.session?.state?.collectAsState()?.value as? Session.State.SignedIn
    val isOnline = app?.reachability?.isOnline?.collectAsState()?.value ?: false
    val seriesDownloads = if (app == null) {
        null
    } else {
        seriesResolution.offeredDownloads(
            askEnabled = coordinator.isEnabled,
            deviceChosen = chosen == null || chosen == AskAnswerer.DEVICE,
            // A reader signed in to the server, whom it has not told may not download.
            mayDownload = signedIn != null && signedIn.user.permissions?.bookDownload != false,
            isOnline = isOnline,
            dismissed = coordinator.isSeriesDownloadDismissed(uuid),
            state = { downloadStates?.get(it) },
            refusal = { app.downloadRefusals[it] },
        )
    }

    fun startEarlierSeriesDownloads(items: List<AskSeriesResolution.DownloadItem>) {
        if (app == null || items.isEmpty()) return
        seriesDownload[0]?.cancel()
        // On the app's scope: a download the reader asked for goes on when the sheet closes.
        seriesDownload[0] = appScope.launch {
            for (item in items) {
                if (!isActive) break
                app.download(item.book, item.format)
                if (!isActive) {
                    app.cancelDownload(item.job)
                    break
                }
            }
        }
    }

    val series = AskSeriesView(
        buttonTitle = if (showsSeriesSend) seriesResolution.buttonTitle else null,
        caption = if (showsSeriesSend) seriesResolution.scopeCaption(omittingMissing = seriesDownloads?.coversAllMissing == true) else null,
        card = seriesDownloads?.let { downloads ->
            AskSeriesCardView(
                phase = seriesResolution.downloadCardPhase(downloads, allMissing = !showsSeriesSend),
                refusal = if (downloads.active.isEmpty()) downloads.refusal else null,
                onDownload = { startEarlierSeriesDownloads(downloads.pending) },
                onCancel = {
                    seriesDownload[0]?.cancel()
                    seriesDownload[0] = null
                    for (item in downloads.active) app?.cancelDownload(item.job)
                },
                onRetry = { startEarlierSeriesDownloads(downloads.failed.map { it.item }) },
                onDismiss = {
                    // What failed or was turned away goes with the card.
                    for (entry in downloads.failed) app?.cancelDownload(entry.item.job)
                    for (item in downloads.pending) if (app?.downloadRefusals?.get(item.job) != null) app.cancelDownload(item.job)
                    coordinator.dismissSeriesDownload(uuid)
                },
            )
        },
    )

    val actions = AskSheetActions(
        // A new question, where the selector says.
        send = { askAt(it, answererChoice?.chosen ?: AskAnswerer.DEVICE) },
        // The same, with the earlier books of the series.
        sendSeries = { askAt(it, answererChoice?.chosen ?: AskAnswerer.DEVICE, includeSeries = true) },
        // The next question of the conversation on screen, at its locked
        // boundary and place.
        followUp = followUp@{ text ->
            val asked = text.trim()
            if (asked.isEmpty() || coordinator.followUp(asked, uuid) == null) return@followUp false
            question = ""
            true
        },
        // A conversation that takes no more: a fresh one at the place it
        // was at while that is still on, otherwise where a new question
        // starts.
        askAnew = { text ->
            val place = coordinator.job(uuid)?.answerer?.takeIf { it in choices } ?: default ?: choices.firstOrNull() ?: AskAnswerer.DEVICE
            askAt(text, place)
        },
        askAt = { text, place -> askAt(text, place) },
        // Asked again where it was asked, straight to the coordinator, as
        // the iPhone's does: whatever the reader has typed since stays in
        // the field, and so does what the field last said about the book
        // opening.
        tryAgain = { failed ->
            AskRetry.tryAgain(failed, followUp = { asked -> coordinator.followUp(asked, uuid) }, askAgain = ::askAgain)
        },
        // A conversation too long to go on, asked afresh with the books it was asked with.
        newChat = { full ->
            question = ""
            askAgain(full)
        },
        // A first question cancelled gives its passage back to the field, as a
        // cancelled follow-up gives the exchange before it back: the reader
        // would otherwise have to find and select it on the page again (the
        // 11 Dec review of PR #27, finding 10). Not over a passage the reader
        // has attached since.
        cancel = {
            AskHighlightState.restoredOnCancel(coordinator.job(uuid), highlight)?.let(onHighlightChange)
            coordinator.cancel(uuid)
        },
        // The conversation goes, and the selector comes back at the default.
        askAnother = {
            coordinator.discard(uuid)
            resetChoice()
            refreshSeries()
        },
        // Non-expiring: an answer is the reader's, and a Copy that empties
        // itself after two minutes is a Copy that sometimes does nothing.
        copy = { Clipboard.copy(context, it, lifetime = null) },
        // Only where Gemini Nano can answer, and only when the reader asks.
        // A first question asked about a passage is asked about it on the
        // phone too; a follow-up has none.
        answerOnDevice = if (coordinator.isReady) {
            ({ asked -> coordinator.ask(asked, model, AskAnswerer.DEVICE, highlight = coordinator.job(uuid)?.highlight) })
        } else {
            null
        },
        done = onDone,
        sourceTitle = { model.title(it.passage.spineIndex, it.passage.start) },
        canOpenSource = { source, scope -> AskSourcePlace.canOpen(source, scope, uuid) },
        openSource = { onOpenSource(it.passage) },
        contentHeight = onContentHeight,
        resetChoice = resetChoice,
    )

    // Ask by voice, where this phone has a recogniser of its own: the
    // microphone in the field, what is heard as it is heard, and one
    // correction offered while the field still holds the transcript as it
    // was heard. Where there is none, nothing of it is drawn.
    val listening = voice.isListening(voiceTarget, uuid, sheetId)
    val voiceView = if (!voice.isAvailable) {
        null
    } else {
        val transcript = question.trim()
        val segments = if (listening) emptyList() else voice.alternativeSegments(transcript, uuid, voiceTarget)
        AskVoiceView(
            phase = voice.phase,
            isListening = listening,
            stableText = voice.stableText,
            volatileText = voice.volatileText,
            level = { voice.level },
            banner = if (!listening && voice.showsBanner(voiceTarget, uuid, sheetId)) AskVoiceView.Banner.of(voice.phase) else null,
            alternatives = if (segments.isEmpty() || voiceReadNames.isEmpty()) {
                emptyList()
            } else {
                AskVoiceAlternative.suggestions(transcript, segments, voiceReadNames, limit = 1)
            },
            onMic = { startVoiceCapture(voiceTarget) },
            onCancel = { voice.cancel(uuid, sheetId, restoreText = true) },
            onStop = { voice.stop() },
            // Stops listening and sends what was heard. Only a turn that
            // finishes with something heard is sent: one that is cancelled,
            // fails or times out with nothing leaves the field as it is.
            onStopAndSend = { includeSeries ->
                if (question.isNotBlank()) {
                    voice.stop(sending = {
                        actions.submit(question, ComposerMode.of(coordinator.job(uuid), choices), includeSeries, highlighted = highlight != null)
                    })
                }
            },
            // An edited transcript is no longer the one the alternatives were
            // heard for, so the chip goes with it.
            onApply = { alternative -> question = alternative.applied(question) },
            onOpenSettings = { AskVoiceSettings.open(context) },
        )
    }

    AskSheetContent(
        notice = coordinator.sheetNotice,
        isReady = coordinator.canAsk,
        job = job,
        chips = chips,
        question = question,
        onQuestionChange = { question = it },
        isStillOpening = isStillOpening,
        height = height,
        actions = actions,
        answererChoice = answererChoice,
        providerModel = job?.providerModelName ?: coordinator.providerModelName(answererChoice?.chosen ?: AskAnswerer.DEVICE),
        // As the question was sent, once there is one; as it would be sent, before.
        chatGptPlan = job?.providerUsesChatGptPlan ?: coordinator.usesChatGptPlan(answererChoice?.chosen ?: AskAnswerer.DEVICE),
        setupNudge = if (coordinator.offersSetupNudge) {
            SetupNudge(onSetUp = { showingSettings = true }, onDismiss = coordinator::dismissSetupNudge)
        } else {
            null
        },
        series = series,
        // Typing is what a reader who opened this means to do, unless they opened it to speak.
        focusesField = remember(uuid) { voice.pendingLaunchBookUuid != uuid },
        voice = voiceView,
        highlight = highlight,
        onClearHighlight = { onHighlightChange(null) },
    )

    if (showingSettings) {
        AskAISettingsOverlay(
            coordinator,
            onClose = {
                showingSettings = false
                // A default changed on the page is where the question starts,
                // unless the reader had picked already.
                choice.offerDefault(coordinator.defaultAnswerer ?: AskAnswerer.DEVICE)
                // Back to this question, with whatever the reader changed: an
                // account added on the page brings the series with it at once.
                if (coordinator.canAsk) {
                    coordinator.prepare(model)
                    refreshSeries()
                }
            },
        )
    }
}

/**
 * Where this question goes: the reader's default until they pick, and their
 * pick after. A default offered late — the availability check, or the book
 * finishing opening — never moves a pick; a new question starts at the
 * default again.
 */
internal class AskChoice(initial: AskAnswerer = AskAnswerer.DEVICE) {
    var answerer: AskAnswerer by mutableStateOf(initial)
        private set
    private var picked = false

    /** The reader's default, unless the reader has picked already. */
    fun offerDefault(default: AskAnswerer) {
        if (!picked) answerer = default
    }

    /** The reader picked. */
    fun pick(place: AskAnswerer) {
        answerer = place
        picked = true
    }

    /** A new question starts at the default again. */
    fun startOver(default: AskAnswerer) {
        answerer = default
        picked = false
    }
}

/**
 * Where the question goes: the places that are on, the default first, the
 * one chosen, and the band that says what that means.
 *
 * @param title a place as the menu lists it, with its model.
 * @param band what the chosen place is sent for a question about this book
 *   ([AskDisclosure.caption]); the sheet adds the earlier books to it where
 *   it offers the series.
 * @param notice why Gemini Nano, chosen, cannot answer yet: said in place of
 *   the band, and the question is not sent.
 */
internal class AskAnswererChoice(
    val choices: List<AskAnswerer>,
    val chosen: AskAnswerer,
    val default: AskAnswerer?,
    val title: (AskAnswerer) -> String,
    val band: AskDisclosure,
    val notice: String? = null,
    val onChoose: (AskAnswerer) -> Unit,
    val onOpenSettings: () -> Unit = {},
    val noun: String = AskDevice.noun,
)

/** The prompt at the foot of the compose state, for a reader with no account of their own. */
internal class SetupNudge(val onSetUp: () -> Unit, val onDismiss: () -> Unit)

/**
 * The series half of a new question, as the sheet draws it.
 *
 * @param buttonTitle the second send button — "Ask Books 1–3", "Ask series" —
 *   or null where a series cannot be asked from here: no earlier book is
 *   open on the phone, or the phone's own model is chosen.
 * @param caption which earlier books a series question searches and sends
 *   from, said with the button.
 * @param card the offer to download the earlier books that are not here.
 */
internal class AskSeriesView(
    val buttonTitle: String? = null,
    val caption: String? = null,
    val card: AskSeriesCardView? = null,
)

/** The earlier-books download card, and what its controls do. */
internal class AskSeriesCardView(
    val phase: AskSeriesDownloadPhase,
    val refusal: String? = null,
    val onDownload: () -> Unit = {},
    val onCancel: () -> Unit = {},
    val onRetry: () -> Unit = {},
    val onDismiss: () -> Unit = {},
)

/**
 * Ask by voice as the sheet draws it, for the field on screen. There is one
 * only where the phone has a recogniser of its own; without one the sheet has
 * no microphone.
 *
 * @param isListening whether a turn is under way for this field: the live
 *   transcript stands where the field was.
 * @param level the microphone's level, read where the bars are drawn and
 *   nowhere else, so twenty readings a second redraw the bars alone.
 * @param banner what a turn that could not start, or heard nothing, says.
 * @param alternatives the corrections on offer for what was last dictated.
 * @param onStopAndSend stops listening and sends what was heard, with the
 *   earlier books of the series when asked.
 */
internal class AskVoiceView(
    val phase: AskVoiceSession.Phase = AskVoiceSession.Phase.Idle,
    val isListening: Boolean = false,
    val stableText: String = "",
    val volatileText: String = "",
    val level: () -> Float = { 0f },
    val banner: Banner? = null,
    val alternatives: List<AskVoiceAlternative> = emptyList(),
    val onMic: () -> Unit = {},
    val onCancel: () -> Unit = {},
    val onStop: () -> Unit = {},
    val onStopAndSend: (includeSeries: Boolean) -> Unit = {},
    val onApply: (AskVoiceAlternative) -> Unit = {},
    val onOpenSettings: () -> Unit = {},
    val noun: String = AskDevice.noun,
) {
    /**
     * The line over the field after a turn that did not end in words.
     *
     * @param offersSettings whether it ends with the way to the system's
     *   settings: only a refused microphone is the reader's to put right there.
     */
    data class Banner(val message: String, val offersSettings: Boolean) {
        companion object {
            fun of(phase: AskVoiceSession.Phase, noun: String = AskDevice.noun): Banner? = when (phase) {
                is AskVoiceSession.Phase.Notice -> Banner(phase.text, offersSettings = false)
                is AskVoiceSession.Phase.Unavailable -> Banner(
                    phase.failure.message(noun),
                    offersSettings = phase.failure == AskVoiceFailure.MICROPHONE_PERMISSION_DENIED,
                )
                else -> null
            }?.takeIf { it.message.isNotEmpty() }
        }
    }
}

/** The app's page in the system's settings, where a refused microphone is turned back on. */
internal object AskVoiceSettings {
    fun intent(packageName: String): Intent =
        Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", packageName, null))

    fun open(context: Context) {
        runCatching { context.startActivity(intent(context.packageName).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
    }
}

/** Whether an excerpt is one the open book can be opened at. */
internal object AskSourcePlace {
    /**
     * In a series question only an excerpt named as the open book's; in a
     * question about one book, also one that names no book at all, as every
     * excerpt was before a question could read more than one.
     */
    fun canOpen(source: AskSource, scope: AskScope?, openBookUuid: String): Boolean =
        if (scope?.isSeries == true) {
            source.passage.bookUuid == openBookUuid
        } else {
            source.passage.bookUuid.isEmpty() || source.passage.bookUuid == openBookUuid
        }
}

/** What the sheet's controls do, so the drawing can be shown without a reader or a coordinator behind it. */
internal class AskSheetActions(
    /** A new question, where the selector says. @return whether it went; false keeps it in the field. */
    val send: (String) -> Boolean = { true },
    /** The same, taking the earlier books of the series with it. @return whether it went. */
    val sendSeries: (String) -> Boolean = { true },
    /** The next question of the conversation on screen. @return whether it went. */
    val followUp: (String) -> Boolean = { true },
    /** A fresh conversation at the place the last one was at, or the default. @return whether it went. */
    val askAnew: (String) -> Boolean = { true },
    /** A fresh conversation at this place: "Try again" for a first question, "Ask in a new chat". */
    val askAt: (String, AskAnswerer) -> Boolean = { _, _ -> true },
    /**
     * A failed question asked again where it was asked — a follow-up as a
     * follow-up — leaving the field and its notes as they are.
     */
    val tryAgain: (AskJob) -> Unit = {},
    /** "Ask in a new chat": a conversation too long to go on, asked afresh where it was asked. */
    val newChat: (AskJob) -> Unit = { job -> askAt(job.question, job.answerer) },
    val cancel: () -> Unit = {},
    /** The conversation goes and the selector comes back at the default; the field is focused by the sheet. */
    val askAnother: () -> Unit = {},
    val copy: (String) -> Unit = {},
    /**
     * Asks Gemini Nano a question the reader's provider could not answer, as a
     * new question — null where Gemini Nano cannot answer either.
     */
    val answerOnDevice: ((String) -> Unit)? = null,
    val done: () -> Unit = {},
    /** The chapter an excerpt of the open book is in. */
    val sourceTitle: (AskSource) -> String? = { null },
    /** Whether "Open in the book" can go to an excerpt: not to one from an earlier book of the series. */
    val canOpenSource: (AskSource, AskScope?) -> Boolean = { _, _ -> true },
    val openSource: (AskSource) -> Unit = {},
    /** The conversation's height once it holds an answer, for the sheet to decide whether to grow. */
    val contentHeight: (Dp) -> Unit = {},
    /** Puts the question's destination back to the reader's default, as a new question starts. */
    val resetChoice: () -> Unit = {},
) {
    /**
     * Sends what is in the field as [mode] says: a new question — with the
     * earlier books of the series when [includeSeries] — a follow-up, or a
     * fresh conversation. One place, so Send, the keyboard and a dictation
     * that is sent as it ends all go the same way.
     *
     * @param highlighted whether a passage from the page is attached: the
     *   question is then a new one about it, at the conversation's place, and
     *   never a follow-up. A follow-up is bounded where its conversation
     *   began, which a passage the reader has read to since may lie past.
     * @return whether it went.
     */
    fun submit(text: String, mode: ComposerMode, includeSeries: Boolean = false, highlighted: Boolean = false): Boolean {
        val asked = text.trim()
        if (asked.isEmpty()) return false
        return when (mode) {
            ComposerMode.WAITING -> false
            ComposerMode.NEW_QUESTION -> if (includeSeries) sendSeries(asked) else send(asked)
            ComposerMode.FOLLOW_UP -> if (highlighted) askAnew(asked) else followUp(asked)
            ComposerMode.ANOTHER -> askAnew(asked)
        }
    }
}

/**
 * Try again, on a question that failed: a follow-up asked again in its
 * conversation where that conversation can still go on, and otherwise asked
 * afresh. Edit Server ends a server's conversations (`registerServer`), so a
 * follow-up that failed before or after it has no conversation left to ask
 * in; Try again then asked nothing at all (the Android review's finding 10).
 */
internal object AskRetry {
    fun tryAgain(failed: AskJob, followUp: (String) -> AskJob?, askAgain: (AskJob) -> Unit) {
        if (failed.earlier.isNotEmpty() && followUp(failed.question) != null) return
        askAgain(failed)
    }
}

/**
 * The passage attached to the next question, as the sheet decides about it.
 *
 * Android's own, beside Swift's: the selection menu's Ask opens the sheet on
 * whatever is there — an answer being worked out, or one waiting to be read —
 * and attaches the passage to the next question, where Swift threw that
 * answer away as the sheet opened (the 11 Dec review of PR #27, finding 1).
 */
internal object AskHighlightState {
    /**
     * The passage a Cancel gives back to the field: a working first
     * question's own, unless another passage is attached already.
     */
    fun restoredOnCancel(job: AskJob?, attached: AskHighlight?): AskHighlight? {
        if (attached != null || job == null || !job.state.isWorking || job.earlier.isNotEmpty()) return null
        return job.highlight
    }
}

/** What Send does, decided by what is on screen, and what the field's placeholder says it will do. */
internal enum class ComposerMode {
    /** No conversation yet: the question goes where the selector says. */
    NEW_QUESTION,

    /** The conversation takes follow-ups: Send continues it. */
    FOLLOW_UP,

    /**
     * It does not — Gemini Nano answered, or the conversation is full or at
     * its limit: Send starts a fresh conversation at the same place.
     */
    ANOTHER,

    /** An answer is being worked out; the field waits. */
    WAITING,
    ;

    companion object {
        fun of(job: AskJob?, offered: List<AskAnswerer>): ComposerMode {
            if (job == null) return NEW_QUESTION
            if (job.state.isWorking) return WAITING
            return if (continues(job, offered)) FOLLOW_UP else ANOTHER
        }

        /**
         * Whether this conversation takes another question: a reader's own
         * provider, still offered, with room and turns left. A failed follow-up
         * can be asked past — the failed question is simply not part of the
         * conversation — but not a full one.
         */
        fun continues(job: AskJob, offered: List<AskAnswerer>): Boolean = job.canContinue(offered)
    }
}

/**
 * The sheet's drawing, as a messages screen (1.10.0): the header, the
 * conversation scrolling above, and the field and Send pinned at the foot.
 *
 * @param notice what to say instead of a conversation — Ask off, the model
 *   still downloading, a phone that cannot run it — or null. With a notice
 *   there is no field.
 * @param isReady whether a question can be asked now: the origin pill is only
 *   drawn then.
 * @param height the sheet's height, or null to take all the height offered.
 * @param answererChoice where a new question goes; its places are also the
 *   ones a conversation may go on at.
 * @param providerModel the model the pill names, for a question going to a
 *   reader's own provider.
 * @param chatGptPlan whether that provider is asked through the reader's
 *   ChatGPT sign-in, for the pill to say "plan" where it would say "key".
 * @param setupNudge the set-up prompt, drawn with a new question only, or null.
 * @param series the series half of a new question: its send button, its
 *   caption and the card for the earlier books not on the phone.
 * @param voice Ask by voice, or null where the phone cannot listen: no
 *   microphone is drawn then.
 * @param highlight the passage attached to the next question, shown above the
 *   field with the way to take it off ([onClearHighlight]), whatever the
 *   field will send. Swift drew it only with a new question while sending it
 *   with any, so on an iPad a passage could go unseen.
 */
@Composable
internal fun AskSheetContent(
    notice: String?,
    isReady: Boolean,
    job: AskJob?,
    chips: List<String>,
    question: String,
    onQuestionChange: (String) -> Unit,
    isStillOpening: Boolean,
    actions: AskSheetActions,
    modifier: Modifier = Modifier,
    height: Dp? = null,
    focusesField: Boolean = true,
    answererChoice: AskAnswererChoice? = null,
    providerModel: String? = null,
    chatGptPlan: Boolean = false,
    setupNudge: SetupNudge? = null,
    series: AskSeriesView? = null,
    voice: AskVoiceView? = null,
    highlight: AskHighlight? = null,
    onClearHighlight: () -> Unit = {},
) {
    // What the pill under the latest turn has to say, when it has anything:
    // nothing for a notice or a failure, which have nothing to disclose, and
    // nothing for a withheld answer, which no machine wrote. While the reader
    // types, the band under "Answer with" says where the question goes. The
    // working state gets the answer's wording, so the pill does not blink out
    // for the seconds a generation takes.
    val originState: AskOriginState? = if (!isReady || notice != null) {
        null
    } else {
        when (val state = job?.state) {
            null -> null
            is AskJob.State.Working -> AskOriginState.Unanswered(job.answerer)
            is AskJob.State.Answered ->
                if (state.answer.origin == AskAnswer.Origin.WITHHELD) null else AskOriginState.Answered(state.answer.origin, job.answerer)
            is AskJob.State.Failed -> null
        }
    }
    val pill: @Composable () -> Unit = {
        if (originState != null) AskOriginPill(originState, providerModel = providerModel, chatGptPlan = chatGptPlan)
    }
    val offered = answererChoice?.choices ?: emptyList()
    val mode = ComposerMode.of(job, offered)
    val focus = remember { FocusRequester() }
    val focusManager = LocalFocusManager.current
    val density = LocalDensity.current

    fun submit(includeSeries: Boolean) {
        if (actions.submit(question, mode, includeSeries, highlighted = highlight != null)) focusManager.clearFocus()
    }

    // Ask another: the conversation goes, and the field is ready to type into.
    // Asked for here rather than by the new question appearing, because a
    // reopened sheet with nothing asked focuses only where [focusesField].
    var focusAsked by remember { mutableStateOf(0) }
    val sheetActions = remember(actions) {
        actions.copyAskingAnother {
            actions.askAnother()
            focusAsked += 1
        }
    }
    LaunchedEffect(focusAsked) { if (focusAsked > 0) focus.requestFocus() }

    Column(
        modifier
            .fillMaxWidth()
            .then(if (height != null) Modifier.height(height) else Modifier.fillMaxHeight())
            .background(Palette.paper),
    ) {
        Header(onDone = actions.done, modifier = Modifier.padding(start = Metrics.spacing24, end = Metrics.spacing24, top = Metrics.spacing12))
        Conversation(
            job = job,
            onContentHeight = { px ->
                // The detent is about whether an answer fits: a new question's
                // chips must not drag the sheet open.
                if (job?.state is AskJob.State.Answered) with(density) { actions.contentHeight(px.toDp()) }
            },
            modifier = Modifier.weight(1f),
        ) { latest ->
            when {
                notice != null -> Unavailable(notice)
                job != null -> {
                    for (exchange in job.earlier) EarlierTurn(exchange, job.seriesScope, sheetActions)
                    LatestTurn(job, offered, sheetActions, pill, latest)
                }
                else -> NewQuestion(
                    // No chips over a passage: the question is about it.
                    if (highlight == null) chips else emptyList(), onQuestionChange, isStillOpening, sheetActions, focusesField, focus,
                    answererChoice, setupNudge.takeIf { isReady }, series,
                )
            }
        }
        if (notice == null) {
            Composer(question, onQuestionChange, mode, conversing = job?.engine != null, focus, ::submit, series, voice, highlight, onClearHighlight)
        }
    }
}

/** [AskSheetActions] with its Ask another replaced, everything else as it was. */
private fun AskSheetActions.copyAskingAnother(askAnother: () -> Unit) = AskSheetActions(
    send = send, sendSeries = sendSeries, followUp = followUp, askAnew = askAnew, askAt = askAt, tryAgain = tryAgain, newChat = newChat,
    cancel = cancel, askAnother = askAnother, copy = copy, answerOnDevice = answerOnDevice, done = done, sourceTitle = sourceTitle,
    canOpenSource = canOpenSource, openSource = openSource, contentHeight = contentHeight, resetChoice = resetChoice,
)

// Chrome

@Composable
private fun Header(onDone: () -> Unit, modifier: Modifier = Modifier) {
    Row(modifier, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
        Text("Ask about this book", style = Typography.headline, color = Palette.ink)
        BetaPill()
        Spacer(Modifier.weight(1f))
        SheetButton("Done", onClick = onDone, color = Palette.tangerine, emphasised = true)
    }
}

/** The sheet's grabber: the iPhone's, a short capsule at the top edge. */
@Composable
internal fun SheetGrabber() {
    Box(Modifier.fillMaxWidth().padding(top = Metrics.spacing8), contentAlignment = Alignment.Center) {
        Box(Modifier.size(width = 36.dp, height = 5.dp).background(Palette.borderStrong, CircleShape))
    }
}

/**
 * A word that acts, in the sheet's ramp: the accent and semibold for the step
 * forward, quiet ink for the rest. 44 high, so the word is easy to hit.
 */
@Composable
private fun SheetButton(title: String, onClick: () -> Unit, color: Color, emphasised: Boolean = false, modifier: Modifier = Modifier) {
    Box(
        modifier
            .heightIn(min = 44.dp)
            .clip(RoundedCornerShape(Metrics.radiusSmall))
            .clickable(role = Role.Button, onClick = onClick),
        contentAlignment = Alignment.CenterStart,
    ) {
        Text(
            title,
            style = if (emphasised) Typography.callout.copy(fontWeight = FontWeight.SemiBold) else Typography.callout,
            color = color,
            modifier = Modifier.padding(vertical = Metrics.spacing4),
        )
    }
}

// The conversation

/**
 * The turns, scrolling, with the newest against the field.
 *
 * Anchored to the bottom twice over: a conversation shorter than the sheet
 * rests on the field rather than hanging from the title, and a sheet opens on
 * the latest turn. When a question goes, the view follows it down; when its
 * answer arrives, the view goes to the top of that turn, so a long answer is
 * read from its first line rather than its last.
 *
 * @param content the turns; its argument marks the latest one, whose top the
 *   view goes to.
 */
@Composable
private fun Conversation(
    job: AskJob?,
    onContentHeight: (Int) -> Unit,
    modifier: Modifier = Modifier,
    content: @Composable ColumnScope.(latest: Modifier) -> Unit,
) {
    val scroll = rememberScrollState()
    val moves = LocalAskMotion.current
    // Where the latest turn sits in the scrolled content, measured as laid out.
    val coordinates = remember { arrayOfNulls<LayoutCoordinates>(2) }
    // Changes when a turn starts or ends, not with every streamed word.
    val turnKey = job?.let { "${it.earlier.size}-${it.state.javaClass.simpleName}" } ?: "none"
    var opened by remember { mutableStateOf(false) }
    LaunchedEffect(turnKey) {
        // A frame first, so the turn that changed is laid out.
        withFrameNanos { }
        if (!opened) {
            opened = true
            scroll.scrollTo(scroll.maxValue)
            return@LaunchedEffect
        }
        val current = job ?: return@LaunchedEffect
        val target = if (current.state.isWorking) {
            scroll.maxValue
        } else {
            val (root, latest) = coordinates
            if (root == null || latest == null || !root.isAttached || !latest.isAttached) {
                scroll.maxValue
            } else {
                root.localPositionOf(latest, Offset.Zero).y.roundToInt().coerceIn(0, scroll.maxValue)
            }
        }
        if (moves) scroll.animateScrollTo(target) else scroll.scrollTo(target)
    }
    BoxWithConstraints(modifier.fillMaxWidth()) {
        val viewport = maxHeight
        Column(Modifier.fillMaxSize().verticalScroll(scroll).testTag("ask.conversation")) {
            Column(
                Modifier
                    .fillMaxWidth()
                    .heightIn(min = viewport)
                    .onGloballyPositioned { coordinates[0] = it }
                    .padding(start = Metrics.spacing24, end = Metrics.spacing24, top = Metrics.spacing12, bottom = Metrics.spacing16),
                verticalArrangement = Arrangement.Bottom,
            ) {
                Column(
                    Modifier.fillMaxWidth().onSizeChanged { onContentHeight(it.height) },
                    verticalArrangement = Arrangement.spacedBy(Metrics.spacing24),
                ) {
                    content(Modifier.onGloballyPositioned { coordinates[1] = it })
                }
            }
        }
    }
}

@Composable
private fun Stack(modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) {
    Column(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(Metrics.spacing16), content = content)
}

/**
 * The reader's question, as a messages screen draws one: on the right, in a
 * bubble, said as "You asked:" to a screen reader. A question about a passage
 * quotes it above the question, inside the bubble, and is said with it.
 */
@Composable
private fun QuestionBubble(text: String, highlight: String? = null) {
    val shape = RoundedCornerShape(14.dp)
    Row(
        Modifier
            .fillMaxWidth()
            .semantics(mergeDescendants = true) { contentDescription = AskAICopy.sheetYouAsked(text, about = highlight) },
        horizontalArrangement = Arrangement.End,
    ) {
        Spacer(Modifier.width(Metrics.spacing48))
        if (highlight == null) {
            SelectionContainer(Modifier.weight(1f, fill = false)) {
                Text(
                    text,
                    style = Typography.body,
                    color = Palette.ink,
                    modifier = Modifier
                        .widthIn(max = BUBBLE_WIDTH)
                        .background(Palette.surface, shape)
                        .border(1.dp, Palette.border, shape)
                        .padding(vertical = Metrics.spacing8, horizontal = Metrics.spacing12),
                )
            }
        } else {
            Column(
                Modifier
                    .weight(1f, fill = false)
                    .widthIn(max = BUBBLE_WIDTH)
                    .background(Palette.surface, shape)
                    .border(1.dp, Palette.border, shape)
                    .padding(vertical = Metrics.spacing8, horizontal = Metrics.spacing12)
                    .testTag("ask.question.highlighted"),
                verticalArrangement = Arrangement.spacedBy(Metrics.spacing8),
            ) {
                HighlightQuote(highlight)
                SelectionContainer {
                    Text(text, style = Typography.body, color = Palette.ink)
                }
            }
        }
    }
}

/**
 * A passage from the page, quoted: a tangerine rule and the text beside it,
 * on two lines with its whitespace folded, and — when it does not fit them —
 * a tap opens it whole in a small box that scrolls, so a long quote never
 * takes over the sheet.
 *
 * Whether it fits is measured. Swift guessed from a character count (90),
 * which left a quote cut short at a larger text size, or on a narrow phone,
 * with no way to see the rest (the 11 Dec review of PR #27, finding 8). And
 * cut at its end: Android draws a middle ellipsis on one line only, where
 * Swift's two lines are cut in the middle.
 */
@Composable
private fun HighlightQuote(text: String, modifier: Modifier = Modifier) {
    val folded = remember(text) { text.split(Regex("\\s+")).filter { it.isNotEmpty() }.joinToString(" ") }
    var expanded by remember(text) { mutableStateOf(false) }
    var overflows by remember(text) { mutableStateOf(false) }
    val rule = Palette.tangerine
    Box(
        modifier
            .fillMaxWidth()
            .drawBehind {
                val width = 2.5.dp.toPx()
                val inset = 2.dp.toPx()
                drawRoundRect(rule, topLeft = Offset(0f, inset), size = Size(width, size.height - inset * 2), cornerRadius = CornerRadius(width / 2))
            }
            .padding(start = 2.5.dp + Metrics.spacing8)
            .testTag("ask.highlight.quote"),
    ) {
        if (expanded) {
            Box(
                Modifier
                    .fillMaxWidth()
                    .heightIn(max = HIGHLIGHT_EXPANDED_HEIGHT)
                    .verticalScroll(rememberScrollState())
                    .clickable { expanded = false }
                    .testTag("ask.highlight.expanded"),
            ) {
                Text(text, style = Typography.footnote, color = Palette.inkSecondary, modifier = Modifier.fillMaxWidth())
            }
        } else {
            Text(
                folded,
                style = Typography.footnote,
                color = Palette.inkSecondary,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
                onTextLayout = { overflows = it.hasVisualOverflow },
                modifier = Modifier
                    .fillMaxWidth()
                    .then(if (overflows) Modifier.clickable { expanded = true } else Modifier),
            )
        }
    }
}

/** The tallest an opened quote grows before it scrolls: Swift's 96. */
private val HIGHLIGHT_EXPANDED_HEIGHT = 96.dp

/**
 * The passage attached to the question being written, over the field, with
 * the way to take it off.
 */
@Composable
private fun HighlightStrip(text: String, onClear: () -> Unit) {
    val shape = RoundedCornerShape(if (Palette.isEInk) EInk.radius else 10.dp)
    Row(
        Modifier
            .fillMaxWidth()
            .background(Palette.surface, shape)
            .border(if (Palette.isEInk) EInk.outline else 1.dp, if (Palette.isEInk) Palette.ink else Palette.border, shape)
            .padding(start = Metrics.spacing12, end = Metrics.spacing4, top = Metrics.spacing8, bottom = Metrics.spacing8)
            .testTag("ask.highlight.strip"),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(Metrics.spacing8),
    ) {
        HighlightQuote(text, Modifier.weight(1f).semantics(mergeDescendants = true) { contentDescription = AskAICopy.sheetSelectedText(text) })
        Box(
            Modifier
                .size(if (Palette.isEInk) EInk.target else 40.dp)
                .clip(CircleShape)
                .clickable(role = Role.Button, onClick = onClear)
                .semantics { contentDescription = AskAICopy.SHEET_CLEAR_HIGHLIGHT }
                .testTag("ask.highlight.clear"),
            contentAlignment = Alignment.Center,
        ) {
            Icon(painterResource(Symbols.xmark), contentDescription = null, tint = Palette.inkTertiary, modifier = Modifier.size(14.dp))
        }
    }
}

/** The design's 310 on a phone. */
private val BUBBLE_WIDTH = 310.dp

/** An answer, as plain prose with no bubble: it is the book talking back, not a correspondent. */
@Composable
private fun AnswerText(text: String, modifier: Modifier = Modifier) {
    SelectionContainer {
        Text(text, style = Typography.body, color = Palette.ink, modifier = modifier.fillMaxWidth())
    }
}

/**
 * An earlier turn: the question, the answer and what it rests on, its sources
 * closed, without the footnote, the actions or the pill, which belong to the
 * latest.
 */
@Composable
private fun EarlierTurn(exchange: AskJob.Exchange, scope: AskScope?, actions: AskSheetActions) {
    Stack(Modifier.testTag("ask.turn.earlier")) {
        QuestionBubble(exchange.question, exchange.highlight?.text)
        AnswerText(exchange.answer.text)
        AskSourcesRow(
            sources = exchange.answer.sources,
            title = { source -> AskSeriesResolution.sourceHeading(source, scope, actions.sourceTitle) },
            canOpen = { actions.canOpenSource(it, scope) },
            onOpen = actions.openSource,
            opensFirst = false,
            tag = "ask.sources.earlier",
        )
    }
}

@Composable
private fun LatestTurn(job: AskJob, offered: List<AskAnswerer>, actions: AskSheetActions, pill: @Composable () -> Unit, modifier: Modifier) {
    Stack(modifier.testTag("ask.turn.latest")) {
        QuestionBubble(job.question, job.highlight?.text)
        when (val state = job.state) {
            is AskJob.State.Working -> Working(job, actions, pill)
            // An answer with no prose in it is a failure that got this far:
            // the engine refuses those now, so this is the last line of defence.
            is AskJob.State.Answered ->
                if (state.answer.text.isEmpty()) {
                    Failed(job, AskFailure.Other(AskFailure.couldNotAnswer), offered, actions)
                } else {
                    Answered(job, state.answer, actions, pill)
                }
            is AskJob.State.Failed -> Failed(job, state.failure, offered, actions)
        }
    }
}

// A new question

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun NewQuestion(
    chips: List<String>,
    onQuestionChange: (String) -> Unit,
    isStillOpening: Boolean,
    actions: AskSheetActions,
    focusesField: Boolean,
    focus: FocusRequester,
    answererChoice: AskAnswererChoice?,
    setupNudge: SetupNudge?,
    series: AskSeriesView?,
) {
    val focusManager = LocalFocusManager.current
    Stack {
        // The band speaks for the book that is open: it names the earlier
        // books only where this sheet is offering to send them, on the same
        // condition as the button that would.
        if (answererChoice != null) AnswererPicker(answererChoice, offersSeries = series?.buttonTitle != null)

        // What the series button takes with the question, said before it is
        // pressed. In the ink a sentence about what is sent is read in.
        if (series?.buttonTitle != null && series.caption != null) {
            Text(series.caption, style = Typography.footnote, color = Palette.inkSecondary, modifier = Modifier.testTag("ask.seriesCaption"))
        }

        // Six, wrapped: the chips are different lengths, and a fixed row
        // leaves the last one half off the screen.
        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(Metrics.spacing8),
            verticalArrangement = Arrangement.spacedBy(Metrics.spacing8),
        ) {
            for (chip in chips) {
                // The text's own height and 8 above and below, as before
                // 1.10.0: a 44 dp minimum made the chips look swollen (the
                // user, 3 Dec 2026, on the iPhone's build 76).
                Box(
                    Modifier
                        .clip(CircleShape)
                        .background(Palette.surface, CircleShape)
                        .border(1.dp, Palette.border, CircleShape)
                        .clickable(role = Role.Button) {
                            onQuestionChange(chip)
                            if (actions.send(chip)) focusManager.clearFocus()
                        }
                        .padding(horizontal = Metrics.spacing12, vertical = Metrics.spacing8),
                    contentAlignment = Alignment.CenterStart,
                ) {
                    Text(chip, style = Typography.footnote, color = Palette.inkSecondary, maxLines = 2)
                }
            }
        }

        // The chips take the same path as the field, so they need the same
        // answer: tapping one before the book is laid out used to do nothing.
        if (isStillOpening) {
            Text(
                "Still opening this book. Try again in a moment.",
                style = Typography.footnote,
                color = Palette.inkTertiary,
                modifier = Modifier.testTag("ask.stillOpening"),
            )
        }

        series?.card?.let { card ->
            AskSeriesDownloadCard(
                card.phase,
                onDownload = card.onDownload,
                onCancel = card.onCancel,
                onRetry = card.onRetry,
                onDismiss = card.onDismiss,
                refusal = card.refusal,
            )
        }

        // One offer at a time: the series' card stands in the prompt's place.
        if (setupNudge != null && series?.card == null) SetupNudgeCard(setupNudge)
    }
    // Focused on appear: the reader opened this to type. And every new
    // question starts at the reader's default.
    LaunchedEffect(Unit) {
        actions.resetChoice()
        if (focusesField) focus.requestFocus()
    }
}

/**
 * Where this question goes: "Answer with" and a menu, wherever more than one
 * place is on — the default first, marked, then the rest, then the way to
 * Ask AI's page — and under it the band that says what the chosen place is
 * sent. A menu, because the places do not fit a phone's width side by side
 * at the larger text sizes; and never a menu of one: with one place only the
 * band is shown.
 *
 * @param offersSeries whether the sheet is offering to ask this question
 *   across the series, and so whether the band names the earlier books
 *   ([AskDisclosure.offeringSeries]).
 */
@Composable
private fun AnswererPicker(choice: AskAnswererChoice, offersSeries: Boolean) {
    Column(verticalArrangement = Arrangement.spacedBy(Metrics.spacing12)) {
        if (choice.choices.size > 1) {
            var open by remember { mutableStateOf(false) }
            Box {
                Row(
                    Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(Metrics.radiusSmall))
                        .clickable(role = Role.Button) { open = true }
                        .padding(vertical = Metrics.spacing4)
                        .testTag("ask.answerer"),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(Metrics.spacing8),
                ) {
                    Text(AskAICopy.ANSWER_WITH, style = Typography.callout, color = Palette.ink)
                    Spacer(Modifier.weight(1f))
                    Text(
                        AskDefaults.choiceTitle(choice.chosen, model = null, noun = choice.noun),
                        style = if (Palette.isEInk) Typography.callout.copy(fontWeight = FontWeight.SemiBold) else Typography.callout,
                        color = Palette.accentText,
                        maxLines = 2,
                    )
                    Icon(
                        painterResource(Symbols.chevronUpChevronDown),
                        contentDescription = null,
                        tint = Palette.accentText,
                        modifier = Modifier.size(16.dp),
                    )
                }
                PaperMenu(expanded = open, onDismissRequest = { open = false }) {
                    for (place in choice.choices) {
                        DropdownMenuItem(
                            text = {
                                Column {
                                    Text(
                                        choice.title(place),
                                        style = if (place == choice.chosen && Palette.isEInk) {
                                            Typography.body.copy(fontWeight = FontWeight.SemiBold)
                                        } else {
                                            Typography.body
                                        },
                                        color = Palette.ink,
                                    )
                                    if (place == choice.default) {
                                        Text(AskAICopy.MENU_DEFAULT_SUB, style = Typography.footnote, color = Palette.inkSecondary)
                                    }
                                }
                            },
                            leadingIcon = {
                                // The check where the iPhone's menu puts it, and
                                // room kept for it on the others, so the names line up.
                                Box(Modifier.size(24.dp), contentAlignment = Alignment.Center) {
                                    if (place == choice.chosen) {
                                        Icon(painterResource(Symbols.checkmark), contentDescription = "Selected", tint = Palette.ink)
                                    }
                                }
                            },
                            onClick = {
                                open = false
                                choice.onChoose(place)
                            },
                            modifier = Modifier.testTag("ask.answerer.${place.rawValue}"),
                        )
                    }
                    HorizontalDivider(color = Palette.border, modifier = Modifier.padding(vertical = Metrics.spacing4))
                    DropdownMenuItem(
                        text = { Text(AskAICopy.MENU_SETTINGS, style = Typography.body, color = Palette.ink) },
                        leadingIcon = { Icon(painterResource(Symbols.gearshape), contentDescription = null, tint = Palette.inkSecondary) },
                        onClick = {
                            open = false
                            choice.onOpenSettings()
                        },
                        modifier = Modifier.testTag("ask.answerer.settings"),
                    )
                }
            }
        }
        val notice = choice.notice
        if (notice != null) {
            Text(notice, style = Typography.footnote, color = Palette.inkSecondary, modifier = Modifier.testTag("ask.answerer.caption"))
        } else {
            AskDisclosureBand(choice.band.offeringSeries(offersSeries), Modifier.testTag("ask.answerer.caption"))
        }
    }
}

/**
 * "Want stronger answers?": for a reader with no account of their own, with a
 * new question, with the way to set one up and the way to say no for good.
 */
@Composable
private fun SetupNudgeCard(nudge: SetupNudge) {
    val shape = RoundedCornerShape(if (Palette.isEInk) EInk.radius else Metrics.radiusLarge + 4.dp)
    Row(
        Modifier
            .fillMaxWidth()
            .clip(shape)
            .background(Palette.bandProvider)
            .einkOutline(shape)
            .padding(start = Metrics.spacing12, end = Metrics.spacing4, top = Metrics.spacing12, bottom = Metrics.spacing12)
            .testTag("ask.setupNudge"),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        AskCircleIcon(Symbols.sparkles, CircleTints.accent, size = 32.dp, glyph = 18.dp)
        Column(Modifier.weight(1f).semantics(mergeDescendants = true) {}, verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(AskAICopy.NUDGE_TITLE, style = Typography.callout.copy(fontWeight = FontWeight.SemiBold), color = Palette.ink)
            Text(AskAICopy.NUDGE_BODY, style = Typography.footnote, color = Palette.inkSecondary)
        }
        AskPill(AskAICopy.NUDGE_SET_UP, nudge.onSetUp, minHeight = 40.dp, horizontalPadding = 14.dp, modifier = Modifier.testTag("ask.setupNudge.setUp"))
        Box(
            Modifier
                .size(if (Palette.isEInk) EInk.target else 40.dp)
                .clip(CircleShape)
                .clickable(role = Role.Button, onClick = nudge.onDismiss)
                .semantics { contentDescription = AskAICopy.NUDGE_CLOSE }
                .testTag("ask.setupNudge.close"),
            contentAlignment = Alignment.Center,
        ) {
            Icon(painterResource(Symbols.xmark), contentDescription = null, tint = Palette.inkSecondary, modifier = Modifier.size(20.dp))
        }
    }
}

// The field

/**
 * The field and Send, pinned at the foot under a hairline.
 *
 * Send is always there — dimmed until there is something to send, then
 * filled — because Done at the top was what readers tapped when they meant to
 * send. The keyboard's action sends too, and says so. While an answer is being
 * worked out, the whole of it waits, dimmed.
 *
 * Where the earlier books of a series can go with a new question, Send
 * becomes two buttons under the field: this book, and the series. Where the
 * phone can listen, the field has a microphone; while it is listening, what
 * is heard stands in the field's place.
 *
 * @param onSubmit sends what is in the field, with the series when asked.
 */
@Composable
private fun Composer(
    question: String,
    onQuestionChange: (String) -> Unit,
    mode: ComposerMode,
    conversing: Boolean,
    focus: FocusRequester,
    onSubmit: (includeSeries: Boolean) -> Unit,
    series: AskSeriesView?,
    voice: AskVoiceView?,
    highlight: AskHighlight? = null,
    onClearHighlight: () -> Unit = {},
) {
    val waiting = mode == ComposerMode.WAITING
    val canSend = question.isNotBlank() && !waiting
    // With a passage attached, Send asks about it — once the answer on screen
    // is in, if one is being worked out — and is never a follow-up.
    val followsUp = mode == ComposerMode.FOLLOW_UP && highlight == null
    val placeholder = when {
        highlight != null -> AskAICopy.SHEET_FIELD_HIGHLIGHTED
        else -> when (mode) {
            ComposerMode.NEW_QUESTION -> AskAICopy.SHEET_FIELD_NEW
            ComposerMode.FOLLOW_UP -> AskAICopy.SHEET_FIELD_FOLLOW_UP
            ComposerMode.ANOTHER -> AskAICopy.SHEET_FIELD_ANOTHER
            // Waiting, the field says what it will do once the answer is in: a
            // follow-up only where there is a conversation to follow. Gemini
            // Nano's answer never promises one.
            ComposerMode.WAITING -> if (conversing) AskAICopy.SHEET_FIELD_FOLLOW_UP else AskAICopy.SHEET_FIELD_ANOTHER
        }
    }
    // The series is a new question's to take: a follow-up keeps the books its conversation began with.
    val seriesTitle = series?.buttonTitle?.takeIf { mode == ComposerMode.NEW_QUESTION }
    val listening = voice?.isListening == true
    val alternatives = if (listening) emptyList() else voice?.alternatives.orEmpty()
    val banner = voice?.banner?.takeIf { !listening }
    val shape = RoundedCornerShape(11.dp)

    // A button under the field sends what is being said, once it has been heard, as it sends what was typed.
    fun sendFromButton(includeSeries: Boolean) {
        if (voice != null && listening) voice.onStopAndSend(includeSeries) else onSubmit(includeSeries)
    }

    Column(Modifier.fillMaxWidth().alpha(if (waiting) 0.55f else 1f)) {
        Box(Modifier.fillMaxWidth().height(1.dp).background(Palette.border))
        Column(
            Modifier
                .padding(start = Metrics.spacing16, end = Metrics.spacing16, top = Metrics.spacing8, bottom = Metrics.spacing12)
                .fillMaxWidth(),
            verticalArrangement = Arrangement.spacedBy(Metrics.spacing8),
        ) {
            if (highlight != null) HighlightStrip(highlight.text, onClearHighlight)
            if (voice != null && alternatives.isNotEmpty()) VoiceAlternativesBar(alternatives, voice.onApply)
            if (voice != null && banner != null) VoiceBanner(banner, voice.onOpenSettings)
            if (voice != null && listening) {
                VoiceLiveField(voice, followUp = followsUp, canSend = !waiting, showsSend = seriesTitle == null)
            } else {
                Row(
                    Modifier
                        .fillMaxWidth()
                        .heightIn(min = 46.dp)
                        .background(Palette.surface, shape)
                        .border(1.dp, Palette.border, shape)
                        .padding(start = Metrics.spacing12),
                    // The buttons stay at the foot as the question grows.
                    verticalAlignment = Alignment.Bottom,
                ) {
                    fun send() = onSubmit(seriesTitle != null)
                    BasicTextField(
                        value = question,
                        onValueChange = onQuestionChange,
                        enabled = !waiting,
                        textStyle = Typography.body.copy(color = Palette.ink),
                        cursorBrush = SolidColor(Palette.tangerine),
                        maxLines = MOST_LINES,
                        keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences, imeAction = ImeAction.Send),
                        keyboardActions = KeyboardActions(onSend = { send() }),
                        modifier = Modifier
                            .weight(1f)
                            .align(Alignment.CenterVertically)
                            .onPreviewKeyEvent { sendsOnReturn(it, ::send) }
                            .focusRequester(focus)
                            .testTag("ask.field"),
                        decorationBox = { field ->
                            Box(Modifier.padding(vertical = Metrics.spacing12), contentAlignment = Alignment.CenterStart) {
                                if (question.isEmpty()) Text(placeholder, style = Typography.body, color = Palette.inkTertiary, maxLines = 1)
                                field()
                            }
                        },
                    )
                    if (voice != null) VoiceMicButton(enabled = !waiting, onClick = voice.onMic)
                    if (seriesTitle == null) {
                        SendButton(enabled = canSend, followUp = followsUp, onClick = { onSubmit(false) })
                    }
                }
            }
            if (seriesTitle != null) {
                SeriesSendButtons(seriesTitle, enabled = canSend, onAsk = { sendFromButton(false) }, onAskSeries = { sendFromButton(true) })
            }
        }
    }
}

/** How many lines of a question the field shows before it scrolls. */
private const val MOST_LINES = 6

/**
 * Return on a real keyboard sends, as the one on the screen does. With Shift
 * held it is the field's own, and starts a new line.
 *
 * @return whether the key was taken. Its release is too, or the field would
 *   see half a key.
 */
private fun sendsOnReturn(event: KeyEvent, send: () -> Unit): Boolean {
    if (event.key != Key.Enter && event.key != Key.NumPadEnter) return false
    if (event.isShiftPressed) return false
    if (event.type == KeyEventType.KeyDown) send()
    return true
}

/** An up arrow in a circle: 30 seen, 48 to hit; the border's colour until there is text, then dark tangerine. */
@Composable
private fun SendButton(enabled: Boolean, followUp: Boolean, onClick: () -> Unit) {
    Box(
        Modifier
            .size(48.dp)
            .clip(CircleShape)
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
            .semantics { contentDescription = if (followUp) AskAICopy.SHEET_SEND_FOLLOW_UP else AskAICopy.SHEET_SEND }
            .testTag("ask.send"),
        contentAlignment = Alignment.Center,
    ) {
        Box(
            Modifier.size(30.dp).background(if (enabled) Palette.accentText else Palette.borderStrong, CircleShape),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                painterResource(Symbols.arrowRight),
                contentDescription = null,
                tint = Palette.surface,
                modifier = Modifier.size(18.dp).rotate(-90f),
            )
        }
    }
}

// The series

/**
 * Send, as two: "Ask" for this book alone, and the series button beside it,
 * which says how far it reaches. Side by side, the series taking the room
 * that is left; one over the other at the largest text sizes.
 */
@Composable
private fun SeriesSendButtons(seriesTitle: String, enabled: Boolean, onAsk: () -> Unit, onAskSeries: () -> Unit) {
    if (isAccessibilityTextSize()) {
        Column(verticalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
            SeriesSendButton("Ask", filled = false, enabled, onAsk, Modifier.fillMaxWidth().testTag("ask.send"))
            SeriesSendButton(seriesTitle, filled = true, enabled, onAskSeries, Modifier.fillMaxWidth().testTag("ask.sendSeries"))
        }
    } else {
        Row(horizontalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
            SeriesSendButton("Ask", filled = false, enabled, onAsk, Modifier.testTag("ask.send"))
            SeriesSendButton(seriesTitle, filled = true, enabled, onAskSeries, Modifier.weight(1f).testTag("ask.sendSeries"))
        }
    }
}

/** One of the pair: outlined on the surface for this book, filled in the accent for the series. */
@Composable
private fun SeriesSendButton(title: String, filled: Boolean, enabled: Boolean, onClick: () -> Unit, modifier: Modifier = Modifier) {
    val eink = Palette.isEInk
    val shape = RoundedCornerShape(if (eink) EInk.radius else Metrics.radiusMedium)
    // A panel has no half-tone to dim with: a button that cannot be pressed
    // yet is drawn as an outline there, and its words in the quiet ink.
    val ground = when {
        !filled -> Palette.surface
        eink -> if (enabled) Palette.ink else Palette.paper
        else -> Palette.accentText.copy(alpha = if (enabled) 1f else 0.35f)
    }
    val label = when {
        eink -> if (!enabled) Palette.inkTertiary else if (filled) Palette.paper else Palette.ink
        filled -> Palette.surface.copy(alpha = if (enabled) 1f else 0.7f)
        else -> Palette.ink.copy(alpha = if (enabled) 1f else 0.45f)
    }
    Box(
        modifier
            .heightIn(min = 48.dp)
            .clip(shape)
            .background(ground)
            .then(if (eink) Modifier.border(EInk.outline, Palette.ink, shape) else if (filled) Modifier else Modifier.border(1.dp, Palette.borderStrong, shape))
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
            .padding(horizontal = if (filled) Metrics.spacing12 else Metrics.spacing16, vertical = Metrics.spacing8),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            title,
            style = Typography.callout.copy(fontWeight = FontWeight.SemiBold),
            color = label,
            maxLines = if (filled) 2 else 1,
            textAlign = TextAlign.Center,
        )
    }
}

// Voice

/** The microphone in the field: 48 to hit, as Send is. */
@Composable
private fun VoiceMicButton(enabled: Boolean, onClick: () -> Unit) {
    Box(
        Modifier
            .size(48.dp)
            .clip(CircleShape)
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
            .semantics { contentDescription = AskAICopy.VOICE_ACTION_LABEL }
            .testTag("ask.voice.mic"),
        contentAlignment = Alignment.Center,
    ) {
        Icon(
            painterResource(Symbols.micFill),
            contentDescription = null,
            tint = if (enabled) Palette.inkSecondary else Palette.inkTertiary,
            modifier = Modifier.size(22.dp),
        )
    }
}

/**
 * What is being heard, where the field was: the words the recogniser has
 * settled on in ink and the ones it is still deciding in the quiet ink, with
 * the level, the way out, the way to stop, and Send.
 *
 * @param showsSend false where the series' two buttons stand under it and send instead.
 */
@Composable
private fun VoiceLiveField(voice: AskVoiceView, followUp: Boolean, canSend: Boolean, showsSend: Boolean) {
    val shape = RoundedCornerShape(11.dp)
    val hasText = voice.stableText.isNotEmpty() || voice.volatileText.isNotEmpty()
    val scroll = rememberScrollState()
    // The newest words stay in sight as the transcript outgrows its box.
    LaunchedEffect(voice.stableText, voice.volatileText) { scroll.scrollTo(scroll.maxValue) }
    Column(
        Modifier
            .fillMaxWidth()
            .background(Palette.surface, shape)
            .border(1.5.dp, if (Palette.isEInk) Palette.ink else Palette.accentText.copy(alpha = 0.65f), shape)
            .padding(horizontal = Metrics.spacing12, vertical = Metrics.spacing8),
        verticalArrangement = Arrangement.spacedBy(Metrics.spacing8),
    ) {
        Box(
            Modifier
                .fillMaxWidth()
                .heightIn(min = 28.dp, max = if (isAccessibilityTextSize()) 140.dp else 104.dp)
                .verticalScroll(scroll)
                .testTag("ask.voice.liveText"),
        ) {
            val waitingFor = when {
                voice.phase == AskVoiceSession.Phase.Downloading -> AskAICopy.VOICE_DOWNLOADING
                voice.phase == AskVoiceSession.Phase.Preparing -> AskAICopy.VOICE_PREPARING
                !hasText -> AskAICopy.VOICE_LISTENING
                else -> null
            }
            if (waitingFor != null) {
                Text(waitingFor, style = Typography.body, color = Palette.inkTertiary)
            } else {
                Text(
                    buildAnnotatedString {
                        withStyle(SpanStyle(color = Palette.ink)) { append(voice.stableText) }
                        if (voice.volatileText.isNotEmpty()) {
                            withStyle(SpanStyle(color = Palette.inkTertiary)) {
                                append(AskVoiceText.separator(voice.stableText, voice.volatileText))
                                append(voice.volatileText)
                            }
                        }
                    },
                    style = Typography.body,
                )
            }
        }
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
            VoiceLevelBars(active = voice.phase == AskVoiceSession.Phase.Listening, level = voice.level)
            // Said where there is room for it, and left out where there is not.
            WhenItFits(Modifier.weight(1f)) {
                Text(AskAICopy.voiceOnDeviceNote(voice.noun), style = Typography.caption, color = Palette.inkSecondary, maxLines = 1, softWrap = false)
            }
            Box(
                Modifier
                    .size(48.dp)
                    .clip(CircleShape)
                    .clickable(role = Role.Button, onClick = voice.onCancel)
                    .semantics { contentDescription = AskAICopy.VOICE_CANCEL_LABEL }
                    .testTag("ask.voice.cancel"),
                contentAlignment = Alignment.Center,
            ) {
                Icon(painterResource(Symbols.xmark), contentDescription = null, tint = Palette.inkSecondary, modifier = Modifier.size(18.dp))
            }
            Box(
                Modifier
                    .size(48.dp)
                    .clip(CircleShape)
                    .clickable(role = Role.Button, onClick = voice.onStop)
                    .semantics { contentDescription = AskAICopy.VOICE_STOP_LABEL }
                    .testTag("ask.voice.stop"),
                contentAlignment = Alignment.Center,
            ) {
                Box(
                    Modifier.size(30.dp).background(Palette.neutralTint, CircleShape).einkOutline(CircleShape),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(painterResource(Symbols.stopFill), contentDescription = null, tint = Palette.ink, modifier = Modifier.size(16.dp))
                }
            }
            if (showsSend) SendButton(enabled = hasText && canSend, followUp = followUp, onClick = { voice.onStopAndSend(false) })
        }
    }
}

/**
 * Draws [content] at its own width when that fits in the room given, and
 * nothing when it does not: for words that are better left out than cut short.
 */
@Composable
private fun WhenItFits(modifier: Modifier = Modifier, content: @Composable () -> Unit) {
    Layout(content, modifier) { measurables, constraints ->
        val placeable = measurables.firstOrNull()?.measure(Constraints())?.takeIf { it.width <= constraints.maxWidth }
        layout(constraints.constrainWidth(placeable?.width ?: 0), constraints.constrainHeight(placeable?.height ?: 0)) {
            placeable?.place(0, 0)
        }
    }
}

/**
 * Five bars for the microphone's level. The level is read here and nowhere
 * else, so its twenty readings a second redraw these alone.
 */
@Composable
private fun VoiceLevelBars(active: Boolean, level: () -> Float) {
    val color = if (active) Palette.accentText else Palette.borderStrong
    Canvas(
        Modifier
            .size(width = 27.dp, height = 18.dp)
            .clearAndSetSemantics {},
    ) {
        val heard = if (active) level() else 0f
        val barWidth = 3.dp.toPx()
        val gap = 3.dp.toPx()
        for ((index, weight) in VOICE_BAR_WEIGHTS.withIndex()) {
            val reach = if (active) maxOf(0.18f, heard * weight) else 0.18f
            val barHeight = (4.dp.toPx() + reach * 12.dp.toPx()).coerceAtMost(size.height)
            drawRoundRect(
                color,
                topLeft = Offset(index * (barWidth + gap), (size.height - barHeight) / 2),
                size = Size(barWidth, barHeight),
                cornerRadius = CornerRadius(barWidth / 2),
            )
        }
    }
}

private val VOICE_BAR_WEIGHTS = floatArrayOf(0.45f, 0.85f, 1.0f, 0.75f, 0.5f)

/**
 * "Did you mean Kestrel?": a name the reader has met, which the recogniser
 * itself heard as a runner-up. A tap puts it in the one place it was heard.
 */
@Composable
private fun VoiceAlternativesBar(alternatives: List<AskVoiceAlternative>, onApply: (AskVoiceAlternative) -> Unit) {
    Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
        for (alternative in alternatives) {
            Box(
                Modifier
                    .heightIn(min = 40.dp)
                    .clip(CircleShape)
                    .background(Palette.accentTint)
                    .einkOutline(CircleShape)
                    .clickable(role = Role.Button) { onApply(alternative) }
                    .padding(horizontal = Metrics.spacing12, vertical = 7.dp)
                    .testTag("ask.voice.alt.${alternative.replacement}"),
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    AskAICopy.voiceDidYouMean(alternative.replacement),
                    style = Typography.footnote.copy(fontWeight = FontWeight.Medium),
                    color = Palette.accentDeep,
                    maxLines = 2,
                )
            }
        }
    }
}

/**
 * Why a voice turn ended without words: nothing was caught, or it could not
 * start — and, for a microphone the reader has refused, the way to the
 * system's settings, where only they can allow it.
 */
@Composable
private fun VoiceBanner(banner: AskVoiceView.Banner, onOpenSettings: () -> Unit) {
    val shape = RoundedCornerShape(if (Palette.isEInk) EInk.radius else 10.dp)
    val settings: @Composable () -> Unit = {
        Box(
            Modifier
                .heightIn(min = 44.dp)
                .clip(RoundedCornerShape(Metrics.radiusSmall))
                .clickable(role = Role.Button, onClick = onOpenSettings)
                .testTag("ask.voice.openSettings"),
            contentAlignment = Alignment.Center,
        ) {
            Text(AskAICopy.VOICE_OPEN_SETTINGS, style = Typography.footnote.copy(fontWeight = FontWeight.SemiBold), color = Palette.accentText, maxLines = 1)
        }
    }
    val box = Modifier
        .fillMaxWidth()
        .background(Palette.surface, shape)
        .border(if (Palette.isEInk) EInk.outline else 1.dp, if (Palette.isEInk) Palette.ink else Palette.border, shape)
        .padding(horizontal = Metrics.spacing12, vertical = Metrics.spacing8)
        .testTag("ask.voice.banner")
    if (isAccessibilityTextSize()) {
        Column(box, verticalArrangement = Arrangement.spacedBy(Metrics.spacing4)) {
            Text(banner.message, style = Typography.footnote, color = Palette.inkSecondary)
            if (banner.offersSettings) settings()
        }
    } else {
        Row(box, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
            Text(banner.message, style = Typography.footnote, color = Palette.inkSecondary, modifier = Modifier.weight(1f))
            if (banner.offersSettings) settings()
        }
    }
}

// Working

@Composable
private fun Working(job: AskJob, actions: AskSheetActions, pill: @Composable () -> Unit) {
    job.phaseLine?.let { Text(it, style = Typography.footnote, color = Palette.inkTertiary) }
    if (job.partial.isEmpty()) {
        PlaceholderBars()
    } else {
        AnswerText(job.partial)
    }
    SheetButton(AskAICopy.SHEET_CANCEL, onClick = actions.cancel, color = Palette.inkSecondary, modifier = Modifier.testTag("ask.cancel"))
    Text(AskAICopy.SHEET_WORKING_NOTE, style = Typography.footnote, color = Palette.inkTertiary)
    pill()
}

// Answer

@Composable
private fun Answered(job: AskJob, answer: AskAnswer, actions: AskSheetActions, pill: @Composable () -> Unit) {
    AnswerText(answer.text, Modifier.testTag("ask.answer"))
    // Part of the answer, so the height an opened excerpt adds is height the
    // sheet should grow to fit.
    AskSourcesRow(
        sources = answer.sources,
        title = { source -> AskSeriesResolution.sourceHeading(source, job.seriesScope, actions.sourceTitle) },
        canOpen = { actions.canOpenSource(it, job.seriesScope) },
        onOpen = actions.openSource,
    )
    // Kept on the scope and the boundary rather than written here, so no two
    // screens can come to word the same claim differently.
    Text(job.scopeFooter, style = Typography.footnote, color = Palette.inkSecondary, modifier = Modifier.testTag("ask.footer"))
    endNote(job)?.let { (text, tag) ->
        Text(text, style = Typography.footnote, color = Palette.inkSecondary, modifier = Modifier.testTag(tag))
    }
    Row(horizontalArrangement = Arrangement.spacedBy(Metrics.spacing16)) {
        SheetButton(AskAICopy.SHEET_ASK_ANOTHER, onClick = actions.askAnother, color = Palette.accentText, emphasised = true, modifier = Modifier.testTag("ask.askAnother"))
        SheetButton(AskAICopy.SHEET_COPY, onClick = { actions.copy(answer.text) }, color = Palette.inkSecondary)
    }
    pill()
}

/** Why the field under this answer starts a new conversation rather than continuing this one, where that is not obvious. */
private fun endNote(job: AskJob): Pair<String, String>? = when {
    job.isConversationFull -> AskAICopy.SHEET_CONVERSATION_FULL to "ask.conversationFull"
    job.reachedFollowUpLimit -> AskAICopy.SHEET_FOLLOW_UP_LIMIT to "ask.followUpLimit"
    else -> null
}

// Failure and unavailability

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun Failed(job: AskJob, failure: AskFailure, offered: List<AskAnswerer>, actions: AskSheetActions) {
    val isFollowUp = job.earlier.isNotEmpty()
    val isMemoryFull = isFollowUp && failure == AskFailure.TooMuchContext
    Text(
        if (isMemoryFull) AskAICopy.SHEET_MEMORY_FULL_FAILURE else failure.message(AskDevice.noun, job.answerer),
        style = Typography.body,
        color = Palette.ink,
        modifier = Modifier.testTag(if (isMemoryFull) "ask.conversationFull" else "ask.failureMessage"),
    )
    if (isMemoryFull) Text(job.scopeFooter, style = Typography.footnote, color = Palette.inkSecondary)
    // The reader's provider refused, ran out or could not be reached: Gemini
    // Nano may well answer, and asking it is the reader's call — where it can
    // answer at all. Never asked behind their back. On a follow-up it is a new
    // question there: the phone cannot carry the conversation on.
    val answerOnDevice = actions.answerOnDevice?.takeIf { job.answerer != AskAnswerer.DEVICE && failure.offersDeviceInstead }
    FlowRow(
        horizontalArrangement = Arrangement.spacedBy(Metrics.spacing16),
        verticalArrangement = Arrangement.spacedBy(Metrics.spacing8),
    ) {
        // The place the reader chose, again — not wherever the default
        // happens to point now. Not offered once that place has been switched
        // off: the reader turned it off, and a retry must not send the book
        // there anyway.
        if (job.answerer in offered) {
            if (isMemoryFull) {
                SheetButton(
                    AskAICopy.SHEET_NEW_CHAT,
                    onClick = { actions.newChat(job) },
                    color = Palette.accentText,
                    emphasised = true,
                    modifier = Modifier.testTag("ask.newChatFromFull"),
                )
            } else {
                SheetButton(
                    AskAICopy.SHEET_TRY_AGAIN,
                    onClick = { actions.tryAgain(job) },
                    color = Palette.accentText,
                    emphasised = true,
                    modifier = Modifier.testTag("ask.tryAgain"),
                )
            }
        }
        if (answerOnDevice != null) {
            SheetButton(
                if (isFollowUp) AskAICopy.sheetAskOnDeviceInstead() else AskAICopy.sheetAnswerOnDevice(),
                onClick = { answerOnDevice(job.question) },
                color = Palette.accentText,
                modifier = Modifier.testTag("ask.answerOnDevice"),
            )
        }
        if (isFollowUp) {
            SheetButton(AskAICopy.SHEET_ASK_ANOTHER, onClick = actions.askAnother, color = Palette.inkSecondary, modifier = Modifier.testTag("ask.askAnother"))
        }
    }
}

/** One sentence, and never a switch: a switch that can do nothing is worse than an explanation. */
@Composable
private fun Unavailable(sentence: String) {
    Text(sentence, style = Typography.body, color = Palette.inkSecondary)
}

// MARK: -

/**
 * Three bars where the answer will be, sweeping.
 *
 * A shimmer rather than a spinner because the wait is five to thirty seconds
 * and the shape of what is coming is known: a spinner says "something is
 * happening", these say "prose is coming, here". They are replaced the moment
 * the first words stream in.
 */
@Composable
private fun PlaceholderBars() {
    if (Palette.isEInk) {
        WaitingIndicator(color = Palette.ink, strokeWidth = 2.dp, size = 16.dp, modifier = Modifier.semantics { contentDescription = "Working out the answer" })
        return
    }
    val moves = LocalAskMotion.current
    val transition = if (moves) rememberInfiniteTransition(label = "placeholder bars") else null
    Column(
        Modifier.fillMaxWidth().semantics { contentDescription = "Working out the answer" },
        verticalArrangement = Arrangement.spacedBy(Metrics.spacing8),
    ) {
        for ((index, fraction) in listOf(1f, 0.92f, 0.6f).withIndex()) {
            // Staggered, so the three read as one sweep down the paragraph
            // rather than three things blinking together.
            val lit = transition?.animateFloat(
                initialValue = 0f,
                targetValue = 1f,
                animationSpec = infiniteRepeatable(
                    tween(900, easing = EaseInOut),
                    RepeatMode.Reverse,
                    initialStartOffset = StartOffset(index * 120),
                ),
                label = "bar $index",
            )?.value ?: 0f
            Box(
                Modifier
                    .fillMaxWidth(fraction)
                    .height(12.dp)
                    .background(lerp(Palette.border, Palette.borderStrong, lit), CircleShape),
            )
        }
    }
}
