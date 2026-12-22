package com.benjaminissa.issareader.app.reader

import com.benjaminissa.issareader.core.sync.PositionOrigin
import com.benjaminissa.issareader.epub.BookLink
import com.benjaminissa.issareader.epub.SmilEntry
import com.benjaminissa.issareader.render.ReaderStyle
import com.benjaminissa.issareader.render.android.ChapterLayout
import kotlin.math.abs

/**
 * A look at a linked place, while the reader's own place stays where they left
 * it.
 *
 * Following a link is not reading on. The link may lead to the notes at the
 * back of the book, or to a chapter not reached yet, so what the reader is
 * looking at is kept apart from where they are. While this is up, everything
 * that speaks of the reader's place answers for [origin]: the save, the
 * progress it carries, the status a server files by that progress, the widget,
 * the lock screen, the car, and the line Ask never reads past. Only the screen
 * is elsewhere.
 *
 * It ends when they go back, when they choose a place some other way, when
 * they press Play, and when they close the book, which is at their own place.
 * It also ends by their reading on from the linked place, which then becomes
 * theirs: see [hasBecomeThePlace].
 *
 * @property isNote the linked place is a note's own page. Nobody reads on from
 *   an endnote, and turning two pages of them is looking for one, so this never
 *   becomes the reader's place.
 * @property turns how many pages on from the linked one they are, less the
 *   ones back: two on and one back is one.
 */
internal data class ReaderVisit(val origin: Origin, val isNote: Boolean, val turns: Int = 0) {
    /**
     * Whether they have read on from the linked place, and not only looked at
     * it: two pages from it, whichever way.
     */
    val hasBecomeThePlace: Boolean get() = !isNote && abs(turns) >= TURNS_TO_STAY

    /**
     * The place a visit goes back to, as it was when the reader left it.
     *
     * @property place what a save writes for it.
     * @property page where it is on the page, to be put back exactly; null for
     *   a place in a chapter that was not laid out, which is opened by what
     *   [place] says of it.
     * @property boundary the line Ask reads up to. Held, and not worked out
     *   again: the page it was worked out from is not on screen.
     * @property voice the sentence a silent voice was on, when that was on this
     *   page, and so part of the place.
     * @property pageLabel the number the page went by, when it went by one.
     */
    internal class Origin(
        val place: ReaderModel.PlaceToSave,
        val page: Page?,
        val boundary: ReadingBoundary?,
        val voice: SmilEntry?,
        val pageLabel: String?,
    ) {
        /** What going back to this page is called: by its number, when it has one. */
        val title: String get() = pageLabel?.let { "Back to page $it" } ?: YOUR_PLACE
    }

    /**
     * A page, in enough detail to stand the reader on it again.
     *
     * @property pagination which laying out of [layout] it was a page of. The
     *   same layout can be cut into pages afresh, and then only [offset] finds it.
     * @property key what the chapter was laid out under, when it can be put
     *   back on screen as it is.
     * @property offset the character held through a run of reflows, or the one
     *   the page begins with.
     */
    internal class Page(
        val layout: ChapterLayout,
        val pagination: Int,
        val key: ReaderModel.NeighbourKey?,
        val index: Int,
        val offset: Int,
    )

    companion object {
        /** How far from the linked page is reading on. One turn is a look at the next page. */
        const val TURNS_TO_STAY = 2

        const val YOUR_PLACE = "Back to your place"
    }
}

// What the reader is looking at, and what is theirs.

/** Whether the reader is at a linked place, with their own held elsewhere. */
val ReaderModel.isVisiting: Boolean get() = visit != null

/**
 * The chapter the reader's own place is in: the one on screen, except during a
 * visit. What Ask's indexing goes by, which stops at the reader's chapter.
 */
val ReaderModel.placeChapterIndex: Int get() = visit?.origin?.place?.chapter ?: chapterIndex

/**
 * The chapter to name wherever the book is spoken of outside its page: the
 * widget, the lock screen, the player. The one on screen, unless the page is
 * somewhere the reader or the voice is not.
 */
val ReaderModel.placeTitle: String
    get() = if (followSuspended) placeToSave()?.locator?.title ?: chapterTitle else chapterTitle

/**
 * Where the reader's place is among the book's chapters, for a list of them to
 * mark the one it is in.
 *
 * @property fragmentOffset where an element of [chapter] begins, when that can
 *   be told here.
 */
class PlaceInContents(val chapter: Int, val offset: Int, val fragmentOffset: (String) -> Int?)

val ReaderModel.placeInContents: PlaceInContents
    get() {
        val place = if (followSuspended) placeToSave() else null
        if (place == null) {
            val layout = layout
            return PlaceInContents(chapterIndex, currentPage?.characterRange?.location ?: 0) { layout?.fragmentRange(it)?.location }
        }
        val laidOut = visit?.origin?.page?.layout?.takeIf { visit?.origin?.place?.chapter == place.chapter }
            ?: layout?.takeIf { chapterIndex == place.chapter }
        return PlaceInContents(place.chapter, place.range.location) { laidOut?.fragmentRange(it)?.location }
    }

// Going there.

/** The page on screen, to come back to; null with no book open. */
private fun ReaderModel.originHere(): ReaderVisit.Origin? {
    val layout = layout ?: return null
    val page = currentPage ?: return null
    val place = pageToSave() ?: return null
    val held = reflowPlace?.takeIf { it.chapter == chapterIndex && it.page == pageIndex }
    return ReaderVisit.Origin(
        place = place,
        page = ReaderVisit.Page(layout, layout.pagination, layoutKey, pageIndex, held?.offset ?: placeOffset ?: page.characterRange.location),
        boundary = readingBoundary(),
        voice = readalong?.activeEntry?.takeIf { narrationIsOn(page, layout, place.locator.href) },
        pageLabel = pageLabelForReturning,
    )
}

/**
 * The page on screen by the number the reader knows it by, which is the one
 * the footer shows. Null when it shows none, and for a page the book gives a
 * name instead ("Cover").
 */
private val ReaderModel.pageLabelForReturning: String?
    get() = when (style.progressDisplay) {
        ReaderStyle.ProgressDisplay.CHAPTER_PAGE -> (pageIndex + 1).toString()
        ReaderStyle.ProgressDisplay.BOOK, ReaderStyle.ProgressDisplay.BOOK_PAGE -> currentBookPage?.takeIf { it.isNumber }?.label
    }

/**
 * Goes to a linked place and holds the reader's own where it is. A second link
 * from there keeps the first place: it is still the one they were reading at.
 *
 * Nothing is saved, because nothing about the reader's place has changed.
 *
 * @param fragment the element named, as the link has it, or null for the top
 *   of the chapter. One the chapter on screen has no place for goes nowhere;
 *   in another chapter it goes to the top, as the contents list does.
 * @param isNote whether what is there is a note: see [ReaderVisit.isNote].
 * @return whether the page moved. False too for a place already on the page.
 */
internal suspend fun ReaderModel.visit(toChapter: Int, fragment: String?, isNote: Boolean = false): Boolean {
    val origin = visit?.origin ?: originHere() ?: return false
    val before = pageKey
    fun landing(): Int? {
        val layout = layout ?: return null
        if (fragment == null) return 0
        val id = BookLink.identifier(fragment) { layout.fragmentRange(it) != null } ?: return null
        return layout.fragmentRange(id)?.location
    }
    if (toChapter == chapterIndex) {
        val offset = landing() ?: return false
        val page = layout?.pageContainingOffset(offset) ?: return false
        if (if (scrolls) isInView(offset) else isShown(page.index)) return false
        land(page.index, PageMove.LINK, offset)
    } else {
        if (!loadChapter(toChapter, PageMove.LINK)) return false
        landing()?.let { landOnOffset(it, PageMove.LINK) }
    }
    if (isOn(origin)) {
        // A note's own way back, or any link to where they already were.
        endVisit(at = origin)
    } else {
        changingWhoMovesThePage { visit = ReaderVisit(origin, isNote) }
        wayBack = origin
    }
    return pageKey != before
}

// Coming back.

/**
 * What the way back is called, or null while there is none.
 *
 * No page number once the voice has read on from the page that was left: back
 * is then to the voice ([goBackFromLink]), and the number would name a page the
 * reader does not land on.
 */
val ReaderModel.wayBackTitle: String?
    get() {
        val origin = wayBack ?: return null
        if (voicesOwnPlace() == null) return origin.title
        val voice = readalong?.activeEntry?.takeIf { it.textHref == origin.place.locator.href }
        val at = voice?.let { origin.page?.layout?.fragmentRange(it.fragmentId)?.location }
        return if (at != null && at in origin.place.range) origin.title else ReaderVisit.YOUR_PLACE
    }

/**
 * Back to where the reader was when they followed the link.
 *
 * To the page itself, the very same one, unless the voice has read on from it
 * meanwhile: the place that has been kept is then the voice's, and going back
 * to a page it has left would be going back over what the reader has heard.
 *
 * @return whether there was anywhere to go back to.
 */
suspend fun ReaderModel.goBackFromLink(): Boolean {
    val origin = wayBack ?: return false
    if (voicesOwnPlace() != null) {
        endVisit()
        turnToNarration()
        return true
    }
    val visiting = isVisiting
    if (!putBack(origin)) return false
    endVisit(at = origin)
    if (!visiting) {
        // They had read on from the linked place, and it had become theirs. So
        // this is a move of their own, to be kept like any other.
        positionOrigin = PositionOrigin.CHOSEN
        scheduleSave()
    }
    return true
}

/**
 * Lets go of the reader's held place: the page on screen is theirs.
 *
 * @param at the place they are back at, when that is how it ended. How the
 *   place came about is then what it was, whatever they turned to meanwhile.
 */
internal fun ReaderModel.endVisit(at: ReaderVisit.Origin? = null) {
    if (at != null && isVisiting) positionOrigin = at.place.origin
    changingWhoMovesThePage { visit = null }
    wayBack = null
}

/**
 * The linked place becomes the reader's own, because they have read on from
 * it. The way back is still offered on that page, for a reader who had not
 * meant to stay, and goes when they next turn one or choose a place.
 *
 * Not from a note's own page, and not while the place is the voice's: it is
 * reading on somewhere else, and letting the page go would have it taken away
 * by the next sentence.
 *
 * Pages ask by [ReaderVisit.hasBecomeThePlace]. For a page that scrolls, one
 * whole screen from where the link landed is as far, and calls this.
 */
internal fun ReaderModel.stayAtLinkedPlace() {
    val visit = visit ?: return
    if (visit.isNote || voicesOwnPlace() != null) return
    changingWhoMovesThePage { this.visit = null }
    positionOrigin = PositionOrigin.CHOSEN
    scheduleSave()
}

/** Whether the page on screen is the one a visit set out from. */
internal fun ReaderModel.isOn(origin: ReaderVisit.Origin): Boolean {
    val layout = layout ?: return false
    val page = origin.page ?: return false
    if (chapterIndex != origin.place.chapter) return false
    if (scrolls) return isInView(page.offset)
    val index = if (layout === page.layout && layout.pagination == page.pagination) {
        page.index
    } else {
        ReaderModel.pageIndexHolding(page.offset, layout.pages)
    }
    return isShown(index)
}

/**
 * What a move of the page makes of a visit, and of a page moved away from the
 * voice: called for every landing, by its reason and never by how many there
 * have been, since a jump into another chapter lands twice.
 *
 * @param forward for a turn, which way.
 */
internal fun ReaderModel.landed(because: PageMove, forward: Boolean) {
    // A note, and the way back's own moment, are about the page that was left.
    if (because != PageMove.LINK && because != PageMove.REFLOW) links.pageMoved()
    when (because) {
        // Following a link is [visit]'s to deal with. A reflow moves nobody.
        PageMove.LINK, PageMove.REFLOW -> Unit

        PageMove.PAGE_TURN, PageMove.NEXT_CHAPTER, PageMove.PREVIOUS_CHAPTER -> {
            val origin = wayBack ?: return
            if (isOn(origin)) {
                // They turned back to it by hand.
                endVisit(at = origin)
                return
            }
            val visit = visit
            if (visit == null) {
                // Reading on from a place that is already theirs.
                endVisit()
                return
            }
            // Scrolling, a turn is a whole chapter, and never made by accident.
            val far = if (scrolls) ReaderVisit.TURNS_TO_STAY else 1
            val turned = visit.copy(turns = visit.turns + if (forward) far else -far)
            this.visit = turned
            if (turned.hasBecomeThePlace) stayAtLinkedPlace()
        }

        PageMove.OPENED, PageMove.LATEST_PLACE, PageMove.NARRATION, PageMove.RETURN_TO_VOICE,
        PageMove.CONTENTS, PageMove.PAGE_NUMBER, PageMove.SEARCH, PageMove.ASK_SOURCE, PageMove.MARK,
        -> {
            // A place they chose, or the voice's. Either way it is theirs.
            endVisit()
            followSuspended = false
        }
    }
}
