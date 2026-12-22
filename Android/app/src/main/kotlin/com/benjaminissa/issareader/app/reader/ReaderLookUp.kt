package com.benjaminissa.issareader.app.reader

import com.benjaminissa.issareader.render.LookUpTerm
import com.benjaminissa.issareader.render.TextRange

/**
 * What Look Up would ask a dictionary for: the word that was pressed, though
 * the press selected its whole sentence, or the short phrase the reader drew
 * the selection in to. Null where there is no one thing to ask about.
 */
val ReaderModel.lookUpTerm: LookUpTerm?
    get() {
        val selection = selection ?: return null
        val layout = layout ?: return null
        return LookUpTerm.of(layout.text, selection, selectionAnchor)
    }

/** Narrows the selection to what was looked up, so that the page shows it. Never past what was selected. */
fun ReaderModel.narrowSelection(range: TextRange) {
    val whole = selection ?: return
    if (range.length > 0 && range.location >= whole.location && range.end <= whole.end) selection = range
}

/** The book's language as it states it, or null where it does not. */
val ReaderModel.language: String? get() = book.language?.takeIf { it.isNotBlank() } ?: epubPackage?.metadata?.language
