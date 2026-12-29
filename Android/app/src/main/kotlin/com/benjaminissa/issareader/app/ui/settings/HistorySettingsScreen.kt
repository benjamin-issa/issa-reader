package com.benjaminissa.issareader.app.ui.settings

import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import com.benjaminissa.issareader.app.local.LocalDevice
import com.benjaminissa.issareader.app.model.BookHistory
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.ui.ButtonRow
import com.benjaminissa.issareader.ui.DialogTextButton
import com.benjaminissa.issareader.ui.Palette
import com.benjaminissa.issareader.ui.PaperAlertDialog
import com.benjaminissa.issareader.ui.SystemText
import com.benjaminissa.issareader.ui.ToggleRow
import com.benjaminissa.issareader.ui.paperSection
import kotlinx.coroutines.launch

/** Settings' Sync history page: whether it is kept, what of it, and a way to clear it. */
@Composable
internal fun HistorySettingsScreen(settings: PlaybackSettings, history: BookHistory, onBack: () -> Unit, largeTitle: Boolean = true) {
    val scope = rememberCoroutineScope()
    var confirming by rememberSaveable { mutableStateOf(false) }
    SettingsPage(title = "Sync history", onBack = onBack, largeTitle = largeTitle, listTag = "screen.settings.history") {
        paperSection(key = "keep", footer = "Kept on this ${LocalDevice.noun} for 30 days, then removed.") {
            row {
                ToggleRow(
                    "Keep sync history", settings.keepsHistory, { settings.keepsHistory = it },
                    modifier = Modifier.testTag("history.keep"),
                )
            }
        }
        paperSection(key = "what", header = "What to keep", footer = "Places from your other devices are kept too.") {
            val kinds = listOf(
                Triple("Starts and pauses", settings.historyStarts) { on: Boolean -> settings.historyStarts = on },
                Triple("Skips and chapter changes", settings.historyMoves) { on: Boolean -> settings.historyMoves = on },
                Triple("Sleep timer", settings.historySleepTimer) { on: Boolean -> settings.historySleepTimer = on },
                Triple("Every five minutes", settings.historyTicks) { on: Boolean -> settings.historyTicks = on },
            )
            for ((title, isOn, turn) in kinds) row { ToggleRow(title, isOn, turn, enabled = settings.keepsHistory) }
        }
        paperSection(key = "clear", footer = "Your place in each book stays where it is.") {
            row { ButtonRow("Clear sync history…", onClick = { confirming = true }, destructive = true) }
        }
    }
    if (confirming) {
        PaperAlertDialog(
            onDismissRequest = { confirming = false },
            title = { Text("Clear sync history?", style = SystemText.title3, color = Palette.ink) },
            text = {
                Text(
                    "The history of every book on this ${LocalDevice.noun} will be deleted. Your place in each book stays where it is.",
                    style = SystemText.subheadline,
                    color = Palette.inkSecondary,
                )
            },
            confirmButton = {
                DialogTextButton(onClick = {
                    confirming = false
                    scope.launch { history.clear() }
                }) {
                    Text(
                        "Clear",
                        style = SystemText.subheadline.copy(fontWeight = FontWeight.SemiBold),
                        color = dialogButtonColor(destructive = true),
                        modifier = Modifier.testTag("history.clear.confirm"),
                    )
                }
            },
            dismissButton = {
                DialogTextButton(onClick = { confirming = false }) {
                    Text("Cancel", style = SystemText.subheadline.copy(fontWeight = FontWeight.SemiBold), color = dialogButtonColor(destructive = false))
                }
            },
        )
    }
}
