package com.benjaminissa.issareader.app.ui.settings

import android.content.ClipboardManager
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.ask.AskAICopy
import com.benjaminissa.issareader.app.ask.AskCoordinator
import com.benjaminissa.issareader.app.ask.AskDevice
import com.benjaminissa.issareader.app.ui.ask.AskCard
import com.benjaminissa.issareader.app.ui.ask.AskDisclosure
import com.benjaminissa.issareader.app.ui.ask.AskDisclosureBand
import com.benjaminissa.issareader.app.ui.ask.AskPill
import com.benjaminissa.issareader.app.ui.ask.Fact
import com.benjaminissa.issareader.app.ui.ask.FactRow
import com.benjaminissa.issareader.app.ui.ask.GovernedLine
import com.benjaminissa.issareader.app.ui.ask.LinkedText
import com.benjaminissa.issareader.app.ui.ask.PillStyle
import com.benjaminissa.issareader.app.ask.LinkedSentence
import com.benjaminissa.issareader.ask.ProviderKind
import com.benjaminissa.issareader.ask.ProviderModel
import com.benjaminissa.issareader.ask.modelGroups
import com.benjaminissa.issareader.core.diagnostics.IssaLog
import com.benjaminissa.issareader.ui.EInk
import com.benjaminissa.issareader.ui.Metrics
import com.benjaminissa.issareader.ui.Palette
import com.benjaminissa.issareader.ui.SectionHeaderText
import com.benjaminissa.issareader.ui.Symbols
import com.benjaminissa.issareader.ui.SystemText
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

/*
 * Adding an API key: Swift's `ProviderKeyEntry.swift` (13, 16, 17), and the
 * model and default after it (14, 18). What the key will be used for comes
 * first — what is sent, to whom, on whose bill, whose policy — then the key,
 * checked with the provider, then the model, and only on "Agree and Add Key"
 * is anything saved.
 *
 * The key is held only in this screen's memory while it is being added: not
 * in saved instance state, which the system can write to disk.
 */

/**
 * A key the Keystore would not seal. Nothing is ever kept unsealed, so it was
 * not added; a restart is what most often brings the Keystore back.
 */
internal const val KEY_NOT_SAVED =
    "The key couldn't be saved securely on this device, so it wasn't added. Restart the device and try again."

/** A key registered here whose sealed copy no longer opens: entered again, nothing deleted. */
internal fun keyUnreadable(kind: ProviderKind, noun: String = AskDevice.noun): String = if (kind == ProviderKind.OPENAI_COMPATIBLE) {
    "The key for your AI server can't be read on this $noun any more. Enter it again to keep using it."
} else {
    "Your ${kind.displayName} key can't be read on this $noun any more. Enter it again to keep using it."
}

/** A ChatGPT sign-in whose sealed session no longer opens: signed in again, nothing deleted. */
internal fun signInUnreadable(noun: String = AskDevice.noun): String =
    "Your ChatGPT sign-in can't be read on this $noun any more. Sign in again to keep using it."

/** A ChatGPT sign-in that could not be sealed. Nothing is kept unsealed, so the reader is not signed in. */
internal fun signInNotSaved(noun: String = AskDevice.noun): String =
    "Your ChatGPT sign-in couldn't be saved on this $noun. Try again."

/** Where adding a key has got to. Paste, check, choose a model and agree: nothing is saved before the last. */
private sealed interface KeyStep {
    data object Enter : KeyStep
    data object Checking : KeyStep
    data class Choose(val models: List<ProviderModel>) : KeyStep
}

/**
 * One provider's key, from the first word to the agreement.
 *
 * @param onDone the key is saved: back to Ask AI.
 */
@Composable
internal fun ProviderKeyEntry(kind: ProviderKind, coordinator: AskCoordinator, onBack: () -> Unit, onDone: () -> Unit) {
    var key by remember(kind) { mutableStateOf("") }
    // The key the provider accepted. Saved in place of the field, which could
    // be edited after the check.
    var checked by remember(kind) { mutableStateOf("") }
    var step by remember(kind) { mutableStateOf<KeyStep>(KeyStep.Enter) }
    // A key this phone can no longer read says so as the screen opens.
    var problem by remember(kind) { mutableStateOf(if (coordinator.keys.needsKeyAgain(kind)) keyUnreadable(kind) else null) }
    // Whether the problem is the provider refusing the key: the field is
    // outlined in the alert colour for that one.
    var refused by remember(kind) { mutableStateOf(false) }
    var chosen by remember(kind) { mutableStateOf<ProviderModel?>(null) }
    // Whether "Other models" is unfolded: decided as the list arrives, and
    // the reader's from then on.
    var othersOpen by remember(kind) { mutableStateOf(false) }
    // A new account starts as the default; a key that replaces one — a new
    // key, one entered again, a key in place of a sign-in — starts where the
    // reader left the default, and keeps its switch as it was.
    var makeDefault by remember(kind) {
        mutableStateOf(if (coordinator.isReplacement(kind)) coordinator.isStoredDefault(kind) else true)
    }
    val scope = rememberCoroutineScope()
    val context = LocalContext.current

    fun check() {
        val candidate = key.trim()
        if (candidate.isEmpty()) return
        problem = null
        refused = false
        step = KeyStep.Checking
        scope.launch {
            try {
                val models = coordinator.models(kind, candidate)
                checked = candidate
                // A reader already connected keeps the model they chose.
                chosen = coordinator.modelToTick(kind, models)
                othersOpen = kind.modelGroups(models, chosen).othersStartOpen
                step = KeyStep.Choose(models)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (failure: Exception) {
                problem = failure.catalogMessage(kind)
                refused = failure == com.benjaminissa.issareader.ask.ProviderCatalog.Failure.KeyRefused
                step = KeyStep.Enter
            }
        }
    }

    when (val current = step) {
        is KeyStep.Choose -> {
            // Back from the models is back to the key, which is still there.
            BackHandler { step = KeyStep.Enter }
            SettingsPage(
                title = AskAICopy.MODEL_TITLE,
                onBack = { step = KeyStep.Enter },
                largeTitle = false,
                listTag = "screen.aiKey",
                // Everything that finishes the page, fixed under the list
                // rather than at the end of it.
                bottomBar = {
                    AskPinnedBar(
                        details = {
                            MakeDefaultSwitch(kind.displayName, makeDefault) { makeDefault = it }
                            KeyConsent(AskAICopy.keyConsent(kind))
                            SearchModelDisclosure(coordinator.searchModelDisclosure(kind))
                        },
                    ) {
                        AskPill(
                            AskAICopy.KEY_AGREE,
                            onClick = {
                                val model = chosen ?: return@AskPill
                                // Stored only now.
                                if (checked.isNotEmpty() && coordinator.registerKey(kind, checked, model, makeDefault)) {
                                    key = ""
                                    checked = ""
                                    onDone()
                                } else {
                                    problem = KEY_NOT_SAVED
                                    refused = false
                                    step = KeyStep.Enter
                                }
                            },
                            enabled = chosen != null,
                            fillWidth = true,
                            modifier = Modifier.testTag("aiKey.agree"),
                        )
                    }
                },
            ) {
                modelChoices(kind, current.models, chosen, onChoose = { chosen = it }, othersOpen, onOthersOpen = { othersOpen = it })
            }
        }
        KeyStep.Enter, KeyStep.Checking -> {
            val checking = current == KeyStep.Checking
            val uriHandler = LocalUriHandler.current
            SettingsPage(title = AskAICopy.keyTitle(kind), onBack = onBack, largeTitle = false, listTag = "screen.aiKey") {
                item(key = "aiKey.what") {
                    Column(
                        Modifier.fillMaxWidth().padding(horizontal = Metrics.screenMargin).padding(top = Metrics.spacing8),
                        verticalArrangement = Arrangement.spacedBy(Metrics.spacing12),
                    ) {
                        if (kind == ProviderKind.ANTHROPIC) {
                            WhyAKeyNote(
                                links = listOfNotNull(
                                    AskAICopy.WHY to AskAICopy.WHY_URL,
                                    AskAICopy.getKeyUrl(kind)?.let { AskAICopy.HOW_TO_GET_KEY to it },
                                ),
                                onOpen = uriHandler::openUri,
                            )
                        }
                        SendsCard(
                            band = AskDisclosure.key(kind),
                            facts = listOf(Fact(Symbols.creditcard, AskAICopy.keyFactCost(kind)), Fact(Symbols.clock, AskAICopy.FACT_WHEN)),
                            governed = AskAICopy.governedOne(kind),
                        )
                    }
                }
                item(key = "aiKey.enter") {
                    KeyFieldSection(
                        kind = kind,
                        key = key,
                        onKey = { key = it },
                        checking = checking,
                        problem = problem,
                        refused = refused,
                        onPaste = {
                            context.getSystemService(ClipboardManager::class.java)?.let { board ->
                                pasteKey(board)?.let { key = it }
                            }
                        },
                        onCheck = ::check,
                    )
                }
            }
        }
    }
}

/**
 * The card that says what a connection sends, on whose bill, and whose
 * policy governs it — the key pages', the ChatGPT page's and Manage's.
 */
@Composable
internal fun SendsCard(
    band: AskDisclosure,
    facts: List<Fact>,
    governed: LinkedSentence,
    modifier: Modifier = Modifier,
    top: (@Composable () -> Unit)? = null,
) {
    AskCard(modifier.testTag("aiKey.sends")) {
        top?.invoke()
        AskDisclosureBand(band)
        Column(verticalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
            for (fact in facts) FactRow(fact.icon, fact.text)
        }
        GovernedLine(governed)
    }
}

/** "Your key": the field, Paste and Check Key, what went wrong, and where to make one. */
@Composable
private fun KeyFieldSection(
    kind: ProviderKind,
    key: String,
    onKey: (String) -> Unit,
    checking: Boolean,
    problem: String?,
    refused: Boolean,
    onPaste: () -> Unit,
    onCheck: () -> Unit,
) {
    // Neither the field nor Paste while the key is being checked: what is
    // checked is what is saved.
    val alert = refused && problem != null
    Column(
        Modifier.fillMaxWidth().padding(horizontal = Metrics.screenMargin),
        verticalArrangement = Arrangement.spacedBy(Metrics.spacing12),
    ) {
        SectionHeaderText(AskAICopy.KEY_HEADER, Modifier.padding(start = 16.dp, top = Metrics.spacing16))
        OutlinedTextField(
            value = key,
            onValueChange = onKey,
            modifier = Modifier
                .fillMaxWidth()
                .testTag("aiKey.field")
                .semantics { contentDescription = AskAICopy.KEY_FIELD_LABEL },
            enabled = !checking,
            singleLine = true,
            label = { Text(AskAICopy.KEY_FIELD_LABEL) },
            placeholder = { Text(AskAICopy.keyPlaceholder(kind), color = Palette.inkSecondary) },
            isError = alert,
            textStyle = SystemText.body.copy(color = Palette.ink),
            visualTransformation = PasswordVisualTransformation(),
            keyboardOptions = KeyboardOptions(
                capitalization = KeyboardCapitalization.None,
                autoCorrectEnabled = false,
                keyboardType = KeyboardType.Password,
                imeAction = ImeAction.Go,
            ),
            keyboardActions = KeyboardActions(onGo = { if (key.isNotBlank() && !checking) onCheck() }),
            shape = keyFieldShape(),
            colors = keyFieldColors(),
        )
        problem?.let { ProblemLine(it) }
        Row(horizontalArrangement = Arrangement.spacedBy(Metrics.spacing12)) {
            AskPill(AskAICopy.PASTE, onPaste, style = PillStyle.OUTLINED, enabled = !checking, modifier = Modifier.testTag("aiKey.paste"))
            AskPill(
                AskAICopy.CHECK_KEY,
                onCheck,
                enabled = key.isNotBlank() && !checking,
                working = checking,
                modifier = Modifier.weight(1f).testTag("aiKey.check"),
            )
        }
        LinkedText(
            AskAICopy.keyFooter(kind),
            SystemText.footnote,
            Palette.inkSecondary,
            Modifier.padding(horizontal = Metrics.spacing16),
        )
    }
}

/** The corner every field of the key and server pages is rounded to. */
@Composable
internal fun keyFieldShape() = androidx.compose.foundation.shape.RoundedCornerShape(if (Palette.isEInk) EInk.radius else 14.dp)

/** The colours of every field on the key and server pages, the alert's when the provider refused what was in it. */
@Composable
internal fun keyFieldColors() = OutlinedTextFieldDefaults.colors(
    focusedBorderColor = if (Palette.isEInk) Palette.ink else Palette.tangerinePressed,
    unfocusedBorderColor = if (Palette.isEInk) Palette.ink else Palette.borderStrong,
    focusedLabelColor = if (Palette.isEInk) Palette.ink else Palette.accentText,
    unfocusedLabelColor = Palette.inkSecondary,
    cursorColor = Palette.tangerine,
    errorBorderColor = Palette.alert,
    errorLabelColor = Palette.alert,
    errorCursorColor = Palette.alert,
    focusedContainerColor = Palette.paper,
    unfocusedContainerColor = Palette.paper,
    errorContainerColor = Palette.paper,
    disabledContainerColor = Palette.paper,
    disabledTextColor = Palette.inkSecondary,
    disabledBorderColor = Palette.border,
    disabledLabelColor = Palette.inkSecondary,
)

/** What went wrong, in the alert's colour, under the field it is about. */
@Composable
internal fun ProblemLine(sentence: String) {
    Row(
        Modifier.testTag("aiKey.problem").semantics(mergeDescendants = true) {},
        horizontalArrangement = Arrangement.spacedBy(Metrics.spacing8),
        verticalAlignment = Alignment.Top,
    ) {
        Icon(painterResource(Symbols.exclamationmarkTriangle), contentDescription = null, tint = Palette.alert, modifier = Modifier.padding(top = 1.dp).size(18.dp))
        Text(sentence, style = SystemText.subheadline, color = Palette.alert)
    }
}

/**
 * Takes a key off the clipboard, and the clipboard's copy of it away: a key
 * left there is readable by the next app that is allowed to look.
 */
internal fun pasteKey(board: ClipboardManager): String? {
    val text = try {
        board.primaryClip?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.text?.toString()?.trim()
    } catch (error: SecurityException) {
        IssaLog.info("ask key paste refused", mapOf("error" to error.javaClass.simpleName))
        null
    }
    if (text.isNullOrEmpty()) return null
    try {
        board.clearPrimaryClip()
    } catch (error: SecurityException) {
        IssaLog.info("ask key clipboard not cleared", mapOf("error" to error.javaClass.simpleName))
    }
    return text
}
