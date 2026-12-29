package com.benjaminissa.issareader.app.reader

import com.benjaminissa.issareader.core.model.ReadiumLocator
import com.benjaminissa.issareader.core.model.asProgression
import com.benjaminissa.issareader.core.sync.HistoryPlace
import com.benjaminissa.issareader.core.sync.PositionOrigin
import com.benjaminissa.issareader.core.sync.ProgressService
import com.benjaminissa.issareader.epub.SmilEntry
import com.benjaminissa.issareader.epub.SmilTimeline
import com.benjaminissa.issareader.playback.ReadalongCoordinator
import kotlinx.coroutines.launch

/** What an open book tells its sync history. Installed by `AppModel`, as the reader's other hooks are. */
interface ReaderHistory {
    /** @return to be told the place again once its page's number is known, which can take a moment. */
    fun opened(place: HistoryPlace): (HistoryPlace) -> Unit
    fun closed(place: HistoryPlace)

    /** @param destination where to, to follow "Before going to". */
    fun moving(destination: String, place: HistoryPlace)

    /** A place just saved. */
    fun passing(place: HistoryPlace)
}

/** Where a jump is going, for the line that says what the reader left. Null for a move that is not a jump of theirs. */
internal fun PageMove.destination(chapter: String?): String? = when (this) {
    PageMove.CONTENTS -> chapter ?: "another chapter"
    PageMove.PAGE_NUMBER -> "a page you picked"
    PageMove.SEARCH -> "a search result"
    PageMove.ASK_SOURCE -> "a passage from Ask"
    PageMove.MARK -> "one of your marks"
    PageMove.LATEST_PLACE -> "the newer place"
    // A link is looked at before it is moved to, and has a way back of its own.
    PageMove.LINK,
    PageMove.PAGE_TURN, PageMove.NEXT_CHAPTER, PageMove.PREVIOUS_CHAPTER, PageMove.OPENED, PageMove.REFLOW,
    PageMove.NARRATION, PageMove.RETURN_TO_VOICE, PageMove.HISTORY,
    -> null
}

/** How far into its chapter the voice is, in seconds, as the player counts it. */
private fun ReadalongCoordinator.secondsIntoChapter(): Double? {
    val now = bookProgress * totalDuration
    if (!now.isFinite()) return null
    return maxOf(0.0, now - (chapterSpan?.start ?: 0.0))
}

/** A place about to be saved, as the history keeps it: heard where the voice is part of it, and read otherwise. */
internal fun ReaderModel.historyPlace(saving: ReaderModel.PlaceToSave): HistoryPlace {
    val anchor = if (saving.voiceIsHere) readalong?.currentAnchor else null
    return HistoryPlace(
        locator = saving.locator,
        audioHref = anchor?.audioHref,
        audioOffset = anchor?.offset,
        chapter = saving.locator.title?.takeIf { it != book.title },
        clock = if (anchor != null) readalong?.secondsIntoChapter() else null,
        page = if (anchor == null && !saving.isElsewhere) currentBookPage?.takeIf { it.isNumber }?.label else null,
        progress = saving.overall,
    )
}

/** Where the voice is, for a start, a pause or a skip; the page, for a voice that is nowhere yet. */
fun ReaderModel.historyPlaceOfVoice(): HistoryPlace? {
    val entry = readalong?.activeEntry ?: return placeToSave()?.let(::historyPlace)
    return placeOfVoice(entry, PositionOrigin.CHOSEN)?.let(::historyPlace)
}

/**
 * Goes back to a place in the history.
 *
 * To the second, with the voice, where the place was heard and the narration
 * is here to be heard again: it goes on playing if it was. Otherwise to the
 * page, where the voice, if it was on, begins again.
 *
 * The reader named this place, so it is saved as theirs however far back it is.
 *
 * @return false when nothing moved.
 */
internal suspend fun ReaderModel.goBack(to: HistoryPlace): Boolean {
    val epubPackage = epubPackage ?: return false
    withdrawLatestPlaceCheck(releasingHold = true)
    val now = ProgressService.now()
    val anchor = to.anchor(now / 1000)
    val timeline = timeline ?: SmilTimeline(emptyList())
    val readalong = readalong
    val sentence = anchor?.let { timeline.entryInFile(it.audioHref, it.offset) }
    if (readalong != null && anchor != null && sentence != null && readalong.totalDuration > 0) {
        val time = sentence.cumulativeEnd - sentence.duration + (anchor.offset - sentence.start).coerceIn(0.0, sentence.duration)
        cueNarration((time / readalong.totalDuration).asProgression ?: return false)
        if (readalong.activeEntry != null) {
            // The page as well, whatever the setting that has it follow the
            // voice: the reader named this place.
            turnToNarration(PositionOrigin.CHOSEN)
            return true
        }
    }
    val landing = ReaderModel.resolveLanding(
        to.locator, java.time.Instant.ofEpochMilli(now.toLong()), anchor, epubPackage, timeline,
    )
    val index = landing.index ?: return false
    val wasPlaying = isPlaying
    // Its place is about to be left behind: the next Play is from this page.
    if (readalong?.activeEntry != null) clearNarration()
    if (!loadChapter(index, PageMove.HISTORY, landing.restoring)) return false
    positionOrigin = PositionOrigin.CHOSEN
    scheduleSave()
    if (wasPlaying) startNarration()
    return true
}
