package com.benjaminissa.issareader.app.reader

/**
 * Why the page on screen moved, said by whatever moved it.
 *
 * Every move the app makes lands through [ReaderModel.land], so a rule about
 * moving has one place to be made and one list to be made from: a new reason
 * is a new case here, and a `when` over them says what it has not thought
 * about. The names are the Swift app's.
 */
enum class PageMove {
    /** The reader turned a page within the chapter. */
    PAGE_TURN,

    /** The reader went past the end of a chapter, to the top of the next. */
    NEXT_CHAPTER,

    /** The reader went back past the start of a chapter, to the end of the one before. */
    PREVIOUS_CHAPTER,

    /** The book opened: at the place it was put down, or at the front. */
    OPENED,

    /** Go There: the newer place another device had saved. */
    LATEST_PLACE,

    /**
     * The same place, after the chapter was laid out or set again: a turned
     * or unfolded phone, a resized window, a change of type.
     */
    REFLOW,

    /** The voice went on, and the page went with it. */
    NARRATION,

    /**
     * The page went back to the voice, for a reader who had been elsewhere:
     * the book reopened while it played, or the car handed it over.
     */
    RETURN_TO_VOICE,

    /** A chapter chosen from the contents, or from the car's list of them. */
    CONTENTS,

    /** A page asked for by its number. */
    PAGE_NUMBER,

    /** A result of Find in Book. */
    SEARCH,

    /** A passage Ask answered from. */
    ASK_SOURCE,

    /** A highlight, a note or a bookmark, from the list of them. */
    MARK,

    /** A place in the book's sync history. */
    HISTORY,

    /** A link in the book's own text, and the way back from one. */
    LINK,
}

/**
 * A page the reader was put on, and why: [ReaderModel.landing].
 *
 * A jump into another chapter is two of these with one reason, the chapter's
 * and then the place's. A turn, across a chapter's edge or not, is one.
 *
 * @property offset the character the page was found from, in the chapter's
 *   own text: the sentence, the mark, the words looked for. Null when the move
 *   was to a page and not to anything on it. A page needs only the page it is
 *   on; the line itself is what a page that scrolls has to be put at, since
 *   the top of the page the line is on can be most of a screen before it.
 * @property serial counts the landings of one model, so that a second jump to
 *   the same place is a second landing and not the first one unchanged.
 */
data class PageLanding(
    val reason: PageMove,
    val key: ReaderModel.PageKey,
    val offset: Int?,
    val serial: Int,
)
