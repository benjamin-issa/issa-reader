package com.benjaminissa.issareader.app.ui.ask

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.ask.AskCoordinator
import com.benjaminissa.issareader.app.ask.AskDevice
import com.benjaminissa.issareader.app.ask.SearchModelCopy
import com.benjaminissa.issareader.app.ask.SearchModelRow
import com.benjaminissa.issareader.app.ui.settings.SettingsPage
import com.benjaminissa.issareader.ask.android.EmbeddingModelState
import com.benjaminissa.issareader.ui.LabeledRow
import com.benjaminissa.issareader.ui.Metrics
import com.benjaminissa.issareader.ui.Palette
import com.benjaminissa.issareader.ui.PaperRowContent
import com.benjaminissa.issareader.ui.SettingsFooter
import com.benjaminissa.issareader.ui.Symbols
import com.benjaminissa.issareader.ui.SystemText
import com.benjaminissa.issareader.ui.paperSection

/**
 * The search model's "How it works" (23): what it does, why Issa Reader
 * recommends it, that it changes nothing about what can leave the phone, and
 * where its one download comes from — then the download, or where it stands.
 */
@Composable
internal fun SearchModelPage(coordinator: AskCoordinator, onBack: () -> Unit) {
    SearchModelPageContent(
        size = coordinator.searchModelSize,
        row = coordinator.searchModelRow,
        preparing = coordinator.isIndexingAnyBook,
        actions = SearchModelActions(
            needsMobileDataConsent = coordinator::searchModelNeedsMobileDataConsent,
            download = coordinator::downloadSearchModel,
            cancel = coordinator::cancelSearchModelDownload,
            remove = coordinator::removeSearchModel,
        ),
        onBack = onBack,
    )
}

/**
 * @param size the download as the app writes sizes, or null where there is
 *   no model to offer at all.
 * @param row the model's state where it is offered; null where it is not, and
 *   the page only explains.
 */
@Composable
internal fun SearchModelPageContent(
    size: String?,
    row: SearchModelRow?,
    actions: SearchModelActions,
    onBack: () -> Unit,
    preparing: Boolean = false,
    noun: String = AskDevice.noun,
) {
    val flow = rememberSearchModelFlow(actions)
    SettingsPage(title = SearchModelCopy.PAGE_TITLE, onBack = onBack, largeTitle = false, listTag = "screen.searchModel") {
        item(key = "search.head") {
            Column(
                Modifier.fillMaxWidth().padding(horizontal = Metrics.screenMargin).padding(top = Metrics.spacing16, bottom = Metrics.spacing8),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(Metrics.spacing12),
            ) {
                AskCircleIcon(Symbols.magnifyingglass, CircleTints.neutral, size = 64.dp, glyph = 34.dp)
                Text(
                    SearchModelCopy.TITLE,
                    style = SystemText.title2.copy(fontWeight = FontWeight.Bold),
                    color = Palette.ink,
                    textAlign = TextAlign.Center,
                    modifier = Modifier.semantics { heading() },
                )
                RecommendedChip()
            }
        }
        item(key = "search.facts") {
            AskCard(Modifier.padding(horizontal = Metrics.screenMargin).padding(top = Metrics.spacing8), spacing = Metrics.spacing12) {
                FactRow(Symbols.book, SearchModelCopy.PAGE_PASSAGES)
                FactRow(Symbols.sparkles, SearchModelCopy.PAGE_BETTER)
                FactRow(Symbols.lock, SearchModelCopy.pageLeaves(noun))
                FactRow(Symbols.creditcard, SearchModelCopy.PAGE_TOKENS)
            }
        }
        if (size != null) {
            paperSection(key = "search.size") {
                row { LabeledRow(SearchModelCopy.SIZE, size) }
                row {
                    PaperRowContent {
                        Text(SearchModelCopy.ONE_TIME, style = SystemText.body, color = Palette.ink)
                        Text(SearchModelCopy.SOURCE, style = SystemText.footnote, color = Palette.inkSecondary)
                    }
                }
            }
        }
        if (row != null) {
            item(key = "search.action") {
                Column(Modifier.fillMaxWidth().padding(horizontal = Metrics.screenMargin).padding(top = Metrics.spacing16)) {
                    if (row.state == EmbeddingModelState.NotInstalled) {
                        AskPill(
                            SearchModelCopy.download(row.size),
                            onClick = flow::startDownload,
                            fillWidth = true,
                            modifier = Modifier.testTag("searchModel.page.download"),
                        )
                        SettingsFooter(SearchModelCopy.MOBILE_DATA_NOTE, Modifier.padding(horizontal = Metrics.spacing16, vertical = Metrics.spacing8))
                    } else {
                        SearchModelCard(row, flow, onHowItWorks = {}, preparing = preparing, noun = noun)
                    }
                }
            }
        }
    }
    flow.Dialogs(row)
}
