package com.benjaminissa.issareader.app.ui.personal

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.isImeVisible
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.DatePicker
import androidx.compose.material3.DatePickerDefaults
import androidx.compose.material3.DatePickerDialog
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.rememberDatePickerState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.model.changeShelf
import com.benjaminissa.issareader.app.ui.book.BookCover
import com.benjaminissa.issareader.app.ui.settings.keyFieldColors
import com.benjaminissa.issareader.app.ui.settings.keyFieldShape
import com.benjaminissa.issareader.app.ui.shell.appModel
import com.benjaminissa.issareader.core.model.BookFormat
import com.benjaminissa.issareader.core.model.LibraryNames
import com.benjaminissa.issareader.core.model.Shelf
import com.benjaminissa.issareader.core.model.ShelfField
import com.benjaminissa.issareader.core.model.ShelfQuickRule
import com.benjaminissa.issareader.core.model.ShelfRule
import com.benjaminissa.issareader.core.model.ShelfSort
import com.benjaminissa.issareader.core.model.ShelfValue
import com.benjaminissa.issareader.core.model.ShelfValueKind
import com.benjaminissa.issareader.core.model.ShelfWords
import com.benjaminissa.issareader.core.model.adding
import com.benjaminissa.issareader.core.model.comparableReferences
import com.benjaminissa.issareader.core.model.comparing
import com.benjaminissa.issareader.core.model.counting
import com.benjaminissa.issareader.core.model.shown
import com.benjaminissa.issareader.core.model.stored
import com.benjaminissa.issareader.core.model.suffix
import com.benjaminissa.issareader.core.model.valueKind
import com.benjaminissa.issareader.ui.ButtonRow
import com.benjaminissa.issareader.ui.DialogTextButton
import com.benjaminissa.issareader.ui.EInk
import com.benjaminissa.issareader.ui.EInkDialogWindow
import com.benjaminissa.issareader.ui.LibrarySearchField
import com.benjaminissa.issareader.ui.Metrics
import com.benjaminissa.issareader.ui.NavigationRow
import com.benjaminissa.issareader.ui.Overline
import com.benjaminissa.issareader.ui.Palette
import com.benjaminissa.issareader.ui.PalettePlaceholder
import com.benjaminissa.issareader.ui.PaperMenu
import com.benjaminissa.issareader.ui.PaperRowFrame
import com.benjaminissa.issareader.ui.PaperSection
import com.benjaminissa.issareader.ui.PaperSectionScope
import com.benjaminissa.issareader.ui.Symbols
import com.benjaminissa.issareader.ui.SystemText
import com.benjaminissa.issareader.ui.TitleAndValue
import com.benjaminissa.issareader.ui.Typography
import com.benjaminissa.issareader.ui.einkOutline
import com.benjaminissa.issareader.ui.pickerChoiceStyle
import com.benjaminissa.issareader.ui.pickerValueStyle
import java.text.NumberFormat
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import kotlin.math.roundToLong
import kotlinx.coroutines.launch

// A smart shelf's rules. `ShelfRulesView.swift`.

/** A smart shelf's rules in a sheet of their own. */
@Composable
internal fun ShelfRulesSheet(shelf: Shelf, onDone: () -> Unit) {
    val draft = rememberShelfRulesDraft(shelf)
    PersonalSheet(onDone, holds = draft.isChanged) { ShelfRulesScreens(draft, onDone) }
}

@Composable
internal fun ShelfRulesScreens(draft: ShelfRulesDraft, onDone: () -> Unit, first: List<ShelfStep> = emptyList()) {
    var steps by rememberSaveable(stateSaver = jsonSaver<List<ShelfStep>>()) { mutableStateOf(first) }
    SheetSteps(steps, { steps = it }) { step, back ->
        if (step == null) {
            ShelfRulesForm(draft, { steps = steps + it }, isNew = false, onCancel = onDone) { onDone() }
        } else {
            ShelfStepView(step, draft, steps, { steps = it }, back)
        }
    }
}

/** A shelf's rules: what has to match, in what order they come, and how many. */
@Composable
internal fun ShelfRulesForm(
    draft: ShelfRulesDraft,
    push: (ShelfStep) -> Unit,
    isNew: Boolean,
    onBack: (() -> Unit)? = null,
    onCancel: () -> Unit = {},
    saved: (Shelf) -> Unit,
) {
    val app = appModel
    var isSaving by remember { mutableStateOf(false) }
    var problem by remember { mutableStateOf<String?>(null) }
    fun save() {
        isSaving = true
        app.scope.launch {
            problem = app.changeShelf { shelves ->
                if (isNew) {
                    saved(shelves.createSmart(draft.shelf))
                } else {
                    shelves.saveRules(draft.shelf, draft.original)
                    saved(draft.shelf)
                }
            }
            isSaving = false
        }
    }
    SheetPage(
        draft.shelf.name, "screen.shelfRules", onBack = onBack,
        leading = { BarButton("Cancel", onCancel) },
        trailing = {
            BarButton(
                if (isNew) "Create" else "Save", ::save, Modifier.testTag("rules.save"),
                enabled = draft.canSave && !isSaving && (isNew || draft.isChanged), strong = true,
            )
        },
        bottom = { MatchingBooks(draft) },
    ) { room ->
        Column(room.verticalScroll(rememberScrollState()).padding(bottom = Metrics.spacing32)) {
            RuleGroupSections(draft, emptyList(), push)
            PaperSection(headerContent = { Overline("Show") }) {
                row {
                    // The shelf's own order is kept in the list, whatever it is.
                    val sort = ShelfSort.of(draft.shelf)
                    Choice(
                        "Sort by", sort, if (sort in ShelfSort.all) ShelfSort.all else listOf(sort) + ShelfSort.all, { it.title }, tag = "rules.sort",
                    ) { draft.shelf = draft.shelf.copy(orderBy = it.field, orderDirection = it.direction) }
                }
                row {
                    val limits = (listOf(5, 10, 25, 50, 100) + listOfNotNull(draft.shelf.limitCount)).distinct().sorted()
                    Choice(
                        "How many", draft.shelf.limitCount, listOf(null) + limits, { if (it == null) "All of them" else "The first $it" }, tag = "rules.limit",
                    ) { draft.shelf = draft.shelf.copy(limitCount = it) }
                }
            }
        }
    }
    Tells(problem, if (isNew) "The shelf wasn’t made" else "The rules weren’t saved") { problem = null }
}

/** How many books the rules gather, and the first of their covers. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun MatchingBooks(draft: ShelfRulesDraft) {
    val app = appModel
    LaunchedEffect(draft.question) { draft.look(app.shelves::preview) }
    val canSave = draft.canSave
    Column(Modifier.fillMaxWidth().background(Palette.surface)) {
        HorizontalDivider(thickness = if (Palette.isEInk) EInk.divider else 0.5.dp, color = Palette.borderStrong)
        Column(
            Modifier.padding(vertical = Metrics.spacing12),
            verticalArrangement = Arrangement.spacedBy(Metrics.spacing8),
        ) {
            Text(
                matchWords(draft),
                style = Typography.subhead.copy(fontWeight = FontWeight.SemiBold),
                color = if (canSave && !draft.couldNotLook) Palette.ink else Palette.inkSecondary,
                modifier = Modifier
                    .padding(horizontal = Metrics.screenMargin)
                    .testTag("rules.matches")
                    .semantics { liveRegion = LiveRegionMode.Polite },
            )
            val found = draft.preview?.bookUuids.orEmpty().take(30).mapNotNull { app.bookByUuid[it] }
            // Not over a keyboard, which leaves a small phone little else.
            if (canSave && found.isNotEmpty() && !WindowInsets.isImeVisible) {
                Row(
                    Modifier
                        .horizontalScroll(rememberScrollState())
                        .alpha(if (draft.isLooking && !Palette.isEInk) 0.5f else 1f)
                        .padding(horizontal = Metrics.screenMargin)
                        .clearAndSetSemantics {},
                    horizontalArrangement = Arrangement.spacedBy(Metrics.spacing8),
                ) { for (book in found) BookCover(book, Modifier.width(44.dp)) }
            }
        }
    }
}

internal fun matchWords(draft: ShelfRulesDraft): String = when {
    draft.rules.rules.isEmpty() -> "Add a rule to see what matches"
    !draft.canSave -> "Finish the rule to see what matches"
    draft.couldNotLook -> "Can’t check what matches right now"
    else -> draft.preview?.words ?: "Checking…"
}

/** One of the screens after the first. */
@Composable
internal fun ShelfStepView(step: ShelfStep, draft: ShelfRulesDraft, steps: List<ShelfStep>, set: (List<ShelfStep>) -> Unit, back: () -> Unit) {
    when (step) {
        // The first screens are the caller's own.
        ShelfStep.Books, ShelfStep.Rules -> Unit
        // In place of this screen, so that Back goes to the rules. A ready-made
        // rule needs no screen.
        is ShelfStep.Add -> RuleSubjects("Add rule", null, quick = { condition ->
            val (rules, _) = draft.rules.adding(condition, step.place) ?: return@RuleSubjects
            draft.rules = rules
            set(steps.dropLast(1))
        }, back, pick = { condition ->
            val (rules, place) = draft.rules.adding(condition, step.place) ?: return@RuleSubjects
            draft.rules = rules
            set(steps.dropLast(1) + ShelfStep.Rule(place))
        }, group = {
            val (rules, place) = draft.rules.adding(ShelfRule.Group(ShelfRule.Match.ANY), step.place) ?: return@RuleSubjects
            draft.rules = rules
            set(steps.dropLast(1) + ShelfStep.Rule(place))
        })
        is ShelfStep.Rule -> {
            val isGroup = remember { draft.group(step.place) != null }
            if (isGroup) RuleGroupPage(draft, step.place, { set(steps + it) }, back) else RulePage(draft, step.place, { set(steps + it) }, back)
        }
        is ShelfStep.Field -> RuleSubjects("Look at", draft.condition(step.place)?.field, quick = null, back, pick = { condition ->
            if (draft.condition(step.place)?.field != condition.field) draft.set(step.place, condition)
            back()
        })
        is ShelfStep.Values -> RuleValues(draft, step.place, back)
    }
}

/** A group's rules, and the way to add one: the heart of the shelf's own screen and of a group inside it. */
@Composable
private fun RuleGroupSections(draft: ShelfRulesDraft, path: List<Int>, push: (ShelfStep) -> Unit, group: ShelfRule.Group = draft.group(path) ?: ShelfRule.Group()) {
    val words = draft.names.words
    PaperSection {
        row {
            Choice("Books must match", group.match, ShelfRule.Match.entries, { it.words }, tag = "rules.match") { draft.set(path, group.copy(match = it)) }
        }
    }
    PaperSection(headerContent = { Overline("Rules") }) {
        group.rules.forEachIndexed { index, rule ->
            val place = path + index
            row {
                val (title, detail) = ruleLines(rule, words)
                PaperRowFrame(
                    Modifier.testTag("rules.row.${place.joinToString(".")}"),
                    onClick = if (rule is ShelfRule.Unknown) null else ({ push(ShelfStep.Rule(place)) }),
                ) {
                    TwoLines(title, detail)
                    if (rule is ShelfRule.Unknown) {
                        IconButton({ draft.remove(place) }, Modifier.testTag("rules.remove")) {
                            Icon(painterResource(Symbols.trash), contentDescription = "Remove rule", tint = Palette.alert, modifier = Modifier.size(20.dp))
                        }
                    } else {
                        Icon(painterResource(Symbols.chevronRight), contentDescription = null, tint = Palette.symbolQuaternary, modifier = Modifier.size(20.dp))
                    }
                }
            }
        }
        row {
            PaperRowFrame(Modifier.testTag("rules.add"), onClick = { push(ShelfStep.Add(path)) }) {
                Icon(painterResource(Symbols.plus), contentDescription = null, tint = Palette.accentText, modifier = Modifier.size(20.dp))
                Text("Add rule…", style = Typography.body.copy(fontWeight = FontWeight.SemiBold), color = Palette.accentText)
            }
        }
    }
}

/** A rule as a row: what it looks at, and how. */
internal fun ruleLines(rule: ShelfRule, words: ShelfWords): Pair<String, String?> = when (rule) {
    is ShelfRule.Condition -> words.subject(rule) to words.predicate(rule)
    is ShelfRule.Group -> rule.match.words.replaceFirstChar { it.uppercase() } to
        if (rule.rules.isEmpty()) "No rules yet" else rule.rules.joinToString(if (rule.match == ShelfRule.Match.ALL) ", and " else ", or ") { words.sentence(it) }
    is ShelfRule.Unknown -> ShelfWords.UNKNOWN to "Change it there, or remove it here."
}

@Composable
private fun RuleGroupPage(draft: ShelfRulesDraft, place: List<Int>, push: (ShelfStep) -> Unit, back: () -> Unit) {
    // What was here as it was removed: it stays drawn while the screen leaves.
    var removed by remember { mutableStateOf<ShelfRule.Group?>(null) }
    SheetPage("Group of rules", "screen.ruleGroup", onBack = back, bottom = { MatchingBooks(draft) }) { room ->
        Column(room.verticalScroll(rememberScrollState()).padding(bottom = Metrics.spacing32)) {
            RuleGroupSections(draft, place, push, removed ?: draft.group(place) ?: ShelfRule.Group())
            PaperSection {
                row {
                    ButtonRow("Remove these rules", {
                        if (removed == null) {
                            removed = draft.group(place)
                            back()
                            draft.remove(place)
                        }
                    }, Modifier.testTag("rules.removeGroup"), destructive = true)
                }
            }
        }
    }
}

/** One rule: what it looks at, how, and with what. */
@Composable
private fun RulePage(draft: ShelfRulesDraft, place: List<Int>, push: (ShelfStep) -> Unit, back: () -> Unit) {
    var removed by remember { mutableStateOf<ShelfRule.Condition?>(null) }
    val condition = removed ?: draft.condition(place)
    val field = condition?.let { ShelfField.named(it.field) }
    SheetPage(condition?.let { draft.names.words.subject(it) }.orEmpty(), "screen.rule", onBack = back, bottom = { MatchingBooks(draft) }) { room ->
        Column(room.verticalScroll(rememberScrollState()).padding(bottom = Metrics.spacing32)) {
            if (condition == null || field == null) return@Column
            val set = { changed: ShelfRule.Condition -> if (removed == null) draft.set(place, changed) }
            PaperSection {
                row { NavigationRow("Look at", { push(ShelfStep.Field(place)) }, Modifier.testTag("rule.field"), value = field.name) }
                ruleOptions(condition, field, draft, set)
                row {
                    val words = draft.names.words
                    Choice(
                        ShelfWords.lead(field, condition.counts), condition.comparison,
                        (field.comparisons(condition.counts) + condition.comparison).distinct(),
                        { words.choice(it, field, condition.counts) }, tag = "rule.comparison",
                    ) { set(condition.comparing(it)) }
                }
                ruleValueRows(condition, field, draft, set) { push(ShelfStep.Values(place)) }
            }
            PaperSection {
                row {
                    ButtonRow("Remove rule", {
                        if (removed == null) {
                            removed = condition
                            back()
                            draft.remove(place)
                        }
                    }, Modifier.testTag("rule.remove"), destructive = true)
                }
            }
        }
    }
}

/** Everything a rule can be about, in groups, under the ones worth a tap. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun RuleSubjects(
    title: String,
    selected: String?,
    quick: ((ShelfRule.Condition) -> Unit)?,
    back: () -> Unit,
    pick: (ShelfRule.Condition) -> Unit,
    group: () -> Unit = {},
) {
    SheetPage(title, "screen.ruleSubjects", onBack = back) { room ->
        Column(room.verticalScroll(rememberScrollState()).padding(bottom = Metrics.spacing32)) {
            if (quick != null) {
                Column(Modifier.padding(start = Metrics.screenMargin, end = Metrics.screenMargin, top = Metrics.spacing16)) {
                    Overline("Quick add", Modifier.padding(start = Metrics.spacing16, bottom = Metrics.spacing4))
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
                        for (rule in ShelfQuickRule.all) QuickChip(rule.name) { quick(rule.condition) }
                    }
                }
            }
            for (heading in ShelfField.Group.entries) {
                PaperSection(headerContent = { Overline(heading.title) }) {
                    for (field in ShelfField.all.filter { it.group == heading }) {
                        row {
                            val isSelected = field.id == selected
                            PaperRowFrame(Modifier.testTag("rules.field.${field.id}").semantics { this.selected = isSelected }, onClick = { pick(field.blank()) }) {
                                Text(field.name, style = Typography.body, color = Palette.ink, modifier = Modifier.weight(1f))
                                if (isSelected) {
                                    Icon(painterResource(Symbols.checkmark), contentDescription = null, tint = Palette.accentText, modifier = Modifier.size(20.dp))
                                } else if (quick != null) {
                                    Icon(painterResource(Symbols.chevronRight), contentDescription = null, tint = Palette.symbolQuaternary, modifier = Modifier.size(20.dp))
                                }
                            }
                        }
                    }
                }
            }
            if (quick != null) {
                PaperSection(footer = "For when any one of a few rules is enough.") {
                    row { NavigationRow("Group of rules", group, Modifier.testTag("rules.addGroup")) }
                }
            }
        }
    }
}

@Composable
private fun QuickChip(name: String, onClick: () -> Unit) {
    val shape = if (Palette.isEInk) RoundedCornerShape(EInk.radius) else CircleShape
    Box(Modifier.heightIn(min = 44.dp).clickable(role = Role.Button, onClick = onClick), contentAlignment = Alignment.Center) {
        Text(
            name, style = Typography.subhead, color = Palette.ink,
            modifier = Modifier
                .background(Palette.surface, shape)
                .border(1.dp, if (Palette.isEInk) Palette.ink else Palette.borderStrong, shape)
                .padding(horizontal = Metrics.spacing12, vertical = 7.dp),
        )
    }
}

// A rule's parts

private data class Kinds(val title: String, val any: String, val options: List<LibraryNames.Option>)

private val roles = listOf(
    LibraryNames.Option("aut", "Author"), LibraryNames.Option("nrt", "Narrator"), LibraryNames.Option("trl", "Translator"),
    LibraryNames.Option("edt", "Editor"), LibraryNames.Option("ill", "Illustrator"),
)

private const val GONE = "One that’s gone"

/**
 * Which of several a field means: one rating category, one series, one edition;
 * and whether it is asked how many there are.
 */
private fun PaperSectionScope.ruleOptions(condition: ShelfRule.Condition, field: ShelfField, draft: ShelfRulesDraft, set: (ShelfRule.Condition) -> Unit) {
    if (field.isCountable) {
        row { Choice("Ask", condition.counts, listOf(false, true), { if (it) "How many" else "Which" }, tag = "rule.counts") { set(condition.counting(it)) } }
    }
    val kinds = when (field.id) {
        "userRating" -> if (draft.hasCategories || condition.qualifier != null) Kinds("Score", "Overall", draft.names.ratingDimensions) else null
        "seriesPosition" -> Kinds("Series", "Any", draft.names.all(ShelfWords.NameKind.SERIES))
        "identifiers" -> Kinds("Kind", "Any", draft.names.all(ShelfWords.NameKind.IDENTIFIER))
        "creators" -> Kinds("As", "Anything", roles)
        else -> null
    }
    if (kinds != null) {
        row {
            val names = kinds.options.associate { it.id to it.name }
            val ids = (listOf(null) + names.keys + condition.qualifier).distinct()
            val other = { id: String -> if (field.id == "creators") ShelfWords.role(id) else GONE }
            Choice(kinds.title, condition.qualifier, ids, { if (it == null) kinds.any else names[it] ?: other(it) }, tag = "rule.qualifier") {
                set(condition.copy(qualifier = it))
            }
        }
    }
    if (field.formats.isNotEmpty()) {
        row {
            Choice("Edition", condition.format, listOf(null) + field.formats, {
                when (it) {
                    null -> "Any"
                    BookFormat.EBOOK -> "Ebook"
                    BookFormat.AUDIOBOOK -> "Audiobook"
                    BookFormat.READALOUD -> "Read-along"
                }
            }, tag = "rule.format") { set(condition.copy(format = it)) }
        }
    }
}

/** What it is compared with: a row, or two, or none. */
private fun PaperSectionScope.ruleValueRows(
    condition: ShelfRule.Condition,
    field: ShelfField,
    draft: ShelfRulesDraft,
    set: (ShelfRule.Condition) -> Unit,
    openValues: () -> Unit,
) {
    val value = condition.value
    val text = (value as? ShelfValue.Text)?.text.orEmpty()
    val items = (value as? ShelfValue.Items)?.items.orEmpty()
    fun number(title: String, unit: ShelfField.Unit, bound: ShelfValue.Bound, change: (ShelfValue.Bound) -> Unit) =
        numberRows(title, unit, condition, bound, change)
    when (val kind = condition.valueKind) {
        ShelfValueKind.Nothing -> Unit
        ShelfValueKind.Words -> row { WordsField(text, field.name) { set(condition.copy(value = ShelfValue.Text(it))) } }
        ShelfValueKind.ManyWords -> row { ManyWords(items) { set(condition.copy(value = ShelfValue.Items(it))) } }
        ShelfValueKind.One -> row {
            val names = draft.names.options(field).associate { it.id to it.name }
            val ids = (listOf(text) + names.keys).distinct().sortedBy { if (it == text && it !in names) -1 else 0 }
            Choice(field.name, text, ids, { names[it] ?: if (it.isEmpty()) "Choose…" else GONE }, tag = "rule.value") {
                set(condition.copy(value = ShelfValue.Text(it)))
            }
        }
        ShelfValueKind.Several -> row {
            val names = draft.names.options(field).associate { it.id to it.name }
            PaperRowFrame(Modifier.testTag("rule.values"), onClick = openValues) {
                RowWithValue(field.name, if (items.isEmpty()) "Choose…" else items.joinToString(", ") { names[it] ?: "one that’s gone" }, Modifier.weight(1f))
                Icon(painterResource(Symbols.chevronRight), contentDescription = null, tint = Palette.symbolQuaternary, modifier = Modifier.size(20.dp))
            }
        }
        is ShelfValueKind.Number -> number(
            when (kind.unit) {
                ShelfField.Unit.SECONDS -> "This long"
                ShelfField.Unit.COUNT -> "This many"
                ShelfField.Unit.STARS -> "This"
                ShelfField.Unit.BYTES, ShelfField.Unit.RATIO, ShelfField.Unit.PERCENT -> "This much"
            },
            kind.unit, value as? ShelfValue.Bound ?: ShelfValue.Number(0.0),
        ) { set(condition.copy(value = it as ShelfValue)) }
        is ShelfValueKind.Range -> {
            val between = value as? ShelfValue.Between ?: ShelfValue.Between(ShelfValue.Number(0.0), ShelfValue.Number(0.0))
            number("From", kind.unit, between.from) { set(condition.copy(value = between.copy(from = it))) }
            number("To", kind.unit, between.to) { set(condition.copy(value = between.copy(to = it))) }
        }
        ShelfValueKind.Day -> row { DayRow("Day", text, "rule.day") { set(condition.copy(value = ShelfValue.Text(it))) } }
        ShelfValueKind.Days -> {
            val dates = value as? ShelfValue.Dates ?: ShelfValue.Dates("", "")
            row {
                // Both at once: each on its own would start from a copy without the other.
                LaunchedEffect(dates) {
                    if (dates.from.isEmpty() || dates.to.isEmpty()) {
                        val today = ShelfWords.text(LocalDate.now())
                        set(condition.copy(value = ShelfValue.Dates(dates.from.ifEmpty { today }, dates.to.ifEmpty { today })))
                    }
                }
                DayRow("From", dates.from, "rule.from", fills = false) { set(condition.copy(value = dates.copy(from = it))) }
            }
            // The day itself is left out, as it is on the website.
            row { DayRow("Before", dates.to, "rule.to", fills = false) { set(condition.copy(value = dates.copy(to = it))) } }
        }
        ShelfValueKind.Role -> row {
            val role = (value as? ShelfValue.Reference)?.qualifier.orEmpty()
            val names = roles.filter { it.id != field.role }.associate { it.id to it.name.lowercase() }
            Choice("Part", role, (names.keys + role).distinct(), { names[it] ?: ShelfWords.role(it).lowercase() }, tag = "rule.role") {
                set(condition.copy(value = ShelfValue.Reference(qualifier = it)))
            }
        }
    }
}

/** A number, or another of the book's own numbers and how much of it. */
private fun PaperSectionScope.numberRows(
    title: String,
    unit: ShelfField.Unit,
    condition: ShelfRule.Condition,
    value: ShelfValue.Bound,
    set: (ShelfValue.Bound) -> Unit,
) {
    val others = condition.comparableReferences
    val reference = value as? ShelfValue.Reference
    if (others.isNotEmpty() || reference != null) {
        row {
            val now = reference?.copy(factor = null)
            val start = (ShelfField.named(condition.field)?.blank()?.value as? ShelfValue.Number)?.number ?: 1.0
            Choice(
                "Compare with", now, (listOf(null) + others + now).distinct(),
                { if (it == null) "A number" else ShelfField.named(it.field ?: condition.field)?.name ?: "Another field" }, tag = "rule.compareWith",
            ) { set(it ?: ShelfValue.Number(start)) }
        }
    }
    if (reference != null) {
        row {
            ValueRow("How much of it") {
                NumberBox(((reference.factor ?: 1.0) * 1000).roundToLong() / 10.0, "%") {
                    set(reference.copy(factor = if (it == 100.0) null else it / 100))
                }
            }
        }
        return
    }
    val number = (value as? ShelfValue.Number)?.number ?: 0.0
    when (unit) {
        ShelfField.Unit.STARS -> row {
            Choice(title, number, (listOf(1.0, 2.0, 3.0, 4.0, 5.0) + number).distinct().sorted(), { ShelfWords.number(it, unit) }, tag = "rule.stars") {
                set(ShelfValue.Number(it))
            }
        }
        ShelfField.Unit.SECONDS -> row {
            val minutes = (number.coerceIn(0.0, 1e8) / 60).roundToLong()
            ValueRow(title) {
                NumberBox((minutes / 60).toDouble(), "hours", isWhole = true) {
                    set(ShelfValue.Number(it.coerceAtMost(9999.0).toLong() * 3600.0 + minutes % 60 * 60))
                }
                NumberBox((minutes % 60).toDouble(), "minutes", isWhole = true) {
                    set(ShelfValue.Number(minutes / 60 * 3600.0 + it.coerceAtMost(59.0).toLong() * 60))
                }
            }
        }
        else -> row {
            ValueRow(title) { NumberBox(unit.shown(number), unit.suffix) { set(ShelfValue.Number(unit.stored(it))) } }
        }
    }
}

/** One of several, in a menu from the row. Its words wrap: some of them are long. */
@Composable
internal fun <T> Choice(title: String, selection: T, options: List<T>, label: (T) -> String, tag: String, onSelect: (T) -> Unit) {
    var isOpen by remember { mutableStateOf(false) }
    Box(Modifier.testTag(tag)) {
        PaperRowFrame(onClick = { isOpen = true }) {
            RowWithValue(title, label(selection), Modifier.weight(1f), isPicker = true)
            Icon(painterResource(Symbols.chevronUpChevronDown), contentDescription = null, tint = Palette.accentText, modifier = Modifier.size(16.dp))
        }
        PaperMenu(isOpen, { isOpen = false }) {
            for (option in options) {
                val isCurrent = option == selection
                DropdownMenuItem(
                    text = { Text(label(option), style = pickerChoiceStyle(isCurrent), color = Palette.ink) },
                    trailingIcon = if (isCurrent) {
                        { Icon(painterResource(Symbols.checkmark), contentDescription = "Selected", tint = Palette.accentText, modifier = Modifier.size(20.dp)) }
                    } else {
                        null
                    },
                    onClick = {
                        isOpen = false
                        if (!isCurrent) onSelect(option)
                    },
                )
            }
        }
    }
}

@Composable
private fun RowWithValue(title: String, value: String, modifier: Modifier, isPicker: Boolean = false) {
    TitleAndValue(
        title = { Text(title, style = SystemText.body, color = Palette.ink) },
        value = {
            Text(
                value, style = if (isPicker) pickerValueStyle() else SystemText.body, color = if (isPicker) Palette.accentText else Palette.inkSecondary,
                maxLines = 2, overflow = TextOverflow.Ellipsis, textAlign = TextAlign.End,
            )
        },
        modifier = modifier,
    )
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ValueRow(title: String, boxes: @Composable () -> Unit) {
    PaperRowFrame {
        FlowRow(
            Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, itemVerticalAlignment = Alignment.CenterVertically,
        ) {
            Text(title, style = SystemText.body, color = Palette.ink, modifier = Modifier.padding(end = Metrics.spacing12))
            Row(horizontalArrangement = Arrangement.spacedBy(Metrics.spacing12), verticalAlignment = Alignment.CenterVertically) { boxes() }
        }
    }
}

/** What was typed, as a number: null for nothing that is one. */
internal fun typedNumber(text: String): Double? = text.trim()
    // In the reader's own digits, which are not everybody's 0 to 9.
    .map { if (it.isDigit()) '0' + it.digitToInt() else if (it == ',' || it == '٫') '.' else it }.joinToString("")
    .toDoubleOrNull()?.takeIf { it.isFinite() && it >= 0 }

/** A number for a box: no thousands marks, which would not read back. */
internal fun boxText(value: Double, isWhole: Boolean): String = NumberFormat.getNumberInstance().apply {
    isGroupingUsed = false
    minimumFractionDigits = 0
    maximumFractionDigits = if (isWhole) 0 else 2
}.format(value)

/** A box a number is typed in, and what it is a number of. */
@Composable
private fun NumberBox(value: Double, suffix: String?, isWhole: Boolean = false, set: (Double) -> Unit) {
    // Its own text, so that a box emptied to type another number stays empty.
    var text by rememberSaveable { mutableStateOf(boxText(value, isWhole)) }
    LaunchedEffect(value) { if (text.isNotEmpty() && boxText(typedNumber(text) ?: -1.0, isWhole) != boxText(value, isWhole)) text = boxText(value, isWhole) }
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Metrics.spacing4)) {
        BasicTextField(
            value = text,
            onValueChange = { typed ->
                val digits = typed.filter { it.isDigit() || (!isWhole && it in ".,٫") }.take(8)
                if (digits.isEmpty() || typedNumber(digits) != null) {
                    text = digits
                    set(typedNumber(digits) ?: 0.0)
                }
            },
            modifier = Modifier.widthIn(min = 52.dp, max = 88.dp).width(64.dp).testTag("rule.number").semantics { contentDescription = suffix ?: "Number" },
            singleLine = true,
            textStyle = Typography.body.copy(color = Palette.ink, textAlign = TextAlign.End),
            cursorBrush = SolidColor(Palette.tangerine),
            keyboardOptions = KeyboardOptions(keyboardType = if (isWhole) KeyboardType.Number else KeyboardType.Decimal),
            decorationBox = { field ->
                val shape = RoundedCornerShape(if (Palette.isEInk) EInk.radius else Metrics.radiusSmall)
                Box(
                    Modifier.heightIn(min = 40.dp).background(Palette.surfaceRaised, shape).einkOutline(shape).padding(horizontal = Metrics.spacing8),
                    contentAlignment = Alignment.CenterEnd,
                ) { field() }
            },
        )
        if (suffix != null) Text(suffix, style = Typography.callout, color = Palette.inkSecondary, modifier = Modifier.clearAndSetSemantics {})
    }
}

@Composable
private fun WordsField(text: String, label: String, tag: String = "rule.words", set: (String) -> Unit) {
    OutlinedTextField(
        value = text, onValueChange = set, singleLine = true, label = { Text(label) },
        modifier = Modifier.fillMaxWidth().padding(horizontal = Metrics.spacing12, vertical = Metrics.spacing8).testTag(tag),
        textStyle = Typography.body.copy(color = Palette.ink),
        keyboardOptions = KeyboardOptions(autoCorrectEnabled = false),
        shape = keyFieldShape(), colors = keyFieldColors(),
    )
}

/** Words typed, as many as are wanted, with an empty row for the next. */
@Composable
private fun ManyWords(items: List<String>, set: (List<String>) -> Unit) {
    var rows by rememberSaveable(stateSaver = jsonSaver<List<String>>()) { mutableStateOf(items + "") }
    Column {
        rows.forEachIndexed { index, text ->
            WordsField(text, if (index == 0) "This" else "Or this", "rule.words.$index") { typed ->
                val changed = rows.mapIndexed { at, old -> if (at == index) typed else old }
                rows = if (changed.last().isEmpty()) changed else changed + ""
                set(rows.filter { it.isNotBlank() })
            }
        }
    }
}

/** A day, as the server writes one. Today until another is chosen. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun DayRow(title: String, text: String, tag: String, fills: Boolean = true, set: (String) -> Unit) {
    var isOpen by rememberSaveable { mutableStateOf(false) }
    val day = ShelfWords.day(text) ?: LocalDate.now()
    LaunchedEffect(text.isEmpty()) { if (fills && text.isEmpty()) set(ShelfWords.text(day)) }
    PaperRowFrame(Modifier.testTag(tag), onClick = { isOpen = true }) {
        RowWithValue(title, day.format(DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM)), Modifier.weight(1f), isPicker = true)
    }
    if (!isOpen) return
    // The picker counts in UTC, and a rule's day is the same day wherever the reader is.
    val state = rememberDatePickerState(initialSelectedDateMillis = day.atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli())
    val colors = DatePickerDefaults.colors(
        containerColor = Palette.surface, selectedDayContainerColor = Palette.tangerineButton, selectedYearContainerColor = Palette.tangerineButton,
        todayDateBorderColor = Palette.accentText, todayContentColor = Palette.accentText,
    )
    DatePickerDialog(
        onDismissRequest = { isOpen = false },
        confirmButton = {
            BarButton("OK", {
                isOpen = false
                state.selectedDateMillis?.let { set(ShelfWords.text(Instant.ofEpochMilli(it).atZone(ZoneOffset.UTC).toLocalDate())) }
            }, strong = true)
        },
        dismissButton = { DialogTextButton({ isOpen = false }) { Text("Cancel", style = SystemText.body, color = Palette.accentText) } },
        colors = colors,
    ) {
        EInkDialogWindow()
        DatePicker(state, colors = colors)
    }
}

/** People, tags and the like to tick, with a search. */
@Composable
private fun RuleValues(draft: ShelfRulesDraft, place: List<Int>, back: () -> Unit) {
    var query by rememberSaveable { mutableStateOf("") }
    val field = draft.condition(place)?.let { ShelfField.named(it.field) }
    val chosen = (draft.condition(place)?.value as? ShelfValue.Items)?.items.orEmpty()
    val options = remember(field) {
        val all = field?.let(draft.names::options).orEmpty()
        val known = all.map { it.id }.toSet()
        // One that has gone can still be taken off, so it stays in the list.
        chosen.filter { it !in known }.map { LibraryNames.Option(it, GONE) } + all
    }
    val words = query.trim()
    val found = if (words.isEmpty()) options else options.filter { it.name.contains(words, ignoreCase = true) }
    fun set(id: String, isOn: Boolean) {
        val condition = draft.condition(place) ?: return
        draft.set(place, condition.copy(value = ShelfValue.Items(if (isOn) chosen + id else chosen - id)))
    }
    SheetPage(field?.name.orEmpty(), "screen.ruleValues", onBack = back) { room ->
        Column(room) {
            LibrarySearchField(
                query, { query = it }, Modifier.padding(horizontal = Metrics.screenMargin, vertical = Metrics.spacing8), placeholder = "Search",
            )
            if (found.isEmpty()) {
                if (words.isEmpty()) {
                    PalettePlaceholder(Symbols.booksVertical, "Nothing to choose", "None of your books have this yet.")
                } else {
                    PalettePlaceholder(Symbols.magnifyingglass, "No results", "Nothing here matches “$words”.")
                }
            }
            LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = Metrics.spacing32)) {
                items(found, key = { it.id }) { option ->
                    val isOn = option.id in chosen
                    Row(
                        Modifier
                            .fillMaxWidth()
                            .heightIn(min = 52.dp)
                            .toggleable(isOn, role = Role.Checkbox) { set(option.id, it) }
                            .testTag("rule.option")
                            .padding(horizontal = Metrics.screenMargin, vertical = Metrics.spacing8),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(Metrics.spacing12),
                    ) {
                        Text(option.name, style = Typography.body, color = Palette.ink, modifier = Modifier.weight(1f))
                        TickMark(isOn)
                    }
                }
            }
        }
    }
}
