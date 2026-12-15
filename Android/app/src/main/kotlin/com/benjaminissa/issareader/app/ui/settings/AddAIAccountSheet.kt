package com.benjaminissa.issareader.app.ui.settings

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.ask.AskAICopy
import com.benjaminissa.issareader.app.ui.ask.AskCircleIcon
import com.benjaminissa.issareader.app.ui.ask.CircleTints
import com.benjaminissa.issareader.app.ui.ask.PlaceCardRadius
import com.benjaminissa.issareader.app.ui.ask.SheetGrabber
import com.benjaminissa.issareader.app.ui.ask.TextAction
import com.benjaminissa.issareader.ask.ProviderKind
import com.benjaminissa.issareader.ui.EInk
import com.benjaminissa.issareader.ui.Metrics
import com.benjaminissa.issareader.ui.Palette
import com.benjaminissa.issareader.ui.PaperSheet
import com.benjaminissa.issareader.ui.Symbols
import com.benjaminissa.issareader.ui.SystemText

/** Which OpenAI connection the reader already has, that the other option would replace. */
internal enum class AddAccountReplaces { CHATGPT, KEY }

/**
 * Add an AI account: Swift's `AddAIAccountSheet.swift`, as a modal bottom
 * sheet with its drag handle. Four ways in — a ChatGPT plan, an OpenAI key,
 * an Anthropic key, a server of the reader's own — and Anthropic's says why
 * it needs a key. Each leads to a page that shows what it sends before
 * anything is connected.
 *
 * @param replaces the OpenAI connection already there, if there is one: the
 *   other OpenAI option then says it replaces it, since a key and a sign-in
 *   are never both kept.
 * @param onServer the OpenAI-compatible server's page.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun AddAIAccountSheet(
    onDismiss: () -> Unit,
    onChatGpt: () -> Unit,
    onKey: (ProviderKind) -> Unit,
    replaces: AddAccountReplaces? = null,
    onServer: () -> Unit = {},
) {
    PaperSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        // Drawn inside the content, on the sheet's own surface.
        dragHandle = {},
        contentColor = Palette.ink,
    ) {
        AddAIAccountContent(onDismiss, onChatGpt, onKey, replaces, onServer = onServer)
    }
}

/** The sheet's drawing, for a screenshot to show without the sheet around it. */
@Composable
internal fun AddAIAccountContent(
    onDismiss: () -> Unit,
    onChatGpt: () -> Unit,
    onKey: (ProviderKind) -> Unit,
    replaces: AddAccountReplaces? = null,
    modifier: Modifier = Modifier,
    onServer: () -> Unit = {},
) {
    val uriHandler = LocalUriHandler.current
    Column(
        modifier
            .fillMaxWidth()
            .background(Palette.surface)
            .verticalScroll(rememberScrollState())
            .navigationBarsPadding()
            .padding(start = 20.dp, end = 20.dp, bottom = Metrics.spacing24)
            .testTag("screen.addAccount"),
        verticalArrangement = Arrangement.spacedBy(Metrics.spacing12),
    ) {
        SheetGrabber()
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(AskAICopy.ADD_TITLE, style = SystemText.title2, color = Palette.ink, modifier = Modifier.weight(1f))
            Box(
                Modifier
                    .size(if (Palette.isEInk) EInk.target else 44.dp)
                    .clip(CircleShape)
                    .clickable(role = Role.Button, onClick = onDismiss)
                    .semantics { contentDescription = AskAICopy.CANCEL },
                contentAlignment = Alignment.Center,
            ) {
                Icon(painterResource(Symbols.xmark), contentDescription = null, tint = Palette.inkSecondary, modifier = Modifier.size(24.dp))
            }
        }
        Text(AskAICopy.ADD_INTRO, style = SystemText.callout, color = Palette.inkSecondary)
        AccountOption(
            icon = Symbols.person,
            title = AskAICopy.ADD_CHATGPT_TITLE,
            subtitle = if (replaces == AddAccountReplaces.KEY) AskAICopy.REPLACES_KEY else AskAICopy.ADD_CHATGPT_SUB,
            onClick = onChatGpt,
            tag = "addAccount.chatgpt",
        )
        AccountOption(
            icon = Symbols.key,
            title = AskAICopy.addKeyTitle(ProviderKind.OPENAI),
            subtitle = if (replaces == AddAccountReplaces.CHATGPT) AskAICopy.REPLACES_CHATGPT else AskAICopy.addKeySub(ProviderKind.OPENAI),
            onClick = { onKey(ProviderKind.OPENAI) },
            tag = "addAccount.openaiKey",
        )
        AccountOption(
            icon = Symbols.key,
            title = AskAICopy.addKeyTitle(ProviderKind.ANTHROPIC),
            subtitle = AskAICopy.addKeySub(ProviderKind.ANTHROPIC),
            onClick = { onKey(ProviderKind.ANTHROPIC) },
            tag = "addAccount.anthropicKey",
        ) {
            WhyAKeyNote(links = listOf(AskAICopy.WHY to AskAICopy.WHY_URL), onOpen = uriHandler::openUri)
        }
        AccountOption(
            icon = Symbols.serverRack,
            title = AskAICopy.ADD_SERVER_TITLE,
            subtitle = AskAICopy.ADD_SERVER_SUB,
            onClick = onServer,
            tag = "addAccount.openAICompatible",
        )
        Row(Modifier.padding(top = Metrics.spacing4), horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.Top) {
            Icon(painterResource(Symbols.arrowUpRight), contentDescription = null, tint = Palette.inkSecondary, modifier = Modifier.padding(top = 2.dp).size(16.dp))
            Text(AskAICopy.ADD_FOOTER, style = SystemText.subheadline, color = Palette.inkSecondary)
        }
        Spacer(Modifier.height(Metrics.spacing8))
    }
}

/** One way in: its mark, name and cost, the whole card one button. */
@Composable
private fun AccountOption(
    icon: Int,
    title: String,
    subtitle: String,
    onClick: () -> Unit,
    tag: String,
    below: (@Composable () -> Unit)? = null,
) {
    val shape = RoundedCornerShape(if (Palette.isEInk) EInk.radius else PlaceCardRadius)
    Column(
        Modifier
            .fillMaxWidth()
            .clip(shape)
            .border(if (Palette.isEInk) EInk.outline else 1.dp, if (Palette.isEInk) Palette.ink else Palette.border, shape),
    ) {
        Row(
            Modifier
                .fillMaxWidth()
                .clickable(role = Role.Button, onClick = onClick)
                .heightIn(min = 72.dp)
                .padding(horizontal = 16.dp, vertical = 14.dp)
                .semantics(mergeDescendants = true) {}
                .testTag(tag),
            horizontalArrangement = Arrangement.spacedBy(Metrics.spacing12),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            AskCircleIcon(icon, CircleTints.accent, size = 36.dp, glyph = 20.dp)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(title, style = SystemText.headline, color = Palette.ink)
                Text(subtitle, style = SystemText.subheadline, color = Palette.inkSecondary)
            }
            Icon(painterResource(Symbols.chevronRight), contentDescription = null, tint = Palette.symbolTertiary, modifier = Modifier.size(20.dp))
        }
        if (below != null) {
            Box(Modifier.padding(start = 14.dp, end = 14.dp, bottom = 14.dp)) { below() }
        }
    }
}

/**
 * Why Claude needs a key, on a raised inset: Anthropic does not let other
 * apps sign in with a Claude plan. Its links follow it.
 */
@Composable
internal fun WhyAKeyNote(links: List<Pair<String, String>>, onOpen: (String) -> Unit, modifier: Modifier = Modifier) {
    val shape = RoundedCornerShape(if (Palette.isEInk) EInk.radius else 14.dp)
    Column(
        modifier
            .fillMaxWidth()
            .clip(shape)
            .background(Palette.surfaceRaised)
            .then(if (Palette.isEInk) Modifier.border(EInk.outline, Palette.ink, shape) else Modifier)
            .padding(start = 14.dp, end = 14.dp, top = 12.dp, bottom = 4.dp)
            .testTag("addAccount.anthropicNote"),
    ) {
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.Top) {
            Icon(painterResource(Symbols.infoCircle), contentDescription = null, tint = Palette.inkSecondary, modifier = Modifier.padding(top = 2.dp).size(18.dp))
            Column {
                Text(AskAICopy.ANTHROPIC_WHY, style = SystemText.subheadline, color = Palette.ink)
                Row(horizontalArrangement = Arrangement.spacedBy(Metrics.spacing16)) {
                    for ((title, url) in links) {
                        TextAction(title, { onOpen(url) }, weight = FontWeight.SemiBold)
                    }
                }
            }
        }
    }
}
