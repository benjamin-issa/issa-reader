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
import com.benjaminissa.issareader.app.ui.ask.AskDisclosure
import com.benjaminissa.issareader.app.ui.ask.AskPill
import com.benjaminissa.issareader.app.ui.ask.Fact
import com.benjaminissa.issareader.app.ui.ask.PillStyle
import com.benjaminissa.issareader.app.ui.ask.TextAction
import com.benjaminissa.issareader.ask.ProviderCatalog
import com.benjaminissa.issareader.ask.ProviderKind
import com.benjaminissa.issareader.ask.ProviderModel
import com.benjaminissa.issareader.ui.Metrics
import com.benjaminissa.issareader.ui.Palette
import com.benjaminissa.issareader.ui.SectionHeaderText
import com.benjaminissa.issareader.ui.Symbols
import com.benjaminissa.issareader.ui.SystemText
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import okhttp3.HttpUrl

/*
 * Adding, or editing, a reader's own OpenAI-compatible server: Swift's
 * `AskCustomServerEntry` and the server half of `AskProviderModelChoice`.
 * What it is sent and whose terms govern it first, then the address and any
 * key, checked by asking the server for its models, then the model — listed,
 * or typed in when the server lists none — and only on "Agree and Add
 * Server" is anything saved.
 *
 * Connect checks that the server answers its model list at that address with
 * that key, which is all it can check without asking the model a question:
 * a question costs the reader's tokens on a paid server, so none is sent
 * before they agree. A server that lists its models to anyone (OpenRouter)
 * passes with a wrong key, and says so at the first question.
 */

/** Where adding a server has got to. */
private sealed interface ServerStep {
    data object Enter : ServerStep
    data object Checking : ServerStep

    /**
     * The model page: the server answered with [models], or the reader chose
     * to name the model, with none.
     *
     * @param key what will be saved: null for none.
     */
    data class Choose(val url: HttpUrl, val key: String?, val models: List<ProviderModel>) : ServerStep
}

/**
 * The server's page, from the address to the agreement.
 *
 * @param onDone the server is saved: back to Ask AI.
 */
@Composable
internal fun CustomServerEntry(coordinator: AskCoordinator, onBack: () -> Unit, onDone: () -> Unit) {
    val kind = ProviderKind.OPENAI_COMPATIBLE
    val keys = coordinator.keys
    // The address it has now, when this edits one, or asks again for a key
    // that no longer reads back (the Android review's finding 2).
    var address by remember { mutableStateOf(keys.storedBaseUrl(kind)?.toString().orEmpty()) }
    // Held in this screen's memory only, as a key page's is.
    var key by remember { mutableStateOf("") }
    var clearSavedKey by remember { mutableStateOf(false) }
    var step by remember { mutableStateOf<ServerStep>(ServerStep.Enter) }
    var problem by remember { mutableStateOf(if (keys.needsKeyAgain(kind)) keyUnreadable(kind) else null) }
    var refused by remember { mutableStateOf(false) }
    var canProceedManually by remember { mutableStateOf(false) }
    var chosen by remember { mutableStateOf<ProviderModel?>(null) }
    var manualId by remember { mutableStateOf("") }
    var othersOpen by remember { mutableStateOf(false) }
    var makeDefault by remember { mutableStateOf(if (coordinator.isReplacement(kind)) coordinator.isStoredDefault(kind) else true) }
    val scope = rememberCoroutineScope()
    val context = LocalContext.current

    val normalized = ProviderKind.normalizeOpenAiCompatibleBaseUrl(address)
    // The saved key goes only where it was saved for: the same scheme, host
    // and port.
    val hasSavedKey = !clearSavedKey && normalized != null && keys.serverKeyApplies(normalized)

    // The key to check and save: what was typed, or the saved one, unsealed
    // off the main thread as Manage's masked key is (the Android review's
    // finding 7). Whether the saved one applies is decided here, on the main
    // thread, before the read.
    suspend fun resolvedKey(): String? {
        val entered = key.trim()
        if (entered.isNotEmpty()) return entered
        if (!hasSavedKey) return null
        return withContext(Dispatchers.IO) { keys.sealedKey(kind) }
    }

    fun check() {
        val url = normalized
        if (url == null) {
            problem = AskAICopy.SERVER_INVALID_URL
            refused = false
            canProceedManually = false
            return
        }
        problem = null
        refused = false
        canProceedManually = false
        step = ServerStep.Checking
        scope.launch {
            try {
                val candidate = resolvedKey()
                val models = coordinator.models(kind, candidate.orEmpty(), url)
                chosen = coordinator.modelToTick(kind, models)
                manualId = ""
                othersOpen = false
                step = ServerStep.Choose(url, candidate, models)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (failure: Exception) {
                problem = failure.catalogMessage(kind)
                refused = failure == ProviderCatalog.Failure.KeyRefused
                canProceedManually = (failure as? ProviderCatalog.Failure)?.allowsManualModel ?: true
                step = ServerStep.Enter
            }
        }
    }

    fun proceedManually(url: HttpUrl) {
        scope.launch {
            val candidate = resolvedKey()
            chosen = null
            manualId = keys.storedModel(kind)?.id.orEmpty()
            problem = null
            step = ServerStep.Choose(url, candidate, emptyList())
        }
    }

    when (val current = step) {
        is ServerStep.Choose -> {
            BackHandler { step = ServerStep.Enter }
            val host = ProviderKind.serverDisplayHost(current.url)
            // The model saved with this server, while the address is still
            // its own: an id typed in that names it keeps the window the
            // server reported, as Change Model does, rather than becoming an
            // assumed 32K (the Android review's finding 12).
            val saved = keys.storedModel(kind)?.takeIf { keys.storedBaseUrl(kind) == current.url }
            val effective = serverModelChoice(manualId, chosen, current.models, current = saved)
            SettingsPage(
                title = AskAICopy.MODEL_TITLE,
                onBack = { step = ServerStep.Enter },
                largeTitle = false,
                listTag = "screen.aiServer.model",
                bottomBar = {
                    AskPinnedBar(
                        details = {
                            MakeDefaultSwitch(host, makeDefault) { makeDefault = it }
                            KeyConsent(AskAICopy.serverConsent(host))
                            SearchModelDisclosure(coordinator.searchModelDisclosure(ProviderKind.OPENAI_COMPATIBLE))
                        },
                    ) {
                        AskPill(
                            AskAICopy.SERVER_AGREE,
                            onClick = {
                                val model = effective ?: return@AskPill
                                // Stored only now.
                                if (coordinator.registerServer(current.url, current.key, model, makeDefault)) {
                                    key = ""
                                    onDone()
                                } else {
                                    problem = AskAICopy.serverNotSaved()
                                    refused = false
                                    step = ServerStep.Enter
                                }
                            },
                            enabled = effective != null,
                            fillWidth = true,
                            modifier = Modifier.testTag("aiKey.agree"),
                        )
                    }
                },
            ) {
                manualModelField(manualId) { typed ->
                    manualId = typed
                    if (typed.isNotBlank()) chosen = null
                }
                if (current.models.isNotEmpty()) {
                    modelChoices(kind, current.models, chosen, onChoose = {
                        chosen = it
                        manualId = ""
                    }, othersOpen, onOthersOpen = { othersOpen = it })
                }
            }
        }
        ServerStep.Enter, ServerStep.Checking -> {
            val checking = current == ServerStep.Checking
            SettingsPage(title = AskAICopy.SERVER_TITLE, onBack = onBack, largeTitle = false, listTag = "screen.aiServer") {
                item(key = "aiServer.what") {
                    Column(
                        Modifier.fillMaxWidth().padding(horizontal = Metrics.screenMargin).padding(top = Metrics.spacing8),
                        verticalArrangement = Arrangement.spacedBy(Metrics.spacing12),
                    ) {
                        SendsCard(
                            // By its address once one is typed; "your AI server" until then.
                            band = normalized?.let { AskDisclosure.server(ProviderKind.serverDisplayHost(it)) } ?: AskDisclosure.key(kind),
                            facts = listOf(Fact(Symbols.serverRack, AskAICopy.SERVER_FACT_COST), Fact(Symbols.clock, AskAICopy.FACT_WHEN)),
                            governed = AskAICopy.governedOne(kind),
                        )
                    }
                }
                item(key = "aiServer.enter") {
                    ServerFieldsSection(
                        address = address,
                        onAddress = {
                            address = it
                            canProceedManually = false
                        },
                        key = key,
                        onKey = { key = it },
                        hasSavedKey = hasSavedKey,
                        onClearSavedKey = { clearSavedKey = true },
                        showsHttpWarning = normalized != null && normalized.scheme == "http" && !ProviderKind.isLoopbackHost(normalized),
                        checking = checking,
                        problem = problem,
                        refused = refused,
                        onPaste = {
                            context.getSystemService(ClipboardManager::class.java)?.let { board ->
                                pasteKey(board)?.let { key = it }
                            }
                        },
                        onConnect = ::check,
                        manualProceed = if (canProceedManually && normalized != null) ({ proceedManually(normalized) }) else null,
                    )
                }
            }
        }
    }
}

/** "Server": the address, the warning for plain http, the optional key, what went wrong, and Connect. */
@Composable
private fun ServerFieldsSection(
    address: String,
    onAddress: (String) -> Unit,
    key: String,
    onKey: (String) -> Unit,
    hasSavedKey: Boolean,
    onClearSavedKey: () -> Unit,
    showsHttpWarning: Boolean,
    checking: Boolean,
    problem: String?,
    refused: Boolean,
    onPaste: () -> Unit,
    onConnect: () -> Unit,
    manualProceed: (() -> Unit)?,
) {
    Column(
        Modifier.fillMaxWidth().padding(horizontal = Metrics.screenMargin),
        verticalArrangement = Arrangement.spacedBy(Metrics.spacing12),
    ) {
        SectionHeaderText(AskAICopy.SERVER_ADDRESS_HEADER, Modifier.padding(start = 16.dp, top = Metrics.spacing16))
        OutlinedTextField(
            value = address,
            onValueChange = onAddress,
            modifier = Modifier
                .fillMaxWidth()
                .testTag("aiServer.url")
                .semantics { contentDescription = AskAICopy.SERVER_ADDRESS_FIELD },
            enabled = !checking,
            singleLine = true,
            label = { Text(AskAICopy.SERVER_ADDRESS_FIELD) },
            placeholder = { Text(AskAICopy.SERVER_ADDRESS_PLACEHOLDER, color = Palette.inkSecondary) },
            textStyle = SystemText.body.copy(color = Palette.ink),
            keyboardOptions = KeyboardOptions(
                capitalization = KeyboardCapitalization.None,
                autoCorrectEnabled = false,
                keyboardType = KeyboardType.Uri,
                imeAction = ImeAction.Next,
            ),
            shape = keyFieldShape(),
            colors = keyFieldColors(),
        )
        Text(AskAICopy.serverAddressHelp(), style = SystemText.footnote, color = Palette.inkSecondary, modifier = Modifier.padding(horizontal = Metrics.spacing16))
        if (showsHttpWarning) {
            Row(
                Modifier.testTag("aiServer.httpWarning").semantics(mergeDescendants = true) {},
                horizontalArrangement = Arrangement.spacedBy(Metrics.spacing8),
                verticalAlignment = Alignment.Top,
            ) {
                Icon(painterResource(Symbols.exclamationmarkTriangle), contentDescription = null, tint = Palette.bandWarningInk, modifier = Modifier.padding(top = 1.dp).size(18.dp))
                Text(AskAICopy.SERVER_HTTP_WARNING, style = SystemText.footnote, color = Palette.bandWarningInk)
            }
        }
        OutlinedTextField(
            value = key,
            onValueChange = onKey,
            modifier = Modifier
                .fillMaxWidth()
                .testTag("aiServer.key")
                .semantics { contentDescription = AskAICopy.SERVER_KEY_FIELD },
            enabled = !checking,
            singleLine = true,
            label = { Text(AskAICopy.SERVER_KEY_FIELD) },
            placeholder = { Text(AskAICopy.keyPlaceholder(ProviderKind.OPENAI_COMPATIBLE), color = Palette.inkSecondary) },
            // Under the field rather than as its placeholder, which a field
            // with a label shows only while it has the focus: a saved key the
            // reader cannot see is one they would type again, or not know is
            // sent.
            supportingText = if (hasSavedKey) {
                { Text(AskAICopy.SERVER_KEY_KEEP_PLACEHOLDER, color = Palette.inkSecondary) }
            } else {
                null
            },
            isError = refused && problem != null,
            textStyle = SystemText.body.copy(color = Palette.ink),
            visualTransformation = PasswordVisualTransformation(),
            keyboardOptions = KeyboardOptions(
                capitalization = KeyboardCapitalization.None,
                autoCorrectEnabled = false,
                keyboardType = KeyboardType.Password,
                imeAction = ImeAction.Go,
            ),
            keyboardActions = KeyboardActions(onGo = { if (address.isNotBlank() && !checking) onConnect() }),
            shape = keyFieldShape(),
            colors = keyFieldColors(),
        )
        if (hasSavedKey && key.isEmpty()) {
            TextAction(AskAICopy.SERVER_CLEAR_SAVED_KEY, onClearSavedKey, color = Palette.inkSecondary, modifier = Modifier.testTag("aiServer.clearSavedKey"))
        }
        problem?.let { ProblemLine(it) }
        Row(horizontalArrangement = Arrangement.spacedBy(Metrics.spacing12)) {
            AskPill(AskAICopy.PASTE, onPaste, style = PillStyle.OUTLINED, enabled = !checking, modifier = Modifier.testTag("aiServer.pasteKey"))
            AskPill(
                AskAICopy.SERVER_CHECK,
                onConnect,
                enabled = address.isNotBlank() && !checking,
                working = checking,
                modifier = Modifier.weight(1f).testTag("aiServer.connect"),
            )
        }
        if (manualProceed != null) {
            TextAction(AskAICopy.SERVER_MANUAL_PROCEED, manualProceed, modifier = Modifier.testTag("aiServer.manualModel"))
        }
        Text(AskAICopy.serverFooter(), style = SystemText.footnote, color = Palette.inkSecondary, modifier = Modifier.padding(horizontal = Metrics.spacing16))
    }
}
