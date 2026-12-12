package com.benjaminissa.issareader.app.ui.settings

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.ask.AIKeys
import com.benjaminissa.issareader.app.ask.AskAICopy
import com.benjaminissa.issareader.app.ask.AskCoordinator
import com.benjaminissa.issareader.app.ui.ask.AskCircleIcon
import com.benjaminissa.issareader.app.ui.ask.AskDisclosure
import com.benjaminissa.issareader.app.ui.ask.CardSection
import com.benjaminissa.issareader.app.ui.ask.CircleTints
import com.benjaminissa.issareader.app.ui.ask.DefaultBadge
import com.benjaminissa.issareader.app.ui.ask.Fact
import com.benjaminissa.issareader.ask.AskAnswerer
import com.benjaminissa.issareader.ask.OpenAiCompatibleThinking
import com.benjaminissa.issareader.ask.ProviderKind
import com.benjaminissa.issareader.ui.ButtonRow
import com.benjaminissa.issareader.ui.DialogTextButton
import com.benjaminissa.issareader.ui.LabeledRow
import com.benjaminissa.issareader.ui.Metrics
import com.benjaminissa.issareader.ui.NavigationRow
import com.benjaminissa.issareader.ui.Palette
import com.benjaminissa.issareader.ui.PaperAlertDialog
import com.benjaminissa.issareader.ui.PaperRowFrame
import com.benjaminissa.issareader.ui.PickerRow
import com.benjaminissa.issareader.ui.Symbols
import com.benjaminissa.issareader.ui.SystemText
import com.benjaminissa.issareader.ui.ToggleRow
import com.benjaminissa.issareader.ui.paperSection

/*
 * One connected account: Swift's `ProviderManagePage.swift` (20, 21, 22).
 * Whether Ask offers it and whether it is where questions start; the account
 * or key and its model; what it is sent, again; and the way to replace it or
 * let it go, each behind a question. A reader's own server is managed here
 * too: its address, its key or none, its model and its Thinking level, and
 * Edit Server in place of Replace Key.
 */

/**
 * @param onChangeModel Manage › Model.
 * @param onKey OpenAI's key page from a sign-in ("Use an API Key Instead"),
 *   or this provider's to replace its key.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun ProviderManagePage(
    kind: ProviderKind,
    coordinator: AskCoordinator,
    onBack: () -> Unit,
    onChangeModel: () -> Unit,
    onKey: () -> Unit,
) {
    LaunchedEffect(kind) { coordinator.refreshKeys() }
    // Whether this page has already gone back, so it goes back once.
    var left by remember(kind) { mutableStateOf(false) }
    val registration = coordinator.keys.registration(kind)
    if (registration == null) {
        // Signed out or removed under the page: nothing to manage.
        LaunchedEffect(Unit) {
            if (!left) {
                left = true
                onBack()
            }
        }
        return
    }
    val chatGptPlan = registration.isChatGptSignIn
    val isServer = kind == ProviderKind.OPENAI_COMPATIBLE
    val serverHost = ProviderKind.serverDisplayHost(registration.baseUrl)
    var confirming by rememberSaveable(kind) { mutableStateOf(false) }
    val isOn = coordinator.isProviderOn(kind)
    val isDefault = coordinator.defaultAnswerer == AskAnswerer.of(kind)
    // Read from the sign-in, or the sealed key, once as the page opens; kept
    // nowhere else.
    val account = remember(registration) { if (chatGptPlan) coordinator.signedInAccount(kind) else null }
    // The key unsealed off the main thread, and shown as "…" until it is.
    var masked by remember(registration) { mutableStateOf<String?>(null) }
    LaunchedEffect(registration) { masked = coordinator.maskedKey(kind) }

    SettingsPage(title = kind.displayName, onBack = onBack, largeTitle = false, listTag = "screen.aiKey") {
        item(key = "manage.header") {
            Row(
                Modifier
                    .fillMaxWidth()
                    .padding(horizontal = Metrics.screenMargin + 4.dp)
                    .padding(top = Metrics.spacing8)
                    .semantics(mergeDescendants = true) {
                        heading()
                        if (isDefault) stateDescription = AskAICopy.MENU_DEFAULT_SUB
                    },
                horizontalArrangement = Arrangement.spacedBy(Metrics.spacing12),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                AskCircleIcon(
                    when {
                        isServer -> Symbols.serverRack
                        chatGptPlan -> Symbols.person
                        else -> Symbols.key
                    },
                    CircleTints.accent,
                    size = 44.dp,
                    glyph = 24.dp,
                )
                Column(Modifier.weight(1f)) {
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(Metrics.spacing8), itemVerticalAlignment = Alignment.CenterVertically) {
                        Text(kind.displayName, style = SystemText.title3.copy(fontWeight = FontWeight.SemiBold), color = Palette.ink)
                        if (isDefault) DefaultBadge()
                    }
                    Text(
                        when {
                            isServer -> serverHost
                            chatGptPlan -> AskAICopy.MANAGE_SUB_CHATGPT
                            else -> AskAICopy.MANAGE_SUB_KEY
                        },
                        style = SystemText.subheadline,
                        color = Palette.inkSecondary,
                    )
                }
            }
        }
        paperSection(key = "manage.use") {
            row {
                ToggleRow(
                    AskAICopy.MANAGE_USE,
                    checked = isOn,
                    onCheckedChange = { coordinator.setProvider(kind, it) },
                    checkThumb = true,
                    modifier = Modifier.testTag("aiKey.use"),
                )
            }
            row {
                when {
                    isDefault -> LabeledRow(AskAICopy.MANAGE_DEFAULT, AskAICopy.MANAGE_DEFAULT_YES, Modifier.testTag("aiKey.default"))
                    isOn -> ButtonRow(
                        AskAICopy.MANAGE_MAKE_DEFAULT,
                        onClick = { coordinator.setDefaultAnswerer(AskAnswerer.of(kind)) },
                        modifier = Modifier.testTag("aiKey.makeDefault"),
                    )
                    // Off, it cannot be where questions start: said, not hidden.
                    else -> PaperRowFrame(Modifier.testTag("aiKey.makeDefault")) {
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            Text(AskAICopy.MANAGE_MAKE_DEFAULT, style = SystemText.body, color = Palette.inkTertiary)
                            Text(AskAICopy.MANAGE_MAKE_DEFAULT_OFF, style = SystemText.subheadline, color = Palette.inkSecondary)
                        }
                    }
                }
            }
        }
        paperSection(key = "manage.account") {
            if (isServer) {
                row { LabeledRow(AskAICopy.MANAGE_SERVER_ADDRESS, serverHost, Modifier.testTag("aiServer.address")) }
            }
            row {
                when {
                    chatGptPlan -> LabeledRow(AskAICopy.MANAGE_ACCOUNT, account ?: AskAICopy.CHATGPT_TITLE, Modifier.testTag("aiKey.account"))
                    isServer && registration.authMethod == AIKeys.AuthMethod.NO_KEY ->
                        LabeledRow(AskAICopy.MANAGE_KEY, AskAICopy.MANAGE_SERVER_KEY_NONE, Modifier.testTag("aiKey.key"))
                    else -> LabeledRow(AskAICopy.MANAGE_KEY, masked ?: "…", Modifier.testTag("aiKey.key"))
                }
            }
            row {
                NavigationRow(AskAICopy.MANAGE_MODEL, onChangeModel, modifier = Modifier.testTag("aiKey.changeModel"), value = registration.model.displayName)
            }
            if (isServer) {
                row {
                    PickerRow(
                        AskAICopy.MANAGE_THINKING,
                        selection = registration.thinking,
                        options = OpenAiCompatibleThinking.entries,
                        label = AskAICopy::thinkingLabel,
                        onSelect = coordinator::setThinking,
                        modifier = Modifier.testTag("aiServer.thinking"),
                    )
                }
            }
        }
        item(key = "manage.sends") {
            CardSection(AskAICopy.MANAGE_HEADER) {
                SendsCard(
                    band = if (isServer) AskDisclosure.server(serverHost) else AskDisclosure.provider(kind),
                    facts = listOf(
                        when {
                            isServer -> Fact(Symbols.serverRack, AskAICopy.SERVER_FACT_COST)
                            chatGptPlan -> Fact(Symbols.creditcard, AskAICopy.CHATGPT_FACT_COST)
                            else -> Fact(Symbols.creditcard, AskAICopy.keyFactCost(kind))
                        },
                    ),
                    governed = AskAICopy.governedOne(kind),
                )
            }
        }
        paperSection(
            key = "manage.change",
            footer = when {
                isServer -> AskAICopy.manageFooterServer()
                chatGptPlan -> AskAICopy.manageFooterSignIn()
                else -> AskAICopy.manageFooterKey()
            },
        ) {
            row {
                ButtonRow(
                    when {
                        isServer -> AskAICopy.MANAGE_EDIT_SERVER
                        chatGptPlan -> AskAICopy.USE_KEY_INSTEAD
                        else -> AskAICopy.REPLACE_KEY
                    },
                    onClick = onKey,
                    modifier = Modifier.testTag("aiKey.replace"),
                )
            }
            row {
                ButtonRow(
                    when {
                        isServer -> AskAICopy.MANAGE_REMOVE_SERVER
                        chatGptPlan -> AskAICopy.SIGN_OUT_CHATGPT
                        else -> AskAICopy.REMOVE_KEY
                    },
                    onClick = { confirming = true },
                    destructive = true,
                    modifier = Modifier.testTag("aiKey.remove"),
                )
            }
        }
    }

    if (confirming) {
        PaperAlertDialog(
            onDismissRequest = { confirming = false },
            title = {
                Text(
                    if (chatGptPlan) AskAICopy.SIGN_OUT_TITLE else AskAICopy.removeKeyTitle(kind),
                    style = SystemText.title3,
                    color = Palette.ink,
                )
            },
            text = {
                Text(
                    if (chatGptPlan) AskAICopy.SIGN_OUT_BODY else AskAICopy.removeKeyBody(kind),
                    style = SystemText.subheadline,
                    color = Palette.inkSecondary,
                )
            },
            confirmButton = {
                DialogTextButton(onClick = {
                    confirming = false
                    left = true
                    // Signed out or removed, and no longer anyone's default.
                    coordinator.removeKey(kind)
                    onBack()
                }) {
                    Text(
                        when {
                            isServer -> AskAICopy.MANAGE_REMOVE_SERVER
                            chatGptPlan -> AskAICopy.SIGN_OUT_CONFIRM
                            else -> AskAICopy.REMOVE_KEY
                        },
                        style = SystemText.subheadline.copy(fontWeight = FontWeight.SemiBold),
                        color = dialogButtonColor(destructive = true),
                        modifier = Modifier.testTag("aiKey.remove.confirm"),
                    )
                }
            },
            dismissButton = {
                DialogTextButton(onClick = { confirming = false }) {
                    Text(AskAICopy.CANCEL, style = SystemText.subheadline.copy(fontWeight = FontWeight.SemiBold), color = dialogButtonColor(destructive = false))
                }
            },
        )
    }
}
