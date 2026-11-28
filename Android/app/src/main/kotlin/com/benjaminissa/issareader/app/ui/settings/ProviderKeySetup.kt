package com.benjaminissa.issareader.app.ui.settings

import android.content.ClipboardManager
import androidx.activity.compose.LocalActivity
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsFocusedAsState
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import com.benjaminissa.issareader.app.ask.AIKeys
import com.benjaminissa.issareader.app.ask.AskCoordinator
import com.benjaminissa.issareader.app.ask.AskDevice
import com.benjaminissa.issareader.app.ask.PendingSignIn
import com.benjaminissa.issareader.ask.ProviderCatalog
import com.benjaminissa.issareader.ask.ProviderKind
import com.benjaminissa.issareader.ask.ProviderModel
import com.benjaminissa.issareader.core.diagnostics.IssaLog
import com.benjaminissa.issareader.ui.ButtonRow
import com.benjaminissa.issareader.ui.LabeledRow
import com.benjaminissa.issareader.ui.Metrics
import com.benjaminissa.issareader.ui.NavigationRow
import com.benjaminissa.issareader.ui.Palette
import com.benjaminissa.issareader.ui.PaperRowFrame
import com.benjaminissa.issareader.ui.PaperSectionScope
import com.benjaminissa.issareader.ui.Symbols
import com.benjaminissa.issareader.ui.SystemText
import com.benjaminissa.issareader.ui.Typography
import com.benjaminissa.issareader.ui.WaitingIndicator
import com.benjaminissa.issareader.ui.paperSection
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

/*
 * "Your own AI accounts", in Settings › Advanced: Swift's `ProviderKeySetup.swift`.
 *
 * Advanced because it is for the few: a reader who has an Anthropic or OpenAI
 * account and wants Ask answered there. Nothing about Ask changes until a key
 * is added here — no picker, no new wording — and adding one goes through a
 * screen that says what will be sent, to whom, and on whose bill, with nothing
 * saved until the reader agrees.
 *
 * The key is held only in this screen's memory while it is being added: not
 * in saved instance state, which the system can write to disk.
 *
 * OpenAI can be reached a second way: Sign in with ChatGPT, which asks through
 * the reader's ChatGPT plan with no key. It goes through the same steps — sign
 * in, choose a model from the plan's list, agree — and its session is held by
 * the coordinator while it is being made (`AskCoordinator.pendingSignIn`), in
 * memory only: the browser is in front for most of it, and this screen may be
 * rebuilt before the reader is back.
 */

/**
 * A key the Keystore would not seal. Nothing is ever kept unsealed, so it was
 * not added; a restart is what most often brings the Keystore back.
 */
internal const val KEY_NOT_SAVED =
    "The key couldn't be saved securely on this device, so it wasn't added. Restart the device and try again."

/** A key registered here whose sealed copy no longer opens: entered again, nothing deleted. */
internal fun keyUnreadable(kind: ProviderKind, noun: String = AskDevice.noun): String =
    "Your ${kind.displayName} key can't be read on this $noun any more. Enter it again to keep using it."

/** A ChatGPT sign-in whose sealed session no longer opens: signed in again, nothing deleted. */
internal fun signInUnreadable(noun: String = AskDevice.noun): String =
    "Your ChatGPT sign-in can't be read on this $noun any more. Sign in again to keep using it."

/** A ChatGPT sign-in that could not be sealed. Nothing is kept unsealed, so the reader is not signed in. */
internal fun signInNotSaved(noun: String = AskDevice.noun): String =
    "Your ChatGPT sign-in couldn't be saved on this $noun. Try again."

/** What Advanced says the rows are for. */
internal const val OWN_ACCOUNTS_NOTE =
    "Use your own Anthropic key, OpenAI key, or ChatGPT subscription for “Ask about this book”. Questions go there only " +
        "when you choose it."

/** What a provider's row in Advanced says in place of a model, before anything is registered. */
internal fun providerRowPrompt(kind: ProviderKind, keys: AIKeys): String = when {
    // A key or a sign-in registered here that no longer reads back is asked
    // for again, not offered as though it had never been added.
    keys.needsSignInAgain(kind) -> "Sign in again…"
    keys.needsKeyAgain(kind) -> "Enter key again…"
    kind == ProviderKind.OPENAI -> "Sign in or add key…"
    else -> "Add key…"
}

/** The rows in Advanced: one per provider, and what they are for. */
internal fun PaperSectionScope.providerKeyRows(coordinator: AskCoordinator, onNavigate: (String) -> Unit) {
    row { OverlineRow("Your own AI accounts") }
    for (kind in ProviderKind.entries) {
        row(dividerStart = IconRowDivider) {
            NavigationRow(
                kind.displayName,
                { onNavigate(SettingsRoutes.aiKey(kind)) },
                modifier = Modifier.testTag("settings.aiKey.${kind.rawValue}"),
                icon = Symbols.key,
                value = coordinator.keys.registration(kind)?.model?.displayName ?: providerRowPrompt(kind, coordinator.keys),
            )
        }
    }
    row { FootnoteRow(OWN_ACCOUNTS_NOTE) }
}

/** One provider's key: how it is set up and the way to change it, or adding one. */
@Composable
internal fun ProviderKeyScreen(kind: ProviderKind, coordinator: AskCoordinator, onBack: () -> Unit, onChangeModel: () -> Unit) {
    var replacing by remember(kind) { mutableStateOf(false) }
    LaunchedEffect(kind) { coordinator.refreshKeys() }
    val registration = coordinator.keys.registration(kind)
    // A sign-in under way is shown wherever it has got to, whatever is
    // registered: a screen rebuilt while the browser was in front has
    // forgotten that the reader pressed Reconnect.
    val pending = if (kind == ProviderKind.OPENAI) coordinator.pendingSignIn else null
    val signingIn = pending is PendingSignIn.SigningIn || pending is PendingSignIn.Ready
    if (registration != null && !replacing && !signingIn) {
        ManageProviderKey(kind, registration, coordinator, onBack, onChangeModel, onReplace = { replacing = true })
    } else {
        AddProviderKey(kind, coordinator, onBack, onDone = { replacing = false })
    }
}

// Adding a key

/** Where adding a key has got to. Paste, check, choose a model, agree: nothing is saved before the last. */
private sealed interface AddStep {
    data object Enter : AddStep
    data object Checking : AddStep
    data class Choose(val models: List<ProviderModel>) : AddStep
    data class Consent(val model: ProviderModel) : AddStep
}

@Composable
private fun AddProviderKey(kind: ProviderKind, coordinator: AskCoordinator, onBack: () -> Unit, onDone: () -> Unit) {
    var key by remember(kind) { mutableStateOf("") }
    // The key the provider accepted. Saved in place of the field, which could
    // be edited after the check.
    var checked by remember(kind) { mutableStateOf("") }
    var step by remember(kind) { mutableStateOf<AddStep>(AddStep.Enter) }
    // A key this phone can no longer read says so as the screen opens.
    var problem by remember(kind) { mutableStateOf(if (coordinator.keys.needsKeyAgain(kind)) keyUnreadable(kind) else null) }
    var chosen by remember(kind) { mutableStateOf<ProviderModel?>(null) }
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    val uriHandler = LocalUriHandler.current

    // Sign in with ChatGPT, for OpenAI. The coordinator holds how far it has
    // got; what is kept here is only what the reader has picked on the way.
    val pending = if (kind == ProviderKind.OPENAI) coordinator.pendingSignIn else null
    val ready = pending as? PendingSignIn.Ready
    var planChosen by remember(ready) {
        mutableStateOf(ready?.models?.let { models -> models.firstOrNull { it.id == kind.preferredModelId } ?: models.firstOrNull() })
    }
    var planConsent by remember(ready) { mutableStateOf<ProviderModel?>(null) }
    // A sign-in this phone can no longer read says so as the screen opens.
    var signInNotice by remember(kind) { mutableStateOf(if (coordinator.keys.needsSignInAgain(kind)) signInUnreadable() else null) }
    if (kind == ProviderKind.OPENAI) {
        // Leaving the screen is backing out: a browser still open stops being
        // waited for, and a session issued but never agreed to is let go of. A
        // screen torn down with its activity has not been left — the phone
        // was turned while the browser was in front — and its sign-in goes on.
        val activity = LocalActivity.current
        DisposableEffect(coordinator) {
            onDispose {
                val tornDown = (activity as? LifecycleOwner)?.lifecycle?.currentState == Lifecycle.State.DESTROYED
                if (!tornDown) coordinator.abandonChatGptSignIn()
            }
        }
    }

    fun check() {
        val candidate = key.trim()
        problem = null
        step = AddStep.Checking
        scope.launch {
            try {
                val models = coordinator.models(kind, candidate)
                checked = candidate
                chosen = models.firstOrNull { it.id == kind.preferredModelId } ?: models.firstOrNull()
                step = AddStep.Choose(models)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (failure: Exception) {
                problem = failure.catalogMessage(kind)
                step = AddStep.Enter
            }
        }
    }

    SettingsPage(title = kind.displayName, onBack = onBack, largeTitle = false, listTag = "screen.aiKey") {
        val current = step
        val consenting = planConsent
        when {
            ready != null && consenting != null -> paperSection(key = "aiKey.consent.chatGpt", header = "Before you connect ChatGPT") {
                // As for a key: what is sent, to whom and when — and, in place
                // of a bill, that it counts against the plan.
                row {
                    ConsentText(
                        "When you ask with ChatGPT, your question and the text of the book up to where you've read are " +
                            "sent to OpenAI.",
                    )
                }
                row {
                    ConsentText(
                        "OpenAI decides how that is stored and used. Issa Reader has no control over it. Read OpenAI's " +
                            "privacy policy before you agree.",
                    )
                }
                row {
                    ConsentText(
                        "Nothing goes to OpenAI unless you choose it for a question or make it your default. Questions " +
                            "count toward your ChatGPT plan's shared usage limit.",
                    )
                }
                row {
                    ButtonRow("${kind.displayName}'s privacy policy", onClick = { uriHandler.openUri(kind.privacyPolicyUrl) })
                }
                row {
                    ButtonRow(
                        "Agree and connect ChatGPT",
                        onClick = {
                            // Stored only now. One that could not be is let go of
                            // by the coordinator, and the reader starts again.
                            if (coordinator.finishChatGptSignIn(consenting)) {
                                key = ""
                                checked = ""
                                step = AddStep.Enter
                                onDone()
                            } else {
                                signInNotice = signInNotSaved()
                                step = AddStep.Enter
                            }
                        },
                        modifier = Modifier.testTag("aiKey.agree"),
                    )
                }
                row {
                    ButtonRow(
                        "Cancel",
                        onClick = {
                            coordinator.abandonChatGptSignIn()
                            onDone()
                        },
                        modifier = Modifier.testTag("aiKey.cancel"),
                    )
                }
            }
            ready != null -> {
                modelList(kind, ready.models, planChosen, onChoose = { planChosen = it }, chatGptPlan = true)
                paperSection(key = "aiKey.continue") {
                    row {
                        ButtonRow(
                            "Continue",
                            onClick = { planConsent = planChosen },
                            enabled = planChosen != null,
                            modifier = Modifier.testTag("aiKey.continue"),
                        )
                    }
                }
            }
            current == AddStep.Enter || current == AddStep.Checking -> {
                val checking = current == AddStep.Checking
                val signingIn = pending == PendingSignIn.SigningIn
                if (kind == ProviderKind.OPENAI) {
                    paperSection(
                        key = "aiKey.signIn",
                        header = "ChatGPT subscription",
                        footer = "Use your ChatGPT Plus or Pro plan without an API key. Your session stays on this ${AskDevice.noun} only.",
                    ) {
                        if (signingIn) {
                            row {
                                PaperRowFrame(modifier = Modifier.testTag("aiKey.signingIn")) {
                                    WaitingIndicator(color = Palette.tangerine, strokeWidth = 2.dp, size = 18.dp)
                                    Text("Signing in with ChatGPT…", style = SystemText.body, color = Palette.inkTertiary)
                                }
                            }
                            // The browser can be closed without OpenAI ever
                            // answering, and nothing tells the app: this is
                            // the way out of the wait.
                            row {
                                ButtonRow(
                                    "Cancel",
                                    onClick = { coordinator.abandonChatGptSignIn() },
                                    modifier = Modifier.testTag("aiKey.signIn.cancel"),
                                )
                            }
                        } else {
                            row {
                                ButtonRow(
                                    "Continue with ChatGPT",
                                    onClick = {
                                        problem = null
                                        signInNotice = null
                                        coordinator.startChatGptSignIn()
                                    },
                                    enabled = !checking,
                                    modifier = Modifier.testTag("aiKey.signInWithChatGPT"),
                                )
                            }
                        }
                        ((pending as? PendingSignIn.Failed)?.message ?: signInNotice)?.let { sentence ->
                            row { FootnoteRow(sentence, Modifier.testTag("aiKey.signIn.problem"), color = Palette.ink) }
                        }
                    }
                }
                paperSection(
                    key = "aiKey.enter",
                    header = if (kind == ProviderKind.OPENAI) "Or use an API key" else null,
                    footer = "${kind.keyInstructions} The key is kept on this ${AskDevice.noun} only.",
                ) {
                    // Neither the field nor Paste while the key is being
                    // checked — what is checked is what is saved — nor while
                    // the reader is signing in instead.
                    val busy = checking || signingIn
                    keyRows(
                        key = key,
                        onKey = { key = it },
                        checking = checking,
                        busy = busy,
                        problem = problem,
                        onPaste = {
                            context.getSystemService(ClipboardManager::class.java)?.let { board ->
                                pasteKey(board)?.let { key = it }
                            }
                        },
                        onCheck = ::check,
                    )
                }
            }
            current is AddStep.Choose -> {
                modelList(kind, current.models, chosen, onChoose = { chosen = it })
                paperSection(key = "aiKey.continue") {
                    row {
                        ButtonRow(
                            "Continue",
                            onClick = { chosen?.let { step = AddStep.Consent(it) } },
                            enabled = chosen != null,
                            modifier = Modifier.testTag("aiKey.continue"),
                        )
                    }
                }
            }
            current is AddStep.Consent -> paperSection(key = "aiKey.consent", header = "Before you add this key") {
                // What is sent, to whom, when, and on whose bill. What the
                // provider does with it is the provider's to say, so this points
                // at its policy rather than speaking for it.
                val model = current.model
                row {
                    ConsentText(
                        "When you ask with this key, your question and the text of the book up to where you've read " +
                            "are sent to ${kind.displayName}.",
                    )
                }
                row {
                    ConsentText(
                        "${kind.displayName} decides how that is stored and used. Issa Reader has no control over it. " +
                            "Read ${kind.displayName}'s privacy policy before you agree.",
                    )
                }
                row {
                    ConsentText(
                        "Nothing goes to ${kind.displayName} unless you choose it for a question or make it your default. " +
                            "Each question is charged to your ${kind.displayName} account.",
                    )
                }
                row {
                    ButtonRow("${kind.displayName}'s privacy policy", onClick = { uriHandler.openUri(kind.privacyPolicyUrl) })
                }
                row {
                    ButtonRow(
                        "Agree and add key",
                        onClick = {
                            if (checked.isNotEmpty() && coordinator.registerKey(kind, checked, model)) {
                                key = ""
                                checked = ""
                                step = AddStep.Enter
                                onDone()
                            } else {
                                problem = KEY_NOT_SAVED
                                step = AddStep.Enter
                            }
                        },
                        modifier = Modifier.testTag("aiKey.agree"),
                    )
                }
                row {
                    ButtonRow(
                        "Cancel",
                        onClick = {
                            key = ""
                            checked = ""
                            step = AddStep.Enter
                            onDone()
                        },
                        modifier = Modifier.testTag("aiKey.cancel"),
                    )
                }
            }
        }
    }
}

/** The field, Paste and Check, and what went wrong with the last check. */
private fun PaperSectionScope.keyRows(
    key: String,
    onKey: (String) -> Unit,
    checking: Boolean,
    busy: Boolean,
    problem: String?,
    onPaste: () -> Unit,
    onCheck: () -> Unit,
) {
    row {
        KeyField(key, onValueChange = onKey, onGo = { if (key.isNotBlank() && !busy) onCheck() }, enabled = !busy)
    }
    row { ButtonRow("Paste", onClick = onPaste, enabled = !busy, modifier = Modifier.testTag("aiKey.paste")) }
    row {
        if (checking) {
            PaperRowFrame {
                WaitingIndicator(color = Palette.tangerine, strokeWidth = 2.dp, size = 18.dp)
                Text("Checking…", style = SystemText.body, color = Palette.inkTertiary)
            }
        } else {
            ButtonRow("Check key", onClick = onCheck, enabled = key.isNotBlank() && !busy, modifier = Modifier.testTag("aiKey.check"))
        }
    }
    problem?.let { sentence ->
        row { FootnoteRow(sentence, Modifier.testTag("aiKey.problem"), color = Palette.ink) }
    }
}

/**
 * Takes a key off the clipboard, and the clipboard's copy of it away: a key
 * left there is readable by the next app that is allowed to look.
 */
private fun pasteKey(board: ClipboardManager): String? {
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

/** The key, masked: the sign-in screen's plain field, with nothing a keyboard should learn. */
@Composable
private fun KeyField(value: String, onValueChange: (String) -> Unit, onGo: () -> Unit, enabled: Boolean = true) {
    val interaction = remember { MutableInteractionSource() }
    val focused by interaction.collectIsFocusedAsState()
    val shape = RoundedCornerShape(Metrics.radiusMedium)
    Box(Modifier.padding(horizontal = 16.dp, vertical = 10.dp)) {
        BasicTextField(
            value = value,
            onValueChange = onValueChange,
            modifier = Modifier.fillMaxWidth().testTag("aiKey.field").semantics { contentDescription = "API key" },
            enabled = enabled,
            textStyle = Typography.body.copy(color = if (enabled) Palette.ink else Palette.inkTertiary),
            singleLine = true,
            cursorBrush = SolidColor(Palette.tangerine),
            interactionSource = interaction,
            visualTransformation = PasswordVisualTransformation(),
            keyboardOptions = KeyboardOptions(
                capitalization = KeyboardCapitalization.None,
                autoCorrectEnabled = false,
                keyboardType = KeyboardType.Password,
                imeAction = ImeAction.Go,
            ),
            keyboardActions = androidx.compose.foundation.text.KeyboardActions(onGo = { onGo() }),
            decorationBox = { field ->
                Box(
                    Modifier
                        .fillMaxWidth()
                        .heightIn(min = 44.dp)
                        .background(Palette.paper, shape)
                        .border(1.dp, if (focused) Palette.tangerine else Palette.border, shape)
                        .padding(horizontal = Metrics.spacing12),
                    contentAlignment = Alignment.CenterStart,
                ) {
                    if (value.isEmpty()) Text("API key", style = Typography.body, color = Palette.inkTertiary, maxLines = 1)
                    field()
                }
            },
        )
    }
}

@Composable
private fun ConsentText(text: String) {
    PaperRowFrame { Text(text, style = SystemText.body, color = Palette.ink) }
}

// A key already added, or a ChatGPT sign-in

@Composable
private fun ManageProviderKey(
    kind: ProviderKind,
    registration: AIKeys.Registration,
    coordinator: AskCoordinator,
    onBack: () -> Unit,
    onChangeModel: () -> Unit,
    onReplace: () -> Unit,
) {
    var confirmingRemoval by remember(kind) { mutableStateOf(false) }
    val chatGptPlan = registration.isChatGptSignIn
    // Read from the sign-in itself, which is the only place it is kept.
    val account = remember(registration) { coordinator.signedInAccount(kind) }
    SettingsPage(title = kind.displayName, onBack = onBack, largeTitle = false, listTag = "screen.aiKey") {
        paperSection(
            key = "aiKey.manage",
            footer = if (chatGptPlan) {
                "Questions you send to ${kind.displayName} go there with the book so far, using your ChatGPT plan."
            } else {
                "Questions you send to ${kind.displayName} go there with the book so far, billed to your account."
            },
        ) {
            if (chatGptPlan) {
                row { LabeledRow("Account", account ?: "ChatGPT", Modifier.testTag("aiKey.account")) }
            }
            row {
                NavigationRow(
                    "Model",
                    onChangeModel,
                    modifier = Modifier.testTag("aiKey.changeModel"),
                    value = registration.model.displayName,
                )
            }
            row {
                ButtonRow(
                    if (chatGptPlan) "Reconnect or use API key…" else "Replace key…",
                    onClick = onReplace,
                    modifier = Modifier.testTag("aiKey.replace"),
                )
            }
        }
        // In place, not a dialog: the sentence and the two answers where the button was.
        paperSection(key = "aiKey.remove") {
            if (confirmingRemoval) {
                row {
                    ConsentText(
                        if (chatGptPlan) {
                            "Sign out of ChatGPT on this ${AskDevice.noun}? Questions can't be sent to ${kind.displayName} " +
                                "until you sign in or add a key again."
                        } else {
                            "Remove the ${kind.displayName} key from this ${AskDevice.noun}? Questions can't be sent to " +
                                "${kind.displayName} until you add one again."
                        },
                    )
                }
                row {
                    ButtonRow(
                        if (chatGptPlan) "Sign out" else "Remove key",
                        onClick = {
                            coordinator.removeKey(kind)
                            onBack()
                        },
                        destructive = true,
                        modifier = Modifier.testTag("aiKey.remove.confirm"),
                    )
                }
                row { ButtonRow("Keep it", onClick = { confirmingRemoval = false }, modifier = Modifier.testTag("aiKey.remove.keep")) }
            } else {
                row {
                    ButtonRow(
                        if (chatGptPlan) "Sign out of ChatGPT…" else "Remove key…",
                        onClick = { confirmingRemoval = true },
                        destructive = true,
                        modifier = Modifier.testTag("aiKey.remove"),
                    )
                }
            }
        }
    }
}

/** The models the key, or the ChatGPT plan, can use, read again from the provider. */
@Composable
internal fun ChangeProviderModelScreen(kind: ProviderKind, coordinator: AskCoordinator, onBack: () -> Unit) {
    val current = coordinator.keys.registration(kind)?.model
    // As the screen opened: the list goes on saying whose models these are
    // if the sign-in goes while it is up.
    val chatGptPlan = remember(kind) {
        coordinator.keys.registration(kind)?.isChatGptSignIn == true || coordinator.keys.needsSignInAgain(kind)
    }
    var models by remember(kind) { mutableStateOf<List<ProviderModel>?>(null) }
    var problem by remember(kind) { mutableStateOf<String?>(null) }
    var chosen by remember(kind) { mutableStateOf<ProviderModel?>(null) }
    LaunchedEffect(kind) {
        try {
            // A sign-in's list is read with the token every question shares.
            val list = coordinator.registeredModels(kind)
            if (list == null) {
                problem = if (chatGptPlan) {
                    "Your ChatGPT sign-in isn't on this ${AskDevice.noun} any more."
                } else {
                    "The key for ${kind.displayName} isn't on this ${AskDevice.noun} any more."
                }
                return@LaunchedEffect
            }
            chosen = list.firstOrNull { it.id == current?.id }
            models = list
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (failure: Exception) {
            problem = failure.catalogMessage(kind)
        }
    }
    SettingsPage(title = "Model", onBack = onBack, largeTitle = false, listTag = "screen.aiKey.model") {
        val list = models
        when {
            list != null -> {
                modelList(kind, list, chosen, onChoose = { chosen = it }, chatGptPlan = chatGptPlan)
                paperSection(key = "aiKey.useModel") {
                    row {
                        ButtonRow(
                            "Use this model",
                            onClick = {
                                chosen?.let { coordinator.chooseModel(kind, it) }
                                onBack()
                            },
                            enabled = chosen != null && chosen != current,
                            modifier = Modifier.testTag("aiKey.useModel"),
                        )
                    }
                }
            }
            problem != null -> paperSection(key = "aiKey.problem") { row { ConsentText(problem.orEmpty()) } }
            else -> paperSection(key = "aiKey.loading") {
                row {
                    PaperRowFrame { WaitingIndicator(color = Palette.tangerine, strokeWidth = 2.dp, size = 18.dp) }
                }
            }
        }
    }
}

/** The list a reader picks a model from: newest first, the preferred one first, the study's models marked. */
private fun androidx.compose.foundation.lazy.LazyListScope.modelList(
    kind: ProviderKind,
    models: List<ProviderModel>,
    chosen: ProviderModel?,
    onChoose: (ProviderModel) -> Unit,
    chatGptPlan: Boolean = false,
) {
    paperSection(
        key = "aiKey.models.${kind.rawValue}",
        header = if (chatGptPlan) "Models your ChatGPT plan can use" else "Models your key can use",
        footer = if (chatGptPlan) {
            "Larger models answer better and use more of your weekly shared limit."
        } else {
            "Larger models answer better and cost more per question."
        },
    ) {
        for (model in models) {
            row {
                PaperRowFrame(
                    modifier = Modifier
                        .testTag("aiKey.model.${model.id}")
                        .semantics { selected = model == chosen },
                    onClick = { onChoose(model) },
                ) {
                    Column(Modifier.weight(1f)) {
                        Text(model.displayName, style = SystemText.body, color = Palette.ink)
                        if (model.id in kind.testedModelIds) {
                            Text("Tested with Issa Reader", style = Typography.footnote, color = Palette.inkTertiary)
                        }
                    }
                    if (model == chosen) {
                        Icon(
                            painterResource(Symbols.checkmark),
                            contentDescription = null,
                            tint = Palette.tangerine,
                            modifier = Modifier.size(20.dp),
                        )
                    }
                }
            }
        }
    }
}

/** What went wrong reading a key's models, in the reader's words. */
private fun Exception.catalogMessage(kind: ProviderKind): String =
    (this as? ProviderCatalog.Failure)?.message(kind)
        ?: "Couldn't reach ${kind.displayName}. Check your connection and try again."
