package com.benjaminissa.issareader.app.ui.reader

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.dropShadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.shadow.Shadow
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.DpOffset
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.app.reader.wayBackTitle
import com.benjaminissa.issareader.ui.EInk
import com.benjaminissa.issareader.ui.Metrics
import com.benjaminissa.issareader.ui.Symbols
import com.benjaminissa.issareader.ui.Typography
import com.benjaminissa.issareader.ui.color

/**
 * The way back from a linked place, over the foot of the page: "Back to page
 * 41".
 *
 * On show from the moment the link lands, controls or no controls, since it is
 * what says the reader's own place has not been lost; once they turn a page or
 * put the controls away it keeps the controls' company. On the page's own
 * surface, as the selection's capsule is, and never at the same time as it.
 */
@Composable
internal fun WayBackPill(model: ReaderModel, modifier: Modifier = Modifier) {
    val title = model.wayBackTitle ?: return
    if (!(model.chromeVisible || model.links.hasJustLanded) || model.selection != null || model.links.note != null) return
    val theme = model.style.theme
    Row(
        modifier
            .then(
                if (theme.isEInk) {
                    Modifier
                } else {
                    Modifier.dropShadow(CircleShape, Shadow(radius = 12.dp, color = Color.Black.copy(alpha = 0.15f), offset = DpOffset(0.dp, 4.dp)))
                },
            )
            .clip(CircleShape)
            .background(theme.background.color, CircleShape)
            .border(if (theme.isEInk) EInk.outline else 1.dp, theme.ink(0.15).color, CircleShape)
            .clickable(role = Role.Button) { model.links.goBack() }
            .heightIn(min = EInk.target)
            .padding(start = Metrics.spacing12, end = Metrics.spacing16, top = Metrics.spacing4, bottom = Metrics.spacing4)
            .testTag("reader.wayBack"),
        horizontalArrangement = Arrangement.spacedBy(Metrics.spacing4),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(painterResource(Symbols.chevronLeft), contentDescription = null, tint = theme.text.color, modifier = Modifier.size(20.dp))
        Text(title, style = Typography.callout, color = theme.text.color)
    }
}
