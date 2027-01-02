package com.benjaminissa.issareader.app.ui.personal

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.input.TextFieldLineLimits
import androidx.compose.foundation.text.input.rememberTextFieldState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.RadioButton
import androidx.compose.material3.RadioButtonDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.model.BookAlert
import com.benjaminissa.issareader.app.model.BookRouter
import com.benjaminissa.issareader.app.model.changeShelf
import com.benjaminissa.issareader.app.ui.book.BookCover
import com.benjaminissa.issareader.app.ui.book.BookGridItem
import com.benjaminissa.issareader.app.ui.book.BookRoutes
import com.benjaminissa.issareader.app.ui.book.CoverGrid
import com.benjaminissa.issareader.app.ui.book.LocalBookRouter
import com.benjaminissa.issareader.app.ui.book.TagChip
import com.benjaminissa.issareader.app.ui.library.SeriesTileCells
import com.benjaminissa.issareader.app.ui.settings.keyFieldColors
import com.benjaminissa.issareader.app.ui.settings.keyFieldShape
import com.benjaminissa.issareader.app.ui.shell.LocalTabNavigator
import com.benjaminissa.issareader.app.ui.shell.PushedScreen
import com.benjaminissa.issareader.app.ui.shell.Refreshable
import com.benjaminissa.issareader.app.ui.shell.ShelfListRoute
import com.benjaminissa.issareader.app.ui.shell.appModel
import com.benjaminissa.issareader.core.download.BookMenu
import com.benjaminissa.issareader.core.model.Book
import com.benjaminissa.issareader.core.model.Shelf
import com.benjaminissa.issareader.core.model.ShelfIcon
import com.benjaminissa.issareader.core.model.ShelfRule
import com.benjaminissa.issareader.core.sync.LibraryDerivation
import com.benjaminissa.issareader.ui.DialogTextButton
import com.benjaminissa.issareader.ui.EInk
import com.benjaminissa.issareader.ui.InlineTitleBar
import com.benjaminissa.issareader.ui.LibrarySearchField
import com.benjaminissa.issareader.ui.LocalPlayerBand
import com.benjaminissa.issareader.ui.Metrics
import com.benjaminissa.issareader.ui.NumberBadge
import com.benjaminissa.issareader.ui.Overline
import com.benjaminissa.issareader.ui.Palette
import com.benjaminissa.issareader.ui.PalettePlaceholder
import com.benjaminissa.issareader.ui.PaperAlertDialog
import com.benjaminissa.issareader.ui.PaperMenu
import com.benjaminissa.issareader.ui.PaperSection
import com.benjaminissa.issareader.ui.RailHeader
import com.benjaminissa.issareader.ui.SettingsFooter
import com.benjaminissa.issareader.ui.ShelfTint
import com.benjaminissa.issareader.ui.Symbols
import com.benjaminissa.issareader.ui.SystemText
import com.benjaminissa.issareader.ui.Typography
import com.benjaminissa.issareader.ui.WaitingIndicator
import com.benjaminissa.issareader.ui.dashedOutline
import java.text.Collator
import kotlin.coroutines.cancellation.CancellationException
import kotlinx.coroutines.launch

// The reader's own shelves. `ShelfViews.swift`.

/** The app's drawing for each picture a shelf can have, by the SF Symbol `ShelfIcon` gives for it. */
internal val shelfDrawings: Map<String, Int> = mapOf(
    "airplane" to Symbols.airplane,
    "archivebox" to Symbols.archivebox,
    "atom" to Symbols.atom,
    "bolt" to Symbols.bolt,
    "book" to Symbols.book,
    "book.pages" to Symbols.bookPages,
    "bookmark" to Symbols.bookmark,
    "books.vertical" to Symbols.booksVertical,
    "brain" to Symbols.brain,
    "bubble.left" to Symbols.bubbleLeft,
    "calendar" to Symbols.calendar,
    "camera" to Symbols.camera,
    "camera.macro" to Symbols.cameraMacro,
    "carrot" to Symbols.carrot,
    "clock" to Symbols.clock,
    "cloud" to Symbols.cloud,
    "crown" to Symbols.crown,
    "cup.and.saucer" to Symbols.cupAndSaucer,
    "diamond" to Symbols.diamond,
    "figure.run" to Symbols.figureRun,
    "film" to Symbols.film,
    "flame" to Symbols.flame,
    "flask" to Symbols.flask,
    "folder" to Symbols.folder,
    "globe" to Symbols.globe,
    "graduationcap" to Symbols.graduationcap,
    "headphones" to Symbols.headphones,
    "heart" to Symbols.heart,
    "infinity" to Symbols.infinity,
    "leaf" to Symbols.leaf,
    "line.3.horizontal.decrease" to Symbols.line3HorizontalDecrease,
    "list.bullet" to Symbols.listBullet,
    "location.north.line" to Symbols.locationNorthLine,
    "map" to Symbols.map,
    "mic" to Symbols.mic,
    "moon" to Symbols.moon,
    "mountain.2" to Symbols.mountain2,
    "music.note" to Symbols.musicNote,
    "note.text" to Symbols.noteText,
    "paintbrush" to Symbols.paintbrush,
    "paintpalette" to Symbols.paintpalette,
    "pencil" to Symbols.pencil,
    "person" to Symbols.person,
    "person.2" to Symbols.person2,
    "scope" to Symbols.scope,
    "shield" to Symbols.shield,
    "sparkles" to Symbols.sparkles,
    "square.3.layers.3d" to Symbols.square3Layers3d,
    "square.grid.2x2" to Symbols.squareGrid2x2,
    "star" to Symbols.star,
    "sun.max" to Symbols.sunMax,
    "tag" to Symbols.tag,
    "target" to Symbols.target,
    "tree" to Symbols.tree,
    "trophy" to Symbols.trophy,
    "wineglass" to Symbols.wineglass,
)

private fun drawing(shelf: Shelf): Int = shelfDrawings[ShelfIcon.symbol(shelf)] ?: Symbols.booksVertical

/**
 * The picture and colour a shelf was given on Storyteller's website: a small
 * circle beside its name. Plain for a shelf that was given none, and on a panel,
 * which has no colours to draw.
 */
@Composable
internal fun ShelfMark(shelf: Shelf, modifier: Modifier = Modifier, size: Dp = 20.dp) {
    val tint = if (Palette.isEInk) null else ShelfTint.of(shelf.color)
    Box(
        modifier
            .size(size)
            .background(tint?.fill ?: Palette.surfaceRaised, CircleShape)
            // A colour near the ground's own still has an edge.
            .border(if (Palette.isEInk) 1.dp else 0.5.dp, if (Palette.isEInk) Palette.ink else Palette.ink.copy(alpha = 0.12f), CircleShape),
        contentAlignment = Alignment.Center,
    ) {
        Icon(
            painterResource(drawing(shelf)), contentDescription = null, tint = tint?.ink ?: Palette.inkSecondary,
            modifier = Modifier.size(size * 0.64f),
        )
    }
}

/** The shelves a book is on, and the way to change them. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun ShelvesSection(book: Book, modifier: Modifier) {
    val app = appModel
    val allowed = allowed()
    if (!allowed.shelves) return
    val state by app.shelves.state.collectAsState()
    val shelves = state.holding(book.uuid)
    LaunchedEffect(book.uuid, state.revision) { app.shelves.findSmartShelves(book) }
    if (shelves.isEmpty() && !allowed.changes) return
    val navigator = LocalTabNavigator.current
    var isEditing by rememberSaveable(book.uuid) { mutableStateOf(false) }
    Column(modifier) {
        SectionHeading(
            "Shelves", action = if (allowed.changes && shelves.isNotEmpty()) "Edit" else null,
            actionLabel = "Edit shelves", actionTag = "bookDetail.editShelves",
        ) { isEditing = true }
        if (shelves.isEmpty()) {
            Pill("Add to a shelf", { isEditing = true }, Modifier.testTag("bookDetail.editShelves"), symbol = Symbols.plus)
        } else {
            FlowRow(horizontalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
                for (shelf in shelves) {
                    TagChip(
                        shelf.name, isLinked = true,
                        modifier = if (shelf.uuid == shelves.first().uuid) Modifier.testTag("bookDetail.shelf") else Modifier,
                        mark = { ShelfMark(shelf, size = 18.dp) },
                    ) { navigator.push(BookRouter.Route.Shelf(shelf.uuid)) }
                }
            }
        }
    }
    if (isEditing) ShelfPickerSheet(book) { isEditing = false }
}

/** "Edit shelves", over whichever screen asked. */
@Composable
internal fun ShelfPickerSheet(book: Book, onDismiss: () -> Unit) {
    val navigator = LocalTabNavigator.current
    var isMaking by rememberSaveable { mutableStateOf(false) }
    PersonalSheet(onDismiss, wholeHeight = false) {
        ShelfPicker(book, onNew = { isMaking = true }) { uuid ->
            onDismiss()
            navigator.push(BookRouter.Route.Shelf(uuid))
        }
    }
    if (isMaking) NewShelfSheet(book, onDismiss = { isMaking = false })
}

/**
 * Which shelves a book is on: a tick each, and the smart ones its rules put it
 * on. A tick counts at once, as Material's lists of them do.
 */
@Composable
internal fun ShelfPicker(book: Book, onNew: () -> Unit, open: (String) -> Unit) {
    val app = appModel
    val state by app.shelves.state.collectAsState()
    var problem by remember { mutableStateOf<String?>(null) }
    // A tick is refused when the server is asked, and the sheet can be shut by
    // then. The page it was opened from says so.
    val router = LocalBookRouter.current
    val isOpen = remember { mutableStateOf(true) }
    DisposableEffect(Unit) { onDispose { isOpen.value = false } }
    fun tell(why: String) {
        if (isOpen.value) problem = why else router?.alert = BookAlert("That didn’t work", why)
    }
    LaunchedEffect(book.uuid, state.revision) { app.shelves.findSmartShelves(book) }
    Column(
        Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).testTag("screen.editShelves").padding(bottom = Metrics.spacing24),
    ) {
        Text(
            "Edit shelves", style = Typography.title, color = Palette.ink,
            modifier = Modifier.padding(horizontal = Metrics.screenMargin).semantics { heading() },
        )
        PaperSection(headerContent = { Overline("Your shelves") }) {
            for (shelf in state.shelves.orEmpty().filter { !it.isSmart }) {
                row {
                    val isOn = book.uuid in shelf.bookUuids
                    ShelfRow(
                        shelf, bookCount(shelf.bookUuids.size),
                        Modifier
                            .toggleable(isOn, role = Role.Checkbox) { on ->
                                app.scope.launch { app.changeShelf { it.put(listOf(book.uuid), on, shelf.uuid) }?.let(::tell) }
                            }
                            .testTag("shelves.row.${shelf.name}"),
                    ) { TickMark(isOn) }
                }
            }
            row {
                Row(
                    Modifier
                        .fillMaxWidth()
                        .heightIn(min = 56.dp)
                        .clickable(role = Role.Button, onClick = onNew)
                        .testTag("shelves.new")
                        .padding(horizontal = Metrics.spacing16, vertical = Metrics.spacing8),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(Metrics.spacing12),
                ) {
                    Box(Modifier.size(28.dp).background(Palette.accentTint, CircleShape), contentAlignment = Alignment.Center) {
                        Icon(painterResource(Symbols.plus), contentDescription = null, tint = Palette.accentText, modifier = Modifier.size(18.dp))
                    }
                    Text("New shelf…", style = Typography.body.copy(fontWeight = FontWeight.SemiBold), color = Palette.accentText)
                }
            }
        }
        val smart = state.holding(book.uuid).filter { it.isSmart }
        if (smart.isNotEmpty()) {
            PaperSection(headerContent = { Overline("Smart shelves") }) {
                for (shelf in smart) {
                    row {
                        ShelfRow(shelf, "This book matches its rules", Modifier.clickable(role = Role.Button) { open(shelf.uuid) }) {
                            Icon(painterResource(Symbols.chevronForward), contentDescription = null, tint = Palette.symbolQuaternary, modifier = Modifier.size(18.dp))
                        }
                    }
                }
            }
        }
    }
    Tells(problem) { problem = null }
}

/** A shelf in a list: its mark, its name, a line about it. */
@Composable
private fun ShelfRow(shelf: Shelf, caption: String, modifier: Modifier, trailing: @Composable () -> Unit) {
    Row(
        modifier.fillMaxWidth().heightIn(min = 56.dp).padding(horizontal = Metrics.spacing16, vertical = Metrics.spacing8),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(Metrics.spacing12),
    ) {
        ShelfMark(shelf, size = 28.dp)
        TwoLines(shelf.name, caption)
        trailing()
    }
}

// A new shelf

/**
 * Names a shelf and says which kind it is, then goes on to fill it.
 *
 * @param book the book it is being made for, which goes straight on it.
 * @param made told of the shelf made, for a screen that goes to it.
 */
@Composable
internal fun NewShelfSheet(book: Book? = null, onDismiss: () -> Unit, made: (Shelf) -> Unit = {}) {
    var holds by remember { mutableStateOf(false) }
    PersonalSheet(onDismiss, holds = holds) {
        NewShelfScreens(book, onHold = { holds = it }, onDone = onDismiss) {
            onDismiss()
            made(it)
        }
    }
}

@Composable
internal fun NewShelfScreens(book: Book?, onHold: (Boolean) -> Unit, onDone: () -> Unit, made: (Shelf) -> Unit) {
    val app = appModel
    val state by app.shelves.state.collectAsState()
    var name by rememberSaveable { mutableStateOf("") }
    var isSmart by rememberSaveable { mutableStateOf(false) }
    var steps by rememberSaveable(stateSaver = jsonSaver<List<ShelfStep>>()) { mutableStateOf(emptyList<ShelfStep>()) }
    var chosen by rememberSaveable(stateSaver = jsonSaver<Set<String>>()) { mutableStateOf(emptySet<String>()) }
    val draft = rememberShelfRulesDraft(Shelf(uuid = "", name = "", filter = ShelfRule.Group()))
    var isSaving by remember { mutableStateOf(false) }
    var problem by remember { mutableStateOf<String?>(null) }
    val trimmed = name.trim()
    val isTaken = state.isTaken(trimmed)
    // With a book to go on it, a shelf the reader fills is finished here.
    val isLastStep = book != null && !isSmart
    LaunchedEffect(steps, chosen) { onHold(chosen.isNotEmpty() || steps.firstOrNull() == ShelfStep.Rules) }

    fun create(with: Set<String>) {
        isSaving = true
        // In the library's order, which is the one they were chosen from.
        val books = app.books.map { it.uuid }.filter { it in with }
        app.scope.launch {
            problem = app.changeShelf { made(it.create(trimmed, books)) }
            isSaving = false
        }
    }
    fun goOn() {
        if (trimmed.isEmpty() || isTaken || isSaving) return
        if (isLastStep) return create(setOfNotNull(book?.uuid))
        if (isSmart) draft.call(trimmed)
        steps = listOf(if (isSmart) ShelfStep.Rules else ShelfStep.Books)
    }

    SheetSteps(steps, { steps = it }) { step, back ->
        when (step) {
            null -> SheetPage(
                "New shelf", "screen.newShelf",
                leading = { BarButton("Cancel", onDone) },
                trailing = {
                    BarButton(
                        if (isLastStep) "Create" else "Next", ::goOn, Modifier.testTag("newShelf.next"),
                        enabled = trimmed.isNotEmpty() && !isTaken && !isSaving, strong = true,
                    )
                },
            ) { room ->
                val focus = remember { FocusRequester() }
                LaunchedEffect(Unit) { if (name.isEmpty()) runCatching { focus.requestFocus() } }
                Column(room.verticalScroll(rememberScrollState())) {
                    Column(Modifier.padding(start = Metrics.screenMargin, end = Metrics.screenMargin, top = Metrics.spacing8)) {
                        OutlinedTextField(
                            value = name, onValueChange = { name = it }, singleLine = true,
                            modifier = Modifier.fillMaxWidth().focusRequester(focus).testTag("newShelf.name"),
                            label = { Text("Name") }, textStyle = Typography.body.copy(color = Palette.ink), isError = isTaken,
                            keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences, imeAction = ImeAction.Next),
                            keyboardActions = KeyboardActions { goOn() },
                            shape = keyFieldShape(), colors = keyFieldColors(),
                        )
                        if (isTaken) {
                            SettingsFooter("You already have a shelf called “$trimmed”.", Modifier.padding(horizontal = Metrics.spacing16, vertical = Metrics.spacing8))
                        }
                    }
                    PaperSection {
                        row { KindRow("Choose the books myself", "You add them and take them off.", Symbols.booksVertical, !isSmart) { isSmart = false } }
                        row { KindRow("Fill it with rules", "Books come and go as they match.", Symbols.line3HorizontalDecrease, isSmart) { isSmart = true } }
                    }
                }
            }
            ShelfStep.Books -> BookChooser(
                trimmed, before = emptyList(), isOn = { it in chosen }, set = { uuid, isOn -> chosen = if (isOn) chosen + uuid else chosen - uuid },
                onBack = back, done = { if (!isSaving) create(chosen) },
            )
            ShelfStep.Rules -> ShelfRulesForm(draft, { steps = steps + it }, isNew = true, onBack = back, saved = made)
            else -> ShelfStepView(step, draft, steps, { steps = it }, back)
        }
    }
    Tells(problem, "The shelf wasn’t made") { problem = null }
}

@Composable
private fun KindRow(title: String, caption: String, symbol: Int, isSelected: Boolean, select: () -> Unit) {
    Row(
        Modifier
            .fillMaxWidth()
            .heightIn(min = 64.dp)
            .selectable(isSelected, role = Role.RadioButton, onClick = select)
            .padding(horizontal = Metrics.spacing16, vertical = Metrics.spacing8),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(Metrics.spacing12),
    ) {
        Icon(painterResource(symbol), contentDescription = null, tint = Palette.inkSecondary, modifier = Modifier.size(22.dp))
        TwoLines(title, caption)
        RadioButton(
            isSelected, onClick = null,
            colors = RadioButtonDefaults.colors(selectedColor = Palette.tangerineButton, unselectedColor = Palette.outline),
        )
    }
}

/**
 * The screens of a sheet, the one after another, sliding as a screen's own do.
 * Each keeps how far it was scrolled while another is over it.
 */
@Composable
internal fun SheetSteps(steps: List<ShelfStep>, set: (List<ShelfStep>) -> Unit, page: @Composable (ShelfStep?, back: () -> Unit) -> Unit) {
    val holder = rememberSaveableStateHolder()
    fun key(steps: List<ShelfStep>) = "${steps.size} ${steps.lastOrNull()}"
    // Never past the first: a screen sliding away keeps its Back live until the
    // next frame.
    val back: () -> Unit = {
        if (steps.isNotEmpty()) {
            holder.removeState(key(steps))
            set(steps.dropLast(1))
        }
    }
    BackHandler(enabled = steps.isNotEmpty(), onBack = back)
    val eink = Palette.isEInk
    AnimatedContent(
        steps,
        transitionSpec = {
            when {
                // A panel would draw every step of the slide over the last.
                eink || targetState.size == initialState.size -> EnterTransition.None togetherWith ExitTransition.None
                targetState.size > initialState.size -> slideInHorizontally { it } togetherWith slideOutHorizontally { -it / 3 }
                else -> slideInHorizontally { -it / 3 } togetherWith slideOutHorizontally { it }
            }
        },
        label = "shelfSteps",
    ) { shown ->
        holder.SaveableStateProvider(key(shown)) { page(shown.lastOrNull(), back) }
    }
}

/**
 * The library as a list with a tick on each book: what goes on a shelf.
 *
 * @param before what was on the shelf as this opened, listed first. It stays so
 *   while the reader ticks: a row that jumped to the other list would be lost.
 */
@Composable
internal fun BookChooser(
    title: String,
    before: List<String>,
    isOn: (String) -> Boolean,
    set: (String, Boolean) -> Unit,
    onBack: (() -> Unit)? = null,
    done: () -> Unit,
) {
    val app = appModel
    var query by rememberSaveable { mutableStateOf("") }
    val everythingElse = remember(app.books) {
        val order = Collator.getInstance()
        app.books.filter { it.uuid !in before }.sortedWith(compareBy(order) { it.title })
    }
    val words = query.trim()
    val folded = remember(words) { LibraryDerivation.fold(words) }
    fun found(books: List<Book>) =
        if (words.isEmpty()) books
        else books.filter { folded in LibraryDerivation.fold(it.title) || folded in LibraryDerivation.fold(it.byline) }
    val on = found(before.mapNotNull { app.bookByUuid[it] })
    val rest = found(everythingElse)
    SheetPage(
        title, "screen.chooseBooks", onBack = onBack,
        trailing = { BarButton("Done", done, Modifier.testTag("chooseBooks.done"), strong = true) },
    ) { room ->
        Column(room) {
            LibrarySearchField(
                query, { query = it }, Modifier.padding(horizontal = Metrics.screenMargin, vertical = Metrics.spacing8),
                placeholder = "Search your library",
            )
            if (on.isEmpty() && rest.isEmpty() && words.isNotEmpty()) {
                PalettePlaceholder(Symbols.magnifyingglass, "No results", "Nothing in your library matches “$words”.")
            }
            LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = Metrics.spacing32)) {
                if (on.isNotEmpty()) {
                    item { ListHeading("On this shelf") }
                    items(on, key = { it.uuid }) { book -> ChooserRow(book, isOn(book.uuid)) { set(book.uuid, it) } }
                }
                if (rest.isNotEmpty()) {
                    if (before.isNotEmpty()) item { ListHeading("Everything else") }
                    items(rest, key = { it.uuid }) { book -> ChooserRow(book, isOn(book.uuid)) { set(book.uuid, it) } }
                }
            }
        }
    }
}

@Composable
internal fun ListHeading(title: String) {
    Overline(title, Modifier.padding(start = Metrics.screenMargin, end = Metrics.screenMargin, top = Metrics.spacing16, bottom = Metrics.spacing8).semantics { heading() })
}

@Composable
private fun ChooserRow(book: Book, isOn: Boolean, set: (Boolean) -> Unit) {
    Row(
        Modifier
            .fillMaxWidth()
            .toggleable(isOn, role = Role.Checkbox, onValueChange = set)
            .testTag("chooseBooks.row")
            .padding(horizontal = Metrics.screenMargin, vertical = Metrics.spacing8),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(Metrics.spacing12),
    ) {
        // Until there is a cover it draws a letter, which was read out before the title.
        BookCover(book, Modifier.width(34.dp).clearAndSetSemantics {})
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
            Text(book.title, style = Typography.body, color = Palette.ink, maxLines = 2, overflow = TextOverflow.Ellipsis)
            Text(book.byline, style = Typography.footnote, color = Palette.inkSecondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        TickMark(isOn)
    }
}

// A shelf's page

/** "9 books that match your rules". */
internal fun shelfSummary(count: Int?, isSmart: Boolean): String = when {
    count == null -> if (isSmart) "Books that match your rules" else ""
    !isSmart -> bookCount(count)
    count == 1 -> "1 book that matches your rules"
    else -> "$count books that match your rules"
}

private enum class ShelfSheet { BOOKS, RULES, RENAME, DELETE }

/** The books on one of the reader's shelves. */
@Composable
internal fun ShelfScreen(uuid: String) {
    val app = appModel
    val navigator = LocalTabNavigator.current
    val state by app.shelves.state.collectAsState()
    val shelf = state.shelf(uuid)
    val canChange = allowed().changes
    val books = shelf?.let { state.bookUuids(it) }.orEmpty().distinct().mapNotNull { app.bookByUuid[it] }
    var couldNotLoad by remember { mutableStateOf(false) }
    var sheet by rememberSaveable { mutableStateOf<ShelfSheet?>(null) }
    var problem by remember { mutableStateOf<String?>(null) }

    suspend fun load() {
        val known = app.shelves.state.value.shelf(uuid) ?: return
        couldNotLoad = try {
            app.shelves.load(known)
            false
        } catch (error: CancellationException) {
            throw error
        } catch (_: Exception) {
            true
        }
    }
    LaunchedEffect(uuid, state.revision) { load() }

    BookRoutes(place = BookMenu.Place.UserShelf(uuid, isSmart = shelf?.isSmart == true)) {
        PushedScreen(
            shelf?.name ?: "Shelf", Modifier.testTag("screen.shelf"),
            topBar = {
                InlineTitleBar(
                    shelf?.name ?: "Shelf", onBack = if (navigator.showsBack) ({ navigator.back() }) else null,
                    actions = { if (shelf != null && canChange) ShelfOptions(shelf) { sheet = it } },
                )
            },
        ) { padding ->
            Refreshable(
                onRefresh = {
                    app.refreshLibrary()
                    load()
                },
                scope = app.scope, modifier = Modifier.padding(padding).fillMaxSize(),
            ) {
                LazyVerticalGrid(
                    columns = CoverGrid.cells,
                    modifier = Modifier.fillMaxSize().testTag("content.shelf"),
                    contentPadding = PaddingValues(
                        start = Metrics.screenMargin, end = Metrics.screenMargin, bottom = Metrics.screenMargin + LocalPlayerBand.current,
                    ),
                    horizontalArrangement = Arrangement.spacedBy(CoverGrid.columnSpacing, Alignment.Start),
                    verticalArrangement = Arrangement.spacedBy(CoverGrid.rowSpacing),
                ) {
                    if (shelf == null) {
                        item(span = { GridItemSpan(maxLineSpan) }) {
                            PalettePlaceholder(Symbols.booksVertical, "Shelf unavailable", "It may have been deleted on another device.")
                        }
                        return@LazyVerticalGrid
                    }
                    item(key = "header", span = { GridItemSpan(maxLineSpan) }) {
                        Row(
                            Modifier.fillMaxWidth().heightIn(min = 44.dp),
                            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Metrics.spacing8),
                        ) {
                            ShelfMark(shelf)
                            Text(
                                shelfSummary(state.count(shelf), shelf.isSmart), style = Typography.footnote, color = Palette.inkSecondary,
                                modifier = Modifier.weight(1f),
                            )
                            if (shelf.isSmart && canChange) {
                                Box(
                                    Modifier.heightIn(min = 44.dp).clickable(role = Role.Button) { sheet = ShelfSheet.RULES }.testTag("shelf.editRules"),
                                    contentAlignment = Alignment.Center,
                                ) { LinkText("Edit rules") }
                            }
                        }
                    }
                    // What a smart shelf holds is the server's to say, and may not
                    // be known yet. That is not a shelf nothing matches.
                    val isPartial = shelf.isSmart && state.count(shelf).let { it == null || state.bookUuids(shelf).size < it }
                    if (books.isEmpty() && !isPartial) {
                        item(span = { GridItemSpan(maxLineSpan) }) {
                            PalettePlaceholder(
                                drawing(shelf),
                                if (shelf.isSmart) "No books match" else "Nothing on this shelf yet",
                                if (shelf.isSmart) "Books appear here when they match your rules." else "Add books here, or from a book’s own page.",
                                actionTitle = if (!canChange) null else if (shelf.isSmart) "Edit rules" else "Choose books…",
                                action = { sheet = if (shelf.isSmart) ShelfSheet.RULES else ShelfSheet.BOOKS },
                            )
                        }
                    }
                    items(books, key = { it.uuid }) { BookGridItem(it) }
                    if (isPartial) {
                        item(span = { GridItemSpan(maxLineSpan) }) {
                            if (couldNotLoad) {
                                Text("${if (books.isEmpty()) "Its books" else "The rest"} will show when your server can be reached.", style = Typography.footnote, color = Palette.inkSecondary)
                            } else {
                                Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) { WaitingIndicator(Palette.tangerine, 2.dp, 24.dp) }
                            }
                        }
                    }
                }
            }
        }
    }
    val close = { sheet = null }
    when (if (shelf == null) null else sheet) {
        ShelfSheet.BOOKS -> {
            val before = rememberSaveable(saver = jsonSaver<List<String>>()) { shelf!!.bookUuids }
            PersonalSheet(close) {
                BookChooser(
                    shelf!!.name, before, isOn = { it in shelf.bookUuids },
                    set = { book, isOn -> app.scope.launch { app.changeShelf { it.put(listOf(book), isOn, uuid) }?.let { problem = it } } }, done = close,
                )
            }
        }
        ShelfSheet.RULES -> ShelfRulesSheet(shelf!!, close)
        ShelfSheet.RENAME -> RenameShelf(shelf!!, close) { name -> app.scope.launch { problem = app.changeShelf { it.rename(uuid, name) } } }
        ShelfSheet.DELETE -> Confirm(
            "Delete “${shelf!!.name}”?", "The books on it stay in your library.", "Delete shelf", close,
        ) {
            app.scope.launch {
                problem = app.changeShelf {
                    it.delete(uuid)
                    navigator.leaveShelf(uuid)
                }
            }
        }
        null -> Unit
    }
    Tells(problem) { problem = null }
}

/** The shelf's own menu. */
@Composable
private fun ShelfOptions(shelf: Shelf, open: (ShelfSheet) -> Unit) {
    var isOpen by remember { mutableStateOf(false) }
    Box {
        IconButton({ isOpen = true }, Modifier.testTag("shelf.options")) {
            Icon(painterResource(Symbols.ellipsis), contentDescription = "Shelf options", tint = Palette.ink)
        }
        PaperMenu(isOpen, { isOpen = false }) {
            val choose = { sheet: ShelfSheet ->
                isOpen = false
                open(sheet)
            }
            OptionRow(
                if (shelf.isSmart) "Edit rules…" else "Choose books…", if (shelf.isSmart) Symbols.line3HorizontalDecrease else Symbols.checkmarkCircle,
            ) { choose(if (shelf.isSmart) ShelfSheet.RULES else ShelfSheet.BOOKS) }
            OptionRow("Rename…", Symbols.pencil) { choose(ShelfSheet.RENAME) }
            HorizontalDivider(thickness = if (Palette.isEInk) EInk.divider else 0.5.dp, color = Palette.border)
            OptionRow("Delete shelf…", Symbols.trash, Palette.alert) { choose(ShelfSheet.DELETE) }
        }
    }
}

@Composable
internal fun OptionRow(title: String, symbol: Int, color: Color = Palette.ink, onClick: () -> Unit) {
    DropdownMenuItem(
        text = { Text(title, style = SystemText.body, color = color) },
        trailingIcon = { Icon(painterResource(symbol), contentDescription = null, tint = color, modifier = Modifier.size(22.dp)) },
        onClick = onClick,
    )
}

@Composable
private fun RenameShelf(shelf: Shelf, onDismiss: () -> Unit, rename: (String) -> Unit) {
    val state by appModel.shelves.state.collectAsState()
    val name = rememberTextFieldState(shelf.name)
    val trimmed = name.text.trim().toString()
    val isTaken = state.isTaken(trimmed, except = shelf.uuid)
    val isAllowed = trimmed.isNotEmpty() && !isTaken
    PaperAlertDialog(
        onDismissRequest = onDismiss,
        confirmButton = {
            BarButton("Rename", {
                onDismiss()
                rename(trimmed)
            }, Modifier.testTag("shelf.rename"), enabled = isAllowed, strong = true)
        },
        dismissButton = { DialogTextButton(onDismiss) { Text("Cancel", style = SystemText.body, color = Palette.accentText) } },
        title = { Text("Rename shelf", style = SystemText.headline, color = Palette.ink) },
        text = {
            OutlinedTextField(
                state = name, lineLimits = TextFieldLineLimits.SingleLine, label = { Text("Name") }, isError = isTaken,
                modifier = Modifier.fillMaxWidth().testTag("shelf.newName"), textStyle = Typography.body.copy(color = Palette.ink),
                supportingText = if (isTaken) ({ Text("You already have a shelf called “$trimmed”.") }) else null,
                keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences),
                shape = keyFieldShape(), colors = keyFieldColors(),
            )
        },
    )
}

// In Browse

/** The reader's shelves as stacked-cover tiles, with a "See all" to the full list. */
@Composable
internal fun ShelvesRail(shelves: List<Shelf>) {
    val navigator = LocalTabNavigator.current
    Column(Modifier.testTag("rail.shelves"), verticalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
        RailHeader("Shelves", onSeeAll = { navigator.push(ShelfListRoute) })
        LazyRow(
            // The rotated back cover pokes above the tile's frame.
            contentPadding = PaddingValues(start = Metrics.screenMargin, end = Metrics.screenMargin, top = Metrics.spacing4),
            horizontalArrangement = Arrangement.spacedBy(Metrics.spacing12),
            verticalAlignment = Alignment.Top,
        ) {
            items(shelves, key = { it.uuid }) { ShelfTile(it) }
        }
    }
}

/** One shelf: its first two covers fanned, a count, its name. */
@Composable
private fun ShelfTile(shelf: Shelf, modifier: Modifier = Modifier) {
    val app = appModel
    val navigator = LocalTabNavigator.current
    val state by app.shelves.state.collectAsState()
    val count = state.count(shelf)
    val books = state.bookUuids(shelf).take(4).mapNotNull { app.bookByUuid[it] }
    val (width, coverWidth) = 104.dp to 60.dp
    Column(
        modifier
            .width(width)
            .clickable(role = Role.Button) { navigator.push(BookRouter.Route.Shelf(shelf.uuid)) }
            .testTag("cell.shelf.${shelf.uuid}")
            .semantics { contentDescription = listOfNotNull(shelf.name, count?.let(::bookCount)).joinToString(", ") },
        verticalArrangement = Arrangement.spacedBy(Metrics.spacing8),
    ) {
        val coverHeight = coverWidth / Metrics.COVER_ASPECT
        Box(Modifier.width(width).heightIn(min = coverHeight + 6.dp)) {
            books.getOrNull(1)?.let { back -> Box(Modifier.width(coverWidth).offset(y = 6.dp).rotate(-4f)) { BookCover(back) } }
            val front = books.firstOrNull()
            if (front != null) {
                Box(Modifier.width(coverWidth).offset(x = 22.dp)) { BookCover(front) }
            } else {
                Box(Modifier.offset(x = 22.dp).size(coverWidth, coverHeight).dashedOutline(Palette.borderStrong, Metrics.radiusSmall, 1.dp))
            }
            if (count != null) NumberBadge("$count", Modifier.align(Alignment.BottomEnd))
        }
        Row(horizontalArrangement = Arrangement.spacedBy(Metrics.spacing4)) {
            ShelfMark(shelf, size = 16.dp)
            Text(shelf.name, style = Typography.serif(13f, FontWeight.Medium), color = Palette.ink, maxLines = 2, overflow = TextOverflow.Ellipsis)
        }
    }
}

/** Every shelf, as tiles, and the way to make another. */
@Composable
internal fun ShelvesListScreen() {
    val app = appModel
    val navigator = LocalTabNavigator.current
    val state by app.shelves.state.collectAsState()
    var isMaking by rememberSaveable { mutableStateOf(false) }
    val canChange = allowed().changes
    PushedScreen(
        "Shelves", Modifier.testTag("screen.shelves"),
        topBar = {
            InlineTitleBar(
                "Shelves", onBack = if (navigator.showsBack) ({ navigator.back() }) else null,
                actions = {
                    if (canChange) {
                        IconButton({ isMaking = true }, Modifier.testTag("shelves.new")) {
                            Icon(painterResource(Symbols.plus), contentDescription = "New shelf", tint = Palette.ink)
                        }
                    }
                },
            )
        },
    ) { padding ->
        Refreshable(onRefresh = { app.refreshLibrary() }, scope = app.scope, modifier = Modifier.padding(padding).fillMaxSize()) {
            LazyVerticalGrid(
                columns = SeriesTileCells,
                modifier = Modifier.fillMaxSize(),
                contentPadding = PaddingValues(
                    start = Metrics.screenMargin, top = Metrics.spacing16, end = Metrics.screenMargin, bottom = Metrics.spacing16 + LocalPlayerBand.current,
                ),
                horizontalArrangement = Arrangement.spacedBy(Metrics.spacing16),
                verticalArrangement = Arrangement.spacedBy(Metrics.spacing24),
            ) {
                items(state.shelves.orEmpty(), key = { it.uuid }) { ShelfTile(it) }
            }
        }
    }
    if (isMaking) NewShelfSheet(onDismiss = { isMaking = false }) { navigator.push(BookRouter.Route.Shelf(it.uuid)) }
}
