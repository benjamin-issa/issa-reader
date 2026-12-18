package com.benjaminissa.issareader.app.ui.settings

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.RadioButton
import androidx.compose.material3.RadioButtonDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.collapse
import androidx.compose.ui.semantics.expand
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.ask.AskAICopy
import com.benjaminissa.issareader.app.ask.AskCoordinator
import com.benjaminissa.issareader.app.ask.AskDevice
import com.benjaminissa.issareader.app.ui.ask.AskPill
import com.benjaminissa.issareader.ask.ProviderCatalog
import com.benjaminissa.issareader.ask.ProviderKind
import com.benjaminissa.issareader.ask.ProviderModel
import com.benjaminissa.issareader.ask.modelGroups
import com.benjaminissa.issareader.ui.LocalPlayerBand
import com.benjaminissa.issareader.ui.Metrics
import com.benjaminissa.issareader.ui.Palette
import com.benjaminissa.issareader.ui.PaperRowFrame
import com.benjaminissa.issareader.ui.PaperSwitch
import com.benjaminissa.issareader.ui.SectionHeaderText
import com.benjaminissa.issareader.ui.Symbols
import com.benjaminissa.issareader.ui.SystemText
import com.benjaminissa.issareader.ui.TitleAndValue
import com.benjaminissa.issareader.ui.WaitingIndicator
import com.benjaminissa.issareader.ui.paperSection
import kotlinx.coroutines.CancellationException

/*
 * Choosing a model, and whether it is where questions start: Swift's
 * `ProviderModelChoice.swift`. The step after a key is checked or a ChatGPT
 * sign-in comes back (11, 14, 18), and Manage's model list.
 *
 * The list scrolls; the switch, a key's consent and the button stand under it
 * in a bar that does not ([AskPinnedBar]).
 */

/** Where the hairline under a model starts: at its name, past the radio. */
private val ModelRowDivider = 64.dp

/** How far a model under "Other models" stands in from the ones above it. */
private val OtherModelIndent = Metrics.spacing16

/**
 * The list a reader picks a model from: the models tested with Issa Reader,
 * the preferred one first, and the rest one row down, under "Other models" —
 * one chosen, by radio.
 *
 * What goes where is [ProviderModelGroups]' to say. This draws it.
 *
 * @param othersOpen whether "Other models" is unfolded. The caller's, from
 *   [ProviderModelGroups.othersStartOpen] as the list first appears and the
 *   reader's from then on: read from the choice each time, it would fold the
 *   row away the moment they picked a model above it.
 */
internal fun LazyListScope.modelChoices(
    kind: ProviderKind,
    models: List<ProviderModel>,
    chosen: ProviderModel?,
    onChoose: (ProviderModel) -> Unit,
    othersOpen: Boolean,
    onOthersOpen: (Boolean) -> Unit,
    chatGptPlan: Boolean = false,
) {
    val groups = kind.modelGroups(models, chosen)
    val isServer = kind == ProviderKind.OPENAI_COMPATIBLE
    paperSection(
        key = "aiKey.models.${kind.rawValue}",
        header = when {
            isServer -> AskAICopy.MODEL_HEADER_SERVER
            chatGptPlan -> AskAICopy.MODEL_HEADER_PLAN
            else -> AskAICopy.MODEL_HEADER_KEY
        },
        footer = when {
            isServer -> AskAICopy.MODEL_FOOTER_SERVER
            chatGptPlan -> AskAICopy.MODEL_FOOTER_PLAN
            else -> AskAICopy.MODEL_FOOTER_KEY
        },
    ) {
        groups.shown.forEachIndexed { index, model ->
            // The hairline over "Other models" starts where its words do.
            val leadsToOthers = index == groups.shown.lastIndex && groups.others.isNotEmpty()
            row(dividerStart = if (leadsToOthers) Metrics.spacing16 else ModelRowDivider) {
                ModelRow(kind, model, chosen, onChoose)
            }
        }
        if (groups.others.isNotEmpty()) {
            row(dividerStart = ModelRowDivider + OtherModelIndent) {
                // Folded over the reader's own choice, the row says which it
                // is: a choice nobody can see is how a model gets connected
                // by accident.
                OtherModelsRow(
                    open = othersOpen,
                    named = chosen?.takeIf { !othersOpen && groups.isAmongOthers(it) },
                    onToggle = { onOthersOpen(!othersOpen) },
                )
            }
            if (othersOpen) {
                for (model in groups.others) {
                    row(dividerStart = ModelRowDivider + OtherModelIndent) {
                        ModelRow(kind, model, chosen, onChoose, indented = true)
                    }
                }
            }
        }
    }
}

/** One model: its radio, its name, and that it was tested with the app where it was. */
@Composable
private fun ModelRow(kind: ProviderKind, model: ProviderModel, chosen: ProviderModel?, onChoose: (ProviderModel) -> Unit, indented: Boolean = false) {
    PaperRowFrame(
        modifier = Modifier
            .testTag("aiKey.model.${model.id}")
            .semantics { selected = model == chosen },
        onClick = { onChoose(model) },
        role = Role.RadioButton,
    ) {
        // Less the row's own gap, which follows it.
        if (indented) Spacer(Modifier.width(OtherModelIndent - Metrics.spacing12))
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

/**
 * "Other models": the row the untested models are folded under, which opens
 * and closes them.
 *
 * @param named the reader's choice, when it is folded away under this row.
 */
@Composable
private fun OtherModelsRow(open: Boolean, named: ProviderModel?, onToggle: () -> Unit) {
    PaperRowFrame(
        modifier = Modifier
            .testTag("aiKey.model.others")
            .semantics {
                if (open) {
                    collapse {
                        onToggle()
                        true
                    }
                } else {
                    expand {
                        onToggle()
                        true
                    }
                }
            },
        onClick = onToggle,
    ) {
        TitleAndValue(
            title = { Text(AskAICopy.MODEL_OTHERS, style = SystemText.body, color = Palette.ink) },
            value = named?.let {
                { Text(it.displayName, style = SystemText.body, color = Palette.inkSecondary, maxLines = 1, overflow = TextOverflow.Ellipsis) }
            },
            modifier = Modifier.weight(1f),
        )
        Icon(
            painterResource(if (open) Symbols.chevronDown else Symbols.chevronRight),
            contentDescription = null,
            tint = Palette.inkSecondary,
            modifier = Modifier.size(20.dp),
        )
    }
}

// The bar under a list of models

/**
 * What a "choose a model" page asks and its one button, fixed to the bottom
 * of the page with the list scrolling above it.
 *
 * They were the list's last rows. An account lists every model it may use,
 * and that list filled the page and looked like the end of it: testers picked
 * a model, took the page for done and left, connected to nothing. The button
 * that finishes the page is now always in view, whatever the length of the
 * list.
 *
 * Opaque paper under a hairline, so the rows passing behind it do not show
 * through, and down to the bottom of the screen — past the system's bar, the
 * keyboard and the mini player's band — so they do not show below it either.
 *
 * At most half the page tall. At the largest text a switch, a sentence and a
 * button are most of a phone's screen: unbounded, the bar would leave the
 * list it belongs to no room at all. Bounded, what is above the button
 * scrolls inside the bar, opening at its end, so what sits directly above the
 * button — the sentence pressing it agrees to — is what shows, and the button
 * itself never leaves.
 *
 * @param details the part above the button: the switch, and the sentence the
 *   button agrees to.
 * @param button the page's one way forward.
 */
@Composable
internal fun AskPinnedBar(details: (@Composable ColumnScope.() -> Unit)? = null, button: @Composable () -> Unit) {
    Column(
        Modifier
            .fillMaxWidth()
            .background(Palette.paper)
            .windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Bottom))
            .padding(bottom = LocalPlayerBand.current)
            .testTag("ask.pinnedBar"),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Box(Modifier.fillMaxWidth().height(1.dp).background(Palette.border))
        Column(
            Modifier
                .huggingUpToHalf()
                // A sheet's width at most: on a page as wide as a tablet the
                // list above runs edge to edge, and a button as wide as the
                // screen is no easier to press for it.
                .widthIn(max = 640.dp)
                .fillMaxWidth()
                .padding(horizontal = Metrics.screenMargin, vertical = Metrics.spacing12),
            verticalArrangement = Arrangement.spacedBy(Metrics.spacing12),
        ) {
            if (details != null) {
                Column(
                    // What the button leaves of the bar's height, and no more
                    // than they need of it.
                    Modifier.weight(1f, fill = false).verticalScroll(rememberScrollState(initial = Int.MAX_VALUE)),
                    verticalArrangement = Arrangement.spacedBy(Metrics.spacing12),
                    content = details,
                )
            }
            button()
        }
    }
}

/**
 * Lays its content out at its own height, up to half of the height on offer,
 * which for a page's bottom bar is the page's.
 *
 * `heightIn(max =)` needs the limit as a number, and the page's height is
 * known only here, as the bar is measured.
 */
private fun Modifier.huggingUpToHalf(): Modifier = layout { measurable, constraints ->
    val limit = if (constraints.hasBoundedHeight) constraints.maxHeight / 2 else Constraints.Infinity
    val placeable = measurable.measure(constraints.copy(minHeight = 0, maxHeight = limit))
    layout(placeable.width, placeable.height) { placeable.place(0, 0) }
}

/**
 * "Make it my default", on unless the reader turns it off: connecting an
 * account is usually so as to ask with it. In the bar, on the paper, so it
 * is the whole width but the switch's.
 *
 * @param name what is being connected: "ChatGPT", "OpenAI" or "Anthropic".
 */
@Composable
internal fun MakeDefaultSwitch(name: String, checked: Boolean, onChange: (Boolean) -> Unit) {
    Row(
        Modifier
            .fillMaxWidth()
            // Android's smallest target, which a row of the list had to spare.
            .heightIn(min = 48.dp)
            .toggleable(value = checked, role = Role.Switch, onValueChange = onChange)
            .testTag("aiKey.makeDefault"),
        horizontalArrangement = Arrangement.spacedBy(Metrics.spacing12),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(AskAICopy.MAKE_DEFAULT_TITLE, style = SystemText.body, color = Palette.ink)
            Text(AskAICopy.makeDefaultSub(name), style = SystemText.subheadline, color = Palette.inkSecondary)
        }
        PaperSwitch(checked, onCheckedChange = null, checkThumb = true)
    }
}

/**
 * A key's consent, where the button that agrees to it is: pressing the button
 * is the agreement, so the sentence is never further from it than the line
 * above.
 */
@Composable
internal fun KeyConsent(sentence: String) {
    Text(sentence, style = SystemText.subheadline, color = Palette.inkSecondary, modifier = Modifier.testTag("ask.model.consent"))
}

/**
 * Under the consent, while connecting would bring the search model with it
 * (1.12.1): one line saying so, from `AskCoordinator.searchModelDisclosure`.
 */
@Composable
internal fun SearchModelDisclosure(line: String?, modifier: Modifier = Modifier) {
    line ?: return
    Text(line, style = SystemText.footnote, color = Palette.inkSecondary, modifier = modifier.testTag("ask.searchModel.disclosure"))
}

/**
 * The model a reader's own server's page would store: the id typed in,
 * else the one ticked.
 *
 * An id that is the model already stored, or one the list has, is that model
 * as it stands — not a new one with an assumed window — so "Use This Model"
 * is offered only for a real change. Swift made an id typed in (or filled in
 * for a server that could not be reached) a new model every time, which was
 * never the stored one, and quietly swapped a reported window for an assumed
 * 32K (the 11 Dec 2026 review's finding 8).
 *
 * @param current the model stored now, on Manage › Model; null while connecting.
 */
internal fun serverModelChoice(manualId: String, chosen: ProviderModel?, listed: List<ProviderModel>, current: ProviderModel?): ProviderModel? {
    val id = manualId.trim()
    if (id.isEmpty()) return chosen
    listed.firstOrNull { it.id == id }?.let { return it }
    if (current != null && current.id == id) return current
    return ProviderModel(
        id = id,
        displayName = id,
        contextSize = ProviderCatalog.DEFAULT_OPENAI_COMPATIBLE_CONTEXT_SIZE,
        hasReportedContextSize = false,
    )
}

/**
 * A model's id, typed in: for a reader's own server that does not list its
 * models, or lists them without the one they mean. Typing clears the ticked
 * one, and ticking one clears what was typed.
 */
internal fun LazyListScope.manualModelField(value: String, onChange: (String) -> Unit) {
    item(key = "aiServer.manualModel") {
        Column(Modifier.fillMaxWidth().padding(horizontal = Metrics.screenMargin), verticalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
            SectionHeaderText(AskAICopy.SERVER_MANUAL_MODEL_HEADER, Modifier.padding(start = 16.dp, top = Metrics.spacing16))
            OutlinedTextField(
                value = value,
                onValueChange = onChange,
                modifier = Modifier.fillMaxWidth().testTag("aiServer.manualModelField"),
                singleLine = true,
                placeholder = { Text(AskAICopy.SERVER_MANUAL_MODEL_PLACEHOLDER, color = Palette.inkSecondary) },
                textStyle = SystemText.body.copy(color = Palette.ink),
                keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false, keyboardType = KeyboardType.Ascii),
                shape = keyFieldShape(),
                colors = keyFieldColors(),
            )
        }
    }
}

/** The models the key, or the ChatGPT plan, or the reader's own server, can use, read again: Manage › Model. */
@Composable
internal fun ChangeProviderModelScreen(kind: ProviderKind, coordinator: AskCoordinator, onBack: () -> Unit) {
    val current = coordinator.keys.registration(kind)?.model
    val isServer = kind == ProviderKind.OPENAI_COMPATIBLE
    // As the screen opened: the list goes on saying whose models these are
    // if the sign-in goes while it is up.
    val chatGptPlan = remember(kind) {
        coordinator.keys.registration(kind)?.isChatGptSignIn == true || coordinator.keys.needsSignInAgain(kind)
    }
    var models by remember(kind) { mutableStateOf<List<ProviderModel>?>(null) }
    var problem by remember(kind) { mutableStateOf<String?>(null) }
    var chosen by remember(kind) { mutableStateOf<ProviderModel?>(null) }
    var othersOpen by remember(kind) { mutableStateOf(false) }
    // A server's model can be named rather than picked.
    var manualId by remember(kind) { mutableStateOf("") }
    LaunchedEffect(kind) {
        try {
            // A sign-in's list is read with the token every question shares.
            val list = coordinator.registeredModels(kind)
            if (list == null) {
                problem = if (chatGptPlan) {
                    "Your ChatGPT sign-in isn't on this ${AskDevice.noun} any more."
                } else {
                    "The key for ${kind.nameInSentence} isn't on this ${AskDevice.noun} any more."
                }
                return@LaunchedEffect
            }
            chosen = list.firstOrNull { it.id == current?.id }
            // A server that no longer lists the model in use: its id stands
            // in the field, and is that model, unchanged.
            if (isServer && chosen == null) manualId = current?.id.orEmpty()
            // The model in use can be one the app never tested: the fold
            // opens on it, or the page would open with nothing chosen in view.
            othersOpen = kind.modelGroups(list, chosen).othersStartOpen
            models = list
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (failure: Exception) {
            if (isServer) manualId = current?.id.orEmpty()
            problem = failure.catalogMessage(kind)
        }
    }
    val list = models
    val effective = if (isServer) serverModelChoice(manualId, chosen, list.orEmpty(), current) else chosen
    SettingsPage(
        title = AskAICopy.MANAGE_MODEL,
        onBack = onBack,
        largeTitle = false,
        listTag = "screen.aiKey.model",
        // The button was the list's last row, and a list of every model an
        // account may use is long. No bar while there is no list to finish —
        // but a server that could not be reached can still be given a model
        // by its id.
        bottomBar = if (list == null && !(isServer && problem != null)) {
            null
        } else {
            {
                AskPinnedBar {
                    AskPill(
                        "Use This Model",
                        onClick = {
                            effective?.let { coordinator.chooseModel(kind, it) }
                            onBack()
                        },
                        enabled = effective != null && effective != current,
                        fillWidth = true,
                        modifier = Modifier.testTag("aiKey.useModel"),
                    )
                }
            }
        },
    ) {
        if (isServer && (list != null || problem != null)) {
            if (problem != null) {
                paperSection(key = "aiKey.problem") {
                    row { PaperRowFrame { Text(problem.orEmpty(), style = SystemText.body, color = Palette.ink) } }
                }
            }
            manualModelField(manualId) { typed ->
                manualId = typed
                if (typed.isNotBlank()) chosen = null
            }
            if (!list.isNullOrEmpty()) {
                modelChoices(kind, list, chosen, onChoose = {
                    chosen = it
                    manualId = ""
                }, othersOpen, onOthersOpen = { othersOpen = it })
            }
            return@SettingsPage
        }
        when {
            list != null -> modelChoices(kind, list, chosen, onChoose = { chosen = it }, othersOpen, onOthersOpen = { othersOpen = it }, chatGptPlan = chatGptPlan)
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
        ?: "Couldn't reach ${kind.nameInSentence}. Check your connection and try again."
