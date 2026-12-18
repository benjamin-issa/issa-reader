package com.benjaminissa.issareader.app.ui.ask

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.withLink
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.ask.AskAICopy
import com.benjaminissa.issareader.app.ask.LinkedSentence
import com.benjaminissa.issareader.ask.ProviderKind
import com.benjaminissa.issareader.ui.EInk
import com.benjaminissa.issareader.ui.Metrics
import com.benjaminissa.issareader.ui.Palette
import com.benjaminissa.issareader.ui.PaperSwitch
import com.benjaminissa.issareader.ui.Symbols
import com.benjaminissa.issareader.ui.SystemText
import com.benjaminissa.issareader.ui.WaitingIndicator
import com.benjaminissa.issareader.ui.einkOutline

/*
 * The pieces Ask AI's page is built from: Swift's `AskPlaceCard.swift`. A card
 * for each place a question can be answered — the same anatomy three times —
 * the account rows inside the accounts card, and the small parts the consent
 * and key pages share with them: fact rows, the governed-by line, the badge
 * and the pills.
 *
 * Every sentence about where something goes is drawn in `inkSecondary` or
 * darker, never `inkTertiary`: the design's 4.5:1 floor.
 */

/** The corner a place card is rounded to. */
internal val PlaceCardRadius = 20.dp

/** A circle's colours: its ground and the glyph on it. */
internal data class CircleTint(val ground: Color, val ink: Color)

internal object CircleTints {
    val device: CircleTint @Composable get() = CircleTint(Palette.bandDevice, Palette.bandDeviceInk)
    val accent: CircleTint @Composable get() = CircleTint(Palette.accentTint, Palette.accentDeep)
    val neutral: CircleTint @Composable get() = CircleTint(Palette.neutralTint, Palette.inkSecondary)
}

/** A glyph in a circle, the place's mark. E-Ink mode outlines the circle in place of its tint. */
@Composable
internal fun AskCircleIcon(icon: Int, tint: CircleTint, size: Dp = 40.dp, glyph: Dp = 22.dp) {
    Box(
        Modifier
            .size(size)
            .clip(CircleShape)
            .background(tint.ground)
            .einkOutline(CircleShape),
        contentAlignment = Alignment.Center,
    ) {
        Icon(painterResource(icon), contentDescription = null, tint = tint.ink, modifier = Modifier.size(glyph))
    }
}

/** "DEFAULT", outlined in the accent beside the default place's name. */
@Composable
internal fun DefaultBadge(modifier: Modifier = Modifier) {
    Text(
        AskAICopy.BADGE_DEFAULT,
        style = SystemText.footnote.copy(fontSize = SystemText.footnote.fontSize * (11f / 13f), fontWeight = FontWeight.Bold, letterSpacing = SystemText.footnote.fontSize * 0.03f),
        color = Palette.accentText,
        maxLines = 1,
        modifier = modifier
            .border(1.dp, if (Palette.isEInk) Palette.ink else Palette.tangerinePressed, CircleShape)
            .padding(horizontal = 8.dp, vertical = 2.dp)
            .testTag("ask.badge.default"),
    )
}

/**
 * A fact about a place: its icon, and one short sentence.
 *
 * @param textTag the sentence's own test tag, where a test finds it by one.
 */
@Composable
internal fun FactRow(icon: Int, text: String, modifier: Modifier = Modifier, textTag: String? = null) {
    Row(modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.Top) {
        Icon(painterResource(icon), contentDescription = null, tint = Palette.inkSecondary, modifier = Modifier.padding(top = 1.dp).size(18.dp))
        Text(
            text,
            style = SystemText.subheadline,
            color = Palette.ink,
            modifier = Modifier.weight(1f).then(if (textTag != null) Modifier.testTag(textTag) else Modifier),
        )
    }
}

/** A fact as data, for a card to list. */
internal data class Fact(val icon: Int, val text: String)

/**
 * A sentence whose links are links: in the accent's text colour, opened in
 * the browser by the system's handler, and each its own TalkBack link.
 */
@Composable
internal fun LinkedText(sentence: LinkedSentence, style: TextStyle, color: Color, modifier: Modifier = Modifier) {
    val linkStyle = TextLinkStyles(
        SpanStyle(color = Palette.accentText, textDecoration = if (Palette.isEInk) TextDecoration.Underline else null),
    )
    val text: AnnotatedString = buildAnnotatedString {
        for (part in sentence.parts) {
            val url = part.url
            if (url == null) {
                append(part.text)
            } else {
                withLink(LinkAnnotation.Url(url, linkStyle)) { append(part.text) }
            }
        }
    }
    Text(text, style = style, color = color, modifier = modifier)
}

/** "Governed by …'s privacy policy.", with the policy linked, under a shield. */
@Composable
internal fun GovernedLine(sentence: LinkedSentence, modifier: Modifier = Modifier) {
    Row(modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(Metrics.spacing8), verticalAlignment = Alignment.Top) {
        Icon(painterResource(Symbols.checkmarkShield), contentDescription = null, tint = Palette.inkSecondary, modifier = Modifier.padding(top = 1.dp).size(16.dp))
        LinkedText(sentence, SystemText.footnote, Palette.inkSecondary, Modifier.weight(1f).testTag("ask.governed"))
    }
}

/** The ground every place card, consent card and key card is drawn on. */
@Composable
internal fun AskCard(modifier: Modifier = Modifier, spacing: Dp = Metrics.spacing12, content: @Composable ColumnScope.() -> Unit) {
    val shape = RoundedCornerShape(if (Palette.isEInk) EInk.radius else PlaceCardRadius)
    Column(
        modifier
            .fillMaxWidth()
            .clip(shape)
            .background(Palette.surface)
            .border(if (Palette.isEInk) EInk.outline else 1.dp, if (Palette.isEInk) Palette.ink else Palette.border, shape)
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(spacing),
        content = content,
    )
}

/**
 * One place a question can be answered: its mark, title, the DEFAULT badge,
 * subtitle and trailing control; then the band that says what it is sent,
 * and [bandNote] under it when the place cannot answer yet; then its facts and whose policy governs it. [content] follows: the accounts
 * card's rows.
 *
 * @param bandSentence the one line the band says what is sent in, in place
 *   of its labels ([AskDisclosureBand]'s `sentence`); null keeps the labels.
 *
 * TalkBack reads the header as one element — title, default, subtitle — the
 * band as another, and the trailing control as its own.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun AskPlaceCard(
    icon: Int,
    tint: CircleTint,
    title: String,
    subtitle: String,
    modifier: Modifier = Modifier,
    isDefault: Boolean = false,
    trailing: (@Composable RowScope.() -> Unit)? = null,
    band: AskDisclosure? = null,
    bandSentence: String? = null,
    bandNote: String? = null,
    facts: List<Fact> = emptyList(),
    governed: LinkedSentence? = null,
    content: @Composable ColumnScope.() -> Unit = {},
) {
    AskCard(modifier) {
        Row(horizontalArrangement = Arrangement.spacedBy(Metrics.spacing12), verticalAlignment = Alignment.CenterVertically) {
            AskCircleIcon(icon, tint)
            Column(
                Modifier
                    .weight(1f)
                    .semantics(mergeDescendants = true) {
                        heading()
                        if (isDefault) stateDescription = AskAICopy.MENU_DEFAULT_SUB
                    },
                verticalArrangement = Arrangement.spacedBy(2.dp),
            ) {
                FlowRow(horizontalArrangement = Arrangement.spacedBy(Metrics.spacing8), verticalArrangement = Arrangement.spacedBy(2.dp), itemVerticalAlignment = Alignment.CenterVertically) {
                    Text(title, style = SystemText.headline, color = Palette.ink)
                    if (isDefault) DefaultBadge()
                }
                Text(subtitle, style = SystemText.footnote, color = Palette.inkSecondary)
            }
            trailing?.invoke(this)
        }
        band?.let { AskDisclosureBand(it, sentence = bandSentence) }
        // What the place needs before it can answer, said in ink.
        bandNote?.let { Text(it, style = SystemText.footnote, color = Palette.ink, modifier = Modifier.testTag("ask.card.note")) }
        if (facts.isNotEmpty()) {
            Column(verticalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
                for (fact in facts) FactRow(fact.icon, fact.text)
            }
        }
        governed?.let { GovernedLine(it) }
        content()
    }
}

/** The kinds of pill the pages act with. */
internal enum class PillStyle {
    /** The page's one step forward: filled in the accent. */
    FILLED,

    /** A small action inside a card: the pale accent, its text deep. */
    TINTED,

    /** The second choice beside a filled pill: outlined, on the surface. */
    OUTLINED,
}

/**
 * A pill that acts. E-Ink mode draws every kind as an outline with ink text,
 * since a panel has no accent to fill with.
 */
@Composable
internal fun AskPill(
    title: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    style: PillStyle = PillStyle.FILLED,
    icon: Int? = null,
    enabled: Boolean = true,
    fillWidth: Boolean = false,
    minHeight: Dp = 48.dp,
    working: Boolean = false,
    horizontalPadding: Dp = if (style == PillStyle.TINTED) 14.dp else 18.dp,
) {
    val eink = Palette.isEInk
    val (ground, label) = when {
        eink -> Palette.paper to (if (enabled) Palette.ink else Palette.inkTertiary)
        // The step forward keeps its fill when it cannot be pressed yet, as
        // the app's primary button does; TalkBack hears it as disabled.
        style == PillStyle.FILLED -> Palette.accentText to Palette.surface
        !enabled -> Palette.surface to Palette.inkSecondary
        style == PillStyle.TINTED -> Palette.accentTint to Palette.accentDeep
        else -> Palette.surface to Palette.ink
    }
    val outlined = eink || style == PillStyle.OUTLINED
    Row(
        modifier
            .then(if (fillWidth) Modifier.fillMaxWidth() else Modifier)
            .heightIn(min = if (eink) maxOf(minHeight, EInk.target) else minHeight)
            .clip(CircleShape)
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
            .background(ground)
            .then(if (outlined) Modifier.border(if (eink) EInk.outline else 1.dp, if (eink) Palette.ink else Palette.borderStrong, CircleShape) else Modifier)
            .padding(horizontal = horizontalPadding),
        horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (working) {
            WaitingIndicator(color = label, strokeWidth = 2.dp, size = 18.dp)
        } else {
            icon?.let { Icon(painterResource(it), contentDescription = null, tint = label, modifier = Modifier.size(18.dp)) }
        }
        if (!working || !eink) Text(
            title,
            style = SystemText.subheadline.copy(fontWeight = if (style == PillStyle.OUTLINED) FontWeight.Normal else FontWeight.SemiBold),
            color = label,
            maxLines = 1,
        )
    }
}

/** A word that acts, in the accent's text colour, with a target of its own: "How it works", "Cancel", "Remove". */
@Composable
internal fun TextAction(title: String, onClick: () -> Unit, modifier: Modifier = Modifier, color: Color = Palette.accentText, weight: FontWeight = FontWeight.Medium) {
    Box(
        modifier
            .heightIn(min = if (Palette.isEInk) EInk.target else 44.dp)
            .clip(RoundedCornerShape(Metrics.radiusSmall))
            .clickable(role = Role.Button, onClick = onClick)
            .padding(horizontal = 4.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            title,
            style = SystemText.subheadline.copy(fontWeight = weight, textDecoration = if (Palette.isEInk) TextDecoration.Underline else null),
            color = color,
            maxLines = 1,
        )
    }
}

/**
 * One of the four ways to connect an account, as the accounts card lists
 * them (Swift's `AskAccountMethod`): each is its own row, and its Add opens
 * its own page.
 *
 * @param tag the end of the Add row's test tag, `settings.ask.add.<tag>`.
 */
internal enum class AccountMethod(val kind: ProviderKind, val isChatGptSignIn: Boolean, val tag: String) {
    CHATGPT(ProviderKind.OPENAI, isChatGptSignIn = true, tag = "chatgpt"),
    OPENAI_KEY(ProviderKind.OPENAI, isChatGptSignIn = false, tag = "openaiKey"),
    ANTHROPIC_KEY(ProviderKind.ANTHROPIC, isChatGptSignIn = false, tag = "anthropicKey"),

    /** A reader's own server, with a key or without one. */
    OPENAI_COMPATIBLE(ProviderKind.OPENAI_COMPATIBLE, isChatGptSignIn = false, tag = "openAICompatible"),
    ;

    val title: String
        get() = when {
            isChatGptSignIn -> AskAICopy.ADD_CHATGPT_TITLE
            this == OPENAI_COMPATIBLE -> AskAICopy.ADD_SERVER_TITLE
            else -> AskAICopy.addKeyTitle(kind)
        }

    /** What it costs, as the Add an AI account sheet says it. */
    val subtitle: String
        get() = when {
            isChatGptSignIn -> AskAICopy.ADD_CHATGPT_SUB
            this == OPENAI_COMPATIBLE -> AskAICopy.ADD_SERVER_SUB
            else -> AskAICopy.addKeySub(kind)
        }

    /** The mark its rows are drawn with: a server for a reader's own, a key for a key. */
    val symbol: Int get() = if (this == OPENAI_COMPATIBLE) Symbols.serverRack else Symbols.key
}

/**
 * One way to connect, as the accounts card lists it.
 *
 * @param subtitle what it is connected with and which model; what to do; or,
 *   not connected, what it costs or what it replaces.
 * @param connected whether a key or a sign-in reads back for it this way.
 * @param needsAgain whether one was saved here this way and no longer reads
 *   back: the subtitle is then in the alert colour, and the row opens the
 *   way to enter it again.
 */
internal data class AccountRowModel(
    val method: AccountMethod,
    val subtitle: String,
    val connected: Boolean,
    val isDefault: Boolean = false,
    val isOn: Boolean = true,
    val needsAgain: Boolean = false,
) {
    val kind: ProviderKind get() = method.kind

    /** The account's provider once there is one; the way to connect until then. */
    val title: String get() = if (connected || needsAgain) kind.displayName else method.title
}

/**
 * The account rows, on a raised inset with a hairline between them.
 *
 * A connected row is two controls and two TalkBack elements: the name and
 * subtitle, which open Manage, and after a hairline the switch that decides
 * whether Ask offers it. A row not connected is one button, Add, opening
 * that way's own page.
 */
@Composable
internal fun AccountRows(
    rows: List<AccountRowModel>,
    onOpen: (ProviderKind) -> Unit,
    onAdd: (AccountMethod) -> Unit,
    onToggle: (ProviderKind, Boolean) -> Unit,
    modifier: Modifier = Modifier,
) {
    val shape = RoundedCornerShape(if (Palette.isEInk) EInk.radius else 14.dp)
    Column(
        modifier
            .fillMaxWidth()
            .clip(shape)
            .background(Palette.surfaceRaised)
            .einkOutline(shape),
    ) {
        rows.forEachIndexed { index, row ->
            if (index > 0) {
                Box(
                    Modifier
                        .padding(start = if (Palette.isEInk) 0.dp else 54.dp)
                        .fillMaxWidth()
                        .heightIn(min = 1.dp, max = 1.dp)
                        .background(if (Palette.isEInk) Palette.ink else Palette.border),
                )
            }
            AccountRow(row, onOpen, onAdd, onToggle)
        }
    }
}

@Composable
private fun AccountRow(
    row: AccountRowModel,
    onOpen: (ProviderKind) -> Unit,
    onAdd: (AccountMethod) -> Unit,
    onToggle: (ProviderKind, Boolean) -> Unit,
) {
    val tag = "settings.ask.account.${row.kind.rawValue}"
    if (!row.connected) {
        // One button: Add, or — for a key or sign-in that no longer reads —
        // the way to enter it again.
        Row(
            Modifier
                .fillMaxWidth()
                .clickable(role = Role.Button, onClick = { onAdd(row.method) })
                .padding(horizontal = 12.dp, vertical = 10.dp)
                .heightIn(min = 44.dp)
                .semantics(mergeDescendants = true) {}
                .testTag(if (row.needsAgain) tag else "settings.ask.add.${row.method.tag}"),
            horizontalArrangement = Arrangement.spacedBy(10.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            AskCircleIcon(
                if (row.needsAgain && row.method != AccountMethod.OPENAI_COMPATIBLE) Symbols.person else row.method.symbol,
                if (row.needsAgain) CircleTints.accent else CircleTints.neutral,
                size = 32.dp,
                glyph = 17.dp,
            )
            AccountName(row, Modifier.weight(1f))
            if (row.needsAgain) {
                Icon(painterResource(Symbols.chevronRight), contentDescription = null, tint = Palette.symbolTertiary, modifier = Modifier.size(16.dp))
            } else {
                Text(
                    AskAICopy.ACCOUNT_ADD,
                    style = SystemText.subheadline.copy(fontWeight = FontWeight.SemiBold),
                    color = Palette.accentDeep,
                    modifier = Modifier
                        .clip(CircleShape)
                        .background(Palette.accentTint)
                        .einkOutline(CircleShape)
                        .heightIn(min = 34.dp)
                        .padding(horizontal = 14.dp, vertical = 7.dp),
                )
            }
        }
        return
    }
    Row(
        Modifier
            .fillMaxWidth()
            .padding(horizontal = 12.dp, vertical = 10.dp)
            .testTag(tag),
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Row(
            Modifier
                .weight(1f)
                .heightIn(min = 44.dp)
                .clip(RoundedCornerShape(Metrics.radiusSmall))
                .clickable(role = Role.Button, onClick = { onOpen(row.kind) })
                .semantics(mergeDescendants = true) {
                    if (row.isDefault) stateDescription = AskAICopy.MENU_DEFAULT_SUB
                }
                .testTag("$tag.manage"),
            horizontalArrangement = Arrangement.spacedBy(10.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            AskCircleIcon(if (row.method == AccountMethod.OPENAI_COMPATIBLE) Symbols.serverRack else Symbols.person, CircleTints.accent, size = 32.dp, glyph = 17.dp)
            AccountName(row, Modifier.weight(1f))
            Icon(painterResource(Symbols.chevronRight), contentDescription = null, tint = Palette.symbolTertiary, modifier = Modifier.size(16.dp))
        }
        Box(Modifier.width(1.dp).heightIn(min = 32.dp, max = 32.dp).background(if (Palette.isEInk) Palette.ink else Palette.borderStrong))
        PaperSwitch(
            checked = row.isOn,
            onCheckedChange = { onToggle(row.kind, it) },
            checkThumb = true,
            modifier = Modifier
                .semantics { contentDescription = AskAICopy.accountSwitch(row.kind) }
                .testTag("$tag.switch"),
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun AccountName(row: AccountRowModel, modifier: Modifier) {
    Column(modifier, verticalArrangement = Arrangement.spacedBy(2.dp)) {
        FlowRow(horizontalArrangement = Arrangement.spacedBy(Metrics.spacing8), verticalArrangement = Arrangement.spacedBy(2.dp), itemVerticalAlignment = Alignment.CenterVertically) {
            Text(row.title, style = SystemText.callout.copy(fontWeight = FontWeight.SemiBold), color = Palette.ink)
            // An Add row is not the account, even beside the other way into
            // the default's provider.
            if (row.isDefault && (row.connected || row.needsAgain)) DefaultBadge()
        }
        Text(
            row.subtitle,
            style = SystemText.footnote,
            color = if (row.needsAgain) Palette.alert else Palette.inkSecondary,
        )
    }
}
