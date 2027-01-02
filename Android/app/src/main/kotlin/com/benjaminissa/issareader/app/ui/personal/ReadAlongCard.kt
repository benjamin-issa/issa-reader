package com.benjaminissa.issareader.app.ui.personal

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import com.benjaminissa.issareader.app.model.AppModel
import com.benjaminissa.issareader.app.model.makeReadAlong
import com.benjaminissa.issareader.app.model.stopReadAlong
import com.benjaminissa.issareader.app.ui.book.FitsOrStacks
import com.benjaminissa.issareader.app.ui.shell.appModel
import com.benjaminissa.issareader.core.model.AlignmentGrade
import com.benjaminissa.issareader.core.model.AlignmentSummary
import com.benjaminissa.issareader.core.model.Book
import com.benjaminissa.issareader.core.model.ReadAlongRequest
import com.benjaminissa.issareader.core.model.ReadAlongState
import com.benjaminissa.issareader.ui.DialogTextButton
import com.benjaminissa.issareader.ui.EInk
import com.benjaminissa.issareader.ui.Metrics
import com.benjaminissa.issareader.ui.Palette
import com.benjaminissa.issareader.ui.PaperAlertDialog
import com.benjaminissa.issareader.ui.PaperMenu
import com.benjaminissa.issareader.ui.ProgressBar
import com.benjaminissa.issareader.ui.Symbols
import com.benjaminissa.issareader.ui.SystemText
import com.benjaminissa.issareader.ui.Typography
import com.benjaminissa.issareader.ui.grade
import java.time.LocalDate
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import kotlin.time.Duration.Companion.seconds
import kotlin.time.TimeSource
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

// Having a read-along made, and how good it is. `ReadAlongCard.swift`.

/** A read-along's grade: its letter, on Storyteller's own colour for it. An outlined letter on a panel. */
@Composable
internal fun GradeMark(grade: AlignmentGrade, modifier: Modifier = Modifier, size: Dp = 32.dp) {
    val tone = Palette.grade(grade.letter)
    // A letter in a circle of a set size does not grow with the text.
    val fontScale = LocalDensity.current.fontScale
    Box(
        modifier
            .size(size)
            .background(tone?.fill ?: Palette.surfaceRaised, CircleShape)
            .border(if (Palette.isEInk) EInk.outline else if (size > 40.dp) 1.5.dp else 1.dp, tone?.line ?: Palette.borderStrong, CircleShape)
            .clearAndSetSemantics {},
        contentAlignment = Alignment.Center,
    ) {
        Text(grade.letter, style = Typography.serif(size.value * 0.56f / fontScale, FontWeight.Medium), color = tone?.ink ?: Palette.ink)
    }
}

/** With nothing to say of it and nothing to offer there is no section. */
internal fun showsReadAlong(state: ReadAlongState, canMake: Boolean, isWorking: Boolean): Boolean = when {
    isWorking -> true
    state.isMade -> state.summary != null || (canMake && state.canBeMade)
    else -> canMake && (state.canBeMade || state.isUnfinished)
}

/**
 * Where a book stands with having a read-along, and the way to have one made.
 * Only what the account may do is offered.
 */
@Composable
internal fun ReadAlongSection(book: Book, modifier: Modifier) {
    val app = appModel
    val state = ReadAlongState.of(book)
    val canMake = allowed().readAlongs
    // The server was asked and has not said anything of it yet. It can take most
    // of a minute to line a book up.
    var isExpected by rememberSaveable(book.uuid) { mutableStateOf(false) }
    var isAsking by remember { mutableStateOf(false) }
    var problem by remember { mutableStateOf<String?>(null) }
    var showsQuality by rememberSaveable { mutableStateOf(false) }
    var asksHow by rememberSaveable { mutableStateOf(false) }
    val work = state.work ?: if (isExpected) ReadAlongState.Work.Waiting else null
    LaunchedEffect(state.work != null) { if (state.work != null) isExpected = false }
    // Asked how it is getting on, while this page is open and something is being made.
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    LaunchedEffect(book.uuid, work != null) {
        if (work == null) return@LaunchedEffect
        lifecycle.repeatOnLifecycle(Lifecycle.State.RESUMED) {
            val asked = TimeSource.Monotonic.markNow()
            while (true) {
                delay(4.seconds)
                app.refresh(book)
                if (asked.elapsedNow() > 60.seconds) isExpected = false
            }
        }
    }
    fun tell(change: suspend (AppModel) -> String?, answered: (isDone: Boolean) -> Unit) {
        isAsking = true
        app.scope.launch {
            problem = change(app)
            answered(problem == null)
            isAsking = false
        }
    }
    fun ask(request: ReadAlongRequest) {
        // Said before asking: a short job can have come and gone by the answer,
        // and would then be waited for again.
        isExpected = true
        tell({ it.makeReadAlong(request, book) }) { isDone -> if (!isDone) isExpected = false }
    }
    if (showsReadAlong(state, canMake, work != null)) {
        Column(modifier.testTag("bookDetail.readAlong"), verticalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
            SectionHeading("Read-along")
            Column(Modifier.card()) {
                if (state.isMade && (state.summary != null || canMake)) {
                    MadeRow(state, canMakeAgain = canMake && state.canBeMade && work == null, isAsking, { showsQuality = true }) { asksHow = true }
                    if (work != null) Hairline()
                }
                if (work != null) {
                    WorkingRow(work, isAnother = state.isMade, canStop = canMake, isAsking) { tell({ it.stopReadAlong(book) }) { isDone -> if (isDone) isExpected = false } }
                } else if (!state.isMade) {
                    UnmadeRow(state.isUnfinished, isAsking) { ask(ReadAlongRequest.MAKE) }
                }
            }
        }
    }
    if (showsQuality) PersonalSheet({ showsQuality = false }, wholeHeight = false) { ReadAlongQuality(book) }
    if (asksHow) HowAgain({ asksHow = false }, ::ask)
    Tells(problem) { problem = null }
}

@Composable
private fun UnmadeRow(isUnfinished: Boolean, isAsking: Boolean, make: () -> Unit) {
    if (isUnfinished) {
        Line("Not finished", "Your server stopped before the read-along was done.") { ActionPill("Try again", isAsking, onClick = make) }
    } else {
        Column(Modifier.fillMaxWidth().padding(Metrics.spacing12), verticalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
            CardWords("Not made yet", "Your server can match the audiobook to the text, so you can read and listen together.")
            ActionPill("Create read-along", isAsking, Symbols.waveform, make)
        }
    }
}

@Composable
private fun WorkingRow(work: ReadAlongState.Work, isAnother: Boolean, canStop: Boolean, isAsking: Boolean, stop: () -> Unit) {
    val title = when (work) {
        ReadAlongState.Work.Waiting -> "Waiting for your server"
        ReadAlongState.Work.Paused -> "Paused"
        is ReadAlongState.Work.Making -> if (isAnother) "Making a new one" else "Making the read-along"
    }
    Column {
        Line(title, ReadAlongState.line(work)) {
            if (canStop) ActionPill(if (work is ReadAlongState.Work.Making) "Stop" else "Cancel", isAsking, onClick = stop)
        }
        if (work is ReadAlongState.Work.Making) {
            ProgressBar(
                work.progress ?: 0.0,
                Modifier.fillMaxWidth().padding(start = Metrics.spacing12, end = Metrics.spacing12, bottom = Metrics.spacing12).clearAndSetSemantics {},
                track = Palette.surfaceRaised,
            )
        }
    }
}

@Composable
private fun MadeRow(state: ReadAlongState, canMakeAgain: Boolean, isAsking: Boolean, showQuality: () -> Unit, makeAgain: () -> Unit) {
    val summary = state.summary
    val grade = summary?.grade
    if (grade == null) {
        Line("Ready", "You can read and listen together.") { if (canMakeAgain) ActionPill("Make again…", isAsking, onClick = makeAgain) }
        return
    }
    Row(verticalAlignment = Alignment.CenterVertically) {
        Row(
            Modifier
                .weight(1f)
                .heightIn(min = 56.dp)
                .clickable(role = Role.Button, onClickLabel = "Shows how well it matches", onClick = showQuality)
                .testTag("bookDetail.grade")
                .semantics { contentDescription = "Grade ${grade.letter}" }
                .padding(Metrics.spacing12),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(Metrics.spacing12),
        ) {
            GradeMark(grade)
            CardWords(grade.title, summary.coverage, Modifier.weight(1f))
            if (!canMakeAgain) {
                Icon(painterResource(Symbols.chevronForward), contentDescription = null, tint = Palette.symbolQuaternary, modifier = Modifier.size(16.dp))
            }
        }
        if (canMakeAgain) {
            var isOpen by remember { mutableStateOf(false) }
            Box {
                IconButton({ isOpen = true }, Modifier.testTag("readAlong.options"), enabled = !isAsking) {
                    Icon(painterResource(Symbols.ellipsis), contentDescription = "Read-along options", tint = Palette.accentText)
                }
                PaperMenu(isOpen, { isOpen = false }) {
                    OptionRow("Read-along quality", Symbols.infoCircle) {
                        isOpen = false
                        showQuality()
                    }
                    OptionRow("Make it again…", Symbols.arrowClockwise) {
                        isOpen = false
                        makeAgain()
                    }
                }
            }
        }
    }
}

/** How to make it again. Three answers, so each is on a line of its own. */
@Composable
private fun HowAgain(onDismiss: () -> Unit, ask: (ReadAlongRequest) -> Unit) {
    val answer = @Composable { title: String, request: ReadAlongRequest? ->
        DialogTextButton({
            onDismiss()
            request?.let(ask)
        }, Modifier.testTag("readAlong.$title")) {
            Text(
                title, style = SystemText.body.copy(fontWeight = if (request == ReadAlongRequest.MATCH_AGAIN) FontWeight.SemiBold else FontWeight.Normal),
                color = Palette.accentText,
            )
        }
    }
    PaperAlertDialog(
        onDismissRequest = onDismiss,
        confirmButton = {
            Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(if (Palette.isEInk) Metrics.spacing8 else 0.dp)) {
                answer("Match again", ReadAlongRequest.MATCH_AGAIN)
                answer("Start over", ReadAlongRequest.START_OVER)
                answer("Cancel", null)
            }
        },
        title = { Text("Make the read-along again?", style = SystemText.headline, color = Palette.ink) },
        text = {
            Text(
                "You can keep using this one until the new one is ready. Matching again is quicker. Starting over listens to the whole audiobook first.",
                style = SystemText.subheadline, color = Palette.inkSecondary,
            )
        },
    )
}

@Composable
private fun CardWords(title: String, detail: String?, modifier: Modifier = Modifier) {
    Column(modifier, verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Text(title, style = Typography.body, color = Palette.ink)
        if (detail != null) Text(detail, style = Typography.footnote.copy(fontFeatureSettings = "tnum"), color = Palette.inkSecondary)
    }
}

/** Words with a button beside them, or under them where the text is too large for both. */
@Composable
private fun Line(title: String, detail: String?, button: @Composable () -> Unit) {
    val isLarge = LocalDensity.current.fontScale >= 1.5f
    val padding = Modifier.fillMaxWidth().padding(Metrics.spacing12)
    if (isLarge) {
        Column(padding, verticalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
            CardWords(title, detail)
            button()
        }
    } else {
        Row(padding, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Metrics.spacing12)) {
            CardWords(title, detail, Modifier.weight(1f))
            button()
        }
    }
}

@Composable
private fun ActionPill(title: String, isAsking: Boolean, symbol: Int? = null, onClick: () -> Unit) {
    Pill(title, onClick, Modifier.testTag("readAlong.$title"), symbol, enabled = !isAsking)
}

@Composable
private fun Hairline() {
    HorizontalDivider(
        Modifier.padding(horizontal = if (Palette.isEInk) 0.dp else Metrics.spacing12), thickness = if (Palette.isEInk) EInk.divider else 0.5.dp,
        color = Palette.borderStrong,
    )
}

/** What a read-along's grade is made of. */
@Composable
internal fun ReadAlongQuality(book: Book) {
    val summary = ReadAlongState.of(book).summary
    Column(
        Modifier
            .fillMaxWidth()
            .testTag("screen.readAlongQuality")
            .verticalScroll(rememberScrollState())
            .padding(start = Metrics.screenMargin, end = Metrics.screenMargin, bottom = Metrics.spacing24),
        verticalArrangement = Arrangement.spacedBy(Metrics.spacing16),
    ) {
        SectionHeading("Read-along quality")
        val grade = summary?.grade
        if (grade != null) {
            Row(
                Modifier.clearAndSetSemantics { contentDescription = "Grade ${grade.letter}, ${grade.title}. ${grade.meaning}" },
                horizontalArrangement = Arrangement.spacedBy(Metrics.spacing16),
            ) {
                GradeMark(grade, size = 64.dp)
                Column(verticalArrangement = Arrangement.spacedBy(Metrics.spacing4)) {
                    Text(grade.title, style = Typography.title, color = Palette.ink)
                    Text(grade.meaning, style = Typography.callout, color = Palette.inkSecondary)
                }
            }
            val shares = listOf("Sentences matched" to summary.sentenceCoverage, "Audio matched" to summary.audioCoverage)
                .mapNotNull { (title, share) -> share?.let { AlignmentSummary.percent(it) }?.let { Triple(title, it, share) } }
            if (shares.isNotEmpty()) {
                Column(Modifier.card()) {
                    shares.forEachIndexed { index, (title, words, share) ->
                        if (index > 0) Hairline()
                        Column(
                            Modifier.semantics(mergeDescendants = true) {}.padding(Metrics.spacing12),
                            verticalArrangement = Arrangement.spacedBy(Metrics.spacing8),
                        ) {
                            Fact(title, words, strong = true)
                            ProgressBar(
                                share / 100, Modifier.fillMaxWidth().clearAndSetSemantics {}, thickness = 4.dp, track = Palette.surfaceRaised,
                                fill = Palette.grade(grade.letter)?.ink ?: Palette.tangerine,
                            )
                        }
                    }
                }
            }
        }
        val facts = listOfNotNull(
            book.alignedAt?.value?.let { "Made" to madeOn(it) },
            book.alignedByStorytellerVersion?.takeIf { it.isNotEmpty() }?.let { "Made by" to "Storyteller $it" },
        )
        if (facts.isNotEmpty()) {
            Column(Modifier.card()) {
                facts.forEachIndexed { index, (title, value) ->
                    if (index > 0) Hairline()
                    Box(Modifier.semantics(mergeDescendants = true) {}.padding(Metrics.spacing12)) { Fact(title, value) }
                }
            }
        }
    }
}

private fun madeOn(date: java.time.Instant): String =
    LocalDate.ofInstant(date, ZoneId.systemDefault()).format(DateTimeFormatter.ofLocalizedDate(FormatStyle.LONG))

@Composable
private fun Fact(title: String, value: String, strong: Boolean = false) {
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(Metrics.spacing16)) {
        Text(title, style = if (strong) Typography.body else Typography.callout, color = if (strong) Palette.ink else Palette.inkSecondary, modifier = Modifier.weight(1f))
        Text(
            value, style = if (strong) Typography.body.copy(fontWeight = FontWeight.SemiBold, fontFeatureSettings = "tnum") else Typography.callout,
            color = Palette.ink, textAlign = TextAlign.End, modifier = Modifier.widthIn(max = 220.dp),
        )
    }
}
