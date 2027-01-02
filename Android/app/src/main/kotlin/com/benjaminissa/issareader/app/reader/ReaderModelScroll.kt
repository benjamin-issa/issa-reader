package com.benjaminissa.issareader.app.reader

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.benjaminissa.issareader.core.model.ReadiumLocator
import com.benjaminissa.issareader.core.sync.PositionOrigin
import com.benjaminissa.issareader.playback.ChapterNaming
import com.benjaminissa.issareader.render.ChapterColumn
import com.benjaminissa.issareader.render.LocatorAnchoring
import com.benjaminissa.issareader.render.RenderedPage
import com.benjaminissa.issareader.render.ScrollContent
import com.benjaminissa.issareader.render.ScrollExtent
import com.benjaminissa.issareader.render.TextRange
import com.benjaminissa.issareader.render.android.ChapterLayout
import kotlin.math.abs
import kotlin.math.round

/**
 * Where a chapter that scrolls stands on screen, while the reader has it set
 * out as one long page.
 *
 * The place is a character, [anchor], and never a height: the same words are
 * at another height the moment the type, the width or the fold changes. The
 * height, [top], is worked out from it each time the chapter is laid out, and
 * only the reader's own scrolling works the other way.
 */
class ScrollPlace internal constructor() {
    /** Whether chapters scroll. Set by the view, before it lays a chapter out. */
    var isOn: Boolean by mutableStateOf(false)
        internal set

    /** How far down the chapter the top of the view is, in pixels. Read where the page is placed or drawn, never where it is composed. */
    var top: Double by mutableDoubleStateOf(0.0)
        internal set

    /**
     * The character the reader's place is kept by.
     *
     * The first whole line's, once the reader has scrolled. After a landing it
     * is the very character landed on, which near the end of a chapter can
     * stand further down the view: the chapter goes no further up, and a place
     * read back from what is on screen would be an earlier one each time.
     */
    var anchor: Int = 0
        internal set

    /** The height of what stands after the last line, in pixels. */
    internal var tail: Double = 0.0

    /** How far the chapter goes, seen through this view. */
    var extent: ScrollExtent by mutableStateOf(ScrollExtent(0.0, 0.0, 0.0))
        internal set

    /** The whole lines in view, as a page: what is spoken, bookmarked and read up to. Changes only when a line comes or goes. */
    var page: RenderedPage? by mutableStateOf(null)
        internal set

    /** The chapter as its pieces, for the view to draw. */
    var content: ScrollContent? by mutableStateOf(null)
        internal set

    /** Whether a finger is on the page, or it is still moving from one: the voice does not move it from under them. */
    var isMoving: Boolean = false

    /** Where it stood when it last came to rest, or was put somewhere: what a scroll set out from. */
    internal var restedAt: Double = 0.0
        private set

    /** Which laid-out chapter [content] was made from, and which cutting of it. */
    private var layout: ChapterLayout? = null
    private var pagination = -1

    /** Whether the view goes to the voice's next sentence in one movement, rather than at once. The view's to say, and to play. */
    var glides: Boolean = false

    /**
     * How far short of [top] the view still is, in pixels, on its way there
     * after the voice. The place is where it is going from the moment it sets
     * out; this is only how it is drawn.
     */
    var glide: Double by mutableDoubleStateOf(0.0)

    /** Whole pixels, which is where text is sharp and where the joins between pieces are. */
    val drawnTop: Int get() = round(top + glide).toInt()

    /** Takes a chapter as it is laid out now. A chapter that was not the one before starts from its top. */
    internal fun fit(layout: ChapterLayout, viewport: Double): ScrollContent {
        glide = 0.0
        if (layout !== this.layout) top = 0.0
        val content = content.takeIf { layout === this.layout && layout.pagination == pagination }
            ?: ScrollContent(layout.lines, layout.pages, layout.text.length).also { this.content = it }
        this.layout = layout
        pagination = layout.pagination
        extent = ScrollExtent(layout.contentHeight, tail, viewport)
        return content
    }

    internal fun put(top: Double, anchor: Int, layout: ChapterLayout) {
        this.top = extent.clamped(top)
        this.anchor = anchor
        page = layout.pageForViewport(this.top, extent.viewport)
    }

    /** The page stands still here. */
    internal fun rest() {
        restedAt = top
    }
}

/** How far down the view something the reader asked to be shown stands: in view, with what leads up to it above. */
private const val SHOWN_AT = 0.25

/**
 * Puts a chapter that scrolls where a landing says, by why it lands. The other
 * half of [ReaderModel.land].
 *
 * A place to read from goes to the top. A passage the reader is to be shown
 * (a search hit, a mark, where an answer came from) goes a little down, so the
 * words before it are there too; and the sentence being read aloud a third
 * down, when it is not in view already.
 *
 * @return the page the first line is on, for the footer.
 */
internal fun ReaderModel.landScrolled(page: Int, because: PageMove, offset: Int?): Int {
    val layout = layout ?: return page
    val content = scroll.fit(layout, pageSize.height)
    val extent = scroll.extent
    val character = offset ?: layout.pages.getOrNull(page)?.characterRange?.location ?: 0
    // Not the first line's own top: a chapter begins with whatever room the
    // book leaves above its heading.
    val line = if (character <= 0) 0.0 else layout.offsetOfCharacter(character)

    fun showFrom(top: Double) {
        // From the top of a line, so nothing opens on half of one.
        val whole = if (top <= 0) 0.0 else layout.offsetOfCharacter(layout.characterAtOrBelow(top))
        val landed = extent.clamped(whole)
        scroll.put(landed, layout.characterAtOrBelow(landed), layout)
    }
    when (because) {
        PageMove.PREVIOUS_CHAPTER -> showFrom(extent.furthest)
        PageMove.SEARCH, PageMove.ASK_SOURCE, PageMove.MARK ->
            if (character <= 0) showFrom(0.0) else showFrom(line - extent.viewport * SHOWN_AT)
        PageMove.NARRATION, PageMove.RETURN_TO_VOICE -> {
            val lit = activeFragmentId?.let(layout::fragmentRange)?.takeIf { it.location == character }
            val sentence = content.heights(lit ?: TextRange(character, 1))
            val top = sentence?.let { extent.topFollowing(it, scroll.top) }
            val from = scroll.top
            val sameChapter = from != 0.0 || scroll.page != null
            showFrom(top ?: from)
            // No further than a screen: a sentence far off is gone to, and the
            // way there is not something to watch.
            if (scroll.glides && sameChapter) scroll.glide = (from - scroll.top).coerceIn(-extent.viewport, extent.viewport)
        }
        else -> scroll.put(line, character, layout)
    }
    scroll.rest()
    return pageOfFirstLine(layout)
}

/** The page the first line in view is on, and the last one at the end of the chapter, where there is nothing more to come. */
private fun ReaderModel.pageOfFirstLine(layout: ChapterLayout): Int {
    val extent = scroll.extent
    if (extent.isAtEnd(scroll.top) && !extent.isAtStart(scroll.top)) return maxOf(layout.pages.size - 1, 0)
    val first = scroll.page?.characterRange?.location ?: return 0
    return layout.pageContainingOffset(first)?.index ?: 0
}

/** Everything of the chapter that is in view, whole lines or not: what a finger can land on. */
internal val ReaderModel.scrollWindow: RenderedPage?
    get() = scroll.content?.pageTouching(scroll.drawnTop.toDouble(), scroll.extent.viewport)

/** Whether a place in the chapter is in view of a reader who scrolls: on a whole line there, or the very one they are held by. */
internal fun ReaderModel.isInView(offset: Int): Boolean =
    offset == scroll.anchor || scroll.page?.characterRange?.contains(offset) == true

// The reader scrolling.

/**
 * Moves the chapter by what the reader's finger, a fling, a key or a screen
 * reader asks for, in pixels, and stops at either end.
 *
 * @return how much of it there was to move.
 */
fun ReaderModel.scrollBy(delta: Double): Double {
    val layout = layout
    if (!scrolls || layout == null) return 0.0
    // A page still on its way to the voice is taken from where it is.
    val from = scroll.top + scroll.glide
    scroll.glide = 0.0
    val to = scroll.extent.clamped(from + delta)
    if (to == scroll.top) return 0.0
    scroll.put(to, layout.characterAtOrBelow(to), layout)
    pageIndex = pageOfFirstLine(layout)
    // Before a note open over the page goes, which had let go of the voice
    // already: from the one to the other it is still the same letting go, and
    // where the voice has got to meanwhile counts.
    seeWhetherVoiceIsInView()
    links.pageScrolled()
    // The reader's own move, whenever it comes to be saved, and nothing for
    // the next reflow to hold on to but where they stop.
    positionOrigin = PositionOrigin.CHOSEN
    reflowPlace = null
    // The whole of it, exactly, unless an end stopped it: what is left over is
    // what a pull or a bounce is made of, and arithmetic is neither.
    return if (to == from + delta) delta else to - from
}

/** The page has come to rest after the reader moved it: their place, if the line at the top is another one. */
fun ReaderModel.scrollSettled() {
    if (!scrolls || layout == null) return
    clearSelectionIfStale()
    scrolledFromLink()
    scroll.rest()
    // The voice was not the page's to follow while they were looking at a
    // linked place, and may be again now.
    seeWhetherVoiceIsInView()
    scheduleSave()
    prefetchNeighbours()
}

/**
 * What a scroll makes of a visit to a linked place: what turning pages does,
 * by how far the reader has gone from where the link landed and not by how
 * often they moved. A whole screen is reading on.
 */
private fun ReaderModel.scrolledFromLink() {
    val origin = wayBack ?: return
    val visit = visit
    if (visit == null) {
        // Reading on from a place that is already theirs.
        endVisit()
        return
    }
    val landed = visit.landed.takeIf { it.chapter == chapterIndex }?.let { topOfLine(it.offset) }
    // Back at their own, by hand, and so not to the very line: where they stop
    // is their move.
    if (endVisitIfBack(origin, byHand = true) { hasScrolledBackTo(origin, landed) }) return
    if (landed == null || abs(scroll.top - landed) >= scroll.extent.viewport) stayAtLinkedPlace()
}

/**
 * Whether the reader's own scrolling has brought them back to the line they
 * left: to the top of the view, or past it, or near it.
 *
 * Its only being in view is not enough. A link can lead to a place less than a
 * screen above, with the line the reader left still showing under it, and the
 * first touch of the page would make that place theirs. But a hand that scrolls
 * back stops a line or two short, and from a note's page, which nobody reads on
 * from, nothing would be saved again. So near is much nearer than the link had
 * it, and within half a screen.
 *
 * @param landed where the top of the view was as the link landed; null when
 *   that was in another chapter.
 */
private fun ReaderModel.hasScrolledBackTo(origin: ReaderVisit.Origin, landed: Double?): Boolean {
    val offset = origin.page?.offset ?: return false
    if (chapterIndex != origin.place.chapter) return false
    val own = topOfLine(offset) ?: return false
    if ((scroll.restedAt - own) * (scroll.top - own) <= 0) return true
    val led = landed?.let { abs(it - own) } ?: Double.POSITIVE_INFINITY
    return abs(scroll.top - own) <= minOf(scroll.extent.viewport / 2, led / 4)
}

/** Where the top of the view is with a character's line at it, or as near as the end of the chapter lets it be. */
private fun ReaderModel.topOfLine(offset: Int): Double? =
    layout?.let { scroll.extent.clamped(if (offset <= 0) 0.0 else it.offsetOfCharacter(offset)) }

/** Where a screen on or back begins; null at the end it is asked to go past. */
fun ReaderModel.topOfNextScreen(forward: Boolean): Double? =
    scroll.content?.topStepping(scroll.top, forward, scroll.extent)

// The voice.

/** Whether a page is one the voice's sentence can be seen on. */
internal fun ReaderModel.isSentence(fragment: String, on: RenderedPage, layout: ChapterLayout): Boolean {
    // Not one of the chapter's pages but what is in view of it: a sentence is
    // on it that has a whole line there.
    if (on.index == ChapterColumn.VIEWPORT_INDEX) {
        val range = layout.fragmentRange(fragment) ?: return false
        return range.intersection(on.characterRange).length > 0
    }
    return layout.pageContainingFragment(fragment)?.index == on.index
}

/**
 * Whether a sentence is on screen as it is, so that following it moves
 * nothing. For a chapter that scrolls, all of it; and always while the reader
 * has hold of the page.
 */
internal fun ReaderModel.isShown(fragment: String): Boolean {
    val layout = layout ?: return false
    if (!scrolls) return layout.pageContainingFragment(fragment)?.let { isShown(it.index) } ?: false
    if (scroll.isMoving) return true
    val sentence = layout.fragmentRange(fragment)?.let { scroll.content?.heights(it) } ?: return false
    return scroll.extent.topFollowing(sentence, scroll.top) == null
}

/** Whether the voice's sentence has a line in view. */
internal val ReaderModel.isVoiceInView: Boolean
    get() {
        val layout = layout ?: return false
        val entry = readalong?.activeEntry ?: return false
        val page = scroll.page ?: return false
        return entry.textHref == currentSpineHref && isSentence(entry.fragmentId, page, layout)
    }

/**
 * Lets go of the voice when the reader has scrolled its sentence out of view,
 * and takes it up again when it is back in it.
 *
 * Only a voice that is speaking. One that is paused has no claim on the page
 * the reader goes on from by eye: see [ReaderModel.followSuspended].
 *
 * @param voiceWasHere whether the voice was in the chapter on screen before
 *   the move this is asked after, for a move that went to another.
 */
internal fun ReaderModel.seeWhetherVoiceIsInView(voiceWasHere: Boolean = isVoiceInChapter) {
    // At a linked place the voice is let go of already, and that is not a
    // scroll's to change.
    if (!scrolls || isVisiting || readalong?.activeEntry == null) return
    lookAway(isPlaying && !isVoiceInView, voiceWasHere)
}

// The place.

/**
 * The page a save describes. In a chapter that scrolls it begins with the
 * character the place is kept by, whatever stands above that on screen.
 */
internal val ReaderModel.placePage: RenderedPage?
    get() {
        val page = currentPage ?: return null
        if (!scrolls) return page
        val end = maxOf(page.characterRange.end, scroll.anchor)
        return page.copy(characterRange = TextRange(scroll.anchor, end - scroll.anchor))
    }

/**
 * Where a stored place is in a chapter that scrolls, when it can be told to the
 * line: by the words written down, looked for where they were written down.
 * Null for a place without both, which another app wrote.
 *
 * [LocatorAnchoring] asks for the sentence first, which names the first one
 * that *begins* on the page. A page holds that sentence and so opens where it
 * was; put at the top of a column it would have moved the reader on by the
 * rest of the sentence before it, and again on every opening.
 */
internal fun ReaderModel.exactOffset(locator: ReadiumLocator, layout: ChapterLayout): Int? {
    if (!scrolls) return null
    val offset = LocatorAnchoring.recordedOffset(locator, layout.offsets) ?: return null
    val words = locator.text?.highlight ?: return null
    if (LocatorAnchoring.quote(layout.text, offset)?.highlight == words) return offset
    return LocatorAnchoring.nearestOccurrence(words, layout.text, offset, locator.text?.before)?.location
}

// The chapters either side.

/** Whether the book has another item that way. What is in it is found out on the way there. */
fun ReaderModel.hasChapter(forward: Boolean): Boolean =
    epubPackage?.spine?.indices?.contains(chapterIndex + if (forward) 1 else -1) == true

/** Whether the chapter that way is still being laid out, from anywhere in this one. */
internal fun ReaderModel.isChapterPending(forward: Boolean): Boolean =
    neighbours[forward]?.let { it.origin == chapterIndex && it.state == ReaderModel.NeighbourState.Pending } ?: false

/**
 * The name of the chapter a turn that way lands on, once it is known: past any
 * with nothing in them. Null until then, and for one with no name fit to show
 * or with the same name as this one, which would tell the reader nothing.
 */
fun ReaderModel.chapterName(forward: Boolean): String? {
    val neighbour = neighbours[forward]?.takeIf { it.origin == chapterIndex } ?: return null
    val landing = (neighbour.state as? ReaderModel.NeighbourState.Ready)?.prepared?.index ?: return null
    val epubPackage = epubPackage ?: return null
    val href = epubPackage.spine.getOrNull(landing)?.href ?: return null
    val names = epubPackage.navigation.filter { it.href == href }.map { it.title }
    // Going back lands at the end of it, which is the last of the chapters a
    // file has several of.
    val name = (if (forward) names.firstOrNull() else names.lastOrNull())?.trim() ?: return null
    return name.takeIf { ChapterNaming.isDisplayable(it) && it != chapterTitle.trim() }
}
