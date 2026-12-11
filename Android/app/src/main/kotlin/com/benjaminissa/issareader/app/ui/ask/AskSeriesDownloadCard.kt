package com.benjaminissa.issareader.app.ui.ask

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.progressSemantics
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.ask.AskAICopy
import com.benjaminissa.issareader.app.ask.AskSeriesDownloadPhase
import com.benjaminissa.issareader.app.ask.SearchModelCopy
import com.benjaminissa.issareader.app.ui.local.isAccessibilityTextSize
import com.benjaminissa.issareader.ui.EInk
import com.benjaminissa.issareader.ui.Metrics
import com.benjaminissa.issareader.ui.Palette
import com.benjaminissa.issareader.ui.ProgressBar
import com.benjaminissa.issareader.ui.Symbols
import com.benjaminissa.issareader.ui.Typography
import com.benjaminissa.issareader.ui.einkOutline

/**
 * The card in the Ask sheet that offers to download the earlier books of a
 * series, so a question can be asked across them: Swift's
 * `AskSeriesDownloadCard`.
 *
 * On the surface with a hairline, like the field and the Ask button beside
 * it — not a tinted band, which says where a question goes — and with the
 * pale accent's pill for its one action. It changes in place between the
 * offer, the downloads in flight (with a bar when their sizes are known) and
 * a failure, which takes the warning's tint.
 *
 * Side by side where the sheet is wide enough, as on a tablet, and with the
 * action under the words on a phone; without its icon at the largest text
 * sizes. Swift measures whether the row fits; a width stands in for that
 * here.
 *
 * @param refusal why a download was turned away before it started, said
 *   under the offer or the failure.
 */
@Composable
internal fun AskSeriesDownloadCard(
    phase: AskSeriesDownloadPhase,
    onDownload: () -> Unit,
    onCancel: () -> Unit,
    onRetry: () -> Unit,
    onDismiss: () -> Unit,
    modifier: Modifier = Modifier,
    refusal: String? = null,
) {
    val isFailed = phase is AskSeriesDownloadPhase.Failed
    val isDownloading = phase is AskSeriesDownloadPhase.Downloading
    val eink = Palette.isEInk
    val shape = RoundedCornerShape(if (eink) EInk.radius else Metrics.radiusLarge)
    val quiet = if (isFailed) Palette.bandWarningInk else Palette.inkSecondary
    Column(
        modifier
            .fillMaxWidth()
            .clip(shape)
            .background(if (isFailed) Palette.bandWarning else Palette.surface)
            .then(if (isFailed || eink) Modifier else Modifier.border(1.dp, Palette.borderStrong, shape))
            .einkOutline(shape)
            .padding(start = Metrics.spacing12, end = Metrics.spacing8, top = 10.dp, bottom = 10.dp)
            .testTag("ask.seriesDownloadCard"),
        verticalArrangement = Arrangement.spacedBy(Metrics.spacing8),
    ) {
        when (phase) {
            is AskSeriesDownloadPhase.Offer -> Prompt(
                icon = Symbols.booksVertical,
                tint = CircleTints.neutral,
                title = phase.title,
                detail = phase.detail,
                isFailed = false,
                onDismiss = onDismiss,
            ) {
                AskPill(
                    AskAICopy.SERIES_DOWNLOAD_ACTION, onDownload,
                    style = PillStyle.TINTED, icon = Symbols.arrowDownToLine, minHeight = 40.dp,
                    modifier = Modifier.semantics { contentDescription = phase.a11yLabel }.testTag("ask.seriesDownload"),
                )
            }
            is AskSeriesDownloadPhase.Downloading -> Downloading(phase, onCancel)
            is AskSeriesDownloadPhase.Failed -> Prompt(
                icon = Symbols.exclamationmarkTriangle,
                tint = CircleTint(Palette.surface, Palette.bandWarningInk),
                title = phase.title,
                detail = phase.reason,
                isFailed = true,
                onDismiss = onDismiss,
            ) {
                AskPill(
                    SearchModelCopy.TRY_AGAIN, onRetry,
                    style = PillStyle.OUTLINED, icon = Symbols.arrowClockwise, minHeight = 40.dp,
                    modifier = Modifier.testTag("ask.seriesDownloadRetry"),
                )
            }
        }

        if (refusal != null && !isDownloading) {
            Box(Modifier.fillMaxWidth().height(1.dp).background(if (isFailed) Palette.bandWarningInk.copy(alpha = 0.2f) else Palette.border))
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.Top) {
                Icon(painterResource(Symbols.infoCircle), contentDescription = null, tint = quiet, modifier = Modifier.padding(top = 1.dp).size(14.dp))
                Text(refusal, style = Typography.footnote, color = quiet, modifier = Modifier.testTag("ask.seriesDownloadRefusal"))
            }
        }
    }
}

/** The sheet's width from which the offer's words and its action stand side by side. */
private val SIDE_BY_SIDE_WIDTH = 480.dp

/**
 * The offer and the failure, which are one layout: an icon, two lines of
 * words, an action and the close button.
 */
@Composable
private fun Prompt(
    icon: Int,
    tint: CircleTint,
    title: String,
    detail: String?,
    isFailed: Boolean,
    onDismiss: () -> Unit,
    action: @Composable () -> Unit,
) {
    val large = isAccessibilityTextSize()
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        if (!large && maxWidth >= SIDE_BY_SIDE_WIDTH) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Metrics.spacing12)) {
                AskCircleIcon(icon, tint, size = 32.dp, glyph = 18.dp)
                Words(title, detail, isFailed, singleLine = true, Modifier.weight(1f))
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Metrics.spacing4)) {
                    action()
                    DismissButton(isFailed, onDismiss)
                }
            }
        } else {
            Column(verticalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
                Row(verticalAlignment = Alignment.Top, horizontalArrangement = Arrangement.spacedBy(Metrics.spacing12)) {
                    if (!large) AskCircleIcon(icon, tint, size = 32.dp, glyph = 18.dp)
                    Words(title, detail, isFailed, singleLine = false, Modifier.weight(1f))
                    DismissButton(isFailed, onDismiss)
                }
                // Under the words, not the icon.
                Box(Modifier.padding(start = if (large) 0.dp else 44.dp)) { action() }
            }
        }
    }
}

@Composable
private fun Downloading(phase: AskSeriesDownloadPhase.Downloading, onCancel: () -> Unit) {
    val large = isAccessibilityTextSize()
    val words: @Composable (Modifier) -> Unit = { modifier ->
        Column(
            modifier.semantics(mergeDescendants = true) {},
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Text(phase.title, style = Typography.subhead.copy(fontWeight = FontWeight.SemiBold), color = Palette.ink)
            Text(phase.detail, style = Typography.footnote, color = Palette.inkSecondary)
            phase.fraction?.let { fraction ->
                val shown = fraction.coerceIn(0.0, 1.0)
                ProgressBar(shown, Modifier.fillMaxWidth().progressSemantics(shown.toFloat()))
            }
        }
    }
    val cancel: @Composable () -> Unit = {
        AskPill(
            AskAICopy.CANCEL, onCancel,
            style = PillStyle.OUTLINED, minHeight = 40.dp,
            modifier = Modifier.testTag("ask.seriesDownloadCancel"),
        )
    }
    if (large) {
        Column(Modifier.testTag("ask.seriesDownloading"), verticalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
            words(Modifier.fillMaxWidth())
            cancel()
        }
    } else {
        Row(
            Modifier.testTag("ask.seriesDownloading"),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(Metrics.spacing12),
        ) {
            // E-Ink mode has no turning mark to draw; the title says it.
            if (!Palette.isEInk) {
                Box(Modifier.size(32.dp).background(Palette.neutralTint, CircleShape), contentAlignment = Alignment.Center) {
                    Turning(Palette.accentText, 16.dp)
                }
            }
            words(Modifier.weight(1f))
            cancel()
        }
    }
}

@Composable
private fun Words(title: String, detail: String?, isFailed: Boolean, singleLine: Boolean, modifier: Modifier = Modifier) {
    Column(modifier.semantics(mergeDescendants = true) {}, verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Text(
            title,
            style = Typography.subhead.copy(fontWeight = FontWeight.SemiBold),
            color = if (isFailed) Palette.bandWarningInk else Palette.ink,
            maxLines = if (singleLine) 1 else Int.MAX_VALUE,
            overflow = TextOverflow.Ellipsis,
        )
        if (!detail.isNullOrEmpty()) {
            Text(
                detail,
                style = Typography.footnote,
                color = Palette.inkSecondary,
                maxLines = if (singleLine) 1 else Int.MAX_VALUE,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

@Composable
private fun DismissButton(isFailed: Boolean, onDismiss: () -> Unit) {
    Box(
        Modifier
            .size(if (Palette.isEInk) EInk.target else 40.dp)
            .clip(CircleShape)
            .clickable(role = Role.Button, onClick = onDismiss)
            .semantics { contentDescription = AskAICopy.NUDGE_CLOSE }
            .testTag("ask.seriesDownloadDismiss"),
        contentAlignment = Alignment.Center,
    ) {
        Icon(
            painterResource(Symbols.xmark),
            contentDescription = null,
            tint = if (isFailed) Palette.bandWarningInk else Palette.inkSecondary,
            modifier = Modifier.size(20.dp),
        )
    }
}

/** A small mark that turns while something is under way, and stands still for a still picture of it. */
@Composable
private fun Turning(color: Color, size: Dp) {
    if (LocalAskMotion.current) {
        CircularProgressIndicator(color = color, strokeWidth = 2.dp, modifier = Modifier.size(size))
        return
    }
    Canvas(Modifier.size(size)) {
        val stroke = 2.dp.toPx()
        drawArc(
            color,
            startAngle = -90f,
            sweepAngle = 270f,
            useCenter = false,
            topLeft = Offset(stroke / 2, stroke / 2),
            size = Size(this.size.width - stroke, this.size.height - stroke),
            style = Stroke(stroke),
        )
    }
}
