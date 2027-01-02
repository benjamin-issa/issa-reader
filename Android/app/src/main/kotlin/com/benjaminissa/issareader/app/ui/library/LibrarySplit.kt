package com.benjaminissa.issareader.app.ui.library

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.width
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInWindow
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import androidx.navigation.NavBackStackEntry
import androidx.navigation.NavController
import androidx.navigation.NavDestination.Companion.hasRoute
import androidx.navigation.toRoute
import com.benjaminissa.issareader.app.ui.book.BookDetailScreen
import com.benjaminissa.issareader.app.ui.shell.BookDetailRoute
import com.benjaminissa.issareader.app.ui.shell.LibraryHome
import com.benjaminissa.issareader.app.ui.shell.LibraryTab
import com.benjaminissa.issareader.app.ui.shell.LocalAdaptiveSignals
import com.benjaminissa.issareader.app.ui.shell.LocalSplitBookSelection
import com.benjaminissa.issareader.app.ui.shell.LocalTabNavigator
import com.benjaminissa.issareader.app.ui.shell.ReadingTab
import com.benjaminissa.issareader.app.ui.shell.SettingsTab
import com.benjaminissa.issareader.app.ui.shell.SplitBookSelection
import com.benjaminissa.issareader.app.ui.shell.TabNavigator
import com.benjaminissa.issareader.app.ui.shell.appModel
import com.benjaminissa.issareader.ui.Palette
import com.benjaminissa.issareader.ui.PalettePlaceholder
import com.benjaminissa.issareader.ui.Symbols

/**
 * The Library tab's stack and, where the display divides — a foldable's
 * inner display held like a book — the selected book's page beside it, with
 * the divider on the hinge (1.12.1). Ported from `LibrarySplit.swift`.
 *
 * One stack in one place whether the pane is there or not, so opening and
 * closing the phone keeps the shelf, the search and the scroll position: the
 * pane comes and goes beside it. Everywhere else — every phone, every tablet,
 * and a foldable shut — it is the stack alone, as 1.12.0 drew it.
 *
 * Closing the phone with a book in the pane pushes its page on the stack, so
 * the cover display carries on where the inner one was, and opening it again
 * puts that page back in the pane, if the stack is as closing left it
 * ([SplitBookSelection]). While the reader is open, or a page stands over the
 * one closing pushed, the split stays as it is and catches up after.
 *
 * @param active whether the Library tab is the one showing: the other tabs
 *   never divide.
 */
@Composable
fun LibrarySplit(
    selection: SplitBookSelection,
    nav: NavController,
    active: Boolean,
    content: @Composable () -> Unit,
) {
    val app = appModel
    val signals = LocalAdaptiveSignals.current
    val density = LocalDensity.current
    // Where this view begins in the window, which the hinge is measured in.
    var minX by remember { mutableFloatStateOf(0f) }
    val backStack by nav.currentBackStack.collectAsState()
    val path = libraryPath(backStack)

    val live = if (active) signals.divider?.let { it - minX } else null
    // Something stands over the split, so it stays as it is: the reader, or
    // a page pushed over the one closing put on the stack, or a sheet with
    // something unsaved in it, which would go with the page under it.
    val held = app.visibleReaderUuid != null || app.sheetsHeld > 0 || selection.holdsSplit(path)
    val holding = (live != null || selection.heldDivider != null) && held
    val divider = if (holding) selection.heldDivider else live
    val split = divider != null

    LaunchedEffect(divider, holding) { if (!holding) selection.heldDivider = divider }
    LaunchedEffect(split) { selection.isSplit = split }
    // Opening and closing, not the first composition: a launch on the inner
    // display has nothing on the stack to move. Nor a change of tab, which
    // takes the split away with the Library and has no page to move either.
    // What it was is the selection's, so a fold while the reader was open is
    // caught up when the Library comes back.
    LaunchedEffect(split) {
        val previous = selection.wasSplit
        selection.wasSplit = split
        if (previous == null || previous == split || !active) return@LaunchedEffect
        val current = libraryPath(nav.currentBackStack.value)
        if (split) {
            val before = current.size
            selection.open(current)
            if (current.size < before) nav.popBackStack()
        } else {
            selection.close(current) { book -> pushPage(nav, book.uuid) }
        }
    }
    // What the shelf and the page closing pushed say for themselves on the
    // iPhone, read here from the stack: whether a page stands over each.
    val top = backStack.lastOrNull()
    LaunchedEffect(top?.id) {
        if (top == null) return@LaunchedEffect
        if (top.destination.hasRoute<LibraryHome>()) selection.shelfAppeared() else if (onLibraryTab(backStack)) selection.shelfDisappeared()
        val page = top.takeIf { it.destination.hasRoute<BookDetailRoute>() }?.toRoute<BookDetailRoute>()?.uuid
        page?.let { app.bookByUuid[it] }?.let { selection.pageAppeared(it) }
        for (entry in backStack.dropLast(1)) {
            if (!entry.destination.hasRoute<BookDetailRoute>()) continue
            app.bookByUuid[entry.toRoute<BookDetailRoute>().uuid]?.let { selection.pageDisappeared(it) }
        }
    }

    // In the stack's column a cover selects into the pane instead of pushing
    // the book's page; everything else is pushed as it always was, and with
    // no pane, everything is.
    val stackNavigator = remember(nav, selection) {
        TabNavigator(nav, intercept = { destination ->
            val book = (destination as? BookDetailRoute)?.let { app.bookByUuid[it.uuid] }
            // As the iPhone's cover does: the book is the pane's, and
            // nothing is pushed over the shelf the pane is there to keep.
            if (selection.isSplit && book != null) {
                selection.book = book
                true
            } else {
                false
            }
        })
    }
    val paneNavigator = remember(nav) { TabNavigator(nav, showsBack = false) }

    Row(
        Modifier
            .fillMaxSize()
            .onGloballyPositioned { minX = with(density) { it.positionInWindow().x.toDp().value } },
    ) {
        Box(
            Modifier
                .fillMaxHeight()
                .then(if (divider != null) Modifier.width(maxOf(divider, 0.0).dp) else Modifier.weight(1f)),
        ) {
            CompositionLocalProvider(
                LocalTabNavigator provides stackNavigator,
                LocalSplitBookSelection provides if (split) selection else null,
            ) {
                content()
            }
        }
        if (divider != null) {
            Box(Modifier.width(1.dp).fillMaxHeight().background(Palette.border))
            Box(
                Modifier
                    .weight(1f)
                    .fillMaxHeight()
                    .background(Palette.paper)
                    .testTag("split.detail"),
                contentAlignment = Alignment.Center,
            ) {
                val book = selection.book
                if (book != null) {
                    // Built again for a request to read the book already here.
                    key(book.uuid, selection.requests) {
                        CompositionLocalProvider(LocalTabNavigator provides paneNavigator) {
                            BookDetailScreen(book.uuid)
                        }
                    }
                } else {
                    PalettePlaceholder(
                        symbol = Symbols.booksVertical,
                        title = "Choose a Book",
                        message = "Its details open here, beside the shelf.",
                    )
                }
            }
        }
    }
}

/**
 * The Library tab's pages above its shelf, as the stack [SplitBookSelection]
 * edits: a key per page, the entry's own id, which a page pushed again does
 * not share.
 */
internal fun libraryPath(backStack: List<NavBackStackEntry>): MutableList<Any> {
    val home = backStack.indexOfLast { it.destination.hasRoute<LibraryHome>() }
    if (home < 0 || !onLibraryTab(backStack)) return mutableListOf()
    return backStack.drop(home + 1).map<NavBackStackEntry, Any> { it.id }.toMutableList()
}

/** Whether the stack showing is the Library tab's: its graph is the last tab graph on it. */
private fun onLibraryTab(backStack: List<NavBackStackEntry>): Boolean {
    val tab = backStack.lastOrNull { entry ->
        entry.destination.hasRoute<LibraryTab>() || entry.destination.hasRoute<ReadingTab>() || entry.destination.hasRoute<SettingsTab>()
    }
    return tab?.destination?.hasRoute<LibraryTab>() == true
}

/** Pushes a book's page as closing does, answering its key on the stack. */
private fun pushPage(nav: NavController, uuid: String): Any {
    nav.navigate(BookDetailRoute(uuid))
    return nav.currentBackStackEntry?.id ?: uuid
}
