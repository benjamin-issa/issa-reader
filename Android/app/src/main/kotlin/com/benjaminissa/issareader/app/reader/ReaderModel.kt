package com.benjaminissa.issareader.app.reader

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import com.benjaminissa.issareader.app.model.AppModel
import com.benjaminissa.issareader.app.model.CurrentBookPublisher
import com.benjaminissa.issareader.core.KeyValueStore
import com.benjaminissa.issareader.core.Session
import com.benjaminissa.issareader.core.diagnostics.IssaLog
import com.benjaminissa.issareader.core.download.BookContentService
import com.benjaminissa.issareader.core.download.DownloadManager
import com.benjaminissa.issareader.core.download.ReadAlongOffer
import com.benjaminissa.issareader.core.download.ReadAlongTipPolicy
import com.benjaminissa.issareader.core.model.Annotation
import com.benjaminissa.issareader.core.model.AudioAnchor
import com.benjaminissa.issareader.core.model.Book
import com.benjaminissa.issareader.core.model.BookFormat
import com.benjaminissa.issareader.core.model.LocalBookFiles
import com.benjaminissa.issareader.core.model.ReadingProgress
import com.benjaminissa.issareader.core.model.ReadiumLocator
import com.benjaminissa.issareader.core.model.StoredPosition
import com.benjaminissa.issareader.core.model.asProgression
import com.benjaminissa.issareader.core.networking.StorytellerError
import com.benjaminissa.issareader.core.sync.PositionOrigin
import com.benjaminissa.issareader.core.sync.ProgressService
import com.benjaminissa.issareader.epub.BookNote
import com.benjaminissa.issareader.epub.BookPages
import com.benjaminissa.issareader.epub.EpubFontResolver
import com.benjaminissa.issareader.epub.EpubPackage
import com.benjaminissa.issareader.epub.EpubStyleSheet
import com.benjaminissa.issareader.epub.SmilEntry
import com.benjaminissa.issareader.epub.SmilParser
import com.benjaminissa.issareader.epub.SmilTimeline
import com.benjaminissa.issareader.epub.link
import com.benjaminissa.issareader.playback.AudioExtraction
import com.benjaminissa.issareader.playback.AudioFileLength
import com.benjaminissa.issareader.playback.AudioPlayer
import com.benjaminissa.issareader.playback.ChapterNaming
import com.benjaminissa.issareader.playback.ChunkDurations
import com.benjaminissa.issareader.playback.DurationMeasurer
import com.benjaminissa.issareader.playback.ListeningHandoff
import com.benjaminissa.issareader.playback.MediaBackend
import com.benjaminissa.issareader.playback.ReadalongCoordinator
import com.benjaminissa.issareader.playback.VolumeTrim
import com.benjaminissa.issareader.render.ArchiveImageSource
import com.benjaminissa.issareader.render.BookSearch
import com.benjaminissa.issareader.render.ChapterColumn
import com.benjaminissa.issareader.render.ChapterParser
import com.benjaminissa.issareader.render.EInkNarrationMark
import com.benjaminissa.issareader.render.FrustratedTapDetector
import com.benjaminissa.issareader.render.LocatorAnchoring
import com.benjaminissa.issareader.render.NarratedPassage
import com.benjaminissa.issareader.render.PageNumbering
import com.benjaminissa.issareader.render.ReaderStyle
import com.benjaminissa.issareader.render.ReaderTapZone
import com.benjaminissa.issareader.render.RenderedPage
import com.benjaminissa.issareader.render.StyledChapter
import com.benjaminissa.issareader.render.TextRange
import com.benjaminissa.issareader.render.android.ChapterLayout
import com.benjaminissa.issareader.render.android.ReaderFonts
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.util.Locale
import java.util.UUID
import kotlin.math.abs

/** A page's size in pixels, inside its margins: what a chapter is laid out for. */
data class PageSize(val width: Double, val height: Double) {
    val isEmpty: Boolean get() = !(width > 0) || !(height > 0)

    companion object {
        val ZERO = PageSize(0.0, 0.0)
    }
}

/**
 * What a reader needs from the app that is not about the book: where its work
 * runs, how its pages are set, and how its narration is played.
 *
 * @param scope a main-thread scope whose dispatcher posts — the coordinators'
 *   end-of-file hop is part of their contract.
 * @param fonts the faces pages are set in; needs an Android `Context`.
 * @param makeMediaBackend a fresh engine for each narration: on Android the
 *   ExoPlayer backend (`:playback-android`).
 * @param scale pixels per point: the parser measures in points, the layout in
 *   pixels.
 * @param measurer reads the length of an audio file whose clips state no end.
 */
class ReaderServices(
    val scope: CoroutineScope,
    val fonts: ReaderFonts,
    val makeMediaBackend: () -> MediaBackend,
    val scale: Double = 1.0,
    val io: CoroutineDispatcher = Dispatchers.IO,
    val measurer: DurationMeasurer = AudioFileLength,
)

/**
 * Drives one open book: downloads it, lays out chapters, tracks position.
 *
 * App-owned and outliving its screen, as the Swift model is: `AppModel` keeps
 * one per open book (`AppModel.reader(book, session)`), installs its hooks,
 * and lets it go when its screen has closed and it is not narrating.
 *
 * Observable: the state a reader screen draws is Compose snapshot state.
 * Main-thread only, as the Swift class is `@MainActor`.
 */
class ReaderModel(
    val book: Book,
    val source: Source,
    internal val services: ReaderServices,
    style: ReaderStyle = ReaderStyle(),
) {
    constructor(book: Book, session: Session, services: ReaderServices, style: ReaderStyle = ReaderStyle()) :
        this(book, Source.Server(session), services, style)

    sealed interface Phase {
        data class Loading(val message: String) : Phase

        /** Fetching the book itself, with real bytes to show. Can take minutes, and must be cancellable. */
        data class Downloading(val received: Long, val total: Long) : Phase
        data object Ready : Phase
        data class Failed(val reason: String) : Phase
    }

    /**
     * Where the book comes from, and so where what the reader writes goes. Not
     * "Origin": `PositionOrigin` is the other kind of where-from.
     */
    sealed interface Source {
        /** A book from the signed-in server, its place written through the app's queue. */
        data class Server(val session: Session) : Source

        /** A book the reader added from their own files, its place kept on this device. */
        data class Local(val files: LocalBookFiles) : Source
    }

    /**
     * A chapter that would not open, once the book already had. Said over the
     * page rather than instead of it; identified, so the same words a second
     * time are a second notice.
     */
    data class ChapterNotice(
        val message: String,
        val id: String = UUID.randomUUID().toString(),
        /** What the notice offers, if anything. Left alone, the notice goes as any other does and nothing is done. */
        val action: Action? = null,
    ) {
        /** Something a notice offers to do, as a button beside its words. */
        enum class Action {
            /** "Listen": reopen this place in the read-along that has just finished downloading, and start its narration. */
            LISTEN_TO_READ_ALONG,
        }
    }

    var phase: Phase by mutableStateOf(Phase.Loading("Opening…"))
        private set
    var epubPackage: EpubPackage? by mutableStateOf(null)
        internal set

    var chapterNotice: ChapterNotice? by mutableStateOf(null)
        private set

    /** Takes a notice down — that one only, so a later notice that replaced it is not cleared by the earlier one's timer. */
    fun dismissChapterNotice(notice: ChapterNotice) {
        if (chapterNotice?.id != notice.id) return
        chapterNotice = null
    }

    // A newer place on another device.

    /**
     * The question put to the reader when the server holds a newer place than
     * this reader knows: go there, or stay here.
     */
    data class LatestPlaceOffer(
        /** The server's place. */
        val position: StoredPosition,
        /** The dialog's message, already worded. */
        val message: String,
        val id: String = UUID.randomUUID().toString(),
    )

    /** The offer on screen, if any. The reader's view draws it as a dialog and answers through [answerLatestPlace]. */
    var latestPlaceOffer: LatestPlaceOffer? by mutableStateOf(null)
        private set

    /** The newest position timestamp (epoch milliseconds) this reader has landed on, written, been told about or turned down. */
    internal var knownPlaceStamp: Double? = null

    /**
     * Asks the server for this book's newest place, within a bound; null when
     * it could not be had in time. Installed by `AppModel.reader`.
     */
    internal var fetchLatestPosition: (suspend () -> StoredPosition?)? = null

    /**
     * Whether the place just written is being kept on the device until the
     * server says what it holds. Installed by the app; see
     * `AppModel.placeIsUnchecked`.
     */
    internal var placeIsUnchecked: (() -> Boolean)? = null

    /** Tells the app what the server said it holds for this book as it opened, null for nothing. */
    internal var onServerPlace: ((StoredPosition?) -> Unit)? = null

    /** When this reader's last accepted write was stamped, sent or kept. */
    private var lastWrittenStamp: Double? = null

    /** False when the last open could not ask the server where the reader was. */
    private var storedPlaceIsKnown = true

    /** The check under way, so a test can wait for it. */
    internal var latestPlaceJob: Job? = null

    /** The least time between two checks for this reader, in milliseconds. */
    internal var latestPlaceRecheckMillis: Long = 30_000

    /** Whether the reader screen is showing this model. */
    internal val isOnScreen: Boolean get() = isReaderVisible

    /**
     * Whether [saveProgress] is holding its writes until the check has
     * answered, or the reader has answered the offer. Set before the check
     * suspends, so no page turn can be written ahead of the answer.
     */
    private var holdsSavesForLatestPlace = false

    /**
     * A place the server is known to hold that this reader has not been asked
     * about yet. Not to be passed over as a routine check is: a voice that was
     * already reading goes on, with its saves held, and the question is asked
     * when it stops.
     */
    private var owedPlace: StoredPosition? = null

    /** Whether a save was asked for while the hold was on: written when the hold lifts, unless Go There abandons it. */
    private var saveWaitingOnLatestPlace = false

    /** Which check or offer is the current one, read after every suspension: a withdrawn one's late answer is ignored. */
    private var latestPlaceGeneration = 0

    /** When the last check finished, on a clock that only runs forward, in nanoseconds. */
    private var lastLatestPlaceCheck: Long? = null

    /** When the offer on screen was put up (`System.nanoTime`), for [latestPlaceUnseenMillis]. */
    private var latestPlaceOfferedAt: Long? = null

    /** The page on screen when the offer was put up. The page can only move from it if the dialog never came up. */
    private var latestPlaceOfferedOn: SettledPlace? = null

    /**
     * How long an offer may be up before a page turned underneath it is taken
     * to mean the question was never seen. Nothing can be turned while the
     * dialog is on screen, so a page that moved under an offer this old moved
     * because the dialog never came up; holding the reader's saves for a
     * question they cannot see would lose the whole session's reading.
     */
    internal var latestPlaceUnseenMillis: Long = 3_000

    /**
     * Asks the server whether another device has saved a newer place, and
     * holds this reader's saves until the answer.
     *
     * Returns at once, doing nothing, for a book that is not open, one from
     * the reader's own files, one with no way to ask, one whose narration is
     * playing (the voice is the live place), while a check or an offer is
     * already up, and within [latestPlaceRecheckMillis] of the last check
     * unless saves are being held, which only a new check can let go of.
     *
     * @param owing a place the server is known to hold that this reader has not
     *   been shown: asked about however recent the last check, and, while
     *   narration plays, once it has stopped.
     */
    internal fun checkLatestPlace(owing: StoredPosition? = null) {
        if (phase != Phase.Ready || isLocal) return
        val fetch = fetchLatestPosition ?: return
        if (owing != null) owedPlace = owing
        val force = owedPlace != null
        if (isPlaying) {
            if (force) holdsSavesForLatestPlace = true
            return
        }
        if (latestPlaceJob?.isActive == true || latestPlaceOffer != null) return
        val last = lastLatestPlaceCheck
        if (!force && !holdsSavesForLatestPlace && last != null && System.nanoTime() - last < latestPlaceRecheckMillis * 1_000_000) return
        holdsSavesForLatestPlace = true
        latestPlaceGeneration += 1
        val generation = latestPlaceGeneration
        latestPlaceJob = services.scope.launch {
            val latest = try {
                fetch()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                // No answer is not a newer place: the reader carries on.
                IssaLog.failure("latest place fetch", e, mapOf("book" to book.title))
                null
            }
            if (generation != latestPlaceGeneration) return@launch
            decideLatestPlace(latest ?: owedPlace, generation)
        }
    }

    /**
     * The voice has started. It is the live place, and a routine check is
     * withdrawn for it, its held save let go. A question that is owed is not:
     * Play is no answer to it.
     */
    internal fun voiceStarted() = withdrawLatestPlaceCheck(releasingHold = owedPlace == null)

    /** The voice has stopped: the moment for a question it was not to be interrupted for. */
    internal fun voiceStopped() {
        if (owedPlace != null) checkLatestPlace()
    }

    /**
     * What the server's answer comes to: nothing to say, the page already on
     * screen, or a question for the reader. Every way out but the question
     * lets go of the hold.
     */
    private suspend fun decideLatestPlace(latest: StoredPosition?, generation: Int) {
        lastLatestPlaceCheck = System.nanoTime()
        val known = knownPlaceStamp
        if (latest == null || (known != null && latest.timestamp <= known) || latest.timestamp == lastWrittenStamp) {
            noteLatestPlace(if (latest == null) "unavailable" else "notNewer")
            releaseLatestPlaceHold()
            return
        }
        val epubPackage = epubPackage
        if (epubPackage == null || phase != Phase.Ready) {
            noteLatestPlace("notOpen")
            releaseLatestPlaceHold()
            return
        }
        val landing = landing(latest, epubPackage)
        if (generation != latestPlaceGeneration) return
        val index = landing.index
        if (index == null) {
            // Nowhere in this edition to go: asking would offer a button that
            // does nothing, and the place is not asked about again.
            adoptPlaceStamp(latest.timestamp)
            noteLatestPlace("nowhere")
            releaseLatestPlaceHold()
            return
        }
        if (landsOnReadersPlace(index, landing.restoring)) {
            // The reader is already at it: nothing to ask, and their place is
            // the server's, so leaving it as it is writes nothing.
            adoptPlaceStamp(latest.timestamp)
            settleWhereTheReaderIs()
            noteLatestPlace("onPageShown")
            releaseLatestPlaceHold()
            return
        }
        latestPlaceOffer = LatestPlaceOffer(
            position = latest,
            message = latestPlaceMessage(latestPlaceChapterName(latest.locator, index), latest.locator.totalProgression),
        )
        latestPlaceOfferedAt = System.nanoTime()
        latestPlaceOfferedOn = placeOffset?.let { SettledPlace(chapterIndex, it, null, null) }
        noteLatestPlace("offered")
    }

    /**
     * The reader's answer to the offer. Takes the offer down before anything
     * else, so the dialog cannot come back while the answer is acted on.
     *
     * Go There turns to the server's place in this model, as the open lands,
     * and writes nothing: the server already holds it. The work is
     * [latestPlaceJob], for a caller that wants to wait for the page. Stay
     * Here writes nothing either, and lets go of the hold, so the next move
     * the reader makes is written as theirs; the place is not asked about
     * again.
     */
    fun answerLatestPlace(offer: LatestPlaceOffer, goThere: Boolean) {
        // An answer to an offer that has since been withdrawn: the withdrawal
        // has already dealt with the hold.
        if (latestPlaceOffer?.id != offer.id) return
        latestPlaceOffer = null
        latestPlaceOfferedAt = null
        latestPlaceOfferedOn = null
        if (!goThere) {
            adoptPlaceStamp(offer.position.timestamp)
            IssaLog.info("latest place declined", mapOf("book" to book.title, "held" to saveWaitingOnLatestPlace.toString()))
            releaseLatestPlaceHold()
            return
        }
        // The reader chose the newer place: what they turned to while the
        // check was out is abandoned, never written over it.
        saveTask?.cancel()
        saveTask = null
        firstUnsavedChangeAt = null
        saveWaitingOnLatestPlace = false
        val generation = latestPlaceGeneration
        latestPlaceJob = services.scope.launch { goToLatestPlace(offer.position, generation) }
    }

    /**
     * Go There: the two calls the open makes, in place. Not a re-open, which
     * would build a second narration engine under the one the lock screen
     * drives, and show a spinner.
     */
    private suspend fun goToLatestPlace(position: StoredPosition, generation: Int) {
        val epubPackage = epubPackage
        val landing = epubPackage?.let { landing(position, it) }
        if (generation != latestPlaceGeneration) return
        val index = landing?.index
        // A chapter that will not load leaves the page where it was, and
        // `reportUnloadable` says so over it.
        val landed = index != null && loadChapter(index, PageMove.LATEST_PLACE, landing.restoring)
        if (generation != latestPlaceGeneration) return
        adoptPlaceStamp(position.timestamp)
        if (landed) {
            restoredSentenceId = position.locator.sentenceId
            // A paused sentence is forgotten, so the next Play starts from
            // this page; left in place, one that happened to sit on it would
            // count as a move, and closing the reader would write.
            if (readalong != null && !isPlaying) clearNarration()
            placeOffset?.let { settledPlace = SettledPlace(chapterIndex, it, null, null) }
            // A rollback from a write still in flight cannot undo this.
            placeWrites += 1
            positionOrigin = PositionOrigin.CHOSEN
            publishSnapshot(bookProgress)
            IssaLog.info(
                "went to latest place",
                mapOf("book" to book.title, "chapter" to chapterIndex.toString(), "page" to pageIndex.toString(), "how" to landing.how.rawValue),
            )
        } else {
            IssaLog.warning("latest place would not open", mapOf("book" to book.title, "chapter" to (index ?: -1).toString()))
        }
        releaseLatestPlaceHold()
    }

    /**
     * Drops a check or an offer that no longer applies. A late answer to it is
     * ignored.
     *
     * @param releasingHold false when the reader is closing, or the account
     *   has gone: the save on the way out stays held and writes nothing, and a
     *   reader kept open checks again when it next appears. True when this
     *   device's own place has become the live one (its narration started, or
     *   the open is resolving the place afresh): a held save is written.
     */
    internal fun withdrawLatestPlaceCheck(releasingHold: Boolean) {
        latestPlaceGeneration += 1
        latestPlaceOffer = null
        latestPlaceOfferedAt = null
        latestPlaceOfferedOn = null
        latestPlaceJob?.cancel()
        latestPlaceJob = null
        if (releasingHold) releaseLatestPlaceHold()
    }

    /**
     * Whether the offer up now was never seen: up for a while, with the page
     * moved since it was put up, which a dialog on screen does not allow. A
     * page turned while the server was being asked, before the offer, does
     * not count. See [latestPlaceUnseenMillis].
     */
    private fun latestPlaceQuestionWentUnseen(): Boolean {
        if (latestPlaceOffer == null) return false
        val offeredAt = latestPlaceOfferedAt ?: return false
        val offeredOn = latestPlaceOfferedOn ?: return false
        if (System.nanoTime() - offeredAt < latestPlaceUnseenMillis * 1_000_000) return false
        val place = placeOffset ?: return false
        val here = SettledPlace(chapterIndex, place, null, null)
        return !offeredOn.covers(here, placeRange ?: return false)
    }

    /** Lets saves through again, and writes the one that was held, if any. */
    private fun releaseLatestPlaceHold() {
        owedPlace = null
        holdsSavesForLatestPlace = false
        if (!saveWaitingOnLatestPlace) return
        saveWaitingOnLatestPlace = false
        beginSave()
    }

    /** Records a place this reader now knows about, never moving back. */
    private fun adoptPlaceStamp(timestamp: Double) {
        knownPlaceStamp = maxOf(knownPlaceStamp ?: timestamp, timestamp)
    }

    /** Where a place from the server lands in this edition, by the open's rule: its anchor read only for an audio place. */
    private suspend fun landing(position: StoredPosition, epubPackage: EpubPackage): Landing {
        val timeline = timeline ?: SmilTimeline(emptyList())
        val anchor = if (position.locator.isAudioScaled && !timeline.isEmpty) loadAudioAnchor?.invoke() else null
        return resolveLanding(position.locator, position.writtenAt, anchor, epubPackage, timeline)
    }

    /**
     * Whether a landing falls where the reader already is, by the rule
     * `commit` places it with: on a page they can see, or during a visit on
     * the page they left to make it.
     */
    private fun landsOnReadersPlace(index: Int, restoring: ReadiumLocator?): Boolean {
        val held = visit?.origin
        if (held != null) {
            val layout = held.page?.layout ?: return false
            if (index != held.place.chapter) return false
            val offset = restoring?.let { LocatorAnchoring.characterOffset(it, layout.text, layout.fragmentRanges, layout.offsets) } ?: 0
            return offset == held.place.range.location || offset in held.place.range
        }
        if (index != chapterIndex) return false
        val layout = layout ?: return false
        val offset = restoring?.let { LocatorAnchoring.characterOffset(it, layout.text, layout.fragmentRanges, layout.offsets) }
        if (scrolls) return isInView(offset ?: 0)
        val page = offset?.let { layout.pageContainingOffset(it) }?.index ?: 0
        return isShown(page)
    }

    /** Takes the reader's place as written, as [saveProgress] would describe it, so leaving it unmoved writes nothing. */
    private fun settleWhereTheReaderIs() {
        val saving = placeToSave() ?: return
        val anchorNow = if (saving.voiceIsHere) readalong?.currentAnchor else null
        settledPlace = SettledPlace(saving.chapter, saving.range.location, anchorNow?.audioHref, anchorNow?.offset)
        placeWrites += 1
    }

    /**
     * What the offer calls the other device's chapter. A text place carries
     * the name its reader showed; an audio place's own name is the audio
     * file's chapter, so the contents' name for where it lands comes first.
     */
    private fun latestPlaceChapterName(locator: ReadiumLocator, landing: Int): String? {
        val written = locator.title?.takeIf(ChapterNaming::isDisplayable)
        val contents = title(landing, 0)?.takeIf { it.isNotBlank() }
        return if (locator.isAudioScaled) contents ?: written else written ?: contents
    }

    /** One line per check, whatever it came to. */
    private fun noteLatestPlace(outcome: String) {
        IssaLog.info(
            "latest place checked",
            mapOf("book" to book.title, "outcome" to outcome, "held" to saveWaitingOnLatestPlace.toString()),
        )
    }

    /** The book's stylesheets, parsed once each; the book's, not the reader's preferences. */
    private var styleSheets: Map<String, EpubStyleSheet> = emptyMap()
    var timeline: SmilTimeline? by mutableStateOf(null)
        private set
    var layout: ChapterLayout? by mutableStateOf(null)
        private set
    var chapterIndex: Int by mutableIntStateOf(0)
        private set
    private var pageIndexState by mutableIntStateOf(0)

    /** The page on screen. Moved by [land] alone; set directly only by a test standing the reader somewhere. */
    var pageIndex: Int
        get() = pageIndexState
        internal set(value) {
            // A turn lets go of the page a Go to page asked for: from here the
            // screen is labelled by the usual rule (see `pageJumpLanding`).
            if (value != pageIndexState) pageJumpLanding = null
            pageIndexState = value
        }

    /** The last landing: which page, why, and the character it was found from. */
    var landing: PageLanding? by mutableStateOf(null)
        private set

    /**
     * Puts the reader on a page of the chapter on screen, and says why.
     *
     * The one door every move of the page comes through: a turn, a jump, the
     * voice, a reflow. It decides nothing. Whether the page should move, what
     * the move makes of the saved position ([positionOrigin]) and whether it
     * is saved are the caller's, because they differ between moves that land
     * the same way.
     *
     * @param page the page, or in a spread the left one.
     * @param offset the character the page was found from, when there was
     *   one: see [PageLanding.offset].
     */
    internal fun land(page: Int, because: PageMove, offset: Int? = null) {
        val forward = because == PageMove.NEXT_CHAPTER || (because == PageMove.PAGE_TURN && page > pageIndex)
        noteJump(because, title(chapterIndex, offset ?: 0))
        pageIndex = if (scrolls) landScrolled(page, because, offset) else page
        landing = PageLanding(because, pageKey, offset, serial = (landing?.serial ?: 0) + 1)
        landed(because, forward)
    }

    /** Lands on the page an element of this chapter is on. False, and nothing moved, when it is not in this chapter. */
    internal fun landOnFragment(fragment: String, because: PageMove): Boolean {
        val layout = layout ?: return false
        val page = layout.pageContainingFragment(fragment) ?: return false
        land(page.index, because, layout.fragmentRange(fragment)?.location)
        return true
    }

    /** Lands on the page a character of this chapter is on. False, and nothing moved, when there is no such page. */
    internal fun landOnOffset(offset: Int, because: PageMove): Boolean {
        val page = layout?.pageContainingOffset(offset) ?: return false
        land(page.index, because, offset)
        return true
    }

    /** The chapter as one long page, and where it stands: see [showAs]. */
    val scroll = ScrollPlace()

    /** Whether a chapter is one long page the reader scrolls, and not cut into pages. */
    val scrolls: Boolean get() = scroll.isOn

    /**
     * Sets chapters out as pages, or as one long page each. For the view, with
     * the page size it goes with ([resize]), before it draws either.
     *
     * The words at the top are the same ones after it, and nothing is written:
     * where the reader is has not changed, so a place already saved stays the
     * place already saved.
     *
     * @param tail the height of what stands after a chapter's last line, in pixels.
     */
    fun showAs(scrolling: Boolean, tail: Double = 0.0) {
        val layout = layout
        val tailMoved = scrolling && tail != scroll.tail
        scroll.tail = tail
        if (scrolling == scroll.isOn && !(tailMoved && layout != null)) return
        val held = reflowPlace?.takeIf { it.chapter == chapterIndex && it.page == pageIndex }
        val anchor = if (scrolls) scroll.anchor else held?.offset ?: placeOffset ?: 0
        val range = placeRange
        // During a visit what is settled is the place they left, and not this one.
        val settled = settledPlace?.takeIf { !isVisiting && it.chapter == chapterIndex && (it.offset == placeOffset || range != null && it.offset in range) }
        scroll.isOn = scrolling
        if (!scrolling && lookedAway && !isVisiting) pagesAgainAfterLookingAway()
        if (layout == null) return
        land(pageIndexHolding(anchor, layout.pages), PageMove.REFLOW, anchor)
        reflowPlace = ReflowPlace(anchor, chapterIndex, pageIndex)
        // On the words, and not on where their page begins: the view has yet to
        // give the page its own width, and it will begin somewhere else then.
        val now = if (scrolling) placeOffset else anchor
        if (settled != null && now != null) settledPlace = SettledPlace(chapterIndex, now, settled.audioHref, settled.audioOffset)
    }

    /**
     * What becomes of a page scrolled away from the voice when the chapter is
     * cut into pages. Nothing scrolls it back into view there, so the voice has
     * the page again, as in pages it always has; but a voice that has been
     * paused keeps the place until the reader turns a page of their own
     * ([landed]).
     *
     * At a linked place it waits for the way back ([endVisit]).
     */
    internal fun pagesAgainAfterLookingAway() {
        if (!voiceHasThePlace) {
            followSuspended = false
        } else if (isPlaying) {
            // Once the page has the size it will be shown at, which comes after this.
            services.scope.launch {
                if (scrolls || !lookedAway || isVisiting) return@launch
                turnToNarration()
                if (isVoiceInChapter) followSuspended = false
            }
        }
    }

    /**
     * The linked place the reader is looking at, while theirs is held where
     * they left it. Null when what is on screen is their own page. Begun and
     * ended in `ReaderVisit.kt`; set there alone.
     */
    internal var visit: ReaderVisit? by mutableStateOf(null)

    /**
     * Where the way back from a linked place goes, while one is offered: all
     * through a visit, and on the page where the linked place became the
     * reader's own, until they turn another or choose a place.
     */
    internal var wayBack: ReaderVisit.Origin? by mutableStateOf(null)

    /**
     * Whether the voice has stopped moving the page, for now: the reader has
     * gone to look at something else while it reads on.
     *
     * Not the setting. `style.followNarration` is the reader's choice for
     * every book, and it lets the voice into the next chapter even when it is
     * off; while this is true the voice moves nothing on screen, neither
     * within the chapter nor across its end.
     *
     * Only the screen stops. The sentence is still lit where it can be seen,
     * every sentence still asks for a save, and what is saved is the voice's
     * place and not the page's ([placeToSave]).
     *
     * True all through a visit to a linked place, and while a note is open over
     * the page, whatever this is set to. Set it for a reader who has moved the
     * page away by hand. What ends either is
     * the reader asking for the voice, by Play, a skip, a cue, a tapped
     * sentence or the car ([voiceWasAskedFor]), their choosing a place
     * ([landed]), and their leaving the book ([readerLeft]). Whose the place is
     * meanwhile is [voiceHasThePlace]'s to say. Setting it to false
     * moves nothing by itself: a voice in another chapter would leave the page
     * where it is until the next one, so follow it with [turnToNarration].
     */
    var followSuspended: Boolean
        get() = lookedAway || visit != null || links.note != null
        set(value) = lookAway(value)

    /** @param voiceWasHere see [changingWhoMovesThePage]. */
    internal fun lookAway(away: Boolean, voiceWasHere: Boolean = isVoiceInChapter) {
        changingWhoMovesThePage(voiceWasHere) { lookedAway = away }
        voiceWasLeftSpeaking = away && isPlaying
    }

    /** Whether the reader has moved the page away from the voice by hand: see [followSuspended]. */
    internal var lookedAway by mutableStateOf(false)
        private set

    /**
     * Whether the voice was speaking as they did. The place is then its own from
     * that moment, and stays so through a pause, theirs or the microphone's,
     * until they next move the page.
     */
    private var voiceWasLeftSpeaking by mutableStateOf(false)

    /**
     * Makes a change to any of what [followSuspended] is made of. Each time
     * the page lets go of the voice, or takes it up again, what the voice did
     * on its own is counted afresh.
     *
     * @param voiceWasHere whether the voice was in the chapter on screen when
     *   this began. For a change made once another chapter is on screen: what
     *   is asked is whether the page they came from was the voice's to move.
     */
    internal fun changingWhoMovesThePage(voiceWasHere: Boolean = isVoiceInChapter, change: () -> Unit) {
        val before = followSuspended
        change()
        if (followSuspended == before) return
        voiceHadThePage = followSuspended && voiceWasHere
        voiceWentOnAlone = false
        voiceLeftTheChapter = false
    }

    /** Whether the sentence the voice is on, playing or paused, is one of the chapter on screen. */
    internal val isVoiceInChapter: Boolean get() = readalong?.activeEntry?.let { it.textHref == currentSpineHref } == true

    /**
     * Whether the page was the voice's to move as it let go of it: the voice
     * was in the chapter on screen. One reading somewhere the reader had
     * already walked away from was moving no page, and there is nothing of
     * theirs it could take along, until they ask for it ([voiceWasAskedFor]).
     */
    private var voiceHadThePage by mutableStateOf(false)

    /**
     * Whether the voice has reached another sentence since the page let go of
     * it. A pause then leaves the place with the voice, and not with whatever
     * page the reader had gone to look at; a voice that was already paused
     * when they went has no claim on the place at all.
     */
    private var voiceWentOnAlone by mutableStateOf(false)

    /** Whether it has gone into another chapter since, which takes the page along even for a reader who has turned following off. */
    private var voiceLeftTheChapter by mutableStateOf(false)

    /**
     * The reader has come into another chapter that scrolls themselves: pulled
     * to it, or gone back from a link.
     *
     * With following off, the voice has the page of a reader who is in its
     * chapter, as it goes into the next. So it has again for one who comes back
     * to where it is reading: an hour of listening from there would be saved
     * nowhere otherwise. With following on the place would be the voice's at
     * once, and it waits until its sentence is in view.
     */
    internal fun readerCameToChapter() {
        if (!lookedAway || voiceHadThePage || style.followNarration || !isVoiceInChapter) return
        lookAway(false)
        seeWhetherVoiceIsInView()
    }

    /** Whether the voice may come to have the reader's place, or has it: it had the page, and following it would have moved it. */
    private val voiceMayHaveThePlace: Boolean
        get() = followSuspended && voiceHadThePage && (style.followNarration || voiceLeftTheChapter)

    /**
     * Whether the reader's place is the voice's, and not a page's: the one rule
     * for it, asked by whatever needs to know. That is what is saved, where the
     * way back goes, where the book closes, what the end of a note does, and
     * where Ask stops.
     *
     * It is while the page is not the voice's to move ([followSuspended]), but
     * was when that began, and
     * - for a linked place or a note, once the voice has reached another
     *   sentence: until then the page they left is as good a place, and the one
     *   they know;
     * - for a page scrolled away from it while it spoke, at once, and still
     *   when it is paused, until the reader scrolls or turns again.
     *
     * So a voice playing in a chapter the reader has walked away from never
     * takes their place because they followed a link, opened a note or
     * scrolled.
     */
    internal val voiceHasThePlace: Boolean
        get() = voiceMayHaveThePlace && (voiceWentOnAlone || voiceWasLeftSpeaking)

    /** Whether the voice is reading on for them somewhere else, so that the page on screen cannot become the place. */
    internal val voiceIsReadingOn: Boolean get() = isPlaying && voiceMayHaveThePlace

    /**
     * Whether the sentence the voice is on is one the reader named, by a tap or
     * a skip, and that is not saved yet. Its place is then their choice, which
     * the guard on the way to the server lets through, and else only where the
     * voice has got to.
     */
    private var voiceWasPlaced = false

    /**
     * How many pages stand side by side: two in a spread on a foldable's
     * inner display held like a book (`ReaderLayout`, 1.12.1), one everywhere
     * else. Set by the view before it lays the chapter out, and every turn
     * steps by it.
     *
     * [pageIndex] is still the place, and in a spread it is the left page:
     * what is saved, anchored, bookmarked and re-found after a re-pagination,
     * exactly as the one page is everywhere else. A spread is any two pages
     * side by side, not only an even and an odd one, so opening the phone
     * never moves the reader to make a pair.
     */
    var pagesShown: Int by mutableIntStateOf(1)

    /**
     * Bumped whenever the chapter on screen is replaced or re-paginated: a
     * chapter and page number alone cannot say whether the page changed.
     */
    var layoutRevision: Int by mutableIntStateOf(0)
        private set

    /** Where the last reflow left the reader, in characters, and the page that landed on: see [relayoutCurrentChapter]. */
    internal var reflowPlace: ReflowPlace? = null

    internal data class ReflowPlace(val offset: Int, val chapter: Int, val page: Int)

    /** Exactly which page is on screen. */
    data class PageKey(
        val chapter: Int,
        val page: Int,
        val revision: Int,
        /** The first character in view of a chapter that scrolls, where a page number is not enough; 0 for a page. */
        val line: Int = 0,
    )

    val pageKey: PageKey
        get() = PageKey(chapterIndex, pageIndex, layoutRevision, line = if (scrolls) scroll.page?.characterRange?.location ?: 0 else 0)

    /** The chapters either side of this one, laid out before anyone turns to them — `true` is the one after. */
    internal var neighbours: Map<Boolean, Neighbour> by mutableStateOf(emptyMap())
        private set

    /**
     * Whether the chapters either side are wanted at all: only while pages
     * slide or cover. Set by the page turner.
     */
    var keepsNeighbours: Boolean = false
        set(value) {
            field = value
            if (!value) dropNeighbours()
        }
    private val neighbourTasks = mutableMapOf<Boolean, Job>()

    /** The key the chapter on screen was laid out under. */
    internal var layoutKey: NeighbourKey? = null
        private set

    /** Called between a neighbour's parse and its layout. A test seam, spent when it fires. */
    internal var whilePreparingNeighbour: (suspend () -> Unit)? = null

    /**
     * The narrated sentence to light on the page: the one the voice is on,
     * when it is in the chapter on screen. Scoped by document because ids are
     * unique per chapter, not per book.
     */
    val activeFragmentId: String? get() = activeFragment(currentSpineHref)

    /** The narrated sentence to light in one document — this chapter's, or a neighbour's sliding in. */
    fun activeFragment(inDocument: String?): String? {
        val fragment = narratedFragment ?: return null
        return if (narratedDocument == inDocument) fragment else null
    }

    private var narratedFragment: String? by mutableStateOf(null)
    private var narratedDocument: String? by mutableStateOf(null)

    /** Present only when the book has usable media overlays. */
    var readalong: ReadalongCoordinator? by mutableStateOf(null)
        private set

    /**
     * How the current position came about. Stored on the model rather than
     * passed per save, so the flush on closing inherits the classification of
     * the move that produced the position.
     */
    internal var positionOrigin: PositionOrigin = PositionOrigin.CHOSEN

    /** The narrated sentence the server said we were on: the one anchor the audio clock can use directly. */
    private var restoredSentenceId: String? = null

    /**
     * Where the voice was when this book was last put down. Consulted by
     * [narrationStart] only while that sentence is on the page on screen.
     */
    private var quitAnchor: AudioAnchor? = null

    /** Which `open` is the current one, read after every suspension in it. */
    private var openGeneration = 0

    /**
     * How many times narration has been put back to the just-opened state by
     * [clearNarration].
     *
     * Read by [startNarration] before it suspends and again when it comes
     * back, to tell a stop that overtook it from a file that would not play.
     * The coordinator already declines to finish a move a stop overtook, so
     * the start comes back refused either way, and only this says which: a
     * stop is the reader's own request and has nothing to report, where a
     * refusal is a notice. Counted rather than flagged, so a start made after
     * the stop is not taken for the one it overtook.
     */
    private var narrationGeneration = 0

    /**
     * The answer [pendingNarrationStart] gave for one page, so that asking
     * again — and the player sheet asks on every redraw, a drag on its
     * scrubber included — is a comparison and not a walk of the chapter.
     * Valid for the page it was worked out on and the generation it was
     * worked out under: a stop empties [quitAnchor], and so counts as one.
     */
    private var pendingNarrationMemo: Triple<PageKey, Int, PendingNarrationStart?>? = null

    /** Called at the start of narration's preparation. A test seam, spent when it fires. */
    internal var whilePreparingNarration: (suspend () -> Unit)? = null

    /** The extraction narration's preparation runs, off the main thread. A test seam, for one it can hold. */
    internal var extractNarration: (EpubPackage, SmilTimeline, String, File?, () -> Boolean) -> Map<String, File> =
        AudioExtraction::extractAudio

    /** What this book offers by way of its own face, once opened. */
    var publisherFont: EpubFontResolver.Resolution? by mutableStateOf(null)
        internal set

    val hasNarration: Boolean get() = readalong != null
    val isPlaying: Boolean get() = readalong?.player?.isPlaying ?: false

    /**
     * Whether narration has left a place on the book: a sentence the voice is
     * on, or one lit on the page — playing or paused. What there is to put
     * back with [clearNarration], and so whether the reader is offered it.
     */
    val hasNarrationMarker: Boolean
        get() {
            // Both read, every time: with `||` a lit sentence short-circuited
            // the read of the highlight, so a composition that asked while
            // narration was lit never heard the stop clear it.
            val lit = activeFragmentId
            val entry = readalong?.activeEntry
            return entry != null || lit != null
        }

    /** The one in-flight response to a style change. Superseded, not stacked. */
    private var styleTask: Job? = null

    /** The narration extraction, held so a removal can revoke it. */
    private val narrationExtraction = ExtractionSlot()

    /**
     * Whether any change in the current burst needs a reparse. Accumulated,
     * not recomputed per change: a margin change landing within the coalesce
     * window of a size change used to lose the size change.
     */
    private var pendingReparse = false

    private var styleState by mutableStateOf(style)

    var style: ReaderStyle
        get() = styleState
        set(value) {
            val oldValue = styleState
            if (value == oldValue) return
            styleState = value
            // A neighbour laid out in the old type, or the old ink, is of no
            // use — everything but display-only chrome is in its text.
            if (value.layoutProjection != oldValue.layoutProjection) dropNeighbours()
            // Synchronously, inside the mutation: the page redraws because the
            // style changed, and it has to find the repainted text when it does.
            if (value.theme != oldValue.theme) layout?.recolour(value.theme.text, value.theme.link)
            // A change of colour, or of what the footer's readout shows, is now
            // finished: neither the glyphs nor where they sit have moved. A tap
            // on the readout flips the second, and must not re-flow the
            // chapter. Everything else falls through — including anything
            // added to `ReaderStyle` later, which is why this compares the
            // whole value rather than listing fields.
            if (value.layoutProjection.copy(theme = oldValue.theme) == oldValue.layoutProjection) return
            // Typography lives in the parsed text, so a font or spacing change
            // needs the chapter parsed again; page size alone re-flows.
            val needsReparse = value.typeface != oldValue.typeface ||
                value.publisherFamily != oldValue.publisherFamily ||
                value.fontSize != oldValue.fontSize ||
                value.lineSpacing != oldValue.lineSpacing ||
                value.justification != oldValue.justification
            setAgainSoon(needsReparse)
        }

    /** Sets the chapter on screen again, once a burst of changes to how it is set has settled. */
    private fun setAgainSoon(needsReparse: Boolean) {
        pendingReparse = pendingReparse || needsReparse
        styleTask?.cancel()
        styleTask = services.scope.launch {
            delay(STYLE_COALESCE_MILLIS)
            val reparse = pendingReparse
            pendingReparse = false
            if (reparse) reloadCurrentChapter() else relayoutCurrentChapter()
        }
    }

    private var followsLinksState by mutableStateOf(true)

    /**
     * Whether the book's own links are marked on the page and can be followed:
     * the reader's setting, "Links and footnotes".
     *
     * Not part of [style], which is how a page is set and is shared with
     * Swift, and which a book can have of its own. Turning it over sets the
     * chapter again on the same words, since the marks are in its text.
     */
    var followsLinks: Boolean
        get() = followsLinksState
        set(value) {
            if (value == followsLinksState) return
            followsLinksState = value
            dropNeighbours()
            if (layout != null) setAgainSoon(needsReparse = true)
        }

    /** What a tap on one of the book's links does, and the note it opened. */
    internal val links = ReaderLinks(this)

    /** How an E Ink page marks the narrated sentence: a setting of the mode's, not of [style]. */
    var narrationMark: EInkNarrationMark by mutableStateOf(EInkNarrationMark.UNDERLINE)

    /** The server's session for a server book; null for a book from the reader's own files. */
    val readerSession: Session? get() = (source as? Source.Server)?.session

    /** Whether this is a book the reader added from their own files. */
    val isLocal: Boolean get() = source is Source.Local

    /**
     * Whether this book may appear outside the app: the widget's snapshot. A
     * book from the reader's files never does — PRIVACY-ANDROID.md promises it
     * stays out of the widget. (A question the reader sends to a provider about
     * one is the one thing that carries its text off the phone, and the policy
     * says so.)
     */
    val publishesToSystem: Boolean get() = !isLocal

    /** The EPUB this model opened, once `open` has found it. What Ask indexes. */
    var fileUrl: File? by mutableStateOf(null)
        private set

    /** Where a book from the reader's files keeps its place; null for a server book. */
    var loadStoredPosition: (suspend () -> StoredPosition?)? = null

    /** The highlights and bookmarks made in earlier sessions. Installed by `AppModel`. */
    var loadStoredAnnotations: (suspend () -> List<Annotation>)? = null

    internal var pageSize: PageSize = PageSize.ZERO

    /** The debounce timer. Cancelled freely on every change: it is only a wait. */
    private var saveTask: Job? = null

    /** The write itself, once it has begun. Never cancelled by the debounce. */
    private var saveInFlight: Job? = null

    /** Playback rate to start narration at, supplied by the app's preferences. */
    var preferredRate: Double = 1.0

    /**
     * This book's level, in decibels, supplied by the app's preferences.
     * Applied live: the slider writes it while the voice is running.
     */
    var preferredVolumeTrim: Int = 0
        set(value) {
            field = value
            readalong?.player?.gain = VolumeTrim.gain(value)
        }

    /** Whether the reader's own chrome is showing: the top bar, and everything in the footer. */
    var chromeVisible: Boolean by mutableStateOf(true)
        private set

    fun toggleChrome() {
        chromeVisible = !chromeVisible
        links.controlsToggled()
    }

    /** Brings the chrome back if it was away, for something that points at it: the read-along tip hangs from the menu button. */
    fun showChrome() {
        if (!chromeVisible) chromeVisible = true
    }

    /** Where the reader gets its downloads from, so it uses the one download engine. */
    var downloadHost: AppModel? = null

    /** Where `open` looks for the book's file, when not the app's own download directory. A test seam. */
    internal var booksDirectory: File? = null

    var onSaveAnnotation: ((Annotation) -> Unit)? = null
    var onDeleteAnnotation: ((Annotation) -> Unit)? = null

    /**
     * Told once the book turns out to have usable narration. The app takes
     * ownership from here: exclusivity with an audiobook, the lock screen, and
     * keeping this model alive after its screen has gone.
     */
    var onNarrationReady: ((ReadalongCoordinator) -> Unit)? = null

    /** The book's sync history, told where the reader was and is. */
    var history: ReaderHistory? = null

    /** Tells the history the place a jump is about to leave. */
    private fun noteJump(because: PageMove, chapter: String?) {
        val history = history ?: return
        val destination = because.destination(chapter) ?: return
        val leaving = placeToSave() ?: return
        history.moving(destination, historyPlace(leaving))
    }

    /** The history's line for a book opened in front of the reader, and not for one the voice was already reading to them. */
    private fun noteOpened() {
        val history = history ?: return
        if (isPlaying) return
        val place = placeToSave()?.let(::historyPlace) ?: return
        val exactly = history.opened(place)
        if (place.page != null || place.clock != null) return
        // The page's number is known once the book's pages have been counted,
        // which an open does not wait for.
        val here = pageKey
        val counting = bookPagesTask ?: return
        services.scope.launch {
            counting.join()
            val page = currentBookPage?.takeIf { it.isNumber && pageKey == here } ?: return@launch
            exactly(place.copy(page = page.label))
        }
    }

    private fun noteClosed() {
        if (isPlaying) return
        placeToSave()?.let { history?.closed(historyPlace(it)) }
    }

    /** Returns whether the write was accepted: a refused position must not reach the widget either. */
    var enqueuePosition: (suspend (ReadiumLocator, Double, PositionOrigin) -> Boolean)? = null

    /** Records where the narration is, in terms the audiobook engine can act on. */
    var recordAudioAnchor: (suspend (AudioAnchor) -> Unit)? = null

    /** Reads back the anchor written by whichever engine last played. */
    var loadAudioAnchor: (suspend () -> AudioAnchor?)? = null

    /**
     * What the widget is told about this book, handed to the app's one
     * publisher, fenced to the account the reader was opened under.
     */
    internal var publishReading: ((ReadingSnapshot) -> Unit)? = null

    /** Where to publish when no hook is installed. */
    internal var publisher: CurrentBookPublisher? = null

    /**
     * The account fence this reader was opened under; null for a book from
     * the reader's own files, which no account owns.
     */
    internal var accountGeneration: Int? = null

    /** When the oldest unwritten change happened, for the debounce ceiling, in seconds. */
    private var firstUnsavedChangeAt: Double? = null

    /** The href of the spine item currently loaded, when there is one. */
    internal val currentSpineHref: String?
        get() {
            val epubPackage = epubPackage ?: return null
            return epubPackage.spine.getOrNull(chapterIndex)?.href
        }

    val chapterTitle: String
        get() {
            val epubPackage = epubPackage ?: return book.title
            if (chapterIndex >= epubPackage.spine.size) return book.title
            return title(chapterIndex, placeOffset ?: 0) ?: book.title
        }

    /**
     * The chapter name for a place inside a spine document: the last
     * navigation entry whose anchor appears at or before the offset, so a book
     * packed into a handful of files is not labelled by its file alone.
     */
    fun title(inSpineItem: Int, atOffset: Int): String? {
        val epubPackage = epubPackage ?: return null
        val href = epubPackage.spine.getOrNull(inSpineItem)?.href ?: return null
        val entries = epubPackage.navigation.filter { it.href == href }
        if (entries.isEmpty()) return null
        val layout = layout
        if (inSpineItem != chapterIndex || layout == null) return entries.first().title
        var best: Pair<String, Int>? = null
        for (entry in entries) {
            val fragment = entry.fragment ?: continue
            val range = layout.fragmentRange(fragment) ?: continue
            if (range.location <= atOffset && range.location >= (best?.second ?: -1)) best = entry.title to range.location
        }
        return best?.first ?: entries.first().title
    }

    /** How far through the whole book the reader is, weighted by each spine item's size. */
    val bookProgress: Double
        get() {
            val epubPackage = epubPackage
            val layout = layout
            val page = currentPage
            if (epubPackage == null || epubPackage.spine.isEmpty() || layout == null || page == null) return book.progress ?: 0.0
            return epubPackage.bookProgress(chapterIndex, layout.progression(page))
        }

    /**
     * The words actually on the page on screen, both pages of a spread: the
     * painted range, not `characterRange`.
     */
    val currentPageText: String
        get() {
            val layout = layout ?: return ""
            return shownPages.map { layout.spokenText(it) }.filter { it.isNotEmpty() }.joinToString("\n\n")
        }

    /** The label a screen reader reads for the page, never empty. */
    val spokenPageText: String
        get() {
            val text = currentPageText
            if (text.isNotEmpty()) return text
            return when (val phase = phase) {
                is Phase.Failed -> phase.reason
                is Phase.Loading -> "Opening the book"
                is Phase.Downloading -> if (phase.total > 0) {
                    "Downloading, ${(phase.received.toDouble() / phase.total * 100).toInt()} percent"
                } else {
                    "Downloading"
                }
                Phase.Ready -> "This page has no text on it."
            }
        }

    /** The footer's progress readout, in whichever form the reader chose. */
    val progressText: String
        get() = when (style.progressDisplay) {
            ReaderStyle.ProgressDisplay.BOOK -> ReadingProgress.percentText(bookProgress)
            ReaderStyle.ProgressDisplay.BOOK_PAGE -> currentBookPage?.footerText ?: ReadingProgress.percentText(bookProgress)
            ReaderStyle.ProgressDisplay.CHAPTER_PAGE ->
                if (pageCount > 0) PageNumbering.text(first = pageIndex + 1, shown = shownPages.size, count = pageCount) else ""
        }

    /** What TalkBack calls the readout, now that a tap on it does something. */
    val spokenProgressToggle: String
        get() = when (style.progressDisplay) {
            ReaderStyle.ProgressDisplay.BOOK -> ReadingProgress.percentText(bookProgress)
            ReaderStyle.ProgressDisplay.BOOK_PAGE -> currentBookPage?.spokenText ?: ReadingProgress.percentText(bookProgress)
            ReaderStyle.ProgressDisplay.CHAPTER_PAGE -> if (pageCount > 0) "Page ${pageIndex + 1} of $pageCount" else ""
        }

    /**
     * What a tap on the readout switches to, or null where it would change
     * nothing on screen.
     *
     * Swift's readout always flipped the setting, so where no book page
     * exists — a comic, an unnumbered cover, a book whose pages are still
     * being worked out — a tap showed the same percentage, TalkBack said
     * "Shows book page", and the next book opened in the other mode (finding 5
     * of the PR #28 review). Page in chapter still goes to the percentage,
     * which always reads differently.
     */
    val progressToggle: ReaderStyle.ProgressDisplay?
        get() = when (val display = style.progressDisplay) {
            ReaderStyle.ProgressDisplay.BOOK, ReaderStyle.ProgressDisplay.BOOK_PAGE -> if (currentBookPage != null) display.toggled else null
            ReaderStyle.ProgressDisplay.CHAPTER_PAGE -> if (pageCount > 0) display.toggled else null
        }

    /**
     * Where the reader is, said the way the footer shows it.
     *
     * In Book page mode the book's page leads, and the chapter's own page
     * follows it. Swift said only the book page there, which stays the same
     * across every screen on which no new page starts, so TalkBack announced
     * one phrase turn after turn and a turn sounded as if it had failed
     * (finding 4). The chapter's page changes on every turn, so each
     * announcement differs.
     */
    val spokenPagePosition: String
        get() {
            val title = chapterTitle
            val chapterPlace = if (pageCount > 0) {
                val place = if (facingPage == null) {
                    "page ${pageIndex + 1} of $pageCount"
                } else {
                    "pages ${pageIndex + 1} and ${pageIndex + 2} of $pageCount"
                }
                if (title.isEmpty()) place else "$place in $title"
            } else {
                null
            }
            if (style.progressDisplay == ReaderStyle.ProgressDisplay.BOOK_PAGE) {
                currentBookPage?.let { page ->
                    val bookPlace = spokenBookPage(page)
                    return when {
                        chapterPlace != null -> "$bookPlace, $chapterPlace"
                        title.isEmpty() -> bookPlace
                        else -> "$bookPlace in $title"
                    }
                }
            }
            return chapterPlace?.replaceFirstChar { it.uppercaseChar() } ?: title
        }

    /** The book's page, said beside the chapter's: "Book page 50 of 300", "Book page iv", or a titled page by its name. */
    private fun spokenBookPage(page: BookPages.Display): String = when {
        page.total != null -> "Book page ${page.label} of ${page.total}"
        page.isNumber -> "Book page ${page.label}"
        else -> page.label
    }

    // Book pages

    /**
     * The book's real print pages, or text-calibrated simulated ones, for the
     * open book: null until built, and for a book with neither (an image-only
     * comic). Built off the main thread each time a book opens.
     */
    var bookPages: BookPages? by mutableStateOf(null)
        private set
    private var bookPagesTask: Job? = null

    /**
     * The page a Go to page asked for, held for the screen it landed on.
     *
     * The footer labels a screen by the first page that starts on it, and a
     * jump lands on the screen holding the page's start: where a screen holds
     * more than one book page, both of those starts are on it, and Swift's
     * footer read N−1 after Go to page N, so page N was never shown (finding 1).
     * Shown until the next turn ([pageIndex]'s setter lets it go), and only
     * on the screen it landed on: the key carries the chapter and the layout
     * revision, so a chapter turn or a reflow lets it go too.
     */
    private var pageJumpLanding: PageJumpLanding? by mutableStateOf(null)

    private data class PageJumpLanding(val key: PageKey, val display: BookPages.Display)

    /**
     * The single real or simulated book page on screen, or null on unnumbered
     * sections (cover, unpaginated back matter) or before pages finish
     * building. A spread is one screen, from its left page's start to what
     * its right page paints.
     */
    val currentBookPage: BookPages.Display?
        get() {
            val pages = bookPages ?: return null
            val layout = layout ?: return null
            val page = currentPage ?: return null
            val last = facingPage ?: page
            pageJumpLanding?.let { if (it.key == pageKey) return it.display }
            val painted = layout.paintedCharacterRange(last)
            val range = if (painted.length > 0) painted else last.characterRange
            val screenStart = page.characterRange.location
            return pages.display(
                spineIndex = chapterIndex,
                screenStart = screenStart,
                screenEnd = maxOf(screenStart, range.end),
                chapterLength = layout.text.length,
                fragmentOffset = { layout.fragmentRange(it)?.location },
            )
        }

    /**
     * Builds the book's pages off the main thread, for the open that asked:
     * superseded by the next open, and stopped between spine items when it is
     * (Swift's detached build ran on after its book had closed — finding 12).
     */
    private fun buildBookPages(epubPackage: EpubPackage, generation: Int) {
        bookPagesTask?.cancel()
        bookPages = null
        bookPagesTask = services.scope.launch {
            val built = try {
                withContext(services.io) { BookPages.build(epubPackage) { !isActive } }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                IssaLog.failure("build book pages", e, mapOf("book" to book.title))
                null
            }
            if (generation != openGeneration || this@ReaderModel.epubPackage !== epubPackage) return@launch
            bookPages = built
        }
    }

    /** What a Go to page came to. */
    enum class PageJump {
        LANDED,

        /** The book has no page by that name. */
        NO_SUCH_PAGE,

        /**
         * The page exists and its chapter would not open. Swift answered
         * `false` here, and Contents said the page did not exist (finding 7).
         */
        CHAPTER_UNREADABLE,
    }

    /**
     * Jumps to a real print page (`"50"`, `"iv"`) or a simulated one (`"50"`),
     * landing on the screen that holds the page's start, and saves it as a
     * place the reader chose.
     *
     * A real page whose anchor the laid-out chapter has no place for — the
     * page break that ends a chapter file, an id on a `<br>` — lands inside
     * that page ([BookPages.landingOffset]), never at the top of the chapter,
     * where Swift landed it, saved it and called it a success (finding 2).
     * Within the chapter on screen nothing is opened again.
     */
    suspend fun go(toPage: String): PageJump {
        val pages = bookPages ?: return PageJump.NO_SUCH_PAGE
        val epubPackage = epubPackage ?: return PageJump.NO_SUCH_PAGE
        val jump = pages.jump(toPage) ?: return PageJump.NO_SUCH_PAGE
        val target = jump.target
        val spineIndex = when (target) {
            is BookPages.Target.Fragment -> target.spineIndex
            is BookPages.Target.Progression -> target.spineIndex
        }
        if (spineIndex !in epubPackage.spine.indices) return PageJump.NO_SUCH_PAGE
        if (spineIndex != chapterIndex || layout == null) {
            if (!loadChapter(spineIndex, PageMove.PAGE_NUMBER)) return PageJump.CHAPTER_UNREADABLE
        }
        val layout = layout ?: return PageJump.CHAPTER_UNREADABLE
        val length = layout.text.length
        val offset = when (target) {
            is BookPages.Target.Fragment -> pages.landingOffset(target, length) { layout.fragmentRange(it)?.location }
            is BookPages.Target.Progression -> LocatorAnchoring.offset(target.progression, length)
        } ?: 0
        positionOrigin = PositionOrigin.CHOSEN
        land(layout.pageContainingOffset(offset)?.index ?: 0, PageMove.PAGE_NUMBER, offset)
        pageJumpLanding = PageJumpLanding(pageKey, jump.display)
        scheduleSave()
        return PageJump.LANDED
    }

    /**
     * The chapter's pages as they are cut now. A reflow cuts new ones inside
     * the layout it has, and can keep the page number, and then nothing Compose
     * watches has changed: the page was drawn again, and TalkBack went on
     * reading the words of the pages before. Reading the revision is what has
     * everything that asks for a page ask again.
     */
    private val pages: List<RenderedPage>
        get() {
            layoutRevision
            return layout?.pages.orEmpty()
        }

    val pageCount: Int get() = pages.size

    /** The page on screen; in a chapter that scrolls, the whole lines in view, which are no page of its own. */
    val currentPage: RenderedPage?
        get() = if (scrolls) layout?.let { scroll.page } else pages.getOrNull(pageIndex)

    /** The character a save names the reader's place by: the page's first, or the one a chapter that scrolls is held by. */
    internal val placeOffset: Int? get() = currentPage?.let { if (scrolls) scroll.anchor else it.characterRange.location }

    /**
     * The stretch of text that is all one place: a page's. A chapter that
     * scrolls has none: half a screen up is a different place, however much of
     * what was there is still in view.
     */
    private val placeRange: TextRange? get() = currentPage?.let { if (scrolls) TextRange(scroll.anchor, 0) else it.characterRange }

    /**
     * The right page of a spread, when there is one: null with one page
     * shown, and on a chapter's last page when it falls on the left.
     */
    val facingPage: RenderedPage? get() = if (pagesShown > 1) pages.getOrNull(pageIndex + 1) else null

    /** Every page on screen, left to right. */
    val shownPages: List<RenderedPage> get() = listOfNotNull(currentPage, facingPage)

    /**
     * The paragraph the voice is in, and where its sentence sits in it: what
     * a foldable propped open like a laptop shows above the fold, large
     * enough to follow from across a desk (1.12.1). Null when no sentence is
     * lit, or the lit one is not in the chapter on screen.
     */
    val narratedPassage: NarratedPassage?
        get() {
            val layout = layout ?: return null
            val fragment = narratedFragment ?: return null
            val document = narratedDocument
            if (document != null && document != currentSpineHref) return null
            val range = layout.fragmentRange(fragment) ?: return null
            return NarratedPassage.of(layout.text, range)
        }

    /** Whether a page of the chapter on screen is one the reader can see. */
    fun isShown(page: Int): Boolean = page >= pageIndex && page < pageIndex + maxOf(pagesShown, 1)

    /** The page a point was made on: the right page of a spread when [facing]. */
    internal fun page(facing: Boolean): RenderedPage? = if (scrolls) scrollWindow else if (facing) facingPage else currentPage

    /** What `open` reads the book from: the server's edition, or the reader's own copy. */
    /**
     * The edition this open chose, which is the job a cancel has to stop. Held,
     * not asked again: the answer goes by what is on the device, which can
     * change while the download runs.
     */
    private var openingFormat: BookContentService.Format? = null

    private sealed interface Opening {
        data class Server(val session: Session, val format: BookContentService.Format) : Opening
        data class Local(val files: LocalBookFiles) : Opening
    }

    suspend fun open(pageSize: PageSize) {
        // The open resolves the place afresh itself, so a check or an offer
        // about the place before it no longer applies.
        withdrawLatestPlaceCheck(releasingHold = true)
        // And a linked place looked at in the book as it was is not one in the
        // book being opened, which opens at the reader's own.
        links.pageMoved()
        endVisit()
        this.pageSize = pageSize
        openGeneration += 1
        bookPagesTask?.cancel()
        bookPagesTask = null
        bookPages = null
        pageJumpLanding = null
        dropNeighbours()
        val generation = openGeneration
        val opening: Opening = when (val source = source) {
            is Source.Server -> {
                val content = BookContentService(source.session.client, booksDirectory)
                val preferred = downloadHost?.readingFormat(book) ?: content.preferredReadingFormat(book) ?: run {
                    listensWhenOpened = false
                    phase = Phase.Failed("This book has no readable edition on the server.")
                    return
                }
                openingFormat = preferred
                Opening.Server(source.session, preferred)
            }
            is Source.Local -> {
                if (!source.files.epub.exists()) {
                    IssaLog.warning("local book file missing", mapOf("book" to book.uuid))
                    listensWhenOpened = false
                    phase = Phase.Failed(LOCAL_FILE_MISSING)
                    return
                }
                Opening.Local(source.files)
            }
        }
        try {
            val file = resolveFile(opening)
            checkStillOpening(generation)
            val epubPackage = withContext(services.io) { EpubPackage.open(file) }
            checkStillOpening(generation)
            this.epubPackage = epubPackage
            buildBookPages(epubPackage, generation)
            fileUrl = file
            openedFormat = openedEdition(file, opening)
            watchReadAlongOffer()
            // A book the server calls ALIGNED can still carry no overlays, and
            // a book from the reader's files narrates only when its import
            // found every file of its audio playable here (`hasReadalong`).
            val timeline = SmilParser.timeline(epubPackage, ChunkDurations.loadFromDirectory(narrationDirectory))
            val narrates = !isLocal || book.hasReadalong
            this.timeline = if (timeline.isEmpty || !narrates) null else timeline

            // Before the first parse, so a book set in its own face is set in
            // it from the first page.
            styleSheets = styleSheets(epubPackage)
            resolvePublisherFont(epubPackage)
            // And the reparse that resolving it asked for, revoked: the parse
            // below is made under the style as it now stands. Left alone it
            // laid out the front of the book under the spinner, and backing out
            // in that window saved the cover as a place the reader had chosen.
            styleTask?.cancel()
            styleTask = null
            pendingReparse = false

            // Resume where the server says we were, before the first render,
            // with a local fallback, reconciled by timestamp. Unless this open
            // is a change of edition, which lands where the reader was looking
            // when they asked for it: see `switchLanding`.
            val stored = switchLanding ?: resolveStoredPosition()
            checkStillOpening(generation)
            restoredSentenceId = stored?.locator?.sentenceId
            val storedAnchor = if (timeline.isEmpty) null else loadAudioAnchor?.invoke()
            checkStillOpening(generation)
            quitAnchor = storedAnchor
            val anchor = if (stored?.locator?.isAudioScaled == true) storedAnchor else null
            val landing = resolveLanding(stored?.locator, stored?.writtenAt, anchor, epubPackage, timeline)
            val resumed = landing.index
            val restoring = landing.restoring
            if (stored != null) {
                if (stored.locator.isAudioScaled && anchor != null) {
                    if (!anchorOutranks(anchor, stored.writtenAt)) {
                        // Read on since the voice stopped, on this device or
                        // another: the anchor is where the reader was, not is.
                        IssaLog.info(
                            "audio anchor older than stored position",
                            mapOf("book" to book.title, "anchorHref" to anchor.audioHref),
                        )
                    } else if (landing.how != Landing.How.AUDIO_ANCHOR) {
                        IssaLog.warning(
                            "audio anchor names no file in the overlay",
                            mapOf(
                                "book" to book.title, "anchorHref" to anchor.audioHref,
                                "narratedFiles" to timeline.entries.map { it.audioHref }.toSet().size.toString(),
                            ),
                        )
                    }
                }
                when (landing.how) {
                    Landing.How.STORED_HREF -> Unit
                    Landing.How.AUDIO_ANCHOR -> IssaLog.info(
                        "stored position resolved by audio anchor",
                        mapOf(
                            "book" to book.title, "fragment" to (landing.restoring?.sentenceId ?: "none"),
                            "chapter" to (landing.index ?: -1).toString(),
                        ),
                    )
                    Landing.How.OLDER_AUDIO_ANCHOR -> IssaLog.info(
                        "stored position resolved by older audio anchor",
                        mapOf(
                            "book" to book.title, "fragment" to (landing.restoring?.sentenceId ?: "none"),
                            "chapter" to (landing.index ?: -1).toString(),
                        ),
                    )
                    Landing.How.PROGRESSION -> IssaLog.info(
                        "stored position resolved by progression",
                        mapOf(
                            "book" to book.title, "href" to stored.locator.href,
                            "progress" to format4(stored.locator.totalProgression ?: -1.0),
                            "chapter" to (landing.index ?: -1).toString(),
                        ),
                    )
                    // Nothing left to resolve from: the reader is about to land
                    // at the front of the book.
                    Landing.How.NONE -> IssaLog.warning(
                        "stored position matched no chapter",
                        mapOf(
                            "book" to book.title, "href" to stored.locator.href,
                            "spineItems" to epubPackage.spine.size.toString(),
                        ),
                    )
                }
            }
            chapterIndex = resumed ?: firstReadableChapter(epubPackage, style)

            // A chapter that failed to parse already set `Failed`.
            var loaded = loadChapter(chapterIndex, PageMove.OPENED, restoring)

            // A resolved landing chapter can still be unreadable; opening the
            // book at the front beats refusing to open it at all.
            var keptPlace = false
            if (!loaded && resumed != null) {
                val fallback = firstReadableChapter(epubPackage, style)
                if (fallback != chapterIndex) {
                    IssaLog.warning(
                        "resume landing chapter unreadable, opening at start",
                        mapOf("book" to book.title, "landing" to chapterIndex.toString()),
                    )
                    chapterIndex = fallback
                    loaded = loadChapter(chapterIndex, PageMove.OPENED)
                    // The landing chapter's failure set `Failed`, and the book
                    // has now opened after all: still opening, not failed.
                    if (loaded) phase = Phase.Loading("Opening…")
                    keptPlace = loaded
                }
            }

            if (!loaded) {
                // Listen was for this attempt, as below: a Try Again that
                // opens the book does not start talking unasked.
                listensWhenOpened = false
                // The other way out of `loadChapter` is its bounds guard, which
                // sets nothing, and left the spinner up for ever.
                if (phase is Phase.Failed) return
                IssaLog.warning(
                    "book has no loadable chapter",
                    mapOf(
                        "book" to book.title, "chapter" to chapterIndex.toString(),
                        "spineItems" to epubPackage.spine.size.toString(),
                    ),
                )
                phase = Phase.Failed("This book's file doesn't contain any readable chapters.")
                return
            }
            checkStillOpening(generation)
            if (this.timeline == null && !timeline.isEmpty) {
                // A local book whose import found narration this device cannot
                // play, and added it as text.
                IssaLog.info("narration unavailable", mapOf("book" to book.title, "reason" to "notPlayableHere"))
            } else {
                prepareNarration(epubPackage, generation)
            }
            // The place the reader came back to is the one the server holds; a
            // book with nothing stored has none, and is saved where it opens.
            // Judged by what was stored, not by where the page landed: a
            // chapter that would not open put the reader at the front, and
            // closing the book there must not write the front over the place
            // they were really at. A deliberate turn still saves.
            // And when the server could not be asked, the front of the book is
            // where this open landed for want of an answer, not a place the
            // reader chose: saved on closing, it replaced the real one on every
            // device (IR-11).
            settledPlace = if (stored == null && storedPlaceIsKnown) {
                null
            } else {
                placeOffset?.let { SettledPlace(chapterIndex, it, null, null) }
            }
            // The newest place this reader knows of is the one it opened on,
            // unless that was written without knowing the server's.
            stored?.takeIf { it.unchecked != true }?.let { adoptPlaceStamp(it.timestamp) }
            phase = Phase.Ready
            if (isReaderVisible) noteOpened()
            // Said once the book is open, so the banner has a page to sit on.
            if (keptPlace) chapterNotice = ChapterNotice(PLACE_KEPT)
            IssaLog.info(
                "book opened",
                mapOf(
                    "book" to book.title,
                    "chapter" to chapterIndex.toString(),
                    "narration" to (!timeline.isEmpty).toString(),
                    "resumed" to (stored != null).toString(),
                    "storedFragment" to (restoredSentenceId ?: "none"),
                    "storedProgress" to format4(stored?.locator?.totalProgression ?: -1.0),
                    "entries" to timeline.entries.size.toString(),
                    "narratedDocuments" to timeline.entries.map { it.textHref }.toSet().size.toString(),
                    "spineItems" to epubPackage.spine.size.toString(),
                ),
            )
            // Seed the anchor from wherever this open landed, if nothing has
            // written one yet — an anchor written by playback knows more — and
            // only for a book that narrates here. Not when the stored chapter
            // would not open: the page on screen is not the place, and an
            // anchor from it would start the car at the front of the book.
            val fragment = restoredSentenceId
            if (!keptPlace && fragment != null && this.timeline != null && storedAnchor == null) {
                val entry = timeline.entryForFragment(fragment, epubPackage.spine[chapterIndex].href)
                if (entry != null) {
                    recordAudioAnchor?.invoke(
                        AudioAnchor(audioHref = entry.audioHref, offset = entry.start, writtenAt = System.currentTimeMillis() / 1000.0),
                    )
                }
            }
            // Nothing saves on open, so a reader who opened a book and put the
            // phone down left the widget showing the previous session.
            publishSnapshot(bookProgress)
            // A change of edition has arrived. Last, so that Listen starts
            // the voice on a book that is open in every other respect.
            //
            // From the page, as `playFromVisiblePage` has it: the first
            // sentence that begins on it. The play button's own start
            // (`startNarration`) takes the sentence carried over from the page
            // before when there is one, and following the voice then turns
            // back to where that sentence began, which is not the place the
            // reader asked to hear.
            //
            // Only to a reader still open. The change of edition runs on the
            // app's scope and outlives the screen: a reader who went back
            // while the read-along was opening has the library in front of
            // them, and the voice is not started there.
            switchLanding = null
            if (listensWhenOpened) {
                listensWhenOpened = false
                if (isReaderVisible) playFromVisiblePage()
            }
        } catch (e: CancellationException) {
            // The opener was replaced, not the reader's intent: the transfer is
            // still running and the next pass picks the wait back up.
            return
        } catch (e: Exception) {
            val edition = (opening as? Opening.Server)?.format?.rawValue ?: "local"
            IssaLog.failure("open book", e, mapOf("book" to book.title, "format" to edition))
            // Listen was for this attempt. A Try Again that then succeeds
            // opens the book, and does not start talking unasked.
            listensWhenOpened = false
            phase = when (opening) {
                is Opening.Server -> {
                    // "The file never arrived" is not "the server is down".
                    val onDisk = BookContentService(opening.session.client, booksDirectory).isDownloaded(book, opening.format)
                    Phase.Failed(
                        if (onDisk) {
                            "Couldn't open this book. " + AppModel.message(e)
                        } else {
                            "This book hasn't finished downloading. " + AppModel.message(e)
                        },
                    )
                }
                // No server and no download in the story: the copy is here and
                // would not open.
                is Opening.Local -> Phase.Failed("Couldn't open this book. Its file may be damaged.")
            }
        }
    }

    /** Throws when this open is no longer the one that counts. */
    private suspend fun checkStillOpening(generation: Int) {
        currentCoroutineContext().ensureActive()
        if (generation != openGeneration) throw CancellationException("superseded open")
    }

    /** Where this book's narration is extracted to: its own folder for a local book, `Audio/` for a server one. */
    private val narrationDirectory: File
        get() = (source as? Source.Local)?.files?.narration ?: AudioExtraction.defaultDirectory(book.uuid)

    /** The EPUB to open: for a server book the download — fetched first when it is not here — and for a local book its copy. */
    private suspend fun resolveFile(opening: Opening): File = when (opening) {
        is Opening.Local -> opening.files.epub
        is Opening.Server -> {
            val content = BookContentService(opening.session.client, booksDirectory)
            // Through the model where there is one, so opening a book whose
            // edition is inside its undo window takes the removal back.
            val alreadyOnDisk = downloadHost?.isDownloaded(book, opening.format) ?: content.isDownloaded(book, opening.format)
            phase = if (alreadyOnDisk) Phase.Loading("Opening…") else Phase.Downloading(0, 0)
            val host = downloadHost
            if (alreadyOnDisk) {
                content.localUrl(book, opening.format)
            } else {
                try {
                    if (host != null) {
                        host.downloadAndWait(book, opening.format) { written, total ->
                            phase = Phase.Downloading(written, total)
                        }
                    } else {
                        content.ensureDownloaded(book, opening.format)
                    }
                } catch (error: Exception) {
                    // Offline: when the small ebook is already here — from
                    // Series Ask's download of an earlier book, say — and the
                    // read-along that was wanted could not be fetched for any
                    // reason but the reader's own cancel, the ebook is opened
                    // rather than leaving the reader with nothing. A hidden
                    // copy for Ask across a series counts: opened here, it is
                    // the reader's from now on, promoted with no transfer of
                    // its own, as Swift's `adoptSeriesEbook` takes it on.
                    val wasCancelled = !currentCoroutineContext().isActive ||
                        error is CancellationException ||
                        (error as? StorytellerError.Download)?.reason == AppModel.DOWNLOAD_CANCELLED
                    val ebookOnDisk = !wasCancelled && opening.format == BookContentService.Format.READALOUD &&
                        (host?.takeEbookForReading(book) ?: content.isDownloaded(book, BookContentService.Format.EBOOK))
                    if (!ebookOnDisk) throw error
                    content.localUrl(book, BookContentService.Format.EBOOK)
                }
            }
        }
    }

    /**
     * Where the reader was, for the open to land on. A server book asks the
     * server, reconciled by timestamp against the copy held here — a newer
     * position can still be undrained in the queue — and falls back to it when
     * the fetch fails; a local book asks the device store.
     *
     * Null when there is none. [storedPlaceIsKnown] then says whether the
     * server said so, or could not be asked.
     */
    private suspend fun resolveStoredPosition(): StoredPosition? = when (val source = source) {
        is Source.Local -> loadStoredPosition?.invoke() ?: book.position
        is Source.Server -> try {
            storedPlaceIsKnown = true
            val held = ProgressService(source.session.client).held(book.uuid, openedBookFormat)
            val server = held.place
            onServerPlace?.invoke(server)
            val mine = book.settling(server).position
            val words = held.words
            // The same place counts as this device's, which says more of it: the
            // words there, and where on the page they are.
            val stands = if (mine != null && (server?.let { mine.timestamp >= it.timestamp } ?: true)) mine else server
            // Somebody was listening, and an ebook has no audio to find the second
            // in. Not for a read-along, which has, and whose words can be an older
            // place's where the server matched the audio to none.
            if (openedBookFormat == BookFormat.EBOOK && words != null && stands != null &&
                stands.locator.isAudioScaled && stands.timestamp == words.timestamp
            ) {
                words
            } else {
                stands
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            IssaLog.failure(
                "stored position fetch", e,
                mapOf("book" to book.title, "fallback" to if (book.position == null) "none" else "local"),
            )
            storedPlaceIsKnown = false
            book.position
        }
    }

    /** Starts the whole open again after a failure; an open still running stands down at its next step. */
    suspend fun retryOpen(pageSize: PageSize) {
        phase = Phase.Loading("Opening…")
        open(pageSize)
    }

    /** Stops an in-progress download and closes the book. */
    fun cancelDownload() {
        if (isLocal) return
        val format = openingFormat ?: return
        downloadHost?.downloads?.cancel(DownloadManager.Job(book.uuid, format))
        phase = Phase.Failed("Download cancelled.")
    }

    // The read-along, from the ebook

    /**
     * The edition this model has open: the ebook or the read-along of a
     * server book. Null before the book has opened, and for a book from the
     * reader's own files, which has the one file.
     *
     * Remembered because the rule that chose it is asked again on every open
     * and can answer differently once a download lands; what is on screen is
     * whatever this says.
     */
    var openedFormat: BookContentService.Format? by mutableStateOf(null)
        private set

    /** The same, as the server names one: which of the book's files a place here is in. */
    internal val openedBookFormat: BookFormat?
        get() = openedFormat?.let { opened -> BookFormat.entries.firstOrNull { it.rawValue == opened.rawValue } }

    /**
     * Whether the reader has anything to say about this book's read-along
     * while its ebook is open: a row in the menu.
     *
     * Stored, and written only when it turns, so that the reader's top bar
     * can read it. [readAlongOffer] itself changes with every chunk of a
     * download that arrives, and read by the bar it would redraw the whole of
     * it several times a second; the row and the ring read it in small
     * composables of their own.
     */
    var offersReadAlong: Boolean by mutableStateOf(false)
        private set

    /**
     * The offer as it was last looked at, to tell what a download came to
     * from one more tick of it. Null until the first look, which announces
     * nothing: a failure left over from last week is not news on opening.
     */
    private var lastReadAlongOffer: ReadAlongOffer? = null

    /** What follows the offer while the reader is on screen; every open starts another. */
    private var offerWatch: Job? = null

    /**
     * The download manager's word on the read-along's transfer, as the watch
     * last heard it. The manager's states are a flow, which a composition
     * reading [readAlongOffer] cannot hear change; this can be heard, and
     * the offer reads the manager itself for the answer.
     */
    private var readAlongTransfer: DownloadManager.State? by mutableStateOf(null)

    /**
     * Where a change of edition lands, in place of the stored position: the
     * place on screen when the reader asked for it.
     *
     * The stored position would be asked of the server, and the save made a
     * moment ago may still be in the queue — or the device offline, where the
     * answer is the copy this model was created with. The reader is looking
     * at the place; it does not need looking up. Kept until an open arrives
     * there, so a Try Again after a failure lands on it too.
     */
    private var switchLanding: StoredPosition? = null

    /**
     * Whether the open in progress was asked for by Listen, and so starts
     * narration when it arrives. On the model and not in the caller, because
     * a change of page size can replace the open that was asked with another.
     */
    private var listensWhenOpened = false

    private var stagedOffer: ReadAlongOffer? by mutableStateOf(null)

    /**
     * Stands in for the offer when set.
     *
     * A seam for the screenshots and for tests, null on every path a reader
     * can reach: a download in flight cannot be had from a book planted in a
     * test, and the ring and the row that show one still have to be drawn.
     */
    internal var stagedReadAlongOffer: ReadAlongOffer?
        get() = stagedOffer
        set(value) {
            stagedOffer = value
            lookAtReadAlongOffer()
        }

    private val readAlongJob: DownloadManager.Job
        get() = DownloadManager.Job(book.uuid, BookContentService.Format.READALOUD)

    /**
     * The edition a file `open` resolved is, which is not always the one
     * asked for: a read-along that would not arrive can fall back to an ebook
     * on the device. Null for a local book, which has the one file.
     */
    private fun openedEdition(file: File, opening: Opening): BookContentService.Format? {
        if (opening !is Opening.Server) return null
        val content = BookContentService(opening.session.client, booksDirectory)
        return BookContentService.Format.entries.firstOrNull { it.carriesText && content.localUrl(book, it) == file }
            ?: opening.format
    }

    /**
     * What this reader can offer about the book's read-along, now.
     *
     * Computed from the app's own account of the download, so it cannot go
     * stale. Reading it registers the transfer's state, the Wi-Fi rule's
     * refusals and a removal in its undo window with whoever is observing,
     * and for exactly that reason it is read by small composables and not by
     * the reader's screen; see [offersReadAlong].
     */
    val readAlongOffer: ReadAlongOffer
        get() {
            stagedReadAlongOffer?.let { return it }
            // Asked first, and of this model alone: with the read-along open,
            // nothing open yet, or a book that has no read-along, there is no
            // offer whatever the app would say, and the disk is not asked.
            val app = downloadHost
            if (openedFormat != BookContentService.Format.EBOOK || isLocal || app == null || book.readaloud == null) {
                return ReadAlongOffer.None
            }
            // Read to be heard, not for what they say: the transfer as the
            // watch last heard it, and the count the app bumps whenever a
            // file comes or goes, since the disk itself tells nobody.
            readAlongTransfer
            app.downloadsRevision
            val job = readAlongJob
            return ReadAlongOffer.resolve(
                book = book,
                isLocal = isLocal,
                opened = openedFormat,
                readaloudOnDevice = app.isDownloaded(book, BookContentService.Format.READALOUD),
                state = app.downloads?.state(job),
                refusal = app.downloadRefusals[job],
            )
        }

    /**
     * Looks at the offer as an open finds it, and follows it from there.
     *
     * What stands at an open is where the book starts from, and is said to
     * nobody: only what a download comes to afterwards is.
     */
    private fun watchReadAlongOffer() {
        lastReadAlongOffer = null
        lookAtReadAlongOffer()
        followReadAlongOffer()
    }

    /**
     * Follows the offer for as long as the reader is on screen.
     *
     * The watch is the model's and not a composable's because what it has to
     * catch happens once: a download finishing or failing while the ebook is
     * open. A composable that happened not to be composed at that moment —
     * the page while a sheet is up, the row while its menu is closed — would
     * miss it. It stops when the screen goes, so a model the app has let go
     * of is not kept by it; coming back looks afresh ([setReaderVisible]).
     */
    private fun followReadAlongOffer() {
        offerWatch?.cancel()
        offerWatch = null
        if (!isReaderVisible) return
        val job = readAlongJob
        offerWatch = services.scope.launch {
            launch {
                snapshotFlow { downloadHost?.downloads }.collectLatest { manager ->
                    manager?.states?.collect { readAlongTransfer = it[job] }
                }
            }
            snapshotFlow { readAlongOffer }.collect { offer ->
                // Nothing to compare with until an open has looked.
                if (lastReadAlongOffer != null) readAlongOfferTurned(offer)
            }
        }
    }

    private fun lookAtReadAlongOffer() = readAlongOfferTurned(readAlongOffer)

    /** Records the offer, and says over the page what a download came to. */
    private fun readAlongOfferTurned(offer: ReadAlongOffer) {
        val previous = lastReadAlongOffer
        lastReadAlongOffer = offer
        val offers = offer != ReadAlongOffer.None
        if (offersReadAlong != offers) offersReadAlong = offers
        // Said to a reader who is here to be told. One who closed the book
        // finds the read-along open the next time, or the row as it stands.
        if (previous == null || previous == offer || !isReaderVisible) return
        when (offer) {
            ReadAlongOffer.Ready -> {
                // Only for a download seen arriving. The read-along turning up
                // by any other route — a removal taken back in Downloads — is
                // not the answer to something asked for here.
                if (previous !is ReadAlongOffer.Downloading) return
                IssaLog.info("read-along ready in reader", mapOf("book" to book.uuid))
                chapterNotice = ChapterNotice(ReadAlongOffer.READY_NOTICE, action = ChapterNotice.Action.LISTEN_TO_READ_ALONG)
            }
            is ReadAlongOffer.Failed, is ReadAlongOffer.WaitingForWiFi -> announceReadAlongSetback(offer)
            ReadAlongOffer.None, is ReadAlongOffer.Available, is ReadAlongOffer.Downloading, is ReadAlongOffer.Paused -> Unit
        }
    }

    /** Says why the read-along is not arriving: the transfer's own reason, or the Wi-Fi rule's sentence. */
    private fun announceReadAlongSetback(offer: ReadAlongOffer) {
        when (offer) {
            is ReadAlongOffer.WaitingForWiFi -> chapterNotice = ChapterNotice(offer.sentence)
            is ReadAlongOffer.Failed -> {
                IssaLog.warning("read-along download failed in reader", mapOf("book" to book.uuid))
                offer.failureNotice?.let { chapterNotice = ChapterNotice(it) }
            }
            else -> Unit
        }
    }

    /**
     * Does what the read-along's row said it would when it was drawn.
     *
     * The row's own intent, not the offer's at the moment of the tap: a row
     * reading "Cancel Download" can be chosen in the instant the download
     * finishes. Each action then declines for itself, since the offer no
     * longer matches it, and a read-along that has just arrived is not thrown
     * away by a stale row.
     */
    suspend fun performReadAlong(intent: ReadAlongOffer.Intent) {
        when (intent) {
            ReadAlongOffer.Intent.DOWNLOAD -> downloadReadAlong()
            ReadAlongOffer.Intent.CANCEL -> cancelReadAlongDownload()
            ReadAlongOffer.Intent.SWITCH_TO_READ_ALONG -> switchToReadAlong()
        }
    }

    /**
     * [performReadAlong], begun on the reader's own scope: the menu a row was
     * chosen in closes, and a notice goes as its button is pressed, and
     * neither may take a change of edition down with it halfway.
     */
    fun performReadAlongSoon(intent: ReadAlongOffer.Intent) {
        services.scope.launch { performReadAlong(intent) }
    }

    /**
     * Asks for the read-along, through the app's one download engine, so the
     * Wi-Fi rule, the free-space check and the Downloads screen all apply.
     *
     * The transfer is the app's from here: it carries on if this book is
     * closed, and nothing in the reader cancels it but its own row.
     */
    suspend fun downloadReadAlong() {
        val app = downloadHost ?: return
        val before = readAlongOffer
        if (before.intent != ReadAlongOffer.Intent.DOWNLOAD) return
        IssaLog.info("read-along asked for in reader", mapOf("book" to book.uuid))
        app.download(book, BookContentService.Format.READALOUD)
        val after = readAlongOffer
        if (after == before) {
            // Refused or failed in exactly the words it was before, the ask
            // changed nothing the watch can see, and a tap that is heard has
            // to say so: the same thing again, over the page.
            lastReadAlongOffer = after
            announceReadAlongSetback(after)
        } else {
            // Looked at now, not left for the watch a turn later: what the
            // download comes to is told from what it was when it was asked for.
            readAlongOfferTurned(after)
        }
    }

    /** Stops the read-along's download and discards what had arrived. */
    fun cancelReadAlongDownload() {
        val app = downloadHost ?: return
        if (readAlongOffer.intent != ReadAlongOffer.Intent.CANCEL) return
        IssaLog.info("read-along download cancelled in reader", mapOf("book" to book.uuid))
        app.cancelDownload(readAlongJob)
        lookAtReadAlongOffer()
    }

    /**
     * Reopens this place in the read-along, once it is on the device, and
     * starts its narration from the page: what Listen does, and the menu's
     * "Switch to Read-Along".
     *
     * The open is `open` itself, which asks the edition rule again and is now
     * answered with the read-along; nothing here chooses a file. The place is
     * saved first, for every other device, and handed to the open directly,
     * for this one ([switchLanding]).
     *
     * Narration starts from the page on screen, by the reader's own
     * [playFromVisiblePage]. A read-along that turns out to have no narration
     * to play is still the edition left open.
     */
    suspend fun switchToReadAlong() {
        if (readAlongOffer.intent != ReadAlongOffer.Intent.SWITCH_TO_READ_ALONG || phase != Phase.Ready ||
            pageSize.isEmpty || placeToSave() == null
        ) {
            return
        }
        IssaLog.info("switching to read-along", mapOf("book" to book.uuid))
        saveProgress()
        // Asked again after the save, which waits on the queue: the reader
        // can have turned a page meanwhile, and a second press of Listen can
        // have got here first.
        if (phase != Phase.Ready) return
        // The reader's place, which during a visit is not the page on screen.
        val place = placeToSave()?.locator ?: return
        switchLanding = StoredPosition(locator = place, timestamp = ProgressService.now())
        listensWhenOpened = true
        // The ebook's chapter is let go of before the read-along's package
        // replaces its own: a save or a reflow arriving between the two would
        // pair one edition's spine with the other's laid-out text.
        saveTask?.cancel()
        saveTask = null
        firstUnsavedChangeAt = null
        clearSelection()
        dropNeighbours()
        layout = null
        phase = Phase.Loading("Opening…")
        open(pageSize)
    }

    // The read-along's tip

    /**
     * Whether the tip about the read-along is up, hanging from the menu
     * button.
     *
     * The Swift reader keeps this, and the taps counted towards it, in its
     * view. Here the page that is tapped and the bar the tip hangs from are
     * separate composables with only the model between them, so the model
     * holds both; and what three taps decide can then be tested without a
     * screen.
     */
    var showsReadAlongTip: Boolean by mutableStateOf(false)
        private set

    /** Counts taps in the middle of the page towards the tip. Fed from the page's one tap handler. */
    private val tapDetector = FrustratedTapDetector()

    /**
     * Where the tip's quiet hour is kept: the app's preferences, handed over
     * by the screen. Kept between launches, and for every book: a reader who
     * closed the tip in one book has been told.
     */
    var readAlongTipStore: KeyValueStore? = null

    /** The quiet hour's clock, in seconds since 1970. A test seam. */
    internal var readAlongTipClock: () -> Double = { System.currentTimeMillis() / 1000.0 }

    /** When the tip was last dismissed, where there is nowhere to keep it. */
    private var readAlongTipDismissedHere = 0.0

    /** When the tip was last dismissed, in seconds since 1970; zero for never. */
    internal var readAlongTipDismissedAt: Double
        get() = readAlongTipStore?.let { it.getString(ReadAlongTipPolicy.DISMISSED_AT_KEY)?.toDoubleOrNull() ?: 0.0 }
            ?: readAlongTipDismissedHere
        private set(value) {
            readAlongTipDismissedHere = value
            readAlongTipStore?.putString(ReadAlongTipPolicy.DISMISSED_AT_KEY, value.toString())
        }

    /**
     * Takes a tap in the middle of the page, and says whether it was the one
     * that brings up the read-along tip instead of toggling the bars.
     *
     * Nothing is counted in a book with no offer, which is nearly every book:
     * the tap is the plain toggle it always was.
     *
     * @param x where the tap landed on the page, in dp.
     * @param uptime when, in seconds on a clock that only runs forward.
     */
    fun middleTapAsksForReadAlong(x: Double, y: Double, uptime: Double = System.nanoTime() / 1e9): Boolean {
        if (!offersReadAlong || showsReadAlongTip) return false
        if (!tapDetector.tap(x, y, uptime, ReaderTapZone.MIDDLE)) return false
        return ReadAlongTipPolicy.mayShow(readAlongOffer, style.tapToPlay, readAlongTipDismissedAt, readAlongTipClock())
    }

    /** Brings the tip up, and the bar it points at with it. */
    fun presentReadAlongTip() {
        showChrome()
        showsReadAlongTip = true
    }

    /**
     * Takes the tip down. However it went — its close button, a tap outside
     * it, its Download, or the offer changing under it — its quiet hour
     * starts from then.
     */
    fun dismissReadAlongTip() {
        if (!showsReadAlongTip) return
        showsReadAlongTip = false
        readAlongTipDismissedAt = readAlongTipClock()
    }

    /** The tip's own Download: the tip goes, and the read-along is asked for. */
    fun downloadFromReadAlongTip() {
        dismissReadAlongTip()
        performReadAlongSoon(ReadAlongOffer.Intent.DOWNLOAD)
    }

    /**
     * Extracts the embedded narration and hooks the audio clock to the page.
     * Only for a non-empty timeline, so a book the server reports as aligned
     * but which carries no overlays reads as a plain ebook.
     */
    private suspend fun prepareNarration(epubPackage: EpubPackage, generation: Int) {
        val timeline = timeline
        if (timeline == null || timeline.isEmpty) {
            IssaLog.info("narration unavailable", mapOf("book" to book.title, "reason" to "emptyTimeline"))
            return
        }
        whilePreparingNarration?.let { hook ->
            whilePreparingNarration = null
            hook()
        }
        checkStillOpening(generation)
        // Off the main thread: this inflates every audio track in the book.
        // Held rather than awaited anonymously, so cancelling the handle is
        // what stops it; it reads its own cancellation between chunks.
        val bookId = book.uuid
        val directory = (source as? Source.Local)?.files?.narration
        val extraction: Deferred<Map<String, File>?> = services.scope.async(services.io) {
            val context = currentCoroutineContext()
            try {
                extractNarration(epubPackage, timeline, bookId, directory) { !context.isActive }
            } catch (_: Exception) {
                null
            }
        }
        narrationExtraction.hold(extraction)
        val files = try {
            extraction.await()
        } catch (_: CancellationException) {
            // This open's own cancellation goes on up, and leaves the slot
            // held: the extraction runs on regardless, and the slot is how a
            // removal revokes it before deleting what it writes. Only the
            // extraction's own cancellation, a revoke, reads as no narration.
            currentCoroutineContext().ensureActive()
            null
        }
        narrationExtraction.release(extraction)
        checkStillOpening(generation)
        if (files.isNullOrEmpty()) {
            // A book whose play button never appears, with no reason given, is
            // indistinguishable from one that was never aligned.
            IssaLog.warning(
                "narration unavailable",
                mapOf("book" to book.title, "reason" to "audioExtractionFailed", "entries" to timeline.entries.size.toString()),
            )
            return
        }
        val resolved = if (timeline.filesNeedingLength.isEmpty()) {
            timeline
        } else {
            measuredTimeline(timeline, epubPackage, files, generation)
        }
        attachNarration(resolved, files)
    }

    /**
     * The timeline again, with the real length of every file whose last clip
     * states no end. Each file is measured once, off the main thread, and the
     * answers kept beside the narration.
     */
    private suspend fun measuredTimeline(
        timeline: SmilTimeline,
        epubPackage: EpubPackage,
        files: Map<String, File>,
        generation: Int,
    ): SmilTimeline {
        val directory = narrationDirectory
        val cached = ChunkDurations.loadFromDirectory(directory)
        val wanted = files.filterKeys { it in timeline.filesNeedingLength }
        val measured = ChunkDurations.measure(wanted, cached, services.measurer, services.io)
        checkStillOpening(generation)
        if (measured.size > cached.size) {
            try {
                ChunkDurations.saveToDirectory(measured, directory)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                IssaLog.failure("save narration lengths", e, mapOf("book" to book.title))
            }
        }
        val resolved = withContext(services.io) { SmilParser.timeline(epubPackage, measured) }
        checkStillOpening(generation)
        IssaLog.info(
            "narration lengths measured",
            mapOf(
                "book" to book.title, "files" to wanted.size.toString(),
                "before" to format3(timeline.totalDuration), "after" to format3(resolved.totalDuration),
            ),
        )
        return resolved
    }

    /**
     * Revokes an extraction that is still writing this book's narration.
     * Called by whatever is about to delete those files; safe when nothing is
     * extracting, which is almost always.
     */
    fun cancelNarrationExtraction() {
        narrationExtraction.cancel()
    }

    /**
     * Builds the narration engine over an already-extracted set of audio files
     * and wires it to the page: the seam a test hands the fixture's files to,
     * getting exactly the coordinator production builds.
     */
    fun attachNarration(timeline: SmilTimeline, audioFiles: Map<String, File>) {
        this.timeline = timeline
        // Whatever this replaces is silenced and cut loose first: two opens
        // racing left two coordinators alive for one book. Released too, which
        // the Swift client leaves to ARC: an ExoPlayer holds threads.
        readalong?.let { previous ->
            previous.player.pause()
            previous.player.removeRateObservers()
            previous.onFragmentChange = null
            previous.onChapterChange = null
            previous.onSeek = null
            previous.player.release()
        }
        val coordinator = ReadalongCoordinator(timeline, audioFiles, AudioPlayer(services.makeMediaBackend()), services.scope)
        pendingNarrationMemo = null
        // The saved rate, otherwise written to preferences and never applied.
        coordinator.player.rate = preferredRate.toFloat()
        // And this book's level, for the same reason.
        coordinator.player.gain = VolumeTrim.gain(preferredVolumeTrim)
        coordinator.onFragmentChange = { fragment ->
            // The document the id belongs to: the coordinator has already
            // moved `activeEntry` onto it.
            val document = coordinator.activeEntry?.textHref
            narratedFragment = fragment
            narratedDocument = document
            // It has come to where the reader is looking, and they are together
            // again: once the whole sentence is there. One cut by the edge of
            // the view would be brought down into it, from under their eyes.
            if (followSuspended && scrolls && !isVisiting && !scroll.isMoving && isVoiceInView && isShown(fragment)) followSuspended = false
            if (followSuspended) voiceWentOnAlone = true
            // Keep the narrated sentence on screen, in its own chapter only,
            // without fighting a reader who can already see it, and only while
            // the page is following at all: see `followSuspended`.
            var moved = false
            val layout = layout
            if (style.followNarration && !followSuspended && layout != null && document == currentSpineHref) {
                if (!isShown(fragment)) moved = landOnFragment(fragment, PageMove.NARRATION)
            }
            // Narration arriving somewhere is not the reader choosing to be
            // there — but only when it actually arrived somewhere; a seek is
            // relabelled by `onSeek`, fired after the move.
            if (moved) positionOrigin = PositionOrigin.DERIVED
            if (moved) voiceWasPlaced = false
            // Listening moves the position as surely as turning pages does.
            scheduleSave()
        }
        coordinator.onChapterChange = { href ->
            if (followSuspended) voiceLeftTheChapter = true
            // `onFragmentChange` fires first, so this is the sentence that
            // crossed the boundary.
            val fragment = narratedFragment
            val generation = narrationGeneration
            services.scope.launch {
                // Not for a move a stop overtook: the stop has put the book
                // back, and turning the page to where it was going would undo it.
                // And not while the page has let go of the voice, asked here and
                // not as the hook fires, because the reader can look away in
                // between. `followNarration` itself does not ask: Play and a cue
                // go through it too, and those are the reader's.
                if (generation == narrationGeneration && !followSuspended) followNarration(href, fragment)
            }
        }
        coordinator.onSeek = {
            positionOrigin = PositionOrigin.CHOSEN
            voiceWasPlaced = true
            voiceWasAskedFor(PositionOrigin.CHOSEN)
        }
        // Play is not a seek and names no place, and it comes from everywhere:
        // this screen, the lock screen, headphones, the car. All of it ends at
        // the player.
        var stoppedFor: AudioPlayer.StopReason? = if (coordinator.player.isPlaying) null else AudioPlayer.StopReason.REQUESTED
        coordinator.player.setRateObserver(this) { rate ->
            if (rate > 0) {
                val wasStopped = stoppedFor
                stoppedFor = null
                // A voice that starts again by itself, after a call or after a
                // question was dictated to Ask, was not asked for.
                if (wasStopped != null && wasStopped != AudioPlayer.StopReason.INTERRUPTION &&
                    wasStopped != AudioPlayer.StopReason.VOICE_INPUT
                ) {
                    voiceWasAskedFor()
                }
            } else {
                stoppedFor = coordinator.player.lastStopReason ?: AudioPlayer.StopReason.REQUESTED
            }
        }
        readalong = coordinator
        // The screen reported visibility before this coordinator existed.
        coordinator.player.setHighFrequencyUpdates(isReaderVisible)
        onNarrationReady?.invoke(coordinator)
    }

    /**
     * The reader has asked for the voice, by Play, a skip, a cue or a tapped
     * sentence: the page has nowhere else to be, and goes to it.
     *
     * Not the page of a reader who has turned following off, unless a link took
     * them away or the voice is in another chapter: those are the moves it makes
     * whatever the setting. Nor one with a note open over it, which goes when the
     * note is closed.
     *
     * Ended first and moved after, because the hook that would have moved the
     * page has already run by the time a seek says it was one.
     *
     * @param origin how the place the page goes to came about.
     */
    private fun voiceWasAskedFor(origin: PositionOrigin = PositionOrigin.DERIVED) {
        val isInAnotherChapter = readalong?.activeEntry != null && !isVoiceInChapter
        // A chapter that scrolls can be gone on from by hand with the voice
        // paused, which suspends nothing: Play is still to go to the voice.
        val goes = isVisiting || followSuspended && style.followNarration || isInAnotherChapter && (followSuspended || scrolls)
        // Play on a linked page is choosing it, and the voice begins there.
        if (isVisiting) positionOrigin = PositionOrigin.CHOSEN
        endVisit()
        followSuspended = false
        if (followSuspended) {
            // Asked for under a note: the page is the voice's to move from here,
            // whoever it was with when the note was opened.
            voiceHadThePage = true
            if (isInAnotherChapter) {
                voiceWentOnAlone = true
                voiceLeftTheChapter = true
            }
        }
        if (goes) services.scope.launch { if (!followSuspended) turnToNarration(origin) }
    }

    /**
     * The reader has closed the book. One kept open by its narration goes on
     * without them, so nothing they had wandered off to is left on its page:
     * they come back to their own place, or to the voice.
     *
     * Not for a screen that is only being built again, for a change of the
     * system's theme or type size: the reader is still looking at it.
     */
    fun readerLeft() {
        // Asked before anything is let go of, which forgets it. A page they had
        // scrolled to, or a note they had open, is no more their place than a
        // linked one is.
        val toVoice = voiceHasThePlace
        if (!toVoice && !isVisiting) {
            links.closeNote()
            followSuspended = false
            wayBack = null
            return
        }
        // Until this lands the place is still held, so a save made on the way
        // out writes the reader's own; and it lands now, before that save.
        services.scope.launch(start = CoroutineStart.UNDISPATCHED) {
            val isThere = goBackToTheirPlace(toVoice)
            links.pageMoved()
            // A chapter that would not open leaves the place where it was held.
            if (isThere) followSuspended = false
        }
    }

    /**
     * Starts narration at the sentence under a point on the page, in pixels.
     * Returns whether it found one, so a tap in the margin keeps turning the
     * page.
     *
     * @param facing the point is on the right page of a spread, in its own coordinates.
     */
    suspend fun playSentence(x: Double, y: Double, facing: Boolean = false): Boolean {
        positionOrigin = PositionOrigin.CHOSEN
        val readalong = readalong
        val layout = layout
        val page = page(facing)
        if (readalong == null || layout == null || page == null) {
            IssaLog.warning("tap to play refused", mapOf("why" to "noReadalongOrPage"))
            return false
        }
        // Ask only for ids the narration actually knows.
        val fragment = layout.fragmentId(x, y, page) { narratedEntry(it) != null }
        if (fragment == null) {
            IssaLog.warning(
                "tap to play found nothing",
                mapOf(
                    "book" to book.title, "chapter" to chapterIndex.toString(), "page" to pageIndex.toString(),
                    "x" to format1(x), "y" to format1(y),
                ),
            )
            return false
        }
        seekNarration(readalong, fragment)
        return true
    }

    /**
     * The narration of an element id in the chapter on screen — that
     * chapter's own, never another chapter's that happens to use the id.
     */
    private fun narratedEntry(fragmentId: String): SmilEntry? {
        val timeline = timeline ?: return null
        val href = currentSpineHref ?: return null
        return timeline.exactEntryForFragment(fragmentId, href)
    }

    /** Plays from an element id in the chapter on screen. */
    private suspend fun seekNarration(readalong: ReadalongCoordinator, fragmentId: String) {
        val href = currentSpineHref ?: return
        val isFirst = readalong.activeEntry == null
        readalong.seekToFragment(fragmentId, href)
        if (isFirst) forgetVoiceNotHeard()
    }

    /**
     * Play on a linked page that came to no sound: the file would not open, or
     * a call has the speaker. The voice is on that page all the same, and the
     * next Play would go there, so it is put back to being nowhere.
     *
     * Only for a voice that was nowhere before.
     */
    private fun forgetVoiceNotHeard() {
        if (!isVisiting || isPlaying) return
        val quit = quitAnchor
        clearNarration()
        quitAnchor = quit
    }

    /** Highlights the whole of the current page: the unit a screen-reader user can refer to. */
    fun annotatePage(tint: Annotation.Tint): Annotation? {
        val page = currentPage ?: return null
        selection = page.characterRange
        return try {
            annotate(Annotation.Kind.HIGHLIGHT, tint)
        } finally {
            clearSelection()
        }
    }

    /** Starts narration at the first narrated sentence on this page. */
    suspend fun playFirstSentenceOnPage() {
        val readalong = readalong ?: return
        val fragment = firstFragmentOnCurrentPage() ?: return
        seekNarration(readalong, fragment)
    }

    /** Plays the narration for whatever is selected. */
    suspend fun playSelection() {
        positionOrigin = PositionOrigin.CHOSEN
        val selection = selection ?: return
        val layout = layout ?: return
        val readalong = readalong ?: return
        if (selection.location < 0 || selection.location >= layout.text.length) return
        val fragment = layout.chapter.fragmentIdAt(selection.location) ?: return
        if (narratedEntry(fragment) == null) return
        seekNarration(readalong, fragment)
    }

    /**
     * Where narration should begin for a reader who is here. Every rung is
     * anchored to the chapter the reader is in, and the last only looks
     * forward: there is no rung that can reach the start of the book from the
     * middle of it.
     */
    internal fun narrationStart(): Pair<SmilEntry, String>? {
        val timeline = timeline ?: return null
        val epubPackage = epubPackage ?: return null
        val href = epubPackage.spine.getOrNull(chapterIndex)?.href ?: return null

        // 0. Where the voice was when the book was last put down, while that
        //    sentence is on the page on screen.
        quitSentenceOnVisiblePage?.let { return it to "quitPoint" }
        // 1. What the reader can see, or the next narrated sentence after it
        //    in this chapter.
        val layout = layout
        val page = currentPage
        if (layout != null && page != null) {
            val rest = NarrationReach.restOfChapter(page.characterRange.location, layout.text.length)
            val fragment = rest?.let { firstNarratedFragment(it, carriedOver = true) }
            val entry = fragment?.let { timeline.exactEntryForFragment(it, href) }
            if (entry != null) return entry to "page"
        }
        // 2. The sentence the stored position named, held to this chapter.
        restoredSentenceId?.let { sentence ->
            timeline.exactEntryForFragment(sentence, href)?.let { return it to "restored" }
        }
        // 3. The nearest narration at or after this chapter. Never behind.
        val entry = timeline.firstEntryInAnyOf(epubPackage.spine.drop(chapterIndex).map { it.href }) ?: return null
        return entry to if (entry.textHref == href) "chapter" else "ahead"
    }

    /**
     * What [narrationStart] found and how far it is from the reader, before
     * anyone has decided whether that is near enough.
     *
     * The decision and the logging used to be one function, which is how the
     * player sheet — asking where Play would begin, with nobody having pressed
     * it — would write Play's refusals into the diagnostics log. This is the
     * decision alone: pure, and the same one for both askers.
     *
     * @property via the rung of [narrationStart] that found it.
     * @property distance how far it is from the reader, in [bookProgress]'s
     *   coordinates; null when the sentence's chapter is not in the spine, so
     *   there is nothing to measure against.
     * @property at where the entry sits in those coordinates, for the log.
     * @property isNear whether Play may begin here. A sentence with no
     *   distance is allowed, as it always was: there is nothing to refuse it by.
     */
    data class NarrationStartCandidate(
        val entry: SmilEntry,
        val via: String,
        val distance: Double?,
        val at: Double?,
        val isNear: Boolean,
    )

    /**
     * Where narration would begin and how far that is from the reader, whether
     * or not it is near enough: [narrationStart] measured against
     * [NARRATION_PROXIMITY_LIMIT], and nothing logged. Null when there is no
     * start at all.
     */
    internal fun narrationStartCandidate(): NarrationStartCandidate? {
        val timeline = timeline ?: return null
        val epubPackage = epubPackage ?: return null
        val (entry, via) = narrationStart() ?: return null
        // The proximity check, measured in the same coordinates as
        // `bookProgress`. Refusing is right: the alternative is a position,
        // written to the server within two seconds.
        val at = spineProgress(entry, epubPackage, timeline)
        val distance = at?.let { abs(it - bookProgress) }
        return NarrationStartCandidate(entry, via, distance, at, isNear = distance?.let { it <= NARRATION_PROXIMITY_LIMIT } ?: true)
    }

    /**
     * Where narration would begin, if it is near enough to the reader to be
     * allowed to: [narrationStartCandidate] held to [NARRATION_PROXIMITY_LIMIT].
     *
     * One decision, because it is asked two ways. Pressing play asks it to
     * begin there, and the player sheet asks it before anything has played, to
     * draw the place Play would begin rather than the start of the book. They
     * must not disagree.
     *
     * Logs its refusals, so a play that does nothing says why. The sheet does
     * not ask this: it asks [narrationStartCandidate], the same decision
     * without the log, because nobody pressed Play and a refusal that never
     * happened does not belong in the diagnostics a reader exports.
     */
    internal fun narrationStartIfNear(): NarrationStartCandidate? {
        val timeline = timeline ?: return null
        if (epubPackage == null) return null
        val candidate = narrationStartCandidate()
        if (candidate == null) {
            IssaLog.warning(
                "narration has nowhere to start",
                mapOf(
                    "book" to book.title, "chapter" to chapterIndex.toString(),
                    "page" to pageIndex.toString(), "entries" to timeline.entries.size.toString(),
                ),
            )
            return null
        }
        if (!candidate.isNear) {
            IssaLog.warning(
                "narration would start too far away",
                mapOf(
                    "book" to book.title, "via" to candidate.via, "chapter" to chapterIndex.toString(),
                    "distance" to format4(candidate.distance ?: -1.0), "reader" to format4(bookProgress),
                    "candidate" to format4(candidate.at ?: -1.0),
                ),
            )
            return null
        }
        return candidate
    }

    /**
     * Where the player sheet should draw a read-along nobody has started, so
     * that it shows the place Play would begin and not the start of the book.
     *
     * Null once the narration has a sentence of its own — the coordinator's
     * numbers are the truth from then on — for a book with no narration, and
     * when there is no narration at or ahead of the reader at all. Until then
     * it is the sentence [narrationStartCandidate] picks, read through
     * [ReadalongCoordinator.readout], so that it is the position and chapter
     * span the coordinator publishes the moment Play puts the voice there.
     *
     * When that sentence is too far away for Play to begin from, it is still
     * what is drawn — on the narrated audio's clock, the only clock the sheet's
     * bar has — but `playable` is false, so the sheet can say Play will not go
     * there.
     *
     * Display only: nothing is loaded, cued, highlighted, saved or logged.
     * Computed, so it cannot go stale behind a page turn or a stop, and
     * memoised per page, because working out where narration starts walks the
     * chapter's fragments and the sheet reads this on every redraw.
     */
    val pendingNarrationStart: PendingNarrationStart?
        get() {
            val readalong = readalong ?: return null
            if (readalong.activeEntry != null) return null
            val page = pageKey
            pendingNarrationMemo?.let { (memoPage, generation, start) ->
                if (memoPage == page && generation == narrationGeneration) return start
            }
            val start = narrationStartCandidate()?.let { candidate ->
                val readout = readalong.readout(candidate.entry)
                PendingNarrationStart(readout.bookProgress, readout.chapterSpan, candidate.entry, candidate.isNear)
            }
            pendingNarrationMemo = Triple(page, narrationGeneration, start)
            return start
        }

    suspend fun startNarration() {
        val readalong = readalong ?: return
        val generation = narrationGeneration
        val (entry, via, distance) = narrationStartIfNear() ?: return
        IssaLog.info(
            "narration start",
            mapOf(
                "book" to book.title, "via" to via, "chapter" to chapterIndex.toString(),
                "page" to pageIndex.toString(), "fragment" to entry.fragmentId,
                "distance" to format4(distance ?: -1.0),
            ),
        )
        // `play(from)`, not a seek: pressing play is not naming a place, which
        // keeps the position guard armed.
        if (!readalong.play(entry)) {
            // Not a file that would not play when a stop landed while it was
            // opening: the coordinator declined to finish the move the stop
            // overtook, and the reader has just asked for that. Nothing to say,
            // and — by returning — nowhere to turn the page to.
            if (generation == narrationGeneration) {
                narrationWouldNotPlay(entry.audioHref)
                forgetVoiceNotHeard()
            }
            return
        }
        if (generation == narrationGeneration) forgetVoiceNotHeard()
        if (readalong.activeEntry == null) return
        followNarration(entry.textHref, entry.fragmentId)
    }

    /**
     * Puts the voice on the sentence at a chosen book position, without
     * playing, and turns the page to it.
     *
     * For the player sheet before narration has started, whose slider and
     * skip buttons name a place while the coordinator holds none. The
     * coordinator announces a chapter change only when it is moving *from* a
     * sentence in another document, and from nothing it announces none — so a
     * cue into another chapter would move the voice and leave the page where
     * it was. This follows explicitly, after a seek of the kind the scrubber
     * makes: the reader naming a place, which `onSeek` records.
     *
     * The chapter it loads is the reader's choice, as the seek was. `onSeek`
     * marks the position CHOSEN when the seek lands, and the follow must not
     * relabel it DERIVED straight after, as for a chapter the voice crossed
     * into: a move back past the position guard's tolerance was then refused
     * on save, and the place the reader had scrubbed away from stayed stored.
     *
     * @param progress a fraction of the whole narrated book, as
     *   [ReadalongCoordinator.seekToBookProgress] takes it.
     */
    suspend fun cueNarration(progress: Double) {
        val readalong = readalong ?: return
        readalong.seekToBookProgress(progress)
        val entry = readalong.activeEntry ?: return
        followNarration(entry.textHref, entry.fragmentId, origin = PositionOrigin.CHOSEN)
    }

    /**
     * Puts narration back to the state of a book just opened: no sentence lit,
     * none the voice is on, nothing playing.
     *
     * After listening, the last sentence stays lit and the coordinator stays on
     * it while the reader reads on, so Play resumes pages back there — and,
     * following the narration, turns the page back to it. This forgets that
     * place, so the next Play begins from the page, as it does on a book
     * nobody has played, and the sheet draws that.
     *
     * The reader's place is not part of what is forgotten, and nothing here
     * writes: not [positionOrigin], not the saved position, not the stored
     * audio anchor. [restoredSentenceId] stays too — it is the stored
     * position's sentence and only a rung [narrationStart] falls to after the
     * page has none.
     *
     * [quitAnchor] goes. It is where the voice was when the book was last put
     * down, and it outranks the page: left in place, the first Play after a
     * stop would start there again.
     *
     * Bumps the generation first, so a start still opening its audio is
     * already overtaken by the time the coordinator is emptied beneath it.
     */
    fun clearNarration() {
        narrationGeneration += 1
        // Where the voice had read on to is the reader's place, and with the
        // voice gone only the page can say so.
        if (visit == null && voiceHasThePlace) {
            services.scope.launch(start = CoroutineStart.UNDISPATCHED) { turnToNarration() }
        }
        // During a visit the voice's place may be the one that was kept. With
        // the voice gone the reader is where it left off, and not back at the
        // page they followed the link from.
        val visit = visit
        val voices = if (visit != null) voicesOwnPlace() else null
        readalong?.clearPosition()
        if (visit != null && voices != null) {
            val origin = ReaderVisit.Origin(voices.copy(voiceIsHere = false), page = null, visit.origin.boundary, voice = null, pageLabel = null)
            this.visit = visit.copy(origin = origin)
            wayBack = origin
        }
        // Nothing is left to look away from.
        followSuspended = false
        voiceHadThePage = false
        voiceWentOnAlone = false
        voiceLeftTheChapter = false
        voiceWasPlaced = false
        narratedFragment = null
        narratedDocument = null
        quitAnchor = null
    }

    /**
     * Turns the book to the page a narrated fragment is on, loading its chapter.
     *
     * @param origin DERIVED for a chapter the voice crossed into; CHOSEN when
     *   the reader named the place, as a cue does.
     * @param because RETURN_TO_VOICE when it is the reader who has come back
     *   to the voice, and not the voice that has gone on.
     */
    private suspend fun followNarration(
        href: String,
        fragment: String?,
        origin: PositionOrigin = PositionOrigin.DERIVED,
        because: PageMove = PageMove.NARRATION,
    ) {
        val epubPackage = epubPackage ?: return
        val index = epubPackage.spine.indexOfFirst { it.href == href }
        if (index < 0 || index == chapterIndex) return
        val anchor = fragment?.let {
            ReadiumLocator(href = href, type = XHTML, locations = ReadiumLocator.Locations(fragments = listOf(it)))
        }
        if (!loadChapter(index, because, anchor)) return
        // By default a chapter the voice crossed into, not one the reader
        // picked.
        positionOrigin = origin
        IssaLog.info(
            "narration crossed chapter",
            mapOf("book" to book.title, "to" to index.toString(), "fragment" to (fragment ?: "none"), "page" to pageIndex.toString()),
        )
    }

    /**
     * Turns the book to the page being spoken, wherever that has got to — but
     * only when the voice did carry on while the reader was away: a paused
     * book whose reader read on silently must not be turned back.
     *
     * Nor while [followSuspended]. Swift does not ask, because there the
     * reader's screen appears only when somebody opens the book. Here a change
     * of theme or of type size in the system's settings builds it again, and
     * that must not take the page from under a reader looking elsewhere.
     */
    suspend fun syncToNarration() {
        if (followSuspended) return
        val readalong = readalong ?: return
        val entry = readalong.activeEntry ?: return
        if (!readalong.player.isPlaying && entry == entryWhenHidden) return
        turnToNarration()
    }

    /** The sentence the voice was on when the reader screen last went away. */
    private var entryWhenHidden: SmilEntry? = null

    /**
     * Puts the page on the sentence the voice is on.
     *
     * @param origin DERIVED for catching up with it, CHOSEN after a seek,
     *   where the reader named the place: see [cueNarration].
     */
    internal suspend fun turnToNarration(origin: PositionOrigin = PositionOrigin.DERIVED) {
        val entry = readalong?.activeEntry ?: return
        followNarration(entry.textHref, entry.fragmentId, origin, because = PageMove.RETURN_TO_VOICE)
        // In the voice's own chapter only.
        if (entry.textHref != currentSpineHref) return
        if (isShown(entry.fragmentId)) return
        if (!landOnFragment(entry.fragmentId, PageMove.RETURN_TO_VOICE)) return
        // Catching up with the voice is the textbook derived move, and it has
        // to be saved.
        positionOrigin = origin
        scheduleSave()
        IssaLog.info(
            "returned to narration",
            mapOf(
                "book" to book.title, "chapter" to chapterIndex.toString(),
                "page" to pageIndex.toString(), "fragment" to entry.fragmentId,
            ),
        )
    }

    /**
     * Picks the book up at a sentence the other engine was on: the reader's
     * half of the hand-off back from the car. Derived at every step, and never
     * a seek — this place was named by an audio clock, not by a person.
     *
     * @return whether the narration reached the sentence. False when its audio
     *   file is not on disk, in which case nothing moved.
     */
    suspend fun resumeNarration(entry: SmilEntry, playing: Boolean): Boolean {
        val readalong = readalong ?: return false
        val reached = if (playing) readalong.play(entry) else readalong.prepare(entry)
        if (!reached) return false
        endVisit()
        followSuspended = false
        positionOrigin = PositionOrigin.DERIVED
        turnToNarration()
        return true
    }

    /** The sentence [quitAnchor] names, when it is on the page on screen. */
    private val quitSentenceOnVisiblePage: SmilEntry?
        get() {
            val anchor = quitAnchor ?: return null
            val timeline = timeline ?: return null
            val epubPackage = epubPackage ?: return null
            val href = currentSpineHref ?: return null
            val layout = layout ?: return null
            val page = currentPage ?: return null
            val placed = ListeningHandoff.place(anchor, epubPackage, timeline) ?: return null
            if (placed.entry.textHref != href) return null
            if (!isSentence(placed.entry.fragmentId, page, layout)) return null
            return placed.entry
        }

    /** The fragment ids carried by the chapter's text across [range], in order. */
    private fun fragmentIds(chapter: StyledChapter, range: TextRange): Sequence<String> =
        chapter.runs.asSequence()
            .filter { it.end > range.location && it.start < range.end }
            .mapNotNull { it.fragmentId }

    /**
     * The first narrated fragment inside a stretch of the chapter's text: one
     * scanner, its range named at each call site. The range is checked against
     * the text it is walked over.
     *
     * @param carriedOver whether a fragment that began before [range] counts —
     *   `false` is what a page turn wants.
     */
    private fun firstNarratedFragment(range: TextRange, carriedOver: Boolean): String? {
        val layout = layout ?: return null
        if (timeline == null) return null
        if (range.location < 0 || range.length <= 0 || range.end > layout.text.length) return null
        for (id in fragmentIds(layout.chapter, range)) {
            if (narratedEntry(id) == null) continue
            if (!carriedOver) {
                val whole = layout.fragmentRange(id) ?: continue
                if (whole.location < range.location) continue
            }
            return id
        }
        return null
    }

    /** The first media-overlay fragment appearing on the current page. */
    fun firstFragmentOnCurrentPage(): String? {
        val page = currentPage ?: return null
        return firstNarratedFragment(page.characterRange, carriedOver = true)
    }

    /**
     * The first narrated sentence that *begins* on a page — not the one
     * carried over from the page before, which would turn the page straight
     * back — falling back to the next one after the page's top within
     * [NarrationReach].
     */
    fun firstNarratedFragment(beginningOn: RenderedPage): String? {
        val layout = layout ?: return null
        if (timeline == null) return null
        layout.firstFragment(beginningOn) { narratedEntry(it) != null }?.let { return it }
        val reach = NarrationReach.range(beginningOn.characterRange.location, beginningOn.characterRange.length, layout.text.length)
            ?: return null
        return firstNarratedFragment(reach, carriedOver = false)
    }

    /** Whether the voice is speaking a sentence on a page being shown: either page of a spread. */
    internal val narrationIsOnVisiblePage: Boolean
        get() {
            val layout = layout ?: return false
            val href = currentSpineHref ?: return false
            return shownPages.any { narrationIsOn(it, layout, href) }
        }

    /** Whether the sentence the voice is on — playing or paused — is on a given page of a given chapter. */
    internal fun narrationIsOn(page: RenderedPage, layout: ChapterLayout, href: String): Boolean {
        val entry = readalong?.activeEntry ?: return false
        if (entry.textHref != href) return false
        return isSentence(entry.fragmentId, page, layout)
    }

    /**
     * The sentence a playing voice moves to after a turn, for the turns that
     * take the voice with them (a screen reader's). A paused book turns
     * silently, and so does one whose reader is at a linked place: the voice is
     * keeping theirs.
     */
    fun narrationTargetOnVisiblePage(): String? {
        if (!isPlaying || isVisiting) return null
        val page = currentPage ?: return null
        return firstNarratedFragment(page)
    }

    /** Moves the voice to a sentence chosen by [narrationTargetOnVisiblePage]. */
    suspend fun carryNarration(fragment: String) {
        val readalong = readalong ?: return
        seekNarration(readalong, fragment)
    }

    /**
     * Play/pause for a page the reader may have turned away from the voice: a
     * paused book whose voice is off-page begins at the first sentence on the
     * visible page instead.
     */
    suspend fun playFromVisiblePage() {
        val readalong = readalong ?: return
        // A first press on a book reopened where its voice stopped starts there.
        if (readalong.activeEntry == null && quitSentenceOnVisiblePage != null) {
            startNarration()
            return
        }
        val page = currentPage
        val fragment = page?.let { firstNarratedFragment(it) }
        if (readalong.player.isPlaying || narrationIsOnVisiblePage || fragment == null) {
            togglePlayback()
            return
        }
        seekNarration(readalong, fragment)
    }

    suspend fun togglePlayback() {
        val readalong = readalong ?: return
        if (readalong.player.isPlaying) {
            IssaLog.info(
                "narration paused",
                mapOf("book" to book.title, "chapter" to chapterIndex.toString(), "fragment" to (narratedFragment ?: "none")),
            )
            readalong.player.pause()
        } else if (readalong.activeEntry == null) {
            startNarration()
        } else if (!readalong.resume()) {
            // `resume` reopens a file that would not play rather than pressing
            // play over it, and says when it still will not.
            narrationWouldNotPlay(readalong.activeEntry?.audioHref)
        } else {
            // Said here as well as by the player, which cannot tell a Play
            // pressed after a call from the call having ended.
            voiceWasAskedFor()
        }
    }

    /** Says so, over the page, rather than leaving a play button that does nothing. */
    private fun narrationWouldNotPlay(audioHref: String?) {
        IssaLog.warning("narration would not play", mapOf("book" to book.title, "audio" to (audioHref ?: "none")))
        chapterNotice = ChapterNotice(NARRATION_UNPLAYABLE)
    }

    /** Notified as the reader screen appears (true) and goes away (false). Installed by `AppModel`. */
    var onVisibilityChanged: ((Boolean) -> Unit)? = null

    private var isReaderVisible = false
    private var isBeingRebuilt = false

    /**
     * The fine-grained clock is only worth running while the page is visible.
     * Leaving also notes the sentence the voice is on, for [syncToNarration].
     *
     * @param isRebuilding whether the screen leaves only to be built again, for
     *   a change of the system's theme or type size. Its reader sees no book
     *   closed, and the history is told of none.
     */
    fun setReaderVisible(visible: Boolean, isRebuilding: Boolean = false) {
        isReaderVisible = visible
        // A question nobody is looking at is withdrawn, and the hold kept: the
        // save as the screen closes writes nothing over a place that may be
        // newer, and a reader kept open asks again when it next appears.
        if (!visible) withdrawLatestPlaceCheck(releasingHold = false)
        if (!visible) dropNeighbours()
        if (!visible) entryWhenHidden = readalong?.activeEntry
        readalong?.player?.setHighFrequencyUpdates(visible)
        onVisibilityChanged?.invoke(visible)
        // A book still opening says so once it has.
        if (phase == Phase.Ready && !isRebuilding && !isBeingRebuilt) if (visible) noteOpened() else noteClosed()
        isBeingRebuilt = isRebuilding
        // After the app has been told, which is where a check is started. A
        // hold left from a check withdrawn as the reader closed, with no check
        // to answer it now (offline, say, or a hand-off under way), is lifted:
        // left on, a reader kept open for its paused narration would write
        // nothing for the rest of the session.
        // A question that is owed can be asked without the server's help.
        if (visible && owedPlace != null) checkLatestPlace()
        if (visible && holdsSavesForLatestPlace && owedPlace == null && latestPlaceJob?.isActive != true && latestPlaceOffer == null) {
            IssaLog.info("latest place hold lifted", mapOf("book" to book.title, "reason" to "noCheck"))
            releaseLatestPlaceHold()
        }
        // Whatever the read-along's offer came to while the reader was away
        // was said to nobody, and is not news to come back to.
        if (visible && lastReadAlongOffer != null) {
            lastReadAlongOffer = null
            lookAtReadAlongOffer()
        }
        followReadAlongOffer()
    }

    suspend fun resize(size: PageSize) {
        if (size == pageSize || size.isEmpty) return
        pageSize = size
        dropNeighbours()
        relayoutCurrentChapter()
    }

    /**
     * Re-parses the current chapter under the current style, holding
     * position: the narrated fragment when there is one, the character offset
     * otherwise.
     */
    private suspend fun reloadCurrentChapter() {
        // A chapter on screen is the only thing there is to reload: `open`
        // sets the package long before it knows which chapter to land on.
        if (epubPackage == null || layout == null) return
        // The first fragment that begins on the page, not the one straddling
        // the break, which walked a narrated book one page back per tap.
        // A chapter that scrolls is held by the character alone, which is where
        // its first line begins and not where its first sentence does.
        val fragment = if (scrolls) null else currentPage?.let { layout?.firstFragment(it) } ?: firstFragmentOnCurrentPage()
        val anchor = placeOffset ?: 0
        if (!loadChapter(chapterIndex, PageMove.REFLOW)) return
        val layout = layout ?: return
        if (fragment != null && landOnFragment(fragment, PageMove.REFLOW)) return
        land(pageIndexHolding(anchor, layout.pages), PageMove.REFLOW, anchor)
    }

    private fun relayoutCurrentChapter() {
        val layout = layout ?: return
        if (pageSize.isEmpty) return
        // The same words across a reflow rather than the same page number.
        //
        // The same words through a run of reflows too. Each one lands on the
        // page holding the anchor, whose start is earlier than the anchor, and
        // taking the next anchor from that start walked the reader backwards:
        // a window settling reflows several times in a second, and that was
        // enough to reach the top of the chapter. So the anchor stands until
        // the page number says the reader has moved.
        val held = reflowPlace
        val anchor = if (scrolls) {
            scroll.anchor
        } else if (held != null && held.chapter == chapterIndex && held.page == pageIndex) {
            held.offset
        } else {
            layout.pages.getOrNull(pageIndex)?.characterRange?.location ?: 0
        }
        layout.layout(pageSize.width, pageSize.height)
        layoutRevision += 1
        // Re-flowed, not re-parsed: not what a fresh layout at the new size
        // would be, so not to be kept as a neighbour.
        layoutKey = null
        land(pageIndexHolding(anchor, layout.pages), PageMove.REFLOW, anchor)
        reflowPlace = ReflowPlace(anchor, chapterIndex, pageIndex)
    }

    /**
     * Loads a chapter, leaving the model untouched if it cannot be read.
     * Nothing is assigned until the whole chapter has parsed and laid out.
     *
     * @param reason why, for the landing it makes: on the page holding
     *   [restoring], or the chapter's first.
     */
    internal suspend fun loadChapter(index: Int, reason: PageMove, restoring: ReadiumLocator? = null): Boolean {
        val epubPackage = epubPackage ?: return false
        if (index !in epubPackage.spine.indices) return false
        val key = neighbourKey
        val layout = prepareOrReport(index) ?: return false
        noteJump(reason, title(index, 0))
        commit(layout, index, key, reason, restoring)
        return true
    }

    /**
     * Stands the reader on the page a visit set out from: the very page, where
     * the chapter is still cut into the same ones, and otherwise the one now
     * holding the words it began with.
     *
     * @return false, with nothing moved, when its chapter will not open again.
     */
    internal fun putBack(origin: ReaderVisit.Origin): Boolean {
        val page = origin.page
        val here = layout
        if (here == null || chapterIndex != origin.place.chapter || page == null) {
            val key = page?.key
            if (page != null && key != null && key == neighbourKey && page.layout.pagination == page.pagination) {
                // As it was left, with nothing read or set again but its ink:
                // a change of page colour paints the chapter on screen alone,
                // and says nothing of it in the key.
                page.layout.recolour(style.theme.text, style.theme.link)
                commit(page.layout, origin.place.chapter, key, PageMove.LINK)
            } else {
                val fresh = prepareOrReport(origin.place.chapter) ?: return false
                commit(fresh, origin.place.chapter, neighbourKey, PageMove.LINK, restoring = origin.place.locator)
            }
        }
        if (page == null) return true
        val layout = layout ?: return false
        val index = if (layout === page.layout && layout.pagination == page.pagination) page.index else pageIndexHolding(page.offset, layout.pages)
        land(index, PageMove.LINK, page.offset)
        // The words it was held by, for the next time the page is set again.
        reflowPlace = ReflowPlace(page.offset, chapterIndex, pageIndex)
        return true
    }

    /** Parses and lays out one chapter, assigning nothing. */
    private fun prepareChapter(index: Int): ChapterLayout {
        val epubPackage = epubPackage ?: throw IllegalStateException("no book")
        val item = epubPackage.spine.getOrNull(index) ?: throw java.io.FileNotFoundException("no spine item $index")
        val parsed = parse(item, epubPackage, style, pageSize, styleSheets, services.scale, followsLinks)
        return layOut(parsed, style)
    }

    /**
     * Sets a note's words as the page's are. Asked for on the main thread,
     * where the style and the page's size are; what it gives back is run off it.
     */
    internal fun noteParser(book: EpubPackage): (BookNote) -> StyledChapter {
        // A picture in a note has half a page at the most, as the note has.
        val size = PageSize(pageSize.width, pageSize.height / 2)
        val style = style
        val sheets = styleSheets
        val follows = followsLinks
        val scale = services.scale
        return { note -> parser(note.href, book, style, size, sheets, scale, follows).parse(note.elements, note.document, note.href) }
    }

    /** Lays a note out at a panel's width, as one page as tall as it needs. */
    internal fun layOutNote(note: OpenNote, width: Double): ChapterLayout =
        ChapterLayout(note.chapter, style, services.fonts, services.scale, bookLocale).also { it.layout(width, UNBROKEN) }

    private fun layOut(chapter: StyledChapter, style: ReaderStyle): ChapterLayout {
        val layout = ChapterLayout(chapter, style, services.fonts, services.scale, bookLocale)
        layout.layout(pageSize.width, pageSize.height)
        return layout
    }

    /** The book's language, for hyphenation. */
    private val bookLocale: Locale?
        get() = (book.language ?: epubPackage?.metadata?.language)?.takeIf { it.isNotBlank() }?.let(Locale::forLanguageTag)

    /** [prepareChapter], saying so when the chapter will not open. */
    private fun prepareOrReport(index: Int): ChapterLayout? = try {
        prepareChapter(index)
    } catch (e: Exception) {
        reportUnloadable(index, e)
        null
    }

    /**
     * Makes a laid-out chapter the one on screen. Everything committed
     * together, once nothing can still throw, the page it lands on included:
     * the one holding [restoring], the last with [onLastPage], or the first.
     */
    private fun commit(
        layout: ChapterLayout,
        index: Int,
        key: NeighbourKey?,
        reason: PageMove,
        restoring: ReadiumLocator? = null,
        onLastPage: Boolean = false,
    ) {
        val left = this.layout?.let { LeftChapter(it, chapterIndex, layoutKey, anchoredRanges) }
        this.layout = layout
        chapterIndex = index
        layoutRevision += 1
        reflowPlace = null
        layoutKey = key
        anchorAnnotations()
        val offset = restoring?.let { exactOffset(it, layout) ?: LocatorAnchoring.characterOffset(it, layout.text, layout.fragmentRanges, layout.offsets) }
        val page = when {
            // Back onto the chapter's last spread: its last two pages, in a spread.
            onLastPage -> maxOf(layout.pages.size - maxOf(pagesShown, 1), 0)
            else -> offset?.let { layout.pageContainingOffset(it) }?.index ?: 0
        }
        land(page, reason, offset)
        keepNeighbours(left)
    }

    /** Says that a chapter would not open. */
    private fun reportUnloadable(index: Int, error: Exception) {
        IssaLog.failure("load chapter", error, mapOf("book" to book.title, "chapter" to index.toString()))
        val reason = AppModel.message(error)
        if (phase == Phase.Ready) {
            // The book is open and its chapter is still on screen, intact:
            // say so over it rather than closing the book.
            chapterNotice = ChapterNotice(unreadable(title(index, 0)) + " " + reason)
        } else {
            // Still opening: `open` decides what to do about it.
            phase = Phase.Failed("Couldn't open this chapter. $reason")
        }
    }

    // Navigation

    // Every deliberate move labels the position only once it has happened.
    suspend fun nextPage() {
        val layout = layout ?: return
        positionOrigin = PositionOrigin.CHOSEN
        val epubPackage = epubPackage
        val step = maxOf(pagesShown, 1)
        if (pageIndex + step < layout.pages.size) {
            land(pageIndex + step, PageMove.PAGE_TURN)
        } else if (epubPackage != null && chapterIndex + 1 < epubPackage.spine.size) {
            move(chapterIndex + 1, landingOnLastPage = false)
        }
        scheduleSave()
    }

    suspend fun previousPage() {
        if (layout == null) return
        positionOrigin = PositionOrigin.CHOSEN
        if (pageIndex > 0) {
            land(maxOf(pageIndex - maxOf(pagesShown, 1), 0), PageMove.PAGE_TURN)
        } else if (chapterIndex > 0) {
            move(chapterIndex - 1, landingOnLastPage = true)
        }
        scheduleSave()
    }

    /**
     * Turns to the chapter after this one, or the one before it, from
     * anywhere in this one: onto its first page, or going back its last.
     * [nextPage] is not that: it turns a page first, and leaves the chapter
     * only from its last page.
     *
     * A neighbour still being laid out is waited for, as the page turner
     * waits, rather than parsed a second time on the main thread. Chapters
     * with nothing on them, and ones that will not open, are stepped over by
     * the same walk a page turn makes.
     *
     * For a chapter that scrolls. Pages cross a chapter's edge by [nextPage]
     * and [previousPage].
     *
     * @return whether the reader is in another chapter now. False at either
     *   end of the book, where no chapter that way would open (a notice has
     *   said so), and where something else moved the reader during the wait.
     */
    suspend fun turnChapter(forward: Boolean): Boolean {
        val epubPackage = epubPackage ?: return false
        if (layout == null) return false
        val from = chapterIndex
        val target = from + if (forward) 1 else -1
        if (target !in epubPackage.spine.indices) return false
        val open = openGeneration
        neighbourSettled(forward)
        if (chapterIndex != from || openGeneration != open || layout == null) return false
        val voiceWasHere = isVoiceInChapter
        move(target, landingOnLastPage = !forward)
        if (chapterIndex == from) return false
        positionOrigin = PositionOrigin.CHOSEN
        // It takes the voice's sentence off the screen as surely as a scroll
        // does, and leaves the voice reading, and the place with it.
        seeWhetherVoiceIsInView(voiceWasHere)
        readerCameToChapter()
        scheduleSave()
        return true
    }

    /**
     * Moves to a chapter, stepping over ones with nothing on them and ones that
     * will not load, by [ChapterWalk]'s rule; a prepared neighbour is where the
     * turn lands without opening anything again.
     */
    private suspend fun move(index: Int, landingOnLastPage: Boolean) {
        val epubPackage = epubPackage ?: return
        val reason = if (landingOnLastPage) PageMove.PREVIOUS_CHAPTER else PageMove.NEXT_CHAPTER
        check(index == chapterIndex + if (landingOnLastPage) -1 else 1)
        val neighbour = usableNeighbour(forward = !landingOnLastPage)
        if (neighbour != null) {
            when (val state = neighbour.state) {
                is NeighbourState.Ready -> {
                    commit(state.prepared.layout, state.prepared.index, neighbour.key, reason, onLastPage = landingOnLastPage)
                    saySkipped(state.skipped)
                    return
                }
                is NeighbourState.Nowhere -> {
                    cannotLand(state.skipped)
                    return
                }
                NeighbourState.Pending -> Unit
            }
        }
        val key = neighbourKey
        var landing: Pair<Int, ChapterLayout>? = null
        val walk = ChapterWalk.walk(index, if (landingOnLastPage) -1 else 1, epubPackage.spine.size) { target ->
            val layout = prepareOrReport(target) ?: return@walk ChapterWalk.Attempt.UNREADABLE
            landing = target to layout
            if (ChapterWalk.isEmpty(layout.text)) ChapterWalk.Attempt.EMPTY else ChapterWalk.Attempt.CONTENT
        }
        val landed = landing
        if (landed == null || walk.chapter != landed.first) {
            cannotLand(walk.skipped)
            return
        }
        commit(landed.second, landed.first, key, reason, onLastPage = landingOnLastPage)
        saySkipped(walk.skipped)
    }

    /** What a turn across a chapter boundary says about chapters it stepped over. */
    private fun saySkipped(skipped: List<Int>) {
        val first = skipped.firstOrNull() ?: return
        val title = title(first, 0)
        chapterNotice = ChapterNotice(
            title?.let { "“$it” couldn't be opened, so it was skipped." }
                ?: "A chapter of this book couldn't be opened, so it was skipped.",
        )
    }

    /** Nowhere to land: said for the chapter that stopped the turn. */
    private fun cannotLand(skipped: List<Int>) {
        val first = skipped.firstOrNull() ?: return
        chapterNotice = ChapterNotice(unreadable(title(first, 0)))
    }

    // The chapters either side

    /** A chapter laid out ahead of a turn: where the turn would land. */
    internal data class PreparedChapter(val index: Int, val layout: ChapterLayout)

    /** What the far side of a chapter boundary holds. */
    internal sealed interface NeighbourState {
        data object Pending : NeighbourState

        /** Where a turn across the boundary lands, and the chapters it steps over. */
        data class Ready(val prepared: PreparedChapter, val skipped: List<Int>) : NeighbourState

        /** Every chapter the walk tried would not open. */
        data class Nowhere(val skipped: List<Int>) : NeighbourState
    }

    /** Everything a laid-out chapter depends on: the style's [ReaderStyle.layoutProjection], without the display-only chrome, and whether its links are marked. */
    internal data class NeighbourKey(val pageSize: PageSize, val style: ReaderStyle, val followsLinks: Boolean, val open: Int)

    internal data class Neighbour(
        /** The chapter it neighbours. Turned away from that, it is stale. */
        val origin: Int,
        val key: NeighbourKey,
        val state: NeighbourState,
        /** Its marks, resolved as [anchorAnnotations] resolves the chapter on screen. */
        val anchoredRanges: Map<String, TextRange> = emptyMap(),
    )

    /** The chapter a commit replaced, and what it was laid out under. */
    private class LeftChapter(val layout: ChapterLayout, val chapter: Int, val key: NeighbourKey?, val ranges: Map<String, TextRange>)

    internal val neighbourKey: NeighbourKey get() = NeighbourKey(pageSize, style.layoutProjection, followsLinks, openGeneration)

    /** The neighbour on one side, when it still belongs to the chapter on screen and to the way it is set. */
    private fun usableNeighbour(forward: Boolean): Neighbour? {
        val neighbour = neighbours[forward] ?: return null
        if (neighbour.origin != chapterIndex || neighbour.key != neighbourKey) return null
        return neighbour
    }

    /**
     * Gets the chapter on the far side of a boundary ready, when the reader is
     * within a page of one, so a turn past the end of a chapter slides the
     * next one in like any other page. Commits nothing: not the chapter, the
     * page, a notice or a save. Parsed off the main thread; laid out on it.
     */
    fun prefetchNeighbours() {
        if (!keepsNeighbours || !isReaderVisible || phase != Phase.Ready) return
        val epubPackage = epubPackage ?: return
        val layout = layout ?: return
        if (pageSize.isEmpty) return
        val key = neighbourKey
        val origin = chapterIndex
        for (forward in listOf(true, false)) {
            // Both, from anywhere in a chapter that scrolls: its end can be a
            // flick away from the middle, and what is after it is named there.
            val nearEdge = scrolls || if (forward) pageIndex >= layout.pages.size - 2 else pageIndex <= 1
            if (!nearEdge) {
                neighbourTasks.remove(forward)?.cancel()
                neighbours = neighbours - forward
                continue
            }
            if ((origin + if (forward) 1 else -1) !in epubPackage.spine.indices) continue
            val existing = neighbours[forward]
            if (existing != null && existing.origin == origin && existing.key == key) continue
            neighbourTasks.remove(forward)?.cancel()
            neighbours = neighbours + (forward to Neighbour(origin, key, NeighbourState.Pending))
            neighbourTasks[forward] = services.scope.launch { prepareNeighbour(forward, origin, key) }
        }
    }

    /** Waits for the neighbour on one side to finish being prepared, if it is being prepared. */
    suspend fun neighbourSettled(forward: Boolean) {
        neighbourTasks[forward]?.join()
    }

    /** Forgets every neighbour, and stops any being prepared. */
    fun dropNeighbours() {
        for (task in neighbourTasks.values) task.cancel()
        neighbourTasks.clear()
        if (neighbours.isNotEmpty()) neighbours = emptyMap()
    }

    private suspend fun neighbourIsWanted(forward: Boolean, origin: Int, key: NeighbourKey): Boolean =
        currentCoroutineContext().isActive && chapterIndex == origin && neighbourKey == key &&
            neighbours[forward]?.origin == origin && neighbours[forward]?.key == key

    private suspend fun prepareNeighbour(forward: Boolean, origin: Int, key: NeighbourKey) {
        val epubPackage = epubPackage ?: return
        val spine = epubPackage.spine
        val sheets = styleSheets
        val size = pageSize
        val style = style
        val scale = services.scale
        val follows = followsLinks
        var landing: PreparedChapter? = null
        val walk = ChapterWalk.walk(origin + if (forward) 1 else -1, if (forward) 1 else -1, spine.size) { index ->
            val parsed = withContext(services.io) {
                runCatching { parse(spine[index], epubPackage, style, size, sheets, scale, follows) }
            }
            whilePreparingNeighbour?.let { seam ->
                whilePreparingNeighbour = null
                seam()
            }
            if (!neighbourIsWanted(forward, origin, key)) return@walk ChapterWalk.Attempt.ABANDONED
            val chapter = parsed.getOrElse { error ->
                IssaLog.failure("prepare chapter", error, mapOf("book" to book.title, "chapter" to index.toString()))
                return@walk ChapterWalk.Attempt.UNREADABLE
            }
            val layout = layOut(chapter, style)
            landing = PreparedChapter(index, layout)
            if (ChapterWalk.isEmpty(layout.text)) ChapterWalk.Attempt.EMPTY else ChapterWalk.Attempt.CONTENT
        }
        if (walk.abandoned || !neighbourIsWanted(forward, origin, key)) return
        val prepared = landing
        val neighbour = if (prepared != null && walk.chapter == prepared.index) {
            Neighbour(
                origin, key, NeighbourState.Ready(prepared, walk.skipped),
                anchoredRanges(prepared.layout, spine[prepared.index].href),
            )
        } else {
            Neighbour(origin, key, NeighbourState.Nowhere(walk.skipped))
        }
        neighbours = neighbours + (forward to neighbour)
        neighbourTasks.remove(forward)
    }

    /**
     * Keeps what is still worth keeping after a commit: the chapter left
     * behind is itself the neighbour of the one arrived at, when the two are
     * next to each other and it has something on it.
     */
    private fun keepNeighbours(left: LeftChapter?) {
        if (!keepsNeighbours || !isReaderVisible) {
            dropNeighbours()
            return
        }
        val kept = mutableMapOf<Boolean, Neighbour>()
        val leftKey = left?.key
        if (left != null && leftKey != null && leftKey == neighbourKey && abs(left.chapter - chapterIndex) == 1 &&
            !ChapterWalk.isEmpty(left.layout.text)
        ) {
            val forward = left.chapter > chapterIndex
            kept[forward] = Neighbour(
                chapterIndex, leftKey,
                NeighbourState.Ready(PreparedChapter(left.chapter, left.layout), emptyList()),
                left.ranges,
            )
        }
        for ((forward, task) in neighbourTasks.toMap()) {
            if (kept[forward] != null || neighbours[forward]?.origin != chapterIndex) {
                task.cancel()
                neighbourTasks.remove(forward)
            }
        }
        for ((forward, neighbour) in neighbours) {
            if (neighbour.origin == chapterIndex && kept[forward] == null) kept[forward] = neighbour
        }
        neighbours = kept
    }

    /** Re-resolves the neighbours' marks after the book's marks changed. */
    private fun reanchorNeighbours() {
        val epubPackage = epubPackage ?: return
        neighbours = neighbours.mapValues { (_, neighbour) ->
            val state = neighbour.state as? NeighbourState.Ready ?: return@mapValues neighbour
            val href = epubPackage.spine.getOrNull(state.prepared.index)?.href ?: return@mapValues neighbour
            neighbour.copy(anchoredRanges = anchoredRanges(state.prepared.layout, href))
        }
    }

    // Pages, as the page turner draws them

    /** The page on screen, as plain values. */
    fun currentSnapshot(): PageSnapshot? {
        val layout = layout ?: return null
        val page = currentPage ?: return null
        return snapshot(layout, page)
    }

    /** The right page of a spread, drawn as the left one is. */
    fun facingSnapshot(): PageSnapshot? {
        val layout = layout ?: return null
        val page = facingPage ?: return null
        return snapshot(layout, page)
    }

    /**
     * What a turn one page that way would show: the next page of the same
     * layout, or across a boundary the prepared neighbour's first page — its
     * last, turning back — or `Pending` while it is still being got ready.
     */
    fun neighbourPreview(forward: Boolean): NeighbourPreview {
        val layout = layout ?: return NeighbourPreview.None
        val epubPackage = epubPackage ?: return NeighbourPreview.None
        val next = pageIndex + if (forward) 1 else -1
        layout.pages.getOrNull(next)?.let { return NeighbourPreview.Page(snapshot(layout, it)) }
        if ((chapterIndex + if (forward) 1 else -1) !in epubPackage.spine.indices) return NeighbourPreview.None
        val neighbour = usableNeighbour(forward) ?: return NeighbourPreview.Pending
        return when (val state = neighbour.state) {
            NeighbourState.Pending -> NeighbourPreview.Pending
            // Not the end of the book: chapters that will not open.
            is NeighbourState.Nowhere -> NeighbourPreview.Pending
            is NeighbourState.Ready -> {
                val pages = state.prepared.layout.pages
                val page = (if (forward) pages.firstOrNull() else pages.lastOrNull()) ?: return NeighbourPreview.Pending
                val href = epubPackage.spine.getOrNull(state.prepared.index)?.href ?: return NeighbourPreview.Pending
                NeighbourPreview.Page(
                    snapshot(
                        state.prepared.layout, page, activeFragment(href),
                        highlightBlocks(page, state.prepared.layout, href, neighbour.anchoredRanges), null,
                    ),
                )
            }
        }
    }

    /** Whether a turn that way would have to wait for a chapter still being laid out. */
    fun neighbourIsPending(forward: Boolean): Boolean {
        val layout = layout ?: return false
        val epubPackage = epubPackage ?: return false
        if (layout.pages.getOrNull(pageIndex + if (forward) 1 else -1) != null) return false
        if ((chapterIndex + if (forward) 1 else -1) !in epubPackage.spine.indices) return false
        val neighbour = usableNeighbour(forward) ?: return true
        return neighbour.state == NeighbourState.Pending
    }

    internal fun snapshot(layout: ChapterLayout, page: RenderedPage): PageSnapshot =
        snapshot(layout, page, activeFragmentId, highlightBlocks(page), selection)

    private fun snapshot(
        layout: ChapterLayout,
        page: RenderedPage,
        activeFragment: String?,
        annotations: List<AnnotationBlock>,
        selection: TextRange?,
    ): PageSnapshot = PageSnapshot(
        layout = layout,
        revision = layout.pagination,
        page = page,
        activeFragment = activeFragment,
        annotations = annotations,
        selection = selection,
        theme = style.theme,
        highlight = style.highlightColor,
        highlightStyle = layout.highlightStyle,
        narrationMark = narrationMark,
    )

    /**
     * Opens a chapter, at an element of it when one is named.
     *
     * @param because for a caller that is not the contents list.
     */
    suspend fun go(toChapter: Int, fragment: String? = null, because: PageMove = PageMove.CONTENTS) {
        // On failure `layout` still holds the previous chapter, and every
        // offset below would resolve against it — and be saved as chosen.
        if (!loadChapter(toChapter, because)) return
        positionOrigin = PositionOrigin.CHOSEN
        if (fragment != null) landOnFragment(fragment, because)
        scheduleSave()
    }

    /** Element ids appearing on the current page, for marking the contents list. */
    fun visibleFragments(): Set<String> {
        val layout = layout ?: return emptySet()
        return shownPages.flatMap { fragmentIds(layout.chapter, it.characterRange) }.toSet()
    }

    // Searching inside the book

    var searchHits: List<BookSearch.Hit> by mutableStateOf(emptyList())
        private set
    var isSearching: Boolean by mutableStateOf(false)
        private set
    private var searchTask: Job? = null

    /**
     * Searches the whole book, chapter by chapter, publishing as it goes.
     * Debounced, so a superseded search that has not begun reading does no
     * work; each chapter is read and parsed off the main thread.
     */
    fun search(query: String) {
        searchTask?.cancel()
        val needle = query.trim()
        val epubPackage = epubPackage
        if (needle.length < 2 || epubPackage == null) {
            searchHits = emptyList()
            isSearching = false
            return
        }
        searchHits = emptyList()
        isSearching = true
        val style = style
        searchTask = services.scope.launch {
            delay(SEARCH_DEBOUNCE_MILLIS)
            for ((index, item) in epubPackage.spine.withIndex()) {
                if (!isActive) break
                val hits = withContext(services.io) { hits(needle, epubPackage, item, index, style) }
                if (!isActive) break
                searchHits = searchHits + hits
            }
            // Only when this task is still the live one.
            if (isActive) isSearching = false
        }
    }

    fun cancelSearch() {
        searchTask?.cancel()
        searchHits = emptyList()
        isSearching = false
    }

    /** Jumps to a hit and leaves the matched text selected. */
    suspend fun go(hit: BookSearch.Hit, matching: String) {
        if (!loadChapter(hit.chapterIndex, PageMove.SEARCH)) return
        if (!landOnOffset(hit.charOffset, PageMove.SEARCH)) return
        positionOrigin = PositionOrigin.CHOSEN
        selection = TextRange(hit.charOffset, matching.length)
        // A selection the jump made, not the reader's press: an anchor left
        // from an earlier press would let a drag extend it, and would let Ask
        // take it for one the reader made (Swift's fix in PR #27).
        selectionAnchor = null
        selectionChapter = chapterIndex
        scheduleSave()
    }

    /**
     * The same jump for somewhere that is not a search hit: a chapter, an
     * offset into its rendered text, and how much of it to leave marked. The
     * one caller is Ask, citing a passage.
     */
    suspend fun go(toChapter: Int, charOffset: Int, marking: Int) {
        if (!loadChapter(toChapter, PageMove.ASK_SOURCE)) return
        if (!landOnOffset(charOffset, PageMove.ASK_SOURCE)) return
        positionOrigin = PositionOrigin.CHOSEN
        selection = TextRange(charOffset, marking)
        selectionAnchor = null
        selectionChapter = chapterIndex
        scheduleSave()
    }

    // Selection and annotations

    /** The characters the reader has selected on this page, if any. */
    var selection: TextRange? by mutableStateOf(null)
        internal set

    /** The chapter the current selection was made in: offsets are rebased per chapter. */
    private var selectionChapter: Int? = null

    private var annotationsState by mutableStateOf(emptyList<Annotation>())

    /** Annotations for this book, drawn under the text and listed on demand. */
    var annotations: List<Annotation>
        get() = annotationsState
        private set(value) {
            annotationsState = value
            anchorAnnotations()
            reanchorNeighbours()
        }

    /**
     * Where each of this chapter's annotations actually is, resolved once:
     * highlights by their own words, bookmarks by the place they mark. Ranges
     * and never rectangles, so a re-flow in place cannot leave them stale.
     */
    private var anchoredRanges: Map<String, TextRange> = emptyMap()

    /**
     * The character the selection was begun on: the one under the finger, not
     * where the sentence it chose begins. Null when a jump left the words
     * marked and nobody pressed them.
     */
    internal var selectionAnchor: Int? = null
        private set

    /**
     * Whether the reader drew the selection, rather than pressed and had the
     * sentence chosen for them. Look Up hands a drawn phrase on whole when no
     * dictionary here knows it.
     */
    internal var selectionIsDrawn: Boolean = false
        private set

    /**
     * Whether the selection on the page is one the reader made with their own
     * press, rather than one a Find-in-Book or cited-passage jump left marked.
     */
    val hasUserSelection: Boolean get() = selection != null && selectionAnchor != null

    val selectedText: String?
        get() {
            val selection = selection ?: return null
            val layout = layout ?: return null
            if (selection.location < 0 || selection.end > layout.text.length) return null
            return layout.text.substring(selection.location, selection.end).trim()
        }

    /**
     * Starts a selection at a point, selecting the sentence there: the
     * aligner has already split this text into sentences.
     */
    fun beginSelection(x: Double, y: Double, facing: Boolean = false) {
        val layout = layout ?: return
        val page = page(facing) ?: return
        val index = layout.characterIndex(x, y, page) ?: return
        val range = layout.sentenceRange(index) { narratedEntry(it) != null } ?: layout.wordRange(index)
        selectionAnchor = index
        selectionIsDrawn = false
        selection = range
        selectionChapter = chapterIndex
    }

    fun extendSelection(x: Double, y: Double, facing: Boolean = false) {
        val layout = layout ?: return
        val page = page(facing) ?: return
        val anchor = selectionAnchor ?: return
        val index = layout.characterIndex(x, y, page) ?: return
        val lower = minOf(anchor, index)
        val upper = maxOf(anchor, index)
        // Snap the ends outward to whole words.
        val start = layout.wordRange(lower)?.location ?: lower
        val end = layout.wordRange(upper)?.end ?: upper
        selection = TextRange(start, maxOf(end - start, 1))
        selectionIsDrawn = true
    }

    fun clearSelection() {
        selection = null
        selectionAnchor = null
        selectionChapter = null
    }

    /**
     * Drops a selection the reader has navigated away from: kept only while it
     * is still on a visible page (either of a spread) of the chapter it was
     * made in.
     */
    fun clearSelectionIfStale() {
        val selection = selection ?: return
        if (selectionChapter == chapterIndex && shownPages.any { selection.intersection(it.characterRange).length > 0 }) return
        clearSelection()
    }

    /** Turns the current selection into a highlight, or drops a bookmark at the top of the page. */
    fun annotate(kind: Annotation.Kind, tint: Annotation.Tint = Annotation.Tint.TANGERINE): Annotation? {
        val layout = layout ?: return null
        val page = currentPage ?: return null
        val range = if (kind == Annotation.Kind.BOOKMARK) {
            TextRange(page.characterRange.location, minOf(80, page.characterRange.length))
        } else {
            selection ?: TextRange(page.characterRange.location, 0)
        }
        // A bookmark is a place, legal on a page with no text; a highlight is
        // a piece of text, and there is none.
        if (kind != Annotation.Kind.BOOKMARK && range.length <= 0) return null
        val text = layout.text
        if (range.end > text.length) return null
        val excerpt = if (range.length > 0) {
            text.substring(range.location, range.end).replace("\n", " ").trim()
        } else {
            chapterTitle
        }
        // The stored offset names the excerpt's own first character, so the
        // rebuilt range does not clip its own tail.
        val storedRange = if (range.length > 0) {
            val raw = text.substring(range.location, range.end)
            val leading = raw.length - raw.trimStart().length
            TextRange(range.location + leading, excerpt.length)
        } else {
            range
        }
        val annotation = Annotation(
            bookUuid = book.uuid,
            kind = kind,
            tint = tint,
            locator = locator(storedRange),
            excerpt = excerpt,
            chapterTitle = chapterTitle,
        )
        annotations = (annotations + annotation).sortedWith(Annotation.readingOrder)
        onSaveAnnotation?.invoke(annotation)
        clearSelection()
        return annotation
    }

    /** Resolves this chapter's annotations to where they are in its text, once. */
    private fun anchorAnnotations() {
        val layout = layout
        val href = currentSpineHref
        anchoredRanges = if (layout == null || href == null) emptyMap() else anchoredRanges(layout, href)
    }

    private fun anchoredRanges(layout: ChapterLayout, href: String): Map<String, TextRange> {
        val resolved = mutableMapOf<String, TextRange>()
        for (annotation in annotations) {
            if (!annotation.locator.matchesHref(href)) continue
            anchoredRange(annotation, layout.text, layout.fragmentRanges)?.let { resolved[annotation.id] = it }
        }
        return resolved
    }

    /** Opens the page an annotation is on. */
    suspend fun go(annotation: Annotation) {
        val epubPackage = epubPackage ?: return
        // The annotation has to belong to a chapter this book still has.
        val index = annotation.locator.bestMatch(epubPackage.spine.map { it.href })
        if (index == null) {
            IssaLog.warning(
                "annotation names no chapter in this book",
                mapOf("book" to book.uuid, "href" to annotation.locator.href),
            )
            return
        }
        if (index != chapterIndex && !loadChapter(index, PageMove.MARK, annotation.locator)) return
        // The page the mark is anchored on, not the one its stored offset names.
        anchoredRanges[annotation.id]?.let { landOnOffset(it.location, PageMove.MARK) }
        positionOrigin = PositionOrigin.CHOSEN
        scheduleSave()
    }

    /** Seeds the marks made in earlier sessions. */
    fun loadAnnotations(stored: List<Annotation>) {
        annotations = stored.sortedWith(Annotation.readingOrder)
    }

    fun remove(annotation: Annotation) {
        annotations = annotations.filter { it.id != annotation.id }
        onDeleteAnnotation?.invoke(annotation)
    }

    /** True when this page already carries a bookmark, so the control can be a toggle. */
    val isPageBookmarked: Boolean get() = bookmarkOnCurrentPage != null

    /** The bookmark on the page being shown, by where it is anchored, and by its stored offset only when it has not been. */
    val bookmarkOnCurrentPage: Annotation?
        get() {
            val page = currentPage ?: return null
            val href = currentSpineHref ?: return null
            return annotations.firstOrNull { annotation ->
                if (annotation.kind != Annotation.Kind.BOOKMARK || !annotation.locator.matchesHref(href)) return@firstOrNull false
                val place = anchoredRanges[annotation.id]?.location ?: annotation.locator.locations?.charOffset
                    ?: return@firstOrNull false
                place in page.characterRange
            }
        }

    fun toggleBookmark() {
        val existing = bookmarkOnCurrentPage
        if (existing != null) remove(existing) else annotate(Annotation.Kind.BOOKMARK)
    }

    /** Where an annotation on this chapter lives, in the same terms as a reading position. */
    private fun locator(range: TextRange): ReadiumLocator {
        val href = currentSpineHref ?: ""
        val text = layout?.text ?: ""
        val length = text.length
        val total = maxOf(length, 1)
        val chapterProgress = range.location.toDouble() / total
        val spineCount = epubPackage?.spine?.size ?: 0
        val overall = if (spineCount > 0) (chapterIndex + chapterProgress) / spineCount else chapterProgress
        // Guarded on the length: a bookmark is legal on a page with no text.
        val fragment = if (length > 0) layout?.chapter?.fragmentIdAt(minOf(range.location, length - 1)) else null
        return ReadiumLocator(
            href = href,
            type = XHTML,
            title = chapterTitle,
            locations = ReadiumLocator.Locations(
                fragments = fragment?.let { listOf(it) },
                progression = chapterProgress,
                totalProgression = overall,
                charOffset = range.location,
                sourceOffset = layout?.offsets?.source(range.location),
            ),
            text = layout?.let { LocatorAnchoring.quote(it.text, range.location, minOf(range.length, 200)) },
        )
    }

    /** Stored highlights that fall on a page, one block per mark. */
    fun highlightBlocks(page: RenderedPage): List<AnnotationBlock> {
        val layout = layout ?: return emptyList()
        val href = currentSpineHref ?: return emptyList()
        return highlightBlocks(page, layout, href, anchoredRanges)
    }

    private fun highlightBlocks(page: RenderedPage, layout: ChapterLayout, href: String, ranges: Map<String, TextRange>): List<AnnotationBlock> {
        val result = ArrayList<AnnotationBlock>()
        for (annotation in annotations) {
            if (annotation.kind == Annotation.Kind.BOOKMARK || !annotation.locator.matchesHref(href)) continue
            val range = ranges[annotation.id] ?: continue
            val lines = layout.lines(range, page)
            if (lines.isEmpty()) continue
            result.add(AnnotationBlock(lines, annotation.tint))
        }
        return result
    }

    // Progress

    internal fun scheduleSave() {
        val now = System.nanoTime() / 1e9
        val first = firstUnsavedChangeAt
        if (first != null && now - first >= SAVE_MAXIMUM_WAIT) {
            saveTask?.cancel()
            firstUnsavedChangeAt = null
            beginSave()
            return
        }
        if (firstUnsavedChangeAt == null) firstUnsavedChangeAt = now
        saveTask?.cancel()
        saveTask = services.scope.launch {
            delay(SAVE_DEBOUNCE_MILLIS)
            firstUnsavedChangeAt = null
            beginSave()
        }
    }

    /**
     * Starts the write, in a task the debounce does not own: the debounce
     * cancels only the wait, and once a write has begun it runs to completion.
     * Chained on the previous write rather than run beside it, because two
     * position writes for one book race.
     */
    private fun beginSave() {
        val previous = saveInFlight
        saveInFlight = services.scope.launch {
            previous?.join()
            saveProgress()
        }
    }

    /**
     * Drops a save that has not run yet — and the one in flight. Sign-out is
     * the caller: a write already on the wire is being sent with a token that
     * has just been revoked.
     */
    fun cancelPendingSave() {
        saveTask?.cancel()
        saveTask = null
        saveInFlight?.cancel()
        saveInFlight = null
        firstUnsavedChangeAt = null
    }

    /**
     * The place last written, or the one the reader opened on: [saveProgress]
     * skips a save that would repeat it. Set when a write is issued, not when
     * it returns, so a save made while a slow write waits is judged against the
     * place most recently asked for.
     */
    private var settledPlace: SettledPlace? = null

    /** Which write [settledPlace] belongs to, so a failure only takes back its own claim. */
    private var placeWrites = 0

    /**
     * A place and the narrated sentence saved beside it. The sentence is
     * compared by what it points at, the file and the offset in it, and never
     * by the time it was stamped, which differs on every read.
     */
    private class SettledPlace(val chapter: Int, val offset: Int, val audioHref: String?, val audioOffset: Double?) {
        /**
         * Whether writing [other] would tell the server nothing this place has
         * not already told it. A voice that is no longer anywhere has no anchor
         * to write, and that is not a move: stopping the narration and closing
         * the reader leaves the place as it was.
         *
         * The place is judged by the page now shown, not by where that page
         * starts: a rotation, a resized window or a change of type lays the
         * same words out on a page that begins somewhere else, and the place
         * written or restored is still on it.
         */
        fun covers(other: SettledPlace, page: TextRange): Boolean =
            chapter == other.chapter &&
                (offset == other.offset || offset in page) &&
                (other.audioHref == null || (audioHref == other.audioHref && audioOffset == other.audioOffset))
    }

    /** The locator for the page on screen, or null when there is none. */
    private fun locatorForCurrentPage(): ReadiumLocator? = placePage?.let { locator(it) }

    /** The locator for a page of the chapter on screen. */
    private fun locator(page: RenderedPage): ReadiumLocator? {
        val epubPackage = epubPackage ?: return null
        val layout = layout ?: return null
        if (chapterIndex !in epubPackage.spine.indices) return null
        val chapterProgress = layout.progression(page)
        // Anchored on the first fragment that begins on this page, which
        // survives a font or margin change as a page number does not, with
        // two anchors beyond it: the character offset and the words that were
        // on screen.
        //
        // In a chapter that scrolls, the element the first line is itself in:
        // the first one to begin can be most of a screen further down, and
        // whoever opens the place by pages goes by it.
        val offset = page.characterRange.location
        val fragment = if (page.index == ChapterColumn.VIEWPORT_INDEX) {
            layout.chapter.fragmentIdAt(offset)?.takeIf { layout.fragmentRange(it) != null }
        } else {
            layout.firstFragment(page)
        }
        return ReadiumLocator(
            href = epubPackage.spine[chapterIndex].href,
            type = XHTML,
            title = title(chapterIndex, page.characterRange.location) ?: book.title,
            locations = ReadiumLocator.Locations(
                fragments = fragment?.let { listOf(it) },
                progression = chapterProgress,
                totalProgression = epubPackage.bookProgress(chapterIndex, chapterProgress),
                charOffset = offset,
                sourceOffset = layout.offsets.source(offset),
            ),
            text = LocatorAnchoring.quote(layout.text, offset),
        )
    }

    /**
     * A place as a save writes it.
     *
     * @property range the characters it stands for: a page's, or none for a
     *   sentence in a chapter that is not laid out here.
     * @property voiceIsHere whether the narration is part of the place, so
     *   that its anchor is written beside it.
     * @property origin how it came about, for the guard on the way to the
     *   server. The place's own, and not of whatever was last done on screen.
     * @property isElsewhere whether this is not the page on screen, but the
     *   voice's place or the one a visit is holding: see [followSuspended].
     */
    internal data class PlaceToSave(
        val locator: ReadiumLocator,
        val chapter: Int,
        val range: TextRange,
        val overall: Double,
        val voiceIsHere: Boolean,
        val origin: PositionOrigin,
        val isElsewhere: Boolean = false,
    )

    /**
     * Where the reader is, for a save: the page on screen, unless the voice
     * has gone on without the page, when it is the voice's sentence, or the
     * page is a linked place they are only looking at, when it is the one they
     * left to look.
     */
    internal fun placeToSave(): PlaceToSave? {
        voicesOwnPlace()?.let { return it }
        visit?.let { visit ->
            val active = readalong?.activeEntry
            return visit.origin.place.copy(voiceIsHere = isPlaying || (active != null && active == visit.origin.voice), isElsewhere = true)
        }
        return pageToSave()
    }

    /** The page on screen, as a save would write it. */
    internal fun pageToSave(): PlaceToSave? {
        val layout = layout ?: return null
        val page = currentPage ?: return null
        val locator = locatorForCurrentPage() ?: return null
        val overall = locator.locations?.totalProgression ?: return null
        return PlaceToSave(
            locator, chapterIndex, placeRange ?: page.characterRange, overall,
            voiceIsHere = isPlaying || narrationIsOn(page, layout, locator.href),
            origin = positionOrigin,
        )
    }

    /**
     * The place of a voice reading on without the page ([followSuspended]);
     * null whenever the place is not the voice's: see [voiceHasThePlace].
     *
     * It is what following would have shown and saved, so for a reader who has
     * turned following off it is nothing until the voice leaves the chapter:
     * until then it is their page that is the place, however far off the voice.
     *
     * In the chapter on screen it is the page the sentence is on. In any other
     * it is the sentence itself: that chapter is not laid out, and a sentence's
     * id is the first thing a stored place is opened by.
     */
    internal fun voicesOwnPlace(): PlaceToSave? {
        if (!voiceHasThePlace) return null
        val origin = if (voiceWasPlaced) PositionOrigin.CHOSEN else PositionOrigin.DERIVED
        val entry = readalong?.activeEntry ?: return null
        val page = if (entry.textHref == currentSpineHref) layout?.pageContainingFragment(entry.fragmentId) else null
        if (page != null) {
            val locator = locator(page) ?: return null
            val overall = locator.locations?.totalProgression ?: return null
            return PlaceToSave(locator, chapterIndex, page.characterRange, overall, voiceIsHere = true, origin, isElsewhere = true)
        }
        return placeOfVoice(entry, origin)
    }

    /** A narrated sentence as a place, whichever chapter it is in: by the sentence itself, and not by a page. */
    internal fun placeOfVoice(entry: SmilEntry, origin: PositionOrigin): PlaceToSave? {
        val epubPackage = epubPackage ?: return null
        val timeline = timeline ?: return null
        val (index, within) = spinePlace(entry, epubPackage, timeline) ?: return null
        val overall = epubPackage.bookProgress(index, within)
        val locator = ReadiumLocator(
            href = entry.textHref,
            type = XHTML,
            title = title(index, 0) ?: book.title,
            locations = ReadiumLocator.Locations(
                fragments = listOf(entry.fragmentId),
                progression = within,
                totalProgression = overall,
            ),
        )
        return PlaceToSave(locator, index, TextRange(0, 0), overall, voiceIsHere = true, origin, isElsewhere = true)
    }

    suspend fun saveProgress() {
        // The server is being asked whether another device has read on, or
        // the reader whether to go there: nothing is written over that place
        // until the answer. Every save comes through here — the debounce, the
        // flush as the app goes to the background, the screen closing — and
        // the one held is written when the hold lifts.
        if (holdsSavesForLatestPlace) {
            if (!latestPlaceQuestionWentUnseen()) {
                saveWaitingOnLatestPlace = true
                IssaLog.info("position not saved", mapOf("book" to book.title, "reason" to "awaitingLatestPlace"))
                return
            }
            // Never seen, so never answered: the reader read on as before there
            // was a question, and this save is theirs. The place is not taken as
            // known, and the gap is cleared, so the next appearance or return to
            // the front asks again.
            IssaLog.warning("latest place question unseen", mapOf("book" to book.title))
            latestPlaceOffer = null
            latestPlaceOfferedAt = null
            latestPlaceOfferedOn = null
            lastLatestPlaceCheck = null
            owedPlace = null
            holdsSavesForLatestPlace = false
            saveWaitingOnLatestPlace = false
        }
        // Decided now, against the page being saved, and whether the narration
        // belongs with it: the reader can turn the page while the write is in
        // flight.
        val saving = placeToSave()
        if (saving == null) {
            IssaLog.info("position not saved", mapOf("book" to book.title, "reason" to "noPage"))
            return
        }
        val locator = saving.locator
        val narrationBelongsToSave = saving.voiceIsHere
        fun publish() = publishSnapshot(saving.overall, chapter = locator.title?.takeIf { saving.isElsewhere } ?: chapterTitle)
        // A reader that has not moved since it was opened on the stored place,
        // or since its last write, has nothing new to say. Written anyway, the
        // position would carry a fresh timestamp and beat one read on another
        // device in the meantime. The narration's anchor counts as movement:
        // it can advance within a page.
        val anchorNow = if (narrationBelongsToSave) readalong?.currentAnchor else null
        val place = SettledPlace(saving.chapter, saving.range.location, anchorNow?.audioHref, anchorNow?.offset)
        if (settledPlace?.covers(place, saving.range) == true) {
            // The widget still learns what changed besides the place, such as
            // the voice having stopped, which nothing else tells it for a
            // reader that stays open.
            publish()
            return
        }
        // Claimed now, so a save made while this write waits compares against
        // it rather than against the place before.
        val previousPlace = settledPlace
        placeWrites += 1
        val write = placeWrites
        settledPlace = place
        val timestamp = ProgressService.now()
        val enqueue = enqueuePosition
        val session = readerSession
        val accepted = try {
            when {
                enqueue != null -> enqueue(locator, timestamp, saving.origin)
                session != null -> try {
                    ProgressService(session.client).save(locator, book.uuid, timestamp, openedBookFormat) != null
                } catch (e: CancellationException) {
                    throw e
                } catch (_: Exception) {
                    false
                }
                // A local book with nowhere to keep its place: refused.
                else -> false
            }
        } catch (e: CancellationException) {
            if (placeWrites == write) settledPlace = previousPlace
            throw e
        }
        // Nothing newer has claimed the place since: it was never taken.
        if (!accepted && placeWrites == write) settledPlace = previousPlace
        // A place this reader wrote is not news when the server hands it back.
        // One kept on the device until the server is asked is no answer to
        // whatever the server turns out to hold.
        if (accepted) lastWrittenStamp = timestamp
        if (accepted && placeIsUnchecked?.invoke() != true) adoptPlaceStamp(timestamp)
        if (accepted && saving.origin == PositionOrigin.CHOSEN) voiceWasPlaced = false
        // Only a position that was actually taken reaches the widget.
        if (accepted) publish()
        if (accepted) history?.passing(historyPlace(saving))
        // The anchor, while the narration is part of where the reader is, and
        // only for an accepted position — the anchor is the more durable half.
        val anchor = readalong?.currentAnchor
        if (accepted && narrationBelongsToSave && anchor != null) recordAudioAnchor?.invoke(anchor)
    }

    /** Publishes the small record the widget reads. Never a book from the reader's own files. */
    internal fun publishSnapshot(progress: Double, chapter: String? = placeTitle) {
        if (!publishesToSystem) return
        val snapshot = ReadingSnapshot(
            progress = progress,
            chapter = chapter,
            remaining = book.narrationDuration?.let { it * (1 - progress) },
            isPlaying = isPlaying,
        )
        publishReading?.let {
            it(snapshot)
            return
        }
        publisher?.let { snapshot.publish(book, readerSession, it) }
    }

    /**
     * Lets go of the engine: pauses narration and frees its player. For the
     * app, once nothing will show or play this model again.
     */
    fun release() {
        readalong?.player?.pause()
        readalong?.player?.release()
        dropNeighbours()
        bookPagesTask?.cancel()
        bookPagesTask = null
    }

    // The publisher's font

    /** Finds the face this book asks to be set in, and makes it usable. */
    internal fun resolvePublisherFont(epubPackage: EpubPackage) {
        val resolution = EpubFontResolver.resolve(epubPackage)
        publisherFont = resolution
        if (resolution !is EpubFontResolver.Resolution.Found) {
            style = style.copy(publisherFamily = null)
            val reason = (resolution as? EpubFontResolver.Resolution.Unavailable)?.reason
            if (reason != null && reason != EpubFontResolver.Unavailable.NoEmbeddedFont) {
                IssaLog.info("publisher font unusable", mapOf("book" to book.title, "reason" to reason.toString()))
            }
            return
        }
        // Every member of the family, registered from the archive in memory:
        // a family registered with only its upright member is a book with no
        // emphasis in it.
        val family = try {
            services.fonts.registerPublisherFace(epubPackage)
        } catch (_: Exception) {
            null
        }
        style = style.copy(publisherFamily = family)
        if (family != null) {
            IssaLog.info(
                "publisher font",
                mapOf("book" to book.title, "declared" to resolution.face.family, "family" to family),
            )
        }
    }

    /** What to tell the reader about this book's own face. */
    val publisherFontDescription: String
        get() = when (val font = publisherFont) {
            is EpubFontResolver.Resolution.Found ->
                if (style.publisherFamily != null) font.face.family else "This book's font couldn't be read."
            null -> "This book doesn't include a font."
            is EpubFontResolver.Resolution.Unavailable -> when (val reason = font.reason) {
                EpubFontResolver.Unavailable.NoEmbeddedFont -> "This book doesn't include a font."
                is EpubFontResolver.Unavailable.UnreadableFormat ->
                    "This book's font is ${reason.format.uppercase()}, which Android can't display."
                EpubFontResolver.Unavailable.Obfuscated -> "This book's font is locked by its publisher."
            }
        }

    /** Whether choosing the publisher's font would actually change anything. */
    val hasPublisherFont: Boolean get() = style.publisherFamily != null

    // The Ask hooks (Swift's ReaderModel+Ask)

    /**
     * The line past which the Ask model is never shown anything, computed at
     * the moment of asking: the narrated sentence's end when the voice is
     * running in the chapter on screen, otherwise the end of what the page
     * *paints* — a paragraph taller than the page runs on past the last word
     * the reader can see.
     *
     * During a visit it is the line at the place the reader left, voice
     * playing or not. The page on screen may be the last of the book, and
     * looking at it is not having read up to it. No more is a page they have
     * scrolled to while the voice reads on: while the place is the voice's,
     * the line is too.
     */
    fun readingBoundary(): ReadingBoundary? {
        visit?.let { return it.origin.boundary }
        voicesOwnPlace()?.let { return voicesBoundary(it) }
        val layout = layout ?: return null
        // The last page on screen, not the first. The saved position stays on
        // the left page, but the right one of a spread has been read as much,
        // and bounding here left all of it out of every answer.
        val page = shownPages.lastOrNull() ?: return null
        val entry = readalong?.activeEntry
        val href = currentSpineHref
        // Still the voice while Ask by voice has it paused to listen: the
        // reader has heard no further than the sentence it stopped on, and a
        // question asked across that pause must not be bounded by the whole
        // page instead.
        val narrating = isPlaying || readalong?.player?.lastStopReason == AudioPlayer.StopReason.VOICE_INPUT
        if (narrating && entry != null && href != null &&
            ReadiumLocator(href = entry.textHref, type = XHTML).matchesHref(href)
        ) {
            // Not a voice the page has let go of that is past what is on it:
            // the place is the page then, and the voice does not raise the line.
            val range = layout.fragmentRange(entry.fragmentId)?.takeIf { !followSuspended || it.end <= paintedEnd(page, layout) }
            if (range != null) return sentenceBoundary(range, layout)
        }
        return ReadingBoundary(chapterIndex, paintedEnd(page, layout), chapterTitle, pageIndex + shownPages.size, ReadingBoundary.Kind.PAGE_END)
    }

    /**
     * Where what a page paints ends. An empty painted range means nothing laid
     * out on it: the page's own range is the only answer left.
     */
    private fun paintedEnd(page: RenderedPage, layout: ChapterLayout): Int {
        val painted = layout.paintedCharacterRange(page)
        return (if (painted.length > 0) painted else page.characterRange).end
    }

    /** The end of a sentence of the chapter on screen, as the line Ask stops at. */
    private fun sentenceBoundary(range: TextRange, layout: ChapterLayout): ReadingBoundary {
        // The page the sentence ends on, as the offset is its end: a
        // sentence crossing a break was numbered a page too early.
        val page = layout.pageContainingOffset(maxOf(range.location, range.end - 1))?.index ?: pageIndex
        return ReadingBoundary(chapterIndex, range.end, chapterTitle, page + 1, ReadingBoundary.Kind.NARRATED_SENTENCE)
    }

    /**
     * The line at a place that is the voice's. In a chapter not laid out here
     * nobody can say how far down its sentence is, so it is the chapter's
     * beginning: everything before it, and none of it.
     */
    private fun voicesBoundary(place: PlaceToSave): ReadingBoundary {
        val layout = layout
        if (layout != null && place.chapter == chapterIndex) {
            readalong?.activeEntry?.let { layout.fragmentRange(it.fragmentId) }?.let { return sentenceBoundary(it, layout) }
        }
        return ReadingBoundary(place.chapter, 0, place.locator.title ?: book.title, 1, ReadingBoundary.Kind.NARRATED_SENTENCE)
    }

    /**
     * Where what the page on screen paints ends, in this chapter: the furthest
     * a selection on it can reach, and so the furthest a highlight may lift
     * the Ask boundary. The page's own range when nothing is painted on it.
     * Null during a visit, when nothing on the page may lift it. And no further
     * than the line itself while the place is the voice's: a page scrolled to
     * past it is not read yet, and one before it is.
     */
    fun visiblePageEnd(): Int? {
        if (isVisiting) return null
        val layout = layout ?: return null
        val end = paintedEnd(shownPages.lastOrNull() ?: return null, layout)
        if (!voiceHasThePlace) return end
        val line = readingBoundary() ?: return null
        return when {
            chapterIndex < line.spineIndex -> end
            chapterIndex == line.spineIndex -> minOf(end, line.charOffset)
            else -> null
        }
    }

    /**
     * The text selected on screen, for Ask to be asked about it: clamped to
     * what the page on screen paints, so a long-pressed sentence that runs
     * onto the next page, or a cited passage that does, never brings words
     * the reader has not seen. Null with no selection, one made in another
     * chapter, or nothing left once clamped and trimmed. And null during a
     * visit: the words there are past the reader's place, and asking about
     * them would take the answer past it too.
     *
     * @param userInitiatedOnly only a selection the reader made with their
     *   own press: the sparkle and the voice launch take one along, and not a
     *   Find-in-Book hit the jump left marked.
     */
    fun askSelection(userInitiatedOnly: Boolean = false): AskSelection? {
        if (isVisiting) return null
        if (userInitiatedOnly && !hasUserSelection) return null
        val selection = selection ?: return null
        val layout = layout ?: return null
        if (selectionChapter != chapterIndex) return null
        val pageEnd = visiblePageEnd() ?: return null
        val text = layout.text
        val start = maxOf(0, selection.location)
        val end = minOf(selection.end, pageEnd, text.length)
        if (end <= start) return null
        val trimmed = text.substring(start, end).trim()
        if (trimmed.isEmpty()) return null
        return AskSelection(trimmed, chapterIndex, end)
    }

    /** The file the index is built from: the very edition the reader opened. */
    fun askSource(): ReaderBookSource? {
        val epubPackage = epubPackage ?: return null
        val file = fileUrl ?: return null
        return ReaderBookSource(book.uuid, file, epubPackage)
    }

    /** Where opening a book lands, and how that was decided. */
    data class Landing(val index: Int?, val restoring: ReadiumLocator?, val how: How) {
        enum class How(val rawValue: String) {
            /** The stored locator named a spine item outright. */
            STORED_HREF("storedHref"),

            /** An audio position, placed through the media overlay by an anchor written after it. */
            AUDIO_ANCHOR("audioAnchor"),

            /** The whole-book fraction, which is a guess but a bounded one. */
            PROGRESSION("progression"),

            /**
             * An audio position placed by an anchor written before it: the
             * last resort, for a position with no usable fraction, since the
             * anchor says where the voice stopped and not where the reader went.
             */
            OLDER_AUDIO_ANCHOR("olderAudioAnchor"),

            /** Nothing this package can resolve. */
            NONE("none"),
        }
    }

    companion object {
        /**
         * The page an anchor is on.
         *
         * A page's range holds no offset when it is empty, and a chapter can
         * end on such a page, so an anchor at the very end matched no page and
         * a reflow sent the reader to the top of the chapter. Past the last
         * page's start it falls back to that last page, which is where the
         * anchor actually is.
         */
        internal fun pageIndexHolding(anchor: Int, pages: List<RenderedPage>): Int {
            val found = pages.indexOfFirst { anchor in it.characterRange }
            if (found >= 0) return found
            return if (anchor >= (pages.lastOrNull()?.characterRange?.location ?: 0)) maxOf(pages.size - 1, 0) else 0
        }

        private const val XHTML = "application/xhtml+xml"

        /** How long a burst of style changes is allowed to run together. */
        private const val STYLE_COALESCE_MILLIS = 60L

        /** How long the typist gets between keystrokes before a search starts. */
        private const val SEARCH_DEBOUNCE_MILLIS = 250L

        /** Position writes are debounced, with a ceiling: narration resets the debounce faster than it elapses. */
        internal const val SAVE_DEBOUNCE_MILLIS = 2_000L
        private const val SAVE_MAXIMUM_WAIT = 20.0

        /** How far narration may begin from where the reader actually is, as book progress. */
        const val NARRATION_PROXIMITY_LIMIT = 0.10

        /** What a book from the reader's files says when its copy has gone. */
        const val LOCAL_FILE_MISSING =
            "This book's file is no longer on this device. Add it again to keep reading — your place and highlights are kept."

        /** What the reader is told when narration would not play. */
        const val NARRATION_UNPLAYABLE = "The narration here couldn't be played. Its audio file may be damaged."

        /**
         * What the reader is told when the chapter they were on would not open,
         * and the book opened at its front instead, with their place left as it
         * was on the server.
         */
        const val PLACE_KEPT = "The chapter you were on couldn't be opened here. Your place is kept."

        private fun unreadable(title: String?): String =
            title?.let { "Couldn't open “$it”." } ?: "Couldn't open a chapter of this book."

        private fun format1(value: Double) = String.format(Locale.ROOT, "%.1f", value)
        private fun format3(value: Double) = String.format(Locale.ROOT, "%.3f", value)
        private fun format4(value: Double) = String.format(Locale.ROOT, "%.4f", value)

        /** One chapter's text, parsed — the same parse in every caller, with the same limits on its plates. */
        internal fun parse(
            item: EpubPackage.SpineItem,
            epubPackage: EpubPackage,
            style: ReaderStyle,
            pageSize: PageSize,
            styleSheets: Map<String, EpubStyleSheet>,
            scale: Double,
            followsLinks: Boolean,
        ): StyledChapter = parser(item.href, epubPackage, style, pageSize, styleSheets, scale, followsLinks)
            .parse(epubPackage.archive.read(item.href), item.href)

        /**
         * What sets a file of the book for the page: a chapter, or a note
         * lifted out of one.
         *
         * @param href the file's archive path, which its links are written
         *   relative to.
         * @param followsLinks whether to mark the links a tap could follow, and
         *   list them. Never a character's difference to the text.
         */
        private fun parser(
            href: String,
            epubPackage: EpubPackage,
            style: ReaderStyle,
            pageSize: PageSize,
            styleSheets: Map<String, EpubStyleSheet>,
            scale: Double,
            followsLinks: Boolean,
        ): ChapterParser {
            val images = ArchiveImageSource(epubPackage.archive)
            val width = maxOf(pageSize.width / scale, 1.0)
            val height = maxOf(pageSize.height / scale, 1.0)
            return ChapterParser(
                style = style,
                maxImageWidth = width,
                maxImageHeight = height,
                columnWidth = width,
                loadImage = { images.image(it) },
                loadStyleSheet = { styleSheets[it] },
                isLiveLink = if (followsLinks) ({ link -> epubPackage.link(link, href) != null }) else null,
            )
        }

        /** Taller than any note, in pixels: a note is one page, and scrolls. */
        private const val UNBROKEN = 1_000_000.0

        /**
         * The first spine item with actual prose: real books routinely open
         * on a cover wrapper holding a single image.
         */
        fun firstReadableChapter(epubPackage: EpubPackage, style: ReaderStyle = ReaderStyle()): Int {
            for ((index, item) in epubPackage.spine.withIndex()) {
                val text = try {
                    ChapterParser(style).parse(epubPackage.archive.read(item.href), item.href).text
                } catch (_: Exception) {
                    continue
                }
                if (text.trim().length > 40) return index
            }
            return 0
        }

        /**
         * How much older than the stored position an anchor may be and still
         * count as written with it, in seconds. The audiobook engine writes an
         * audio position and its anchor together, each stamped with its own
         * reading of the clock, and the anchor's can fall a millisecond before
         * the position's: judged strictly, this device's own listening opened
         * the book by the audio fraction, a few points out, rather than on the
         * sentence the anchor names. Another device's later position is
         * minutes or days newer, not seconds.
         */
        const val ANCHOR_SAME_MOMENT_SECONDS = 5L

        /** Whether an anchor should place the book rather than the stored position's fraction: written after it, or with it. */
        fun anchorOutranks(anchor: AudioAnchor, storedAt: java.time.Instant?): Boolean =
            anchor.isNewerThan(storedAt?.minusSeconds(ANCHOR_SAME_MOMENT_SECONDS))

        /** The dialog's wording, in one place for the view and every test. */
        const val LATEST_PLACE_TITLE = "Go to your latest place?"
        const val LATEST_PLACE_GO_THERE = "Go There"
        const val LATEST_PLACE_STAY_HERE = "Stay Here"

        /**
         * The dialog's message: how far the other device got, by its chapter
         * and its percentage where each is known, and plainly without them.
         *
         * @param progression the whole-book fraction the other device wrote;
         *   for an audio place, the audio's, which can differ from this
         *   reader's own by a few points.
         */
        internal fun latestPlaceMessage(chapter: String?, progression: Double?): String {
            val lead = "You read this book on another device more recently"
            val name = chapter?.trim()?.takeIf { it.isNotEmpty() }
            val percent = progression?.takeIf { it.isFinite() }?.let { ReadingProgress.percentText(it) }
            return when {
                name != null && percent != null -> "$lead, up to $name ($percent)."
                name != null -> "$lead, up to $name."
                percent != null -> "$lead, up to $percent."
                else -> "$lead."
            }
        }

        /**
         * Turns a stored position into a chapter to open at: a pure function
         * of what is known. An audio position is placed through the media
         * overlay by its anchor — reading its fraction as a fraction of the
         * text is the mirror image of the car resuming tens of minutes early —
         * and an href no spine entry matches falls back to the whole-book
         * progression rather than the front of the book.
         *
         * The anchor is trusted only when it was written after the position
         * ([storedAt]), as `ListeningResume` already has it: narrate a while,
         * read on in silence, and the anchor names where the voice stopped,
         * which the reader has since left. An older anchor is the last resort,
         * for a position with no fraction to go by.
         *
         * @param storedAt when the position was written (`StoredPosition.writtenAt`):
         *   an instant, so its milliseconds never meet the anchor's seconds.
         */
        fun resolveLanding(
            stored: ReadiumLocator?,
            storedAt: java.time.Instant?,
            anchor: AudioAnchor?,
            epubPackage: EpubPackage,
            timeline: SmilTimeline,
        ): Landing {
            stored ?: return Landing(null, null, Landing.How.NONE)
            stored.bestMatch(epubPackage.spine.map { it.href })?.let { return Landing(it, stored, Landing.How.STORED_HREF) }
            val placed = if (stored.isAudioScaled && anchor != null) ListeningHandoff.place(anchor, epubPackage, timeline) else null
            fun anchored(placed: ListeningHandoff.Placement, how: Landing.How) = Landing(
                placed.spineIndex,
                ReadiumLocator(
                    href = epubPackage.spine[placed.spineIndex].href,
                    type = XHTML,
                    locations = ReadiumLocator.Locations(fragments = listOf(placed.entry.fragmentId)),
                ),
                how,
            )
            if (placed != null && anchor != null && anchorOutranks(anchor, storedAt)) return anchored(placed, Landing.How.AUDIO_ANCHOR)
            val progress = stored.totalProgression
            if (progress != null && progress.isFinite()) {
                val landing = spinePosition(progress, epubPackage)
                if (landing != null) {
                    // A synthetic anchor rather than the stored locator, whose
                    // progression is within the original resource.
                    return Landing(
                        landing.first,
                        ReadiumLocator(
                            href = epubPackage.spine[landing.first].href,
                            type = XHTML,
                            locations = ReadiumLocator.Locations(progression = landing.second),
                        ),
                        Landing.How.PROGRESSION,
                    )
                }
            }
            // Only an older anchor gets here placed: a newer one returned above.
            if (placed != null) return anchored(placed, Landing.How.OLDER_AUDIO_ANCHOR)
            return Landing(null, stored, Landing.How.NONE)
        }

        /**
         * The spine location a whole-book progression names — the inverse of
         * `EpubPackage.bookProgress`, sharing its weighting and its
         * equal-count fallback so the two round-trip.
         */
        fun spinePosition(atTotalProgression: Double, epubPackage: EpubPackage): Pair<Int, Double>? {
            if (epubPackage.spine.isEmpty()) return null
            val clamped = atTotalProgression.asProgression ?: 0.0
            val weights = epubPackage.spineWeights
            val total = weights.sum()
            if (!(total > 0)) {
                val scaled = clamped * epubPackage.spine.size
                val index = minOf(scaled.toInt(), epubPackage.spine.size - 1)
                return index to minOf(maxOf(scaled - index, 0.0), 1.0)
            }
            val target = clamped * total
            var before = 0.0
            for ((index, weight) in weights.withIndex()) {
                if (weight > 0 && target < before + weight) return index to (target - before) / weight
                before += weight
            }
            // A progression of exactly 1 walks past every item.
            val last = weights.indexOfLast { it > 0 }.takeIf { it >= 0 } ?: (epubPackage.spine.size - 1)
            return last to 1.0
        }

        /**
         * Where a narration entry sits, in the same byte-weighted spine
         * coordinates as `bookProgress`, so the proximity check compares like
         * with like.
         */
        private fun spineProgress(entry: SmilEntry, epubPackage: EpubPackage, timeline: SmilTimeline): Double? =
            spinePlace(entry, epubPackage, timeline)?.let { (index, within) -> epubPackage.bookProgress(index, within) }

        /** The spine item a narration entry is in, and how far through that item's narration it begins. */
        private fun spinePlace(entry: SmilEntry, epubPackage: EpubPackage, timeline: SmilTimeline): Pair<Int, Double>? {
            val index = epubPackage.spine.indexOfFirst { it.href == entry.textHref }
            if (index < 0) return null
            var within = 0.0
            val span = timeline.spanOfDocumentContaining(entry)
            val time = timeline.bookTimeForFragment(entry.fragmentId, entry.textHref)
            if (span != null && time != null && span.duration > 0) {
                within = ((time - span.start) / span.duration).asProgression ?: 0.0
            }
            return index to within
        }

        /**
         * Where a stored mark is in the chapter as it reads now: a highlight by
         * its own words — the copy nearest the recorded offset, matched by
         * whitespace runs and whole words — and by the offset only when they
         * cannot be found; a bookmark the way a reading position is.
         */
        fun anchoredRange(annotation: Annotation, text: String, fragmentRanges: Map<String, TextRange> = emptyMap()): TextRange? {
            if (annotation.kind == Annotation.Kind.BOOKMARK) {
                return LocatorAnchoring.characterOffset(annotation.locator, text, fragmentRanges)?.let { TextRange(it, 0) }
            }
            val recorded = annotation.locator.locations?.charOffset
            LocatorAnchoring.nearestOccurrence(annotation.excerpt, text, recorded, annotation.locator.text?.before)
                ?.let { return it }
            // The words are not in the chapter any more: the recorded offset is
            // a better guess than painting the mark somewhere arbitrary.
            if (recorded == null || recorded < 0) return null
            return TextRange(recorded, annotation.excerpt.length)
        }

        /** Every stylesheet the book declares, parsed, keyed by archive path. */
        fun styleSheets(epubPackage: EpubPackage): Map<String, EpubStyleSheet> {
            val sheets = mutableMapOf<String, EpubStyleSheet>()
            for (href in EpubFontResolver.stylesheets(epubPackage)) {
                val data = try {
                    epubPackage.archive.read(href)
                } catch (_: Exception) {
                    continue
                }
                val css = decodeCss(data)
                val sheet = EpubStyleSheet().adding(css)
                if (!sheet.isEmpty) sheets[href] = sheet
            }
            return sheets
        }

        private fun decodeCss(data: ByteArray): String {
            val decoder = Charsets.UTF_8.newDecoder()
            return try {
                decoder.decode(java.nio.ByteBuffer.wrap(data)).toString()
            } catch (_: java.nio.charset.CharacterCodingException) {
                String(data, Charsets.ISO_8859_1)
            }
        }

        /** Search hits in one spine item, read and parsed with its images so offsets match the laid-out chapter. */
        private fun hits(needle: String, epubPackage: EpubPackage, item: EpubPackage.SpineItem, index: Int, style: ReaderStyle): List<BookSearch.Hit> {
            val images = ArchiveImageSource(epubPackage.archive)
            val parsed = try {
                ChapterParser(style, loadImage = { images.image(it) }).parse(epubPackage.archive.read(item.href), item.href)
            } catch (_: Exception) {
                return emptyList()
            }
            val navigation = epubPackage.navigation.filter { it.href == item.href }
            return BookSearch.hits(
                needle = needle,
                haystack = parsed.text,
                chapterIndex = index,
                chapterTitle = navigation.firstOrNull()?.title ?: "Chapter ${index + 1}",
                navigation = navigation,
                fragmentRanges = parsed.fragmentRanges,
            )
        }
    }
}

/** Hands a reader's snapshot to the one publisher. */
internal fun ReadingSnapshot.publish(book: Book, session: Session?, publisher: CurrentBookPublisher) {
    publisher.publish(
        book = book,
        session = session,
        progress = progress,
        chapter = chapter,
        remaining = remaining,
        isPlaying = isPlaying,
        candidate = CurrentBookPublisher.Owner.Reading(book.uuid),
    )
}
