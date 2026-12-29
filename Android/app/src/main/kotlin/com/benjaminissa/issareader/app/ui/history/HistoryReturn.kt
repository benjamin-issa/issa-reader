package com.benjaminissa.issareader.app.ui.history

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalAccessibilityManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.model.BookHistory
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.app.ui.local.LocalToast
import com.benjaminissa.issareader.app.ui.reader.ReaderSheet
import com.benjaminissa.issareader.app.ui.settings.HistorySettingsScreen
import com.benjaminissa.issareader.core.sync.HistoryEvent
import com.benjaminissa.issareader.core.sync.HistorySessions
import com.benjaminissa.issareader.core.sync.HistoryWords
import com.benjaminissa.issareader.ui.EInk
import com.benjaminissa.issareader.ui.Metrics
import com.benjaminissa.issareader.ui.Palette
import com.benjaminissa.issareader.ui.Symbols
import com.benjaminissa.issareader.ui.Typography
import kotlinx.coroutines.delay

/** The history as a sheet, over the reader or the player, and the page that says what is kept behind its last line. */
@Composable
internal fun HistorySheet(bookUuid: String, history: BookHistory, settings: PlaybackSettings, onDismiss: () -> Unit) {
    var choosing by remember { mutableStateOf(false) }
    ReaderSheet(onDismiss = onDismiss) { dismiss ->
        BackHandler(enabled = choosing) { choosing = false }
        if (choosing) {
            HistorySettingsScreen(settings, history, onBack = { choosing = false }, largeTitle = false)
        } else {
            HistoryView(
                bookUuid, history,
                onGoBack = { place ->
                    // The app's to finish: the sheet is on its way out.
                    history.goBackSoon(bookUuid, place)
                    dismiss()
                },
                onSettings = { choosing = true },
            )
        }
    }
}

/** What there is to say of a way back just taken, or not found; null when nothing is. Said for as long as it takes to read. */
@Composable
private fun rememberReturn(bookUuid: String, history: BookHistory): ReturnWords? {
    val returned = history.returned?.takeIf { it.bookUuid == bookUuid }
    if (returned == null && history.couldNotReturn != bookUuid) return null
    val accessibility = LocalAccessibilityManager.current
    LaunchedEffect(returned) {
        delay(accessibility?.calculateRecommendedTimeoutMillis(TOAST_MILLIS, containsIcons = false, containsText = true, containsControls = true) ?: TOAST_MILLIS)
        if (history.returned === returned) history.dismissReturned()
    }
    if (returned == null) {
        val words = if (history.mayBeInThePages(bookUuid)) IN_THE_PAGES else NOT_FOUND
        return ReturnWords(words, "OK", words, history::dismissReturned)
    }
    val words = "Back at ${HistoryWords.place(returned.to)}"
    return ReturnWords(words, "Undo", "$words. Undo available.", history::undoSoon)
}

private class ReturnWords(val message: String, val action: String, val spoken: String, val onAction: () -> Unit)

/** "Back at Ch. 11 · 4:12", with Undo, over the page. */
@Composable
internal fun HistoryReturnToast(bookUuid: String, history: BookHistory, modifier: Modifier = Modifier) {
    val words = rememberReturn(bookUuid, history) ?: return
    LocalToast(words.message, words.action, words.spoken, words.onAction, modifier.semantics { liveRegion = LiveRegionMode.Polite })
}

/**
 * The morning after: the player's way back to where the sleep timer was set.
 * And once one is taken, from here or from the history, its Undo in the same
 * place and of the same size, so that nothing under the finger moves.
 */
@Composable
internal fun SleepTimerReturn(bookUuid: String, history: BookHistory, modifier: Modifier = Modifier) {
    val words = rememberReturn(bookUuid, history)
    if (words != null) {
        PlayerPill(modifier, end = Metrics.spacing4) {
            Text(
                words.message,
                style = Typography.callout,
                color = Palette.ink,
                modifier = Modifier.weight(1f).semantics {
                    contentDescription = words.spoken
                    liveRegion = LiveRegionMode.Polite
                },
            )
            TextButton(onClick = words.onAction, modifier = Modifier.testTag("toast.action")) {
                Text(words.action, style = Typography.callout.copy(fontWeight = FontWeight.SemiBold), color = Palette.accentText)
            }
        }
        return
    }
    val set by produceState<HistoryEvent?>(null, bookUuid, history.revision) {
        value = HistorySessions.sleepTimerPlace(history.events(bookUuid), history.now())
    }
    val event = set ?: return
    val context = LocalContext.current
    PlayerPill(modifier.testTag("player.backToTimer"), onClick = { history.goBackSoon(bookUuid, event.place) }) {
        Icon(painterResource(Symbols.arrowUturnBackward), contentDescription = null, tint = Palette.accentText, modifier = Modifier.size(20.dp))
        Text(
            "Back to where you set the timer",
            style = Typography.callout.copy(fontWeight = FontWeight.SemiBold),
            color = Palette.ink,
            modifier = Modifier.weight(1f),
        )
        Text(HistoryTime(context, history.now()).clock(event.at), style = Typography.footnote, color = Palette.inkCaption)
    }
}

@Composable
private fun PlayerPill(modifier: Modifier, onClick: (() -> Unit)? = null, end: Dp = Metrics.spacing16, content: @Composable RowScope.() -> Unit) {
    Row(
        modifier
            .fillMaxWidth()
            .clip(CircleShape)
            .background(Palette.surface)
            .border(if (Palette.isEInk) EInk.outline else 1.dp, Palette.outline, CircleShape)
            .then(if (onClick != null) Modifier.clickable(role = Role.Button, onClick = onClick) else Modifier)
            .heightIn(min = PILL_HEIGHT)
            .padding(start = Metrics.spacing16, end = end),
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        verticalAlignment = Alignment.CenterVertically,
        content = content,
    )
}

private val PILL_HEIGHT = 50.dp

/** Material's longest for a snackbar with something to press on it. */
private const val TOAST_MILLIS = 10_000L

private const val NOT_FOUND = "That place isn’t in this book any more."

/** Listening, and the place was one read. */
private const val IN_THE_PAGES = "Open the book to go back to that place."
