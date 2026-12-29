package com.benjaminissa.issareader.app.ui.history

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.local.LocalDevice
import com.benjaminissa.issareader.app.model.BookHistory
import com.benjaminissa.issareader.app.ui.reader.SheetLargeTitle
import com.benjaminissa.issareader.core.sync.HistoryEvent
import com.benjaminissa.issareader.core.sync.HistoryMoment
import com.benjaminissa.issareader.core.sync.HistoryPlace
import com.benjaminissa.issareader.core.sync.HistorySession
import com.benjaminissa.issareader.core.sync.HistorySessions
import com.benjaminissa.issareader.core.sync.HistorySource
import com.benjaminissa.issareader.core.sync.HistoryWords
import com.benjaminissa.issareader.ui.EInk
import com.benjaminissa.issareader.ui.Metrics
import com.benjaminissa.issareader.ui.Palette
import com.benjaminissa.issareader.ui.Symbols
import com.benjaminissa.issareader.ui.Typography
import kotlinx.coroutines.delay

/**
 * Sync history: whether this book's place has reached the server, and where the
 * reader has been in it, newest first. A tap on a place goes back to it.
 *
 * @param onGoBack the place tapped. The sheet closes and the book moves.
 * @param onSettings what "Choose what's kept" opens.
 */
@Composable
internal fun HistoryView(
    bookUuid: String,
    history: BookHistory,
    onGoBack: (HistoryPlace) -> Unit,
    onSettings: () -> Unit,
) {
    val sessions by produceState<List<HistorySession>?>(null, bookUuid, history.revision) {
        value = HistorySessions.of(history.events(bookUuid))
    }
    var standing by remember(bookUuid) { mutableStateOf<BookHistory.Standing?>(null) }
    LaunchedEffect(bookUuid) {
        while (true) {
            var now = history.standing(bookUuid)
            // A place saved a moment ago is on its way, and there before it can
            // be read that it is not.
            if (now is BookHistory.Standing.Waiting && history.isOnline) {
                delay(SENDING_MILLIS)
                now = history.standing(bookUuid)
            }
            standing = now
            delay(CHECK_MILLIS)
        }
    }
    val known = sessions
    Column(Modifier.fillMaxWidth()) {
        SheetLargeTitle("Sync history", Modifier.semantics { heading() })
        if (known != null && standing != null) HistoryList(known, checkNotNull(standing), history.now(), onGoBack, onSettings)
    }
}

/** The page itself, given what is in it. */
@Composable
internal fun HistoryList(
    sessions: List<HistorySession>,
    standing: BookHistory.Standing,
    now: Double,
    onGoBack: (HistoryPlace) -> Unit,
    onSettings: () -> Unit,
) {
    val context = LocalContext.current
    val time = remember(context, now) { HistoryTime(context, now) }
    val days = remember(sessions, time) { sessions.groupBy { time.date(it.start) }.toList() }
    // The newest is open when the page comes up: what the reader is after is
    // most often in it.
    var open by rememberSaveable { mutableStateOf(sessions.firstOrNull()?.let { setOf(it.id) } ?: emptySet()) }
    LazyColumn(
        Modifier.fillMaxWidth().testTag("history.list"),
        contentPadding = PaddingValues(start = Metrics.screenMargin, end = Metrics.screenMargin, bottom = Metrics.spacing32),
        verticalArrangement = Arrangement.spacedBy(Metrics.spacing12),
    ) {
        if (standing !is BookHistory.Standing.NoServer) item(key = "standing") { StandingCard(standing, time) }
        item(key = "hint") {
            Text(
                if (sessions.isEmpty()) "Nothing here yet. Places are kept as you read and listen." else "Tap a place to go back to it. You can undo.",
                style = Typography.subhead,
                color = Palette.inkSecondary,
                modifier = Modifier.padding(horizontal = Metrics.spacing16, vertical = Metrics.spacing4),
            )
        }
        items(days, key = { it.first.toString() }) { (_, ofDay) ->
            Column(verticalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
                Text(
                    time.day(ofDay.first().start).uppercase(),
                    style = Typography.overline,
                    color = Palette.inkCaption,
                    modifier = Modifier.padding(horizontal = Metrics.spacing16).semantics { heading() },
                )
                Column(Modifier.card()) {
                    for ((index, session) in ofDay.withIndex()) {
                        if (index > 0) HorizontalDivider(Modifier.padding(start = TextStart), color = Palette.border)
                        SessionRow(
                            session, time,
                            waits = standing.isWaitingFor(session, newest = sessions.first()),
                            isOpen = session.id in open,
                            onToggle = { open = if (session.id in open) open - session.id else open + session.id },
                            onGoBack = onGoBack,
                        )
                    }
                }
            }
        }
        item(key = "kept") {
            Column(Modifier.padding(horizontal = Metrics.spacing16)) {
                Text("Kept on this ${LocalDevice.noun} for 30 days.", style = Typography.footnote, color = Palette.inkCaption)
                Text(
                    "Choose what’s kept",
                    style = Typography.footnote.copy(fontWeight = FontWeight.SemiBold),
                    color = Palette.accentText,
                    modifier = Modifier
                        .clickable(role = Role.Button, onClick = onSettings)
                        .heightIn(min = EInk.target)
                        .padding(vertical = Metrics.spacing12)
                        .testTag("history.settings"),
                )
            }
        }
    }
}

/** A white card, or on E Ink an outlined one. */
@Composable
private fun Modifier.card(): Modifier {
    val shape = RoundedCornerShape(Metrics.radiusLarge)
    return fillMaxWidth()
        .clip(shape)
        .background(Palette.surface)
        .then(if (Palette.isEInk) Modifier.border(EInk.outline, Palette.ink, shape) else Modifier)
}

/** Which sessions hold a place the server has not had yet: those since the one it has, or with none known the newest. */
private fun BookHistory.Standing.isWaitingFor(session: HistorySession, newest: HistorySession): Boolean {
    if (this !is BookHistory.Standing.Waiting) return false
    if (session.kind == HistorySession.Kind.SERVER || session.kind == HistorySession.Kind.KEPT) return false
    val since = since ?: return session === newest
    return session.end > since
}

@Composable
private fun StandingCard(standing: BookHistory.Standing, time: HistoryTime) {
    val waits = standing is BookHistory.Standing.Waiting
    val ink = if (waits) Palette.bandWarningInk else Palette.ink
    Row(
        Modifier
            .card()
            .then(if (waits) Modifier.background(Palette.bandWarning) else Modifier)
            .semantics(mergeDescendants = true) {}
            .padding(horizontal = Metrics.spacing16, vertical = Metrics.spacing12)
            .testTag("history.standing"),
        horizontalArrangement = Arrangement.spacedBy(Metrics.spacing12),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (waits) {
            Box(Modifier.size(Badge), contentAlignment = Alignment.Center) {
                Icon(painterResource(Symbols.icloudAndArrowUp), contentDescription = null, tint = ink, modifier = Modifier.size(26.dp))
            }
        } else {
            BadgeIcon(Symbols.checkmark, ground = Palette.foundBadge, tint = Palette.foundMark)
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(
                if (waits) "Not on your server yet" else "Up to date with your server",
                style = Typography.body.copy(fontWeight = if (waits) FontWeight.SemiBold else FontWeight.Medium),
                color = ink,
            )
            Text(
                when (standing) {
                    is BookHistory.Standing.UpToDate ->
                        standing.at?.let { "Last saved there ${time.lastSaved(it)}" } ?: "No place saved there yet"
                    else -> "Your place is safe on this ${LocalDevice.noun}. It will be sent when your server can be reached."
                },
                style = Typography.footnote,
                color = if (waits) ink else Palette.inkCaption,
            )
        }
    }
}

@Composable
private fun BadgeIcon(icon: Int, ground: Color, tint: Color) {
    Box(
        Modifier
            .size(Badge)
            .background(ground, CircleShape)
            .then(if (Palette.isEInk) Modifier.border(1.dp, Palette.ink, CircleShape) else Modifier),
        contentAlignment = Alignment.Center,
    ) {
        Icon(painterResource(icon), contentDescription = null, tint = tint, modifier = Modifier.size(19.dp))
    }
}

private fun icon(session: HistorySession): Int = when (session.kind) {
    HistorySession.Kind.SERVER -> if (session.source == HistorySource.WATCH) Symbols.applewatch else Symbols.cloud
    HistorySession.Kind.KEPT -> Symbols.checkmarkShield
    HistorySession.Kind.WENT_BACK -> Symbols.arrowUturnBackward
    HistorySession.Kind.READ, HistorySession.Kind.READ_ALONG -> Symbols.book
    HistorySession.Kind.LISTENED -> when (session.source) {
        HistorySource.CAR -> Symbols.car
        HistorySource.WATCH -> Symbols.applewatch
        HistorySource.DEVICE, HistorySource.OTHER -> if (LocalDevice.noun == "tablet") Symbols.ipad else Symbols.iphone
    }
}

@Composable
private fun SessionRow(
    session: HistorySession,
    time: HistoryTime,
    waits: Boolean,
    isOpen: Boolean,
    onToggle: () -> Unit,
    onGoBack: (HistoryPlace) -> Unit,
) {
    val title = HistoryWords.title(session, device = "this ${LocalDevice.noun}", car = "Android Auto")
    val span = HistoryWords.span(session)
    val times = listOfNotNull(time.range(session.start, session.end), HistoryWords.aside(session)).joinToString(" · ")
    val stacks = placesGoUnder()
    val turn by animateFloatAsState(if (isOpen) 180f else 0f, label = "session")
    Row(
        Modifier
            .fillMaxWidth()
            .clickable(role = Role.Button, onClick = onToggle)
            .testTag("history.session")
            .clearAndSetSemantics {
                contentDescription = listOfNotNull(
                    title, times, if (session.usedSleepTimer) "Sleep timer used" else null, if (waits) "Waiting to send" else null, span.ifEmpty { null },
                ).joinToString(", ")
                stateDescription = if (isOpen) "Expanded" else "Collapsed"
                role = Role.Button
                onClick { onToggle(); true }
            }
            .heightIn(min = 66.dp)
            .padding(horizontal = Metrics.spacing16, vertical = Metrics.spacing12),
        horizontalArrangement = Arrangement.spacedBy(Metrics.spacing12),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        BadgeIcon(icon(session), ground = Palette.neutralTint, tint = Palette.inkSecondary)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Text(title, style = Typography.body.copy(fontWeight = FontWeight.Medium), color = Palette.ink)
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(times, style = Typography.footnote, color = Palette.inkCaption, modifier = Modifier.weight(1f, fill = false))
                if (session.usedSleepTimer) {
                    Icon(painterResource(Symbols.moonFill), contentDescription = null, tint = Palette.accentText, modifier = Modifier.size(13.dp))
                }
            }
            if (waits) Text("Waiting to send", style = Typography.footnote.copy(fontWeight = FontWeight.SemiBold), color = Palette.bandWarningInk)
            if (stacks && span.isNotEmpty()) Text(span, style = Typography.footnote, color = Palette.inkSecondary)
        }
        if (!stacks && span.isNotEmpty()) Text(span, style = Typography.footnote, color = Palette.inkSecondary, maxLines = 1)
        Icon(
            painterResource(Symbols.chevronDown), contentDescription = null, tint = Palette.inkCaption,
            modifier = Modifier.size(18.dp).rotate(turn),
        )
    }
    // Drawn whole on E Ink, which would show every step of it.
    if (Palette.isEInk) {
        if (isOpen) Moments(session, time, onGoBack)
    } else {
        AnimatedVisibility(isOpen) { Moments(session, time, onGoBack) }
    }
}

@Composable
private fun Moments(session: HistorySession, time: HistoryTime, onGoBack: (HistoryPlace) -> Unit) {
    Column(Modifier.padding(bottom = Metrics.spacing8)) {
        for (moment in session.moments) MomentRow(moment, time) { onGoBack(moment.place) }
    }
}

@Composable
private fun MomentRow(moment: HistoryMoment, time: HistoryTime, onTap: () -> Unit) {
    val title = HistoryWords.title(moment)
    val place = HistoryWords.place(moment.place)
    val clock = time.clock(moment.at)
    val isTimer = moment.event.kind == HistoryEvent.Kind.SLEEP_SET
    val spoken = "$place, $clock"
    val stacks = placesGoUnder()
    Row(
        Modifier
            .fillMaxWidth()
            .then(if (isTimer) Modifier.background(Palette.accentTint) else Modifier)
            .clickable(role = Role.Button, onClick = onTap)
            .testTag("history.moment")
            .clearAndSetSemantics {
                contentDescription = if (title.isEmpty()) spoken else "$title. $spoken"
                role = Role.Button
                onClick("Go back to this place") { onTap(); true }
            }
            .heightIn(min = if (moment.isQuiet) EInk.target else 50.dp)
            .padding(horizontal = Metrics.spacing16, vertical = Metrics.spacing4),
        horizontalArrangement = Arrangement.spacedBy(Metrics.spacing12),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(Modifier.width(Badge), contentAlignment = Alignment.Center) { MomentIcon(moment, tint = if (isTimer) Palette.accentDeep else Palette.inkCaption) }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
            if (title.isNotEmpty()) Text(title, style = Typography.callout, color = if (isTimer) Palette.accentDeep else Palette.ink)
            Text(clock, style = Typography.footnote, color = if (isTimer) Palette.accentDeep else Palette.inkCaption)
            if (stacks) PlaceText(place)
        }
        // A chapter with a name and no number goes on to a second line sooner
        // than it squeezes the words beside it.
        if (!stacks) PlaceText(place, Modifier.widthIn(max = 150.dp), TextAlign.End)
    }
}

@Composable
private fun PlaceText(place: String, modifier: Modifier = Modifier, align: TextAlign? = null) {
    Text(
        place,
        modifier,
        style = Typography.callout.copy(fontWeight = FontWeight.SemiBold),
        color = Palette.accentText,
        textAlign = align,
        maxLines = 2,
        overflow = TextOverflow.Ellipsis,
    )
}

/** With large type on a phone there is no room for a place beside the words: it goes under them. */
@Composable
@ReadOnlyComposable
private fun placesGoUnder(): Boolean =
    LocalConfiguration.current.let { it.screenWidthDp / it.fontScale < LEAST_WIDTH_FOR_TWO_COLUMNS }

@Composable
private fun MomentIcon(moment: HistoryMoment, tint: Color) {
    // Google's set has the one arrow for a skip, which a skip ahead turns round.
    val isAhead = moment.event.kind == HistoryEvent.Kind.BEFORE_SKIP && (moment.event.seconds ?: 0.0) > 0
    val icon = when (moment.event.kind) {
        HistoryEvent.Kind.TICK -> {
            Spacer(Modifier.size(5.dp).background(tint, CircleShape))
            return
        }
        HistoryEvent.Kind.STARTED -> Symbols.playFill
        HistoryEvent.Kind.PAUSED -> Symbols.pauseFill
        HistoryEvent.Kind.OPENED -> Symbols.book
        HistoryEvent.Kind.CLOSED -> Symbols.stopCircle
        HistoryEvent.Kind.BEFORE_SKIP -> Symbols.gobackward
        HistoryEvent.Kind.BEFORE_MOVE -> Symbols.listBullet
        HistoryEvent.Kind.SLEEP_SET -> Symbols.moonFill
        HistoryEvent.Kind.SLEEP_ENDED -> Symbols.moon
        HistoryEvent.Kind.SERVER_PLACE, HistoryEvent.Kind.SERVER_OLDER -> Symbols.cloud
        HistoryEvent.Kind.PLACE_BEFORE, HistoryEvent.Kind.WENT_BACK -> Symbols.arrowUturnBackward
        HistoryEvent.Kind.KEPT_PLACE -> Symbols.checkmarkShield
    }
    Icon(painterResource(icon), contentDescription = null, tint = tint, modifier = Modifier.size(17.dp).scale(if (isAhead) -1f else 1f, 1f))
}

/** The round badge at a session's start, and the column a moment's icon stands in the middle of. */
private val Badge = 34.dp

/** Where a session's words begin, and the rule above it. */
private val TextStart = 62.dp

/** In dp at the ordinary type size: a 320 dp phone has room, and a 402 dp one at one and a half times has not. */
private const val LEAST_WIDTH_FOR_TWO_COLUMNS = 300f

/** How long a place on its way to the server is given before the page says it is not there. */
private const val SENDING_MILLIS = 1_200L

/** How often the page looks again. */
private const val CHECK_MILLIS = 2_000L
