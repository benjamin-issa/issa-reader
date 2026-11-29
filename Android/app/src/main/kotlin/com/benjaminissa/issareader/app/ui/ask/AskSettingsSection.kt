package com.benjaminissa.issareader.app.ui.ask

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.progressSemantics
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.ask.AskCoordinator
import com.benjaminissa.issareader.app.ask.AskCopy
import com.benjaminissa.issareader.app.ask.AskDefaults
import com.benjaminissa.issareader.app.ask.AskSettingsState
import com.benjaminissa.issareader.app.ask.SearchModelCopy
import com.benjaminissa.issareader.app.ask.SearchModelRow
import com.benjaminissa.issareader.app.ui.settings.dialogButtonColor
import com.benjaminissa.issareader.ask.AskAnswerer
import com.benjaminissa.issareader.ask.android.EmbeddingModelState
import com.benjaminissa.issareader.ui.BetaPill
import com.benjaminissa.issareader.ui.DialogTextButton
import com.benjaminissa.issareader.ui.EInk
import com.benjaminissa.issareader.ui.Metrics
import com.benjaminissa.issareader.ui.Palette
import com.benjaminissa.issareader.ui.PaperAlertDialog
import com.benjaminissa.issareader.ui.PaperSection
import com.benjaminissa.issareader.ui.PickerRow
import com.benjaminissa.issareader.ui.ProgressBar
import com.benjaminissa.issareader.ui.SystemText
import com.benjaminissa.issareader.ui.ToggleRow
import com.benjaminissa.issareader.ui.einkOutline

/**
 * The Ask section of Settings, as one item of the Settings list.
 *
 * Reading it asks ML Kit nothing: the section draws [AskCoordinator.settingsState],
 * which is only ever filled in after the reader has turned the switch on.
 * Availability is read again as the app comes forward — only while Ask is on —
 * by the coordinator itself, not by this screen.
 */
fun LazyListScope.askSettingsSection(coordinator: AskCoordinator, key: Any = "settings.ask") {
    item(key = key) { AskSettingsSection(coordinator) }
}

/** The section for a Settings screen that is not a lazy list. */
@Composable
fun AskSettingsSection(coordinator: AskCoordinator, modifier: Modifier = Modifier) {
    // A key that would not read at launch counts once it reads.
    LaunchedEffect(Unit) { coordinator.refreshKeys() }
    val state = coordinator.settingsState
    // With a key of their own, the reader's default is one of every place a
    // question can go — still this phone unless they choose otherwise.
    val choices = coordinator.offeredAnswerers
    val offersDefault = coordinator.keys.hasAny && state.isOn && choices.size > 1
    AskSettingsSection(
        state,
        onToggle = coordinator::setEnabled,
        modifier = modifier,
        enabled = coordinator.isSupported,
        footer = coordinator.settingsFooter,
        defaultAnswerer = if (offersDefault) coordinator.defaultAnswerer else null,
        answerChoices = choices,
        onDefaultAnswerer = coordinator::setDefaultAnswerer,
        searchModel = coordinator.searchModelRow,
        searchModelActions = SearchModelActions(
            needsMobileDataConsent = coordinator::searchModelNeedsMobileDataConsent,
            download = coordinator::downloadSearchModel,
            cancel = coordinator::cancelSearchModelDownload,
            remove = coordinator::removeSearchModel,
        ),
    )
}

/**
 * What the search model's row does when it is tapped.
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
 * The switch, and the one honest sentence under it.
 *
 * [enabled] is false on a phone without the system's AI service: the switch is
 * drawn off and disabled (dashed in E-Ink mode, which ToggleRow handles) with
 * the unsupported sentence under it.
 *
 * Always the switch, unlike the iPhone's — see [AskSettingsState] — with the
 * header the iPhone's, "Ask AI about this book" and its Beta capsule: read when
 * deciding whether to turn it on, which is when the hedge matters.
 *
 * [defaultAnswerer] is null — no picker — until the reader has a key of their
 * own and somewhere other than this phone to choose; [footer] then says where
 * its questions go.
 *
 * [searchModel] is the optional search model's row, null where it is not
 * offered. Its download asks first on a metered network, "Try again" as well
 * as "Download", and removing it asks first always: it is 164 MB to fetch
 * again.
 */
@Composable
fun AskSettingsSection(
    state: AskSettingsState,
    onToggle: (Boolean) -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    footer: String = state.footer(),
    defaultAnswerer: AskAnswerer? = null,
    answerChoices: List<AskAnswerer> = emptyList(),
    onDefaultAnswerer: (AskAnswerer) -> Unit = {},
    searchModel: SearchModelRow? = null,
    searchModelActions: SearchModelActions = SearchModelActions(),
) {
    var confirmingRemoval by rememberSaveable { mutableStateOf(false) }
    var confirmingMobileData by rememberSaveable { mutableStateOf(false) }

    // "Try again" comes through here too: it is the same download.
    fun startDownload() {
        if (searchModelActions.needsMobileDataConsent()) confirmingMobileData = true else searchModelActions.download()
    }

    PaperSection(
        header = "Ask AI about this book",
        footer = footer,
        modifier = modifier,
        headerContent = { BetaPill() },
    ) {
        row {
            ToggleRow(
                title = AskCopy.SWITCH_TITLE,
                checked = state.isOn,
                onCheckedChange = onToggle,
                enabled = enabled,
                modifier = Modifier.testTag("settings.ask.toggle"),
            )
        }
        if (defaultAnswerer != null) {
            row {
                PickerRow(
                    "Answer with",
                    selection = defaultAnswerer,
                    options = answerChoices,
                    label = { AskDefaults.choiceTitle(it) },
                    onSelect = onDefaultAnswerer,
                    modifier = Modifier.testTag("settings.ask.defaultAnswerer"),
                )
            }
        }
        if (searchModel != null) {
            row {
                SearchModelRowView(
                    searchModel,
                    onDownload = ::startDownload,
                    onCancel = searchModelActions.cancel,
                    onRemove = { confirmingRemoval = true },
                )
            }
        }
    }

    // Only while there is still a model to remove: the row may have changed
    // under the question.
    if (confirmingRemoval && searchModel?.state is EmbeddingModelState.Ready) {
        PaperAlertDialog(
            onDismissRequest = { confirmingRemoval = false },
            title = { Text(SearchModelCopy.REMOVE_TITLE, style = SystemText.title3, color = Palette.ink) },
            text = { Text(SearchModelCopy.removeMessage(searchModel.size), style = SystemText.subheadline, color = Palette.inkSecondary) },
            confirmButton = {
                DialogTextButton(onClick = {
                    confirmingRemoval = false
                    searchModelActions.remove()
                }) {
                    Text(
                        SearchModelCopy.removeConfirm(searchModel.size),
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

    // On mobile data or a hotspot the reader is asked first: the size is on
    // the button, but whose data it comes out of is not.
    if (confirmingMobileData && searchModel != null) {
        PaperAlertDialog(
            onDismissRequest = { confirmingMobileData = false },
            title = { Text(SearchModelCopy.MOBILE_DATA_TITLE, style = SystemText.title3, color = Palette.ink) },
            text = { Text(SearchModelCopy.mobileDataMessage(searchModel.size), style = SystemText.subheadline, color = Palette.inkSecondary) },
            confirmButton = {
                DialogTextButton(onClick = {
                    confirmingMobileData = false
                    searchModelActions.download()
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

/**
 * The optional search model's row, in each of its four states.
 *
 * The title takes the width that is left and wraps; what the row does —
 * "Download (164.6 MB)", "Cancel", "Remove" — is never cut short, at any
 * width or text size. While nothing is installed the whole row is the button;
 * once there is a second thing in it (a percentage, "Ready"), only the words
 * that act do.
 */
@Composable
private fun SearchModelRowView(row: SearchModelRow, onDownload: () -> Unit, onCancel: () -> Unit, onRemove: () -> Unit) {
    when (val state = row.state) {
        EmbeddingModelState.NotInstalled -> ActionRow(
            SearchModelCopy.TITLE, SearchModelCopy.download(row.size), onDownload,
            Modifier.testTag("settings.ask.searchModel.download"),
        )
        is EmbeddingModelState.Downloading -> Column(Modifier.fillMaxWidth().testTag("settings.ask.searchModel.downloading")) {
            Row(
                Modifier.fillMaxWidth().heightIn(min = ROW_HEIGHT).padding(start = ROW_PADDING),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(Metrics.spacing8),
            ) {
                Text(SearchModelCopy.DOWNLOADING, style = SystemText.body, color = Palette.ink, modifier = Modifier.weight(1f).padding(vertical = 10.dp))
                Text(
                    SearchModelCopy.percent(state.progress),
                    style = SystemText.footnote.copy(fontFeatureSettings = "tnum"),
                    color = Palette.inkSecondary,
                    maxLines = 1,
                )
                InlineAction(SearchModelCopy.CANCEL, Palette.tangerine, onCancel, Modifier.testTag("settings.ask.searchModel.cancel"))
            }
            ProgressBar(
                state.progress,
                Modifier
                    .fillMaxWidth()
                    .padding(start = ROW_PADDING, end = ROW_PADDING, bottom = 12.dp)
                    .progressSemantics(state.progress.toFloat().coerceIn(0f, 1f)),
            )
        }
        EmbeddingModelState.Ready -> Row(
            Modifier.fillMaxWidth().heightIn(min = ROW_HEIGHT).padding(start = ROW_PADDING).testTag("settings.ask.searchModel.ready"),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(Metrics.spacing8),
        ) {
            Text(SearchModelCopy.TITLE, style = SystemText.body, color = Palette.ink, modifier = Modifier.weight(1f).padding(vertical = 10.dp))
            Text(
                if (row.usable) SearchModelCopy.READY else SearchModelCopy.notUsed(),
                style = SystemText.footnote, color = Palette.inkSecondary, maxLines = 1,
            )
            InlineAction(SearchModelCopy.REMOVE, Palette.alert, onRemove, Modifier.testTag("settings.ask.searchModel.remove"))
        }
        is EmbeddingModelState.Failed -> Column(Modifier.fillMaxWidth().testTag("settings.ask.searchModel.failed")) {
            ActionRow(
                SearchModelCopy.TITLE, SearchModelCopy.TRY_AGAIN, onDownload,
                Modifier.testTag("settings.ask.searchModel.retry"),
            )
            Text(
                state.message,
                style = SystemText.footnote,
                color = Palette.inkSecondary,
                modifier = Modifier.padding(start = ROW_PADDING, end = ROW_PADDING, bottom = 12.dp),
            )
        }
    }
}

private val ROW_PADDING = 16.dp
private val ROW_HEIGHT = 50.dp

/** A row that is one button: its title in ink, and what tapping it does in the accent, as `LabeledContent` in a `Button`. */
@Composable
private fun ActionRow(title: String, action: String, onClick: () -> Unit, modifier: Modifier = Modifier) {
    Row(
        modifier
            .fillMaxWidth()
            .heightIn(min = ROW_HEIGHT)
            .clickable(role = Role.Button, onClick = onClick)
            .padding(horizontal = ROW_PADDING, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(Metrics.spacing12),
    ) {
        Text(title, style = SystemText.body, color = Palette.ink, modifier = Modifier.weight(1f))
        Text(action, style = SystemText.body, color = Palette.tangerine, maxLines = 1)
    }
}

/** A word that acts, at the end of a row that is not itself a button: a full-height target, outlined in E-Ink mode. */
@Composable
private fun InlineAction(title: String, color: Color, onClick: () -> Unit, modifier: Modifier = Modifier) {
    val shape = RoundedCornerShape(if (Palette.isEInk) EInk.radius else 8.dp)
    Box(
        modifier
            // Clear of the card's own outline in E-Ink mode, where this has one too.
            .padding(end = if (Palette.isEInk) Metrics.spacing8 else Metrics.spacing4)
            .heightIn(min = if (Palette.isEInk) EInk.target else ROW_HEIGHT - 6.dp)
            .clip(shape)
            .einkOutline(shape)
            .clickable(role = Role.Button, onClick = onClick)
            .padding(horizontal = Metrics.spacing12),
        contentAlignment = Alignment.Center,
    ) {
        Text(title, style = SystemText.body, color = color, maxLines = 1)
    }
}
