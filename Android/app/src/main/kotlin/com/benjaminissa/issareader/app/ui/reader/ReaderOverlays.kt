package com.benjaminissa.issareader.app.ui.reader

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsIgnoringVisibility
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.tappableElementIgnoringVisibility
import androidx.compose.foundation.layout.widthIn
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.DialogProperties
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.app.ui.settings.ReadingSettings
import com.benjaminissa.issareader.app.ui.settings.dialogButtonColor
import com.benjaminissa.issareader.core.model.ByteCountText
import com.benjaminissa.issareader.render.ReaderChrome
import com.benjaminissa.issareader.render.ReaderTheme
import com.benjaminissa.issareader.ui.DialogTextButton
import com.benjaminissa.issareader.ui.Metrics
import com.benjaminissa.issareader.ui.Palette
import com.benjaminissa.issareader.ui.PaperAlertDialog
import com.benjaminissa.issareader.ui.ProgressBar
import com.benjaminissa.issareader.ui.Symbols
import com.benjaminissa.issareader.ui.SystemText
import com.benjaminissa.issareader.ui.Typography
import com.benjaminissa.issareader.ui.WaitingIndicator
import com.benjaminissa.issareader.ui.WrappingText
import com.benjaminissa.issareader.ui.color

/**
 * What is said over the page, below the top bar's reserve: a chapter that
 * would not open, over the page it left in place; and narration that stopped
 * because the audio stopped responding, under it.
 */
@Composable
internal fun ReaderNotices(model: ReaderModel, environment: ReaderEnvironment, modifier: Modifier = Modifier) {
    Column(
        modifier.padding(horizontal = Metrics.spacing24),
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

/**
 * The question when another device has read further in this book. Put away
 * by back, it is Stay Here, which writes nothing: the reader's next turn is
 * what makes this page the newest. A tap outside it does nothing, as on the
 * iPhone: it comes up while the reader may be tapping to turn the page, and a
 * turn's tap taken for Stay Here would let the next turn write over the
 * newer place.
 */
@Composable
internal fun LatestPlaceDialog(message: String, onAnswer: (goThere: Boolean) -> Unit) {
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
internal fun BookTitleCaption(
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
internal fun bookTitlePlacement(setting: Boolean): ReaderChrome.BookTitlePlacement {
    val density = LocalDensity.current
    val navBar = with(density) { WindowInsets.navigationBarsIgnoringVisibility.getBottom(density).toDp().value.toDouble() }
    val tappable = with(density) { WindowInsets.tappableElementIgnoringVisibility.getBottom(density).toDp().value.toDouble() }
    val phone = ReadingSettings.offersBookTitle(LocalConfiguration.current.smallestScreenWidthDp)
    return ReaderChrome.bookTitlePlacement(setting && phone, navBar, tappable)
}

/**
 * What a book looks like while it is still arriving: real bytes and a way
 * out, rather than a bare spinner indistinguishable from a hang.
 */
@Composable
internal fun DownloadingView(model: ReaderModel, theme: ReaderTheme, received: Long, total: Long) {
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
internal fun FailedView(theme: ReaderTheme, reason: String, onRetry: () -> Unit) {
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
