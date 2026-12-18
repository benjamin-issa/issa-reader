package com.benjaminissa.issareader.app.ui.ask

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.progressSemantics
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.ask.AskDevice
import com.benjaminissa.issareader.app.ask.SearchModelCopy
import com.benjaminissa.issareader.app.ask.SearchModelRow
import com.benjaminissa.issareader.app.ui.settings.dialogButtonColor
import com.benjaminissa.issareader.ask.android.EmbeddingModelState
import com.benjaminissa.issareader.ui.DialogTextButton
import com.benjaminissa.issareader.ui.Metrics
import com.benjaminissa.issareader.ui.Palette
import com.benjaminissa.issareader.ui.PaperAlertDialog
import com.benjaminissa.issareader.ui.ProgressBar
import com.benjaminissa.issareader.ui.Symbols
import com.benjaminissa.issareader.ui.SystemText
import com.benjaminissa.issareader.ui.WaitingIndicator
import com.benjaminissa.issareader.ui.einkOutline

/**
 * What the search model's controls do when they are tapped.
 *
 * @param needsMobileDataConsent asked at the tap: whether the download would
 *   go over a metered network, which is the reader's to agree to first.
 */
class SearchModelActions(
    val needsMobileDataConsent: () -> Boolean = { false },
    val download: () -> Unit = {},
    val cancel: () -> Unit = {},
    val remove: () -> Unit = {},
)

/**
 * The download and the removal, each behind the question it needs: on a
 * metered network the download asks first — "Try again" as well as
 * "Download" — and removing asks first always, since it is 164 MB to fetch
 * again. Remembered by the screen that draws [dialogs].
 */
internal class SearchModelFlow(
    private val currentActions: () -> SearchModelActions,
    removal: MutableState<Boolean> = mutableStateOf(false),
    mobileData: MutableState<Boolean> = mutableStateOf(false),
) {
    /** The screen's actions as it last drew them: a screen builds them anew each time. */
    private val actions: SearchModelActions get() = currentActions()

    var confirmingRemoval by removal
    var confirmingMobileData by mobileData

    /** "Download" and "Try again": the same download. */
    fun startDownload() {
        if (actions.needsMobileDataConsent()) confirmingMobileData = true else actions.download()
    }

    fun cancel() = actions.cancel()

    fun askToRemove() {
        confirmingRemoval = true
    }

    /** The two questions, in today's words. */
    @Composable
    fun Dialogs(row: SearchModelRow?) {
        // Only while there is still a model to remove: the card may have
        // changed under the question.
        if (confirmingRemoval && row?.state is EmbeddingModelState.Ready) {
            PaperAlertDialog(
                onDismissRequest = { confirmingRemoval = false },
                title = { Text(SearchModelCopy.REMOVE_TITLE, style = SystemText.title3, color = Palette.ink) },
                text = { Text(SearchModelCopy.removeMessage(row.size), style = SystemText.subheadline, color = Palette.inkSecondary) },
                confirmButton = {
                    DialogTextButton(onClick = {
                        confirmingRemoval = false
                        actions.remove()
                    }) {
                        Text(
                            SearchModelCopy.removeConfirm(row.size),
                            style = SystemText.subheadline.copy(fontWeight = FontWeight.SemiBold),
                            color = dialogButtonColor(destructive = true),
                            modifier = Modifier.testTag("settings.ask.searchModel.remove.confirm"),
                        )
                    }
                },
                dismissButton = {
                    DialogTextButton(onClick = { confirmingRemoval = false }) {
                        Text(SearchModelCopy.CANCEL, style = SystemText.subheadline.copy(fontWeight = FontWeight.SemiBold), color = dialogButtonColor(destructive = false))
                    }
                },
            )
        }
        // On mobile data or a hotspot the reader is asked first: the size is
        // on the button, but whose data it comes out of is not.
        if (confirmingMobileData && row != null) {
            PaperAlertDialog(
                onDismissRequest = { confirmingMobileData = false },
                title = { Text(SearchModelCopy.MOBILE_DATA_TITLE, style = SystemText.title3, color = Palette.ink) },
                text = { Text(SearchModelCopy.mobileDataMessage(row.size), style = SystemText.subheadline, color = Palette.inkSecondary) },
                confirmButton = {
                    DialogTextButton(onClick = {
                        confirmingMobileData = false
                        actions.download()
                    }) {
                        Text(
                            SearchModelCopy.MOBILE_DATA_CONFIRM,
                            style = SystemText.subheadline.copy(fontWeight = FontWeight.SemiBold),
                            color = dialogButtonColor(destructive = false),
                            modifier = Modifier.testTag("settings.ask.searchModel.mobileData.download"),
                        )
                    }
                },
                dismissButton = {
                    DialogTextButton(onClick = { confirmingMobileData = false }) {
                        Text(SearchModelCopy.CANCEL, style = SystemText.subheadline.copy(fontWeight = FontWeight.SemiBold), color = dialogButtonColor(destructive = false))
                    }
                },
            )
        }
    }
}

/**
 * The question put when a place was turned on away from Wi-Fi (1.12.1):
 * Download now spends the reader's data, Wait for Wi-Fi queues the download
 * to start on Wi-Fi. Put away, it starts nothing.
 */
@Composable
internal fun SearchModelQuestion(size: String, onAnswer: (Boolean?) -> Unit) {
    PaperAlertDialog(
        onDismissRequest = { onAnswer(null) },
        title = { Text(SearchModelCopy.AUTO_TITLE, style = SystemText.title3, color = Palette.ink) },
        text = { Text(SearchModelCopy.autoMessage(size), style = SystemText.subheadline, color = Palette.inkSecondary) },
        confirmButton = {
            DialogTextButton(onClick = { onAnswer(true) }) {
                Text(
                    SearchModelCopy.DOWNLOAD_NOW,
                    style = SystemText.subheadline.copy(fontWeight = FontWeight.SemiBold),
                    color = dialogButtonColor(destructive = false),
                    modifier = Modifier.testTag("settings.ask.searchModel.question.now"),
                )
            }
        },
        dismissButton = {
            DialogTextButton(onClick = { onAnswer(false) }) {
                Text(
                    SearchModelCopy.WAIT_FOR_WIFI,
                    style = SystemText.subheadline.copy(fontWeight = FontWeight.SemiBold),
                    color = dialogButtonColor(destructive = false),
                    modifier = Modifier.testTag("settings.ask.searchModel.question.wait"),
                )
            }
        },
    )
}

/** The flow for one screen, its questions surviving a rotation. */
@Composable
internal fun rememberSearchModelFlow(actions: SearchModelActions): SearchModelFlow {
    val removal = rememberSaveable { mutableStateOf(false) }
    val mobileData = rememberSaveable { mutableStateOf(false) }
    // One flow for the screen's life, reaching whichever actions it drew last.
    val current by rememberUpdatedState(actions)
    return remember(removal, mobileData) { SearchModelFlow({ current }, removal, mobileData) }
}

/**
 * The search model's card under "Better answers", in each of its states:
 * not installed (why it is recommended, Download and How it works),
 * downloading, preparing a book, ready, and failed.
 *
 * What the card does — "Download · 164.6 MB", "Cancel", "Remove" — is never
 * cut short, at any width or text size.
 *
 * @param preparing whether a book is being indexed with the model just now.
 */
@Composable
internal fun SearchModelCard(
    row: SearchModelRow,
    flow: SearchModelFlow,
    onHowItWorks: () -> Unit,
    modifier: Modifier = Modifier,
    preparing: Boolean = false,
    noun: String = AskDevice.noun,
) {
    val facts = listOf(
        Fact(Symbols.magnifyingglass, SearchModelCopy.FACT_PASSAGES),
        Fact(Symbols.lock, SearchModelCopy.factLeaves(noun)),
        Fact(Symbols.creditcard, SearchModelCopy.FACT_TOKENS),
    )
    when (val state = row.state) {
        EmbeddingModelState.NotInstalled -> AskPlaceCard(
            icon = Symbols.magnifyingglass,
            tint = CircleTints.neutral,
            title = SearchModelCopy.TITLE,
            subtitle = SearchModelCopy.subtitle(row.size),
            modifier = modifier.testTag("settings.ask.searchModel.notInstalled"),
            trailing = { RecommendedChip() },
            facts = facts,
        ) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Metrics.spacing12)) {
                AskPill(
                    SearchModelCopy.downloadPill(row.size),
                    onClick = flow::startDownload,
                    icon = Symbols.arrowDownToLine,
                    minHeight = 40.dp,
                    modifier = Modifier.testTag("settings.ask.searchModel.download"),
                )
                Spacer(Modifier.weight(1f))
                TextAction(SearchModelCopy.HOW_IT_WORKS, onHowItWorks, Modifier.testTag("settings.ask.searchModel.howItWorks"))
            }
        }
        is EmbeddingModelState.Downloading -> AskPlaceCard(
            icon = Symbols.magnifyingglass,
            tint = CircleTints.neutral,
            title = SearchModelCopy.TITLE,
            subtitle = row.size,
            modifier = modifier.testTag("settings.ask.searchModel.downloading"),
        ) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
                // An automatic download waiting for Wi-Fi, or to go on after
                // stopping short, says so, and never that it failed (1.12.1).
                Text(
                    if (row.waiting) SearchModelCopy.WAITING else SearchModelCopy.DOWNLOADING_ROW,
                    style = SystemText.subheadline,
                    color = Palette.ink,
                    modifier = Modifier.weight(1f).testTag(if (row.waiting) "settings.ask.searchModel.waiting" else "settings.ask.searchModel.downloadingLine"),
                )
                Text(
                    SearchModelCopy.percent(state.progress),
                    style = SystemText.footnote.copy(fontFeatureSettings = "tnum"),
                    color = Palette.inkSecondary,
                    maxLines = 1,
                )
                TextAction(SearchModelCopy.CANCEL, flow::cancel, Modifier.testTag("settings.ask.searchModel.cancel"), weight = FontWeight.Normal)
            }
            ProgressBar(
                state.progress,
                Modifier
                    .fillMaxWidth()
                    .progressSemantics(state.progress.toFloat().coerceIn(0f, 1f)),
            )
        }
        EmbeddingModelState.Ready -> AskPlaceCard(
            icon = Symbols.magnifyingglass,
            tint = CircleTints.neutral,
            title = SearchModelCopy.TITLE,
            subtitle = row.size,
            modifier = modifier.testTag("settings.ask.searchModel.ready"),
            facts = if (preparing) emptyList() else facts,
        ) {
            if (preparing && row.usable) {
                Row(
                    Modifier.testTag("settings.ask.searchModel.preparing"),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    WaitingIndicator(color = Palette.tangerine, strokeWidth = 2.dp, size = 18.dp)
                    Text(SearchModelCopy.PREPARING, style = SystemText.subheadline, color = Palette.ink)
                }
            } else {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    if (row.usable) {
                        Icon(painterResource(Symbols.checkmark), contentDescription = null, tint = Palette.bandDeviceInk, modifier = Modifier.size(18.dp))
                        Text(SearchModelCopy.READY, style = SystemText.subheadline.copy(fontWeight = FontWeight.SemiBold), color = Palette.bandDeviceInk)
                    } else {
                        Text(SearchModelCopy.notUsed(noun), style = SystemText.subheadline, color = Palette.inkSecondary)
                    }
                    Spacer(Modifier.weight(1f))
                    TextAction(SearchModelCopy.REMOVE, flow::askToRemove, Modifier.testTag("settings.ask.searchModel.remove"), color = Palette.alert, weight = FontWeight.Normal)
                }
                // Why it is here, for a reader who never tapped Download: it
                // may have come with an account (1.12.1).
                if (row.usable) {
                    Text(
                        SearchModelCopy.readyWhy(noun),
                        style = SystemText.footnote,
                        color = Palette.inkSecondary,
                        modifier = Modifier.testTag("settings.ask.searchModel.why"),
                    )
                }
            }
        }
        is EmbeddingModelState.Failed -> AskPlaceCard(
            icon = Symbols.magnifyingglass,
            tint = CircleTints.neutral,
            title = SearchModelCopy.TITLE,
            subtitle = row.size,
            modifier = modifier.testTag("settings.ask.searchModel.failed"),
        ) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text(SearchModelCopy.FAILED, style = SystemText.subheadline.copy(fontWeight = FontWeight.SemiBold), color = Palette.ink, modifier = Modifier.weight(1f))
                TextAction(SearchModelCopy.TRY_AGAIN, flow::startDownload, Modifier.testTag("settings.ask.searchModel.retry"), weight = FontWeight.Normal)
            }
            Text(state.message, style = SystemText.footnote, color = Palette.inkSecondary)
        }
    }
}

/** "Recommended", in a quiet capsule with a sparkle. */
@Composable
internal fun RecommendedChip(modifier: Modifier = Modifier) {
    Row(
        modifier
            .clip(CircleShape)
            .background(Palette.neutralTint)
            .einkOutline(CircleShape)
            .padding(start = 7.dp, end = 9.dp, top = 3.dp, bottom = 3.dp)
            .semantics(mergeDescendants = true) {},
        horizontalArrangement = Arrangement.spacedBy(4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(painterResource(Symbols.sparkles), contentDescription = null, tint = Palette.inkSecondary, modifier = Modifier.size(12.dp))
        Text(
            SearchModelCopy.RECOMMENDED,
            style = SystemText.footnote.copy(fontSize = SystemText.footnote.fontSize * (12f / 13f), fontWeight = FontWeight.SemiBold),
            color = Palette.inkSecondary,
            maxLines = 1,
        )
    }
}
