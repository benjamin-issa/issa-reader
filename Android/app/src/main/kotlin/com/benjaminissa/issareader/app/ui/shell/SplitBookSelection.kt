package com.benjaminissa.issareader.app.ui.shell

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.compositionLocalOf
import com.benjaminissa.issareader.core.model.Book

/**
 * Which book stands beside the Library on a foldable's inner display held
 * like a book (1.12.1). Ported from `SplitBookSelection` in
 * `AdaptiveSignals.swift`, iPhone Duo's.
 *
 * Asked by a cover whether there is a pane to select into, and otherwise the
 * book's page is pushed as it always has been. The stack is the Library tab's
 * pages above its shelf, as a list of one key per page; [close] and [show]
 * push the book's page through the function they are given, which answers
 * the key the new page has, and [open] takes the last one off, which the
 * shell then pops.
 */
class SplitBookSelection {
    var book: Book? by mutableStateOf(null)

    /** Whether the pane is showing, and so where a book asked for goes. */
    var isSplit: Boolean by mutableStateOf(false)

    /**
     * The divider as the split last showed it, kept for as long as it is
     * held: while the reader is open, or a page stands over the one closing
     * pushed. `LibrarySplit`'s, kept here with the selection, which outlives
     * it while the reader is open.
     */
    var heldDivider: Double? by mutableStateOf(null)

    /**
     * Whether the Library was divided when `LibrarySplit` last looked, so a
     * fold or an unfold while the reader was over it is caught up when the
     * Library comes back. Null before the first look.
     */
    var wasSplit: Boolean? = null

    /**
     * Counts the books asked for, so that asking for the one already in the
     * pane builds its page again and a request to read it is taken up.
     */
    var requests: Int by mutableIntStateOf(0)
        private set

    /** The book a close pushed onto the stack, and the stack it left. */
    private var collapsed: Pair<Book, List<Any>>? = null

    /** Whether another page has been pushed over that one: the page says so itself. */
    private var pageIsCovered = false

    /** Whether a page stands over the shelf, which the shelf says for the same reason. */
    private var shelfIsCovered = false

    /**
     * Closed: the selected book's page becomes the one the stack shows, so
     * the cover display carries on where the inner one was, and Back goes to
     * the shelf. Not over a page the stack cannot be told about: the book
     * stays chosen instead, and is in the pane when the phone opens.
     */
    fun close(path: MutableList<Any>, push: (Book) -> Any = { it }) {
        val book = book ?: return
        if (shelfIsCovered) return
        path.add(push(book))
        collapsed = book to path.toList()
        pageIsCovered = false
        this.book = null
    }

    /**
     * Opened again: the page that close pushed goes back into the pane, if
     * the stack is as close left it. Back from that page empties it, and a
     * link replaces it, and then there is nothing of close's left to move.
     */
    fun open(path: MutableList<Any>) {
        val collapsed = collapsed ?: return
        this.collapsed = null
        if (path != collapsed.second) return
        path.removeAt(path.lastIndex)
        book = collapsed.first
    }

    /**
     * Whether a page stands over the one close pushed, so that the split has
     * to wait for the reader to come back to it.
     */
    fun holdsSplit(path: List<Any>): Boolean = pageIsCovered && collapsed?.second == path

    /** The shelf came into view, or was uncovered. */
    fun shelfAppeared() {
        shelfIsCovered = false
    }

    /** The shelf left view: a page has been pushed over it. */
    fun shelfDisappeared() {
        shelfIsCovered = true
    }

    /** The page for this book came into view, or was uncovered. */
    fun pageAppeared(book: Book) {
        if (collapsed?.first?.uuid == book.uuid) pageIsCovered = false
    }

    /** The page for this book left view, and if it is still the stack's, a page has been pushed over it. */
    fun pageDisappeared(book: Book) {
        if (collapsed?.first?.uuid == book.uuid) pageIsCovered = true
    }

    /**
     * A book asked for from outside: a link, a widget. In the pane where there
     * is one; otherwise on the stack, as the page close would have pushed, so
     * that opening the phone puts it beside the shelf.
     */
    fun show(book: Book, path: MutableList<Any>, push: (Book) -> Any = { it }) {
        path.clear()
        requests += 1
        if (isSplit) {
            collapsed = null
            this.book = book
        } else {
            this.book = null
            path.add(push(book))
            collapsed = book to path.toList()
            pageIsCovered = false
        }
    }
}

/**
 * The selection while the pane is showing, and null otherwise: a cover asks
 * whether the book it draws is the one beside the shelf.
 */
val LocalSplitBookSelection = compositionLocalOf<SplitBookSelection?> { null }
