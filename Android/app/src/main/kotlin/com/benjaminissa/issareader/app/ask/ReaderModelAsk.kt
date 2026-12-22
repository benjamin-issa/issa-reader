package com.benjaminissa.issareader.app.ask

import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.ask.AskHighlight
import com.benjaminissa.issareader.ask.BookSource
import com.benjaminissa.issareader.ask.Passage
import com.benjaminissa.issareader.ask.ReadingBoundary
import com.benjaminissa.issareader.app.reader.ReadingBoundary as ReaderBoundary

/*
 * Where the reader has got to, and which file to answer from: Swift's
 * `ReaderModel+Ask`. In a file of its own because these are the only things
 * the Ask machinery ever asks the reader for — everything else it needs comes
 * out of the index.
 *
 * The reader computes both itself (`ReaderModel.readingBoundary()` and
 * `askSource()`, in the reader's own types, ported before `:ask` was); these
 * hand them across in the engine's.
 */

/**
 * The line past which the model is never shown anything, in the engine's type.
 *
 * Computed on the main thread at the moment of asking and then carried by
 * value: an answer that takes twenty seconds must be bounded by where the
 * reader was when they asked, and the footer under it has to name the same
 * place the SQL used. The narrated sentence's end when the voice is running in
 * the chapter on screen; otherwise the end of what the page *paints*.
 */
fun ReaderModel.askBoundary(): ReadingBoundary? = readingBoundary()?.let(::askBoundary)

/**
 * The boundary for a question about [reaching]: where the reader is, lifted
 * to the end of the highlight when narration is running behind the page it
 * was made on — and never past what the page on screen paints.
 *
 * Swift lifted the boundary to a highlight's end wherever it was in the
 * chapter, so "Try again" after paging back sent text past where the reader
 * now is. A highlight made on the page on screen ends inside it, so this is
 * Swift's lift for every fresh one; one carried over from a later page lifts
 * the boundary only as far as this page goes, and the coordinator then cuts
 * the highlight to the boundary.
 */
fun ReaderModel.askBoundary(reaching: AskHighlight?): ReadingBoundary? {
    val base = askBoundary() ?: return null
    val highlight = reaching ?: return base
    // Nothing lifts it past a place that is the voice's: what is on screen then
    // is somewhere they have scrolled to, and may be in another chapter.
    if (voiceHasThePlace) return base
    val pageEnd = visiblePageEnd() ?: return base
    val onScreen = highlight.clamped(base.copy(charOffset = maxOf(base.charOffset, pageEnd))) ?: return base
    return base.reaching(onScreen)
}

/**
 * The text selected on screen as the engine's highlight: Swift's
 * `ReaderModel.askHighlight(userInitiatedOnly:)`, clamped to the page on
 * screen by [ReaderModel.askSelection].
 */
fun ReaderModel.askHighlight(userInitiatedOnly: Boolean = false): AskHighlight? =
    askSelection(userInitiatedOnly)?.let { AskHighlight(it.text, it.chapterIndex, it.end) }

/**
 * Whether the sparkle, the voice launch and a keyboard shortcut take the
 * reader's selection along into the sheet they open: over nothing, and over
 * a question that failed with the sheet closed; not over an answer being
 * worked out, or held, or waiting to be read, which is what they open to.
 *
 * Swift skipped the selection over any job at all, so a question that had
 * failed out of sight — which shows no pulse and no dot — left the reader's
 * selection behind without a word (the 11 Dec review of PR #27, finding 11).
 */
internal fun opensWithSelection(job: AskJob?): Boolean = job == null || !(job.isPending || job.state.isAnswered)

/** The reader's own selection, for the sparkle and the voice launch to take along: see [opensWithSelection]. */
fun ReaderModel.idleSelectionHighlight(job: AskJob?): AskHighlight? =
    if (opensWithSelection(job)) askHighlight(userInitiatedOnly = true) else null

/** The reader's boundary in the engine's terms: the same fields, the same coordinate. */
internal fun askBoundary(reader: ReaderBoundary): ReadingBoundary = ReadingBoundary(
    spineIndex = reader.spineIndex,
    charOffset = reader.charOffset,
    chapterTitle = reader.chapterTitle,
    pageNumber = reader.pageNumber,
    kind = when (reader.kind) {
        ReaderBoundary.Kind.NARRATED_SENTENCE -> ReadingBoundary.Kind.NARRATED_SENTENCE
        ReaderBoundary.Kind.PAGE_END -> ReadingBoundary.Kind.PAGE_END
    },
)

/**
 * The file the index is built from: the very edition the reader opened, with
 * the package it already holds rather than a second read of the archive's
 * directory. A server book's download and a local book's copy answer "which
 * file is this" the same way.
 */
fun ReaderModel.askBookSource(): BookSource? = askSource()?.let { BookSource(it.bookUuid, it.file, it.epubPackage) }

/**
 * Opens the book at a cited excerpt, with the excerpt left selected.
 *
 * No conversion: `Passage.spineIndex` is the same coordinate the boundary and
 * a search hit both use, and `start`/`end` are UTF-16 offsets into the same
 * rendered chapter string the page is laid out from.
 *
 * The sheet is dismissed to get here, which discards the answer: tapping a
 * source is a **departure**, not a detour.
 */
suspend fun ReaderModel.go(passage: Passage) {
    go(toChapter = passage.spineIndex, charOffset = passage.start, marking = maxOf(passage.end - passage.start, 0))
}
