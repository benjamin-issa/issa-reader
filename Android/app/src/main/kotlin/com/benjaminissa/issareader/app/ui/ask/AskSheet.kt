package com.benjaminissa.issareader.app.ui.ask

import android.Manifest
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.core.EaseInOut
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.StartOffset
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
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
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.ask.AskAICopy
import com.benjaminissa.issareader.app.ask.AskCoordinator
import com.benjaminissa.issareader.app.ask.AskDefaults
import com.benjaminissa.issareader.app.ask.AskDevice
import com.benjaminissa.issareader.app.ask.AskJob
import com.benjaminissa.issareader.app.model.Clipboard
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.ask.AskAnswer
import com.benjaminissa.issareader.ask.AskAnswerer
import com.benjaminissa.issareader.ask.AskFailure
import com.benjaminissa.issareader.ask.AskSource
import com.benjaminissa.issareader.ask.AskSuggestions
import com.benjaminissa.issareader.ask.Passage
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
import kotlin.math.roundToInt
import kotlinx.coroutines.launch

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
 * height only when an answer genuinely needs the room — the iPhone's medium
 * and large detents.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun AskSheet(model: ReaderModel, coordinator: AskCoordinator, onDismiss: () -> Unit) {
    val uuid = model.book.uuid
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = false)
    val scope = rememberCoroutineScope()
    var large by remember(uuid) { mutableStateOf(false) }
    var closed by remember(uuid) { mutableStateOf(false) }

    fun close() {
        if (closed) return
        closed = true
        coordinator.sheetDismissed(uuid)
        onDismiss()
    }

    fun dismiss() {
        scope.launch { sheetState.hide() }.invokeOnCompletion { close() }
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

    PaperSheet(
        onDismissRequest = ::close,
        sheetState = sheetState,
        contentColor = Palette.ink,
        dragHandle = { SheetGrabber() },
    ) {
        AskSheetBody(
            model = model,
            coordinator = coordinator,
            height = if (large) null else LocalConfiguration.current.screenHeightDp.dp * MEDIUM_FRACTION,
            onContentHeight = { height ->
                // A little slack: the detent is about whether the answer fits,
                // not about the last two points of a footer.
                if (height > LARGE_THRESHOLD) large = true
            },
            onDone = ::dismiss,
            onOpenSource = { passage ->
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

/** The sheet's own state, between the coordinator and the drawing. */
@Composable
private fun AskSheetBody(
    model: ReaderModel,
    coordinator: AskCoordinator,
    height: Dp?,
    onContentHeight: (Dp) -> Unit,
    onDone: () -> Unit,
    onOpenSource: (Passage) -> Unit,
) {
    val uuid = model.book.uuid
    val context = LocalContext.current
    var question by rememberSaveable(uuid) { mutableStateOf("") }
    var chips by remember(uuid) { mutableStateOf(AskSuggestions.chips(emptyList())) }
    // Whether the last Send arrived before the book had finished laying out.
    var isStillOpening by remember(uuid) { mutableStateOf(false) }
    // Where this question goes. Starts at the reader's default for every new
    // question, so choosing a provider once never quietly sends the next one
    // there too. Only ever more than the phone once a key is registered.
    val choice = remember(uuid) { AskChoice() }
    val resetChoice = { choice.startOver(coordinator.defaultAnswerer ?: AskAnswerer.DEVICE) }
    // Ask AI's page, over the book, from the menu or the set-up prompt. Kept
    // across the activity being rebuilt, as its own stack is; a ChatGPT
    // sign-in it lost track of anyway is taken up when the page next opens.
    var showingSettings by rememberSaveable(uuid) { mutableStateOf(false) }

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
        if (coordinator.job(uuid) == null) choice.offerDefault(coordinator.defaultAnswerer ?: AskAnswerer.DEVICE)
        // The index is built and the chips found wherever something can
        // answer. Nothing in this is a request to a provider: only Gemini Nano
        // is ever warmed (`AskCoordinator.prepare`).
        if (!coordinator.canAsk) return@LaunchedEffect
        coordinator.prepare(model)
        chips = coordinator.suggestions(model)
    }

    // The places this question could go, the default first: only those that
    // are on. Empty only where nothing can answer, and the sheet then says so.
    val default = coordinator.defaultAnswerer
    val choices = AskDefaults.defaultFirst(coordinator.offeredAnswerers, default)
    val answererChoice = if (choices.isEmpty()) {
        null
    } else {
        val chosen = if (choice.answerer in choices) choice.answerer else default ?: choices.first()
        AskAnswererChoice(
            choices = choices,
            chosen = chosen,
            default = default,
            title = { AskDefaults.choiceTitle(it, coordinator.providerModelName(it)) },
            band = AskDisclosure.caption(chosen, chatGptPlan = coordinator.usesChatGptPlan(chosen)),
            // Gemini Nano chosen while it cannot answer yet says why, rather
            // than the question going somewhere the reader did not pick.
            notice = if (chosen == AskAnswerer.DEVICE) coordinator.deviceNotice else null,
            onChoose = choice::pick,
            onOpenSettings = { showingSettings = true },
        )
    }

    val job = coordinator.job(uuid)

    // Sends a question to [place] as a new conversation, or says why it could
    // not be sent: a book still laying out has no position or file yet, and a
    // question dropped then vanished with no message. The question is kept,
    // because the fix is to send it again a moment later.
    fun askAt(text: String, place: AskAnswerer): Boolean {
        val asked = text.trim()
        if (asked.isEmpty()) return false
        // Gemini Nano, chosen while it cannot answer yet: the caption already
        // says why, and the question stays in the field.
        if (place == AskAnswerer.DEVICE && coordinator.deviceNotice != null) return false
        if (coordinator.ask(asked, model, place) == null) {
            isStillOpening = true
            return false
        }
        isStillOpening = false
        question = ""
        return true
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
        actions = AskSheetActions(
            // A new question, where the selector says.
            send = { askAt(it, answererChoice?.chosen ?: AskAnswerer.DEVICE) },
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
            askAt = ::askAt,
            // Asked again where it was asked, straight to the coordinator, as
            // the iPhone's does: whatever the reader has typed since stays in
            // the field, and so does what the field last said about the book
            // opening.
            tryAgain = { failed ->
                if (failed.earlier.isNotEmpty()) {
                    coordinator.followUp(failed.question, uuid)
                } else {
                    coordinator.ask(failed.question, model, failed.answerer)
                }
            },
            cancel = { coordinator.cancel(uuid) },
            // The conversation goes, and the selector comes back at the default.
            askAnother = {
                coordinator.discard(uuid)
                resetChoice()
            },
            // Non-expiring: an answer is the reader's, and a Copy that empties
            // itself after two minutes is a Copy that sometimes does nothing.
            copy = { Clipboard.copy(context, it, lifetime = null) },
            // Only where Gemini Nano can answer, and only when the reader asks.
            answerOnDevice = if (coordinator.isReady) ({ coordinator.ask(it, model, AskAnswerer.DEVICE) }) else null,
            done = onDone,
            sourceTitle = { model.title(it.passage.spineIndex, it.passage.start) },
            openSource = { onOpenSource(it.passage) },
            contentHeight = onContentHeight,
            resetChoice = resetChoice,
        ),
        answererChoice = answererChoice,
        providerModel = job?.providerModelName ?: coordinator.providerModelName(answererChoice?.chosen ?: AskAnswerer.DEVICE),
        // As the question was sent, once there is one; as it would be sent, before.
        chatGptPlan = job?.providerUsesChatGptPlan ?: coordinator.usesChatGptPlan(answererChoice?.chosen ?: AskAnswerer.DEVICE),
        setupNudge = if (coordinator.offersSetupNudge) {
            SetupNudge(onSetUp = { showingSettings = true }, onDismiss = coordinator::dismissSetupNudge)
        } else {
            null
        },
    )

    if (showingSettings) {
        AskAISettingsOverlay(
            coordinator,
            onClose = {
                showingSettings = false
                // A default changed on the page is where the question starts,
                // unless the reader had picked already.
                choice.offerDefault(coordinator.defaultAnswerer ?: AskAnswerer.DEVICE)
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

/** What the sheet's controls do, so the drawing can be shown without a reader or a coordinator behind it. */
internal class AskSheetActions(
    /** A new question, where the selector says. @return whether it went; false keeps it in the field. */
    val send: (String) -> Boolean = { true },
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
    val sourceTitle: (AskSource) -> String? = { null },
    val openSource: (AskSource) -> Unit = {},
    /** The conversation's height once it holds an answer, for the sheet to decide whether to grow. */
    val contentHeight: (Dp) -> Unit = {},
    /** Puts the question's destination back to the reader's default, as a new question starts. */
    val resetChoice: () -> Unit = {},
)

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
        fun continues(job: AskJob, offered: List<AskAnswerer>): Boolean {
            if (job.answerer !in offered || job.engine?.canFollowUp != true) return false
            return when (val state = job.state) {
                is AskJob.State.Working -> false
                is AskJob.State.Answered -> job.canFollowUp
                is AskJob.State.Failed ->
                    !job.isConversationFull && state.failure != AskFailure.TooMuchContext && job.earlier.size <= AskJob.FOLLOW_UP_LIMIT
            }
        }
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

    fun submit() {
        val text = question.trim()
        if (text.isEmpty()) return
        val sent = when (mode) {
            ComposerMode.WAITING -> false
            ComposerMode.NEW_QUESTION -> actions.send(text)
            ComposerMode.FOLLOW_UP -> actions.followUp(text)
            ComposerMode.ANOTHER -> actions.askAnew(text)
        }
        if (sent) focusManager.clearFocus()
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
                    for (exchange in job.earlier) EarlierTurn(exchange, sheetActions)
                    LatestTurn(job, offered, sheetActions, pill, latest)
                }
                else -> NewQuestion(chips, onQuestionChange, isStillOpening, sheetActions, focusesField, focus, answererChoice, setupNudge.takeIf { isReady })
            }
        }
        if (notice == null) Composer(question, onQuestionChange, mode, conversing = job?.engine != null, focus, ::submit)
    }
}

/** [AskSheetActions] with its Ask another replaced, everything else as it was. */
private fun AskSheetActions.copyAskingAnother(askAnother: () -> Unit) = AskSheetActions(
    send = send, followUp = followUp, askAnew = askAnew, askAt = askAt, tryAgain = tryAgain, cancel = cancel, askAnother = askAnother,
    copy = copy, answerOnDevice = answerOnDevice, done = done, sourceTitle = sourceTitle, openSource = openSource,
    contentHeight = contentHeight, resetChoice = resetChoice,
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
 * bubble, said as "You asked:" to a screen reader.
 */
@Composable
private fun QuestionBubble(text: String) {
    val shape = RoundedCornerShape(14.dp)
    Row(
        Modifier
            .fillMaxWidth()
            .semantics(mergeDescendants = true) { contentDescription = AskAICopy.sheetYouAsked(text) },
        horizontalArrangement = Arrangement.End,
    ) {
        Spacer(Modifier.width(Metrics.spacing48))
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
private fun EarlierTurn(exchange: AskJob.Exchange, actions: AskSheetActions) {
    Stack(Modifier.testTag("ask.turn.earlier")) {
        QuestionBubble(exchange.question)
        AnswerText(exchange.answer.text)
        AskSourcesRow(
            sources = exchange.answer.sources,
            title = actions.sourceTitle,
            onOpen = actions.openSource,
            opensFirst = false,
            tag = "ask.sources.earlier",
        )
    }
}

@Composable
private fun LatestTurn(job: AskJob, offered: List<AskAnswerer>, actions: AskSheetActions, pill: @Composable () -> Unit, modifier: Modifier) {
    Stack(modifier.testTag("ask.turn.latest")) {
        QuestionBubble(job.question)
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
) {
    val focusManager = LocalFocusManager.current
    Stack {
        if (answererChoice != null) AnswererPicker(answererChoice)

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

        if (setupNudge != null) SetupNudgeCard(setupNudge)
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
 */
@Composable
private fun AnswererPicker(choice: AskAnswererChoice) {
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
            AskDisclosureBand(choice.band, Modifier.testTag("ask.answerer.caption"))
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
 */
@Composable
private fun Composer(
    question: String,
    onQuestionChange: (String) -> Unit,
    mode: ComposerMode,
    conversing: Boolean,
    focus: FocusRequester,
    onSubmit: () -> Unit,
) {
    val waiting = mode == ComposerMode.WAITING
    val canSend = question.isNotBlank() && !waiting
    val placeholder = when (mode) {
        ComposerMode.NEW_QUESTION -> AskAICopy.SHEET_FIELD_NEW
        ComposerMode.FOLLOW_UP -> AskAICopy.SHEET_FIELD_FOLLOW_UP
        ComposerMode.ANOTHER -> AskAICopy.SHEET_FIELD_ANOTHER
        // Waiting, the field says what it will do once the answer is in: a
        // follow-up only where there is a conversation to follow. Gemini
        // Nano's answer never promises one.
        ComposerMode.WAITING -> if (conversing) AskAICopy.SHEET_FIELD_FOLLOW_UP else AskAICopy.SHEET_FIELD_ANOTHER
    }
    val shape = RoundedCornerShape(11.dp)
    Column(Modifier.fillMaxWidth().alpha(if (waiting) 0.55f else 1f)) {
        Box(Modifier.fillMaxWidth().height(1.dp).background(Palette.border))
        Row(
            Modifier
                .padding(start = Metrics.spacing16, end = Metrics.spacing16, top = Metrics.spacing8, bottom = Metrics.spacing12)
                .fillMaxWidth()
                .heightIn(min = 46.dp)
                .background(Palette.surface, shape)
                .border(1.dp, Palette.border, shape)
                .padding(start = Metrics.spacing12),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            BasicTextField(
                value = question,
                onValueChange = onQuestionChange,
                enabled = !waiting,
                textStyle = Typography.body.copy(color = Palette.ink),
                cursorBrush = SolidColor(Palette.tangerine),
                singleLine = true,
                keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences, imeAction = ImeAction.Send),
                keyboardActions = KeyboardActions(onSend = { onSubmit() }),
                modifier = Modifier.weight(1f).focusRequester(focus).testTag("ask.field"),
                decorationBox = { field ->
                    Box(contentAlignment = Alignment.CenterStart) {
                        if (question.isEmpty()) Text(placeholder, style = Typography.body, color = Palette.inkTertiary, maxLines = 1)
                        field()
                    }
                },
            )
            SendButton(enabled = canSend, followUp = mode == ComposerMode.FOLLOW_UP, onClick = onSubmit)
        }
    }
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
    AskSourcesRow(sources = answer.sources, title = actions.sourceTitle, onOpen = actions.openSource)
    // Kept on the boundary rather than written here, so no two screens can
    // come to word the same claim differently.
    Text(job.boundary.footer, style = Typography.footnote, color = Palette.inkSecondary)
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
    if (isMemoryFull) Text(job.boundary.footer, style = Typography.footnote, color = Palette.inkSecondary)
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
                    onClick = { actions.askAt(job.question, job.answerer) },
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
