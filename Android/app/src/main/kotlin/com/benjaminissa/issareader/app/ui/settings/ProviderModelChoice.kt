package com.benjaminissa.issareader.app.ui.settings

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.selection.toggleable
import androidx.compose.material3.RadioButton
import androidx.compose.material3.RadioButtonDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.ask.AskAICopy
import com.benjaminissa.issareader.app.ask.AskCoordinator
import com.benjaminissa.issareader.app.ask.AskDevice
import com.benjaminissa.issareader.app.ui.ask.AskPill
import com.benjaminissa.issareader.ask.ProviderCatalog
import com.benjaminissa.issareader.ask.ProviderKind
import com.benjaminissa.issareader.ask.ProviderModel
import com.benjaminissa.issareader.ui.ButtonRow
import com.benjaminissa.issareader.ui.Metrics
import com.benjaminissa.issareader.ui.Palette
import com.benjaminissa.issareader.ui.PaperRowFrame
import com.benjaminissa.issareader.ui.PaperSwitch
import com.benjaminissa.issareader.ui.SystemText
import com.benjaminissa.issareader.ui.WaitingIndicator
import com.benjaminissa.issareader.ui.paperSection
import kotlinx.coroutines.CancellationException

/*
 * Choosing a model, and whether it is where questions start: Swift's
 * `ProviderModelChoice.swift`. The step after a key is checked or a ChatGPT
 * sign-in comes back (11, 14, 18), and Manage's model list.
 */

/** Where the hairline under a model starts: at its name, past the radio. */
private val ModelRowDivider = 64.dp

/**
 * The models a key or a plan can use, newest first, the preferred one first,
 * the ones tested with Issa Reader marked — one chosen, by radio.
 */
internal fun LazyListScope.modelChoices(
    kind: ProviderKind,
    models: List<ProviderModel>,
    chosen: ProviderModel?,
    onChoose: (ProviderModel) -> Unit,
    chatGptPlan: Boolean = false,
) {
    paperSection(
        key = "aiKey.models.${kind.rawValue}",
        header = if (chatGptPlan) AskAICopy.MODEL_HEADER_PLAN else AskAICopy.MODEL_HEADER_KEY,
        footer = if (chatGptPlan) AskAICopy.MODEL_FOOTER_PLAN else AskAICopy.MODEL_FOOTER_KEY,
    ) {
        for (model in models) {
            row(dividerStart = ModelRowDivider) {
                PaperRowFrame(
                    modifier = Modifier
                        .testTag("aiKey.model.${model.id}")
                        .semantics { selected = model == chosen },
                    onClick = { onChoose(model) },
                    role = Role.RadioButton,
                ) {
                    RadioButton(
                        selected = model == chosen,
                        onClick = null,
                        colors = RadioButtonDefaults.colors(selectedColor = Palette.tangerinePressed, unselectedColor = Palette.inkSecondary),
                    )
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text(model.displayName, style = SystemText.body, color = Palette.ink)
                        if (model.id in kind.testedModelIds) {
                            Text(AskAICopy.MODEL_TESTED, style = SystemText.subheadline, color = Palette.inkSecondary)
                        }
                    }
                }
            }
        }
    }
}

/** The model a list starts on: the provider's preferred one where it is offered, else the first. */
internal fun List<ProviderModel>.preferred(kind: ProviderKind): ProviderModel? = firstOrNull { it.id == kind.preferredModelId } ?: firstOrNull()

/**
 * "Make it my default", on unless the reader turns it off: connecting an
 * account is usually so as to ask with it.
 *
 * @param name what is being connected: "ChatGPT", "OpenAI" or "Anthropic".
 */
internal fun LazyListScope.makeDefaultSection(name: String, checked: Boolean, onChange: (Boolean) -> Unit) {
    paperSection(key = "aiKey.makeDefault") {
        row {
            PaperRowFrame(
                Modifier
                    .toggleable(value = checked, role = Role.Switch, onValueChange = onChange)
                    .testTag("aiKey.makeDefault"),
            ) {
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(AskAICopy.MAKE_DEFAULT_TITLE, style = SystemText.body, color = Palette.ink)
                    Text(AskAICopy.makeDefaultSub(name), style = SystemText.subheadline, color = Palette.inkSecondary)
                }
                PaperSwitch(checked, onCheckedChange = null, checkThumb = true)
            }
        }
    }
}

/**
 * The step's one way forward, at the foot of the list: what agreeing means
 * where there is a sentence to say it, then the button.
 */
internal fun LazyListScope.agreeFooter(consent: String?, title: String, onClick: () -> Unit, enabled: Boolean = true, tag: String = "aiKey.agree") {
    item(key = "aiKey.agreeFooter") {
        Column(
            Modifier.fillMaxWidth().padding(start = Metrics.screenMargin, end = Metrics.screenMargin, top = Metrics.spacing16),
            verticalArrangement = Arrangement.spacedBy(Metrics.spacing12),
        ) {
            consent?.let { Text(it, style = SystemText.subheadline, color = Palette.inkSecondary, modifier = Modifier.padding(horizontal = Metrics.spacing8)) }
            AskPill(title, onClick, enabled = enabled, fillWidth = true, modifier = Modifier.testTag(tag))
        }
    }
}

/** The models the key, or the ChatGPT plan, can use, read again from the provider: Manage › Model. */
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
    SettingsPage(title = AskAICopy.MANAGE_MODEL, onBack = onBack, largeTitle = false, listTag = "screen.aiKey.model") {
        val list = models
        when {
            list != null -> {
                modelChoices(kind, list, chosen, onChoose = { chosen = it }, chatGptPlan = chatGptPlan)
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
            problem != null -> paperSection(key = "aiKey.problem") {
                row { PaperRowFrame { Text(problem.orEmpty(), style = SystemText.body, color = Palette.ink) } }
            }
            else -> paperSection(key = "aiKey.loading") {
                row {
                    PaperRowFrame { WaitingIndicator(color = Palette.tangerine, strokeWidth = 2.dp, size = 18.dp) }
                }
            }
        }
    }
}

/** What went wrong reading a key's models, in the reader's words. */
internal fun Exception.catalogMessage(kind: ProviderKind): String =
    (this as? ProviderCatalog.Failure)?.message(kind)
        ?: "Couldn't reach ${kind.displayName}. Check your connection and try again."
