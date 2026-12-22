package com.benjaminissa.issareader.app.reader

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.benjaminissa.issareader.core.diagnostics.IssaLog
import com.benjaminissa.issareader.epub.BookLink
import com.benjaminissa.issareader.epub.BookNote
import com.benjaminissa.issareader.epub.EpubPackage
import com.benjaminissa.issareader.epub.NoteFinder
import com.benjaminissa.issareader.epub.link
import com.benjaminissa.issareader.render.ChapterLink
import com.benjaminissa.issareader.render.StyledChapter
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * A footnote open over the page.
 *
 * @property chapter the note's own words, set as the page is.
 */
internal class OpenNote(val note: BookNote, val chapter: StyledChapter) {
    /** Where the note's own page is; null when it is in a file with no page of its own, and there is nowhere to go. */
    val place: BookLink.Place? get() = note.place as? BookLink.Place
}

/**
 * The book's own links: what a tap on one does, and the note it opened.
 *
 * Three things can come of a tap. A link to the web or to an email address
 * goes to the app the reader has for it. A footnote's number opens the note
 * over the page, which does not move. Anything else in the book is a place to
 * look at, with the reader's own place held: see [ReaderVisit].
 *
 * Which of the last two it is takes reading the file the link leads to, so it
 * is found out when the link is tapped and off the main thread, and nothing
 * happens if the page has moved on before the answer comes.
 */
internal class ReaderLinks(private val model: ReaderModel) {
    /** The note open over the page. One at a time: a link in a note to another note replaces it. */
    var note: OpenNote? by mutableStateOf(null)
        private set

    /**
     * Whether something of the reader's screen is over the page: a sheet, the
     * guide, a question. A tap that reaches the page past one is not meant for
     * a link under it. Kept by the screen.
     */
    var isCovered = false

    /** Hands a web or an email address to the app the reader has for it. Kept by the screen, which has a window to open one from. */
    var openOutside: ((BookLink) -> Unit)? = null

    /**
     * Whether the way back is on show though the controls are away: from the
     * landing until the reader turns a page or puts the controls away. After
     * that it comes and goes with them.
     */
    var hasJustLanded: Boolean by mutableStateOf(false)
        private set

    private var following: Job? = null

    /** The links on the page or pages on screen, each with what TalkBack calls it. */
    fun onPage(): List<Pair<String, ChapterLink>> {
        val layout = model.layout ?: return emptyList()
        if (!model.followsLinks) return emptyList()
        return model.shownPages.flatMap { layout.links(it) }.distinct()
            .map { spokenName(it, layout.chapter) to it }
    }

    /** Follows a link on the page. */
    fun follow(link: ChapterLink) {
        val book = model.epubPackage ?: return
        val href = book.spine.getOrNull(model.chapterIndex)?.href ?: return
        follow(link, href, book)
    }

    /** Follows a link in the note that is open. */
    fun followFromNote(link: ChapterLink) {
        val book = model.epubPackage ?: return
        val open = note ?: return
        follow(link, open.note.href, book)
    }

    /** @param document the file the link is written in. */
    private fun follow(link: ChapterLink, document: String, book: EpubPackage) {
        following?.cancel()
        when (val target = book.link(link.href, document)) {
            null -> Unit
            is BookLink.Web, is BookLink.Mail -> openOutside?.invoke(target)
            is BookLink.Place, is BookLink.OffSpine -> {
                val page = model.pageKey
                val from = note
                following = model.services.scope.launch {
                    val found = lookFor(link, document, book)
                    // The reader turned the page, or closed the note, while it
                    // was being looked for.
                    if (model.pageKey != page || note !== from) return@launch
                    // Or opened something over the page: a note would wait
                    // under it, and come up unasked when it closed.
                    if (isCovered) return@launch
                    when {
                        found != null -> open(found)
                        target is BookLink.Place -> goTo(target, isNote = link.isMarkedNote)
                    }
                }
            }
        }
    }

    /** The note a link leads to, ready to show; null for a link that is not a note's, and for a note that cannot be read. */
    private suspend fun lookFor(link: ChapterLink, document: String, book: EpubPackage): OpenNote? {
        val parser = model.noteParser(book)
        return withContext(model.services.io) {
            try {
                NoteFinder.note(link.ordinal, document, book)
                    ?.let { OpenNote(it, parser(it)) }
                    ?.takeIf { it.chapter.text.isNotBlank() }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                // It is a place in the book all the same, and can be gone to.
                IssaLog.failure("open note", e)
                null
            }
        }
    }

    private fun open(found: OpenNote) {
        model.clearSelection()
        model.changingWhoMovesThePage { note = found }
    }

    /** Goes to the page the open note is on. */
    fun goToNote() {
        val place = note?.place ?: return
        following?.cancel()
        following = model.services.scope.launch { goTo(place, isNote = true) }
    }

    private suspend fun goTo(place: BookLink.Place, isNote: Boolean) {
        model.clearSelection()
        // The visit first and the note after: between the two the page is still
        // not the voice's to move, and what it has read meanwhile still counts.
        if (model.visit(place.spineIndex, place.fragment, isNote) && model.isVisiting) hasJustLanded = true
        closeNote()
    }

    /** Puts the note away. The voice may have read past the page while it was open, and the page then goes to it. */
    fun closeNote() {
        if (note == null) return
        val voiceReadOn = model.voiceHasThePlace
        model.changingWhoMovesThePage { note = null }
        if (voiceReadOn && !model.followSuspended) model.services.scope.launch { model.turnToNarration() }
    }

    /** The page has moved for some other reason than a link: whatever was about the page it left goes with it. */
    fun pageMoved() {
        following?.cancel()
        following = null
        hasJustLanded = false
        if (note != null) model.changingWhoMovesThePage { note = null }
    }

    /**
     * The reader has scrolled a chapter. A note open over it is put away, and a
     * link still being looked up is let go; but the way back stays on show,
     * which a turned page would hide: this is looking further down the same place.
     */
    fun pageScrolled() {
        following?.cancel()
        following = null
        if (note != null) model.changingWhoMovesThePage { note = null }
    }

    /** The controls came or went: from here the way back does as they do. */
    fun controlsToggled() {
        hasJustLanded = false
    }

    /** The way back, taken: from its button, the back gesture or TalkBack. */
    fun goBack() {
        following?.cancel()
        closeNote()
        hasJustLanded = false
        following = model.services.scope.launch { model.goBackFromLink() }
    }

    companion object {
        /** What TalkBack calls a link in [chapter], by its own words there. */
        fun spokenName(link: ChapterLink, chapter: StyledChapter): String {
            val style = chapter.runAt(link.range.location)?.style
            val words = chapter.text.substring(link.range.location, link.range.end)
            return spokenName(link, words, isRaised = style?.script?.isRaised == true, alt = style?.imageAlt)
        }

        /**
         * "Note 3" for the number of a note, and otherwise the words of the
         * link.
         *
         * @param words the link's own, as the page has them.
         * @param isRaised whether they stand above the line, as a note's number
         *   does whether or not the publisher said it was one.
         * @param alt what a picture that is a link shows, in the book's words.
         */
        fun spokenName(link: ChapterLink, words: String, isRaised: Boolean = false, alt: String? = null): String {
            val said = words.replace(PICTURE, ' ').split(Regex("\\s+")).filter { it.isNotEmpty() }.joinToString(" ")
            if (said.isEmpty()) return if (link.isMarkedNote) "Note" else "Link: ${alt?.take(LONGEST_NAME) ?: "image"}"
            val mark = said.trim('[', ']', '(', ')', '.', ' ')
            // Up to three figures: "1984" is a year, and more likely a chapter.
            val isNumber = mark.length in 1..3 && (mark.all { it.isDigit() } || mark.all { it in "*†‡§" })
            val isNote = link.isMarkedNote || isRaised || isNumber
            return (if (isNote) "Note ${mark.ifEmpty { said }}" else "Link: $said").take(LONGEST_NAME)
        }

        /**
         * As many of a page's links as TalkBack is offered. Compose allows a
         * view thirty-two actions and stops the app at one more, and the page
         * has some of its own; a page of an index can have a hundred links.
         */
        const val MOST_SPOKEN = 20

        /** What stands for a picture in the page's text. */
        private const val PICTURE = '\uFFFC'

        /** A name is read whole before the next one is, and a link can be a paragraph. */
        private const val LONGEST_NAME = 60
    }
}
