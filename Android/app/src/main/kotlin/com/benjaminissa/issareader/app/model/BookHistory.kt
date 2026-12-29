package com.benjaminissa.issareader.app.model

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.benjaminissa.issareader.app.reader.ReaderHistory
import com.benjaminissa.issareader.app.reader.goBack
import com.benjaminissa.issareader.app.reader.historyPlaceOfVoice
import com.benjaminissa.issareader.app.reader.historyPlace
import com.benjaminissa.issareader.core.model.Book
import com.benjaminissa.issareader.core.model.StoredPosition
import com.benjaminissa.issareader.core.store.LibraryStore
import com.benjaminissa.issareader.core.sync.HistoryEvent
import com.benjaminissa.issareader.core.sync.HistoryKeeping
import com.benjaminissa.issareader.core.sync.HistoryMode
import com.benjaminissa.issareader.core.sync.HistoryPlace
import com.benjaminissa.issareader.core.sync.HistoryRecorder
import com.benjaminissa.issareader.core.sync.HistorySource
import com.benjaminissa.issareader.core.sync.ProgressService
import com.benjaminissa.issareader.playback.AudiobookCoordinator
import com.benjaminissa.issareader.playback.ChapterNaming
import com.benjaminissa.issareader.playback.ControlSurface
import com.benjaminissa.issareader.playback.ListenerMove
import com.benjaminissa.issareader.playback.PlaybackDriving
import com.benjaminissa.issareader.playback.SleepTimer
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlin.math.abs

/**
 * Sync history: where the reader has been in each book, and the way back.
 *
 * What there is to tell comes from four places, and each has one hook: the
 * player ([NowPlayingController], which every engine attaches to), an open
 * reader ([ReaderHistory]), the server's answers ([serverAnswered]) and the
 * way back itself ([goBack]). [recorder] decides what is worth a line.
 *
 * On this device only. Nothing here is sent anywhere.
 */
class BookHistory internal constructor(private val app: AppModel) {
    /** What the reader chose to have kept. Handed over at launch. */
    var keeping: () -> HistoryKeeping = { HistoryKeeping() }

    /** The device's own store, for the reader's own books. Handed over with the local library. */
    var localStore: () -> LibraryStore? = { null }

    /** Moves on whenever a line is written, for a list on screen to read again. */
    var revision: Int by mutableIntStateOf(0)
        private set

    /** The time, in milliseconds since 1970. A test seam. */
    internal var now: () -> Double = { ProgressService.now() }

    val recorder = HistoryRecorder(
        scope = app.scope, store = ::store, keeping = { keeping() }, now = { now() }, onChange = { revision += 1 },
    )

    private fun store(bookUuid: String): LibraryStore? =
        if (bookUuid in app.localBookUuids()) localStore() else app.historyStore

    /** Whether a place is being gone back to: the moves that makes are not the listener's. */
    private var isGoingBack = false

    // The player

    /** Where an engine is, now. Null for a book whose place cannot be named. */
    private fun place(coordinator: PlaybackDriving, book: Book): HistoryPlace? {
        if (coordinator !is AudiobookCoordinator) return app.openReader(book.uuid)?.historyPlaceOfVoice()
        val (locator, anchor) = app.listeningPlace(coordinator) ?: return null
        val now = coordinator.bookProgress * coordinator.totalDuration
        return HistoryPlace(
            locator = locator,
            audioHref = anchor?.audioHref,
            audioOffset = anchor?.offset,
            chapter = coordinator.chapterTitle.takeIf(ChapterNaming::isDisplayable),
            clock = if (now.isFinite()) maxOf(0.0, now - (coordinator.chapterSpan?.start ?: 0.0)) else null,
            progress = coordinator.bookProgress,
        )
    }

    private fun source(): HistorySource =
        if (app.nowPlayingController?.remote?.activeSurface == ControlSurface.CAR) HistorySource.CAR else HistorySource.DEVICE

    /** Reading along is having the page in front of one while the voice goes; a phone locked on the bedside table is listening. */
    private fun modeOfVoice(bookUuid: String): HistoryMode =
        if (app.isReading(bookUuid) && source() == HistorySource.DEVICE) HistoryMode.READING_ALONG else HistoryMode.LISTENING

    internal fun rateChanged(coordinator: PlaybackDriving, book: Book, isPlaying: Boolean) {
        if (isGoingBack) return
        val place = place(coordinator, book) ?: return
        if (isPlaying) {
            recorder.started(book.uuid, modeOfVoice(book.uuid), source(), place)
        } else {
            recorder.paused(book.uuid, modeOfVoice(book.uuid), source(), place)
        }
    }

    internal fun aboutToMove(coordinator: PlaybackDriving, book: Book, move: ListenerMove) {
        if (isGoingBack) return
        val place = place(coordinator, book) ?: return
        val mode = modeOfVoice(book.uuid)
        when (move) {
            is ListenerMove.Skip -> recorder.skipping(book.uuid, move.seconds, mode, source(), place)
            is ListenerMove.Chapter ->
                recorder.moving(book.uuid, move.title.takeIf(ChapterNaming::isDisplayable) ?: "another chapter", mode, source(), place)
            ListenerMove.Scrub -> recorder.moving(book.uuid, null, mode, source(), place)
        }
    }

    internal fun sleepTimerSet(coordinator: PlaybackDriving, book: Book, timer: SleepTimer.Mode) {
        val place = place(coordinator, book) ?: return
        recorder.sleepTimerSet(
            book.uuid, (timer as? SleepTimer.Mode.Duration)?.seconds, modeOfVoice(book.uuid), source(), place,
        )
    }

    internal fun sleepTimerEnded(coordinator: PlaybackDriving, book: Book) {
        val place = place(coordinator, book) ?: return
        recorder.sleepTimerEnded(book.uuid, modeOfVoice(book.uuid), source(), place)
    }

    /** The audiobook's writer has just written where it is. */
    internal fun passing(coordinator: AudiobookCoordinator, book: Book) {
        val place = place(coordinator, book) ?: return
        recorder.passing(book.uuid, modeOfVoice(book.uuid), source(), place)
    }

    // The reader

    /**
     * What an open book tells of itself.
     *
     * @param isCurrent whether the account the book was opened under is still
     *   the one signed in. Its screen closes after the next one has arrived,
     *   and closing is a line.
     */
    internal fun ofReader(bookUuid: String, isCurrent: () -> Boolean): ReaderHistory = object : ReaderHistory {
        private val isPlaying: Boolean get() = app.openReader(bookUuid)?.isPlaying == true

        private fun mode() = if (isPlaying) modeOfVoice(bookUuid) else HistoryMode.READING

        private fun from() = if (isPlaying) source() else HistorySource.DEVICE

        override fun opened(place: HistoryPlace): (HistoryPlace) -> Unit =
            if (isCurrent()) recorder.opened(bookUuid, place) else { _ -> }
        override fun closed(place: HistoryPlace) {
            if (isCurrent()) recorder.closed(bookUuid, place)
        }
        override fun moving(destination: String, place: HistoryPlace) {
            if (isCurrent() && !isGoingBack) recorder.moving(bookUuid, destination, mode(), from(), place)
        }
        override fun passing(place: HistoryPlace) {
            if (isCurrent()) recorder.passing(bookUuid, mode(), from(), place)
        }
    }

    // The server

    /**
     * What a server's answer did to the places here, for the books it was
     * asked about.
     *
     * A place another device wrote takes over from an older one here without a
     * word: this is the word. And one older than the place here is told too,
     * unless it is only this device's own last-sent place, which every refresh
     * brings back until the next one has gone.
     *
     * @param askedAt when the question went out, in milliseconds since 1970: a
     *   place this device delivered while the answer was on its way is newer
     *   than the answer, and not a disagreement.
     */
    internal fun serverAnswered(before: List<Book>, answer: List<Book>, after: List<Book>, askedAt: Double) {
        val store = app.historyStore ?: return
        val generation = app.catalogueGeneration
        val held = before.associateBy { it.uuid }
        val now = after.associateBy { it.uuid }
        val told = answer.mapNotNull { book -> book.position?.let { book.uuid to it } }
        app.scope.launch {
            val known = runCatchingCancellable { store.serverPlaces() } ?: return@launch
            // Another account's by now, with the same books.
            if (app.catalogueGeneration != generation) return@launch
            val fresh = mutableMapOf<String, Double>()
            for ((uuid, theirs) in told) {
                val last = known[uuid]
                if (last != null && last.at > askedAt) continue
                if (last?.stamp == theirs.timestamp) continue
                fresh[uuid] = theirs.timestamp
                // A book new to this device has no history to interrupt.
                val mine = held[uuid] ?: continue
                val position = mine.position
                val kept = now[uuid]?.position ?: continue
                // Told again of a place the reader is at already.
                if (position != null && isSame(position, theirs)) continue
                when {
                    kept.timestamp == theirs.timestamp && position?.timestamp != theirs.timestamp ->
                        recorder.serverMoved(uuid, place(theirs), position?.let(::place))
                    // Told only once the server's own place has been known
                    // here: before that, an older one is no news.
                    last != null && position != null && theirs.timestamp < position.timestamp && kept.timestamp == position.timestamp ->
                        recorder.keptOwnPlace(uuid, place(position), place(theirs))
                }
            }
            // As of the question, which is all the answer can speak for: one
            // asked since, and answered while this was written, is newer.
            if (fresh.isNotEmpty()) runCatchingCancellable { store.setServerPlaces(fresh, at = askedAt) }
        }
    }

    /**
     * The same, where the server was asked for one book's place alone: as the
     * book opens, which goes to whichever place wins without asking.
     */
    internal fun serverPlaced(bookUuid: String, theirs: StoredPosition?) {
        val book = app.books.firstOrNull { it.uuid == bookUuid } ?: return
        theirs ?: return
        val answer = book.copy(position = theirs)
        serverAnswered(listOf(book), listOf(answer), listOf(book.reconciled(answer)), ProgressService.now())
    }

    private fun place(position: StoredPosition): HistoryPlace = HistoryPlace(
        locator = position.locator, chapter = position.locator.title, progress = position.locator.totalProgression,
    )

    private fun isSame(one: StoredPosition, other: StoredPosition): Boolean {
        val a = one.locator.totalProgression ?: return false
        val b = other.locator.totalProgression ?: return false
        return one.locator.href == other.locator.href && abs(a - b) < 0.0005
    }

    // Reading it

    suspend fun events(bookUuid: String): List<HistoryEvent> =
        store(bookUuid)?.let { store -> runCatchingCancellable { store.history(bookUuid) } } ?: emptyList()

    /** Whether a book's place has reached its server, as the page says it. */
    sealed interface Standing {
        /** A book with no server has nobody to be up to date with. */
        data object NoServer : Standing

        /** @property at when the place the server holds was written, in milliseconds since 1970; null for a book never placed. */
        data class UpToDate(val at: Double?) : Standing

        /** @property since the stamp of the place the server was last known to have; what came after it is waiting. */
        data class Waiting(val since: Double?) : Standing
    }

    suspend fun standing(bookUuid: String): Standing {
        val store = app.historyStore
        if (store == null || bookUuid in app.localBookUuids()) return Standing.NoServer
        val position = app.books.firstOrNull { it.uuid == bookUuid }?.position
        val last = runCatchingCancellable { store.serverPlaces() }?.get(bookUuid)?.stamp
        val waiting = position?.unchecked == true || runCatchingCancellable { app.hasUnsentPlace(bookUuid) } == true
        return if (waiting) Standing.Waiting(last) else Standing.UpToDate(position?.timestamp)
    }

    /** Deletes one book's history, or all of it. */
    suspend fun clear(bookUuid: String? = null) {
        recorder.settle()
        if (bookUuid != null) {
            store(bookUuid)?.let { store -> runCatchingCancellable { store.clearHistory(bookUuid) } }
        } else {
            for (store in listOfNotNull(app.historyStore, localStore())) {
                runCatchingCancellable { store.clearHistory() }
                store.clearHistoryElsewhere()
            }
        }
        recorder.forget(bookUuid)
        dismissReturned()
        revision += 1
    }

    /**
     * An account is leaving: what it did is written before its rows are
     * deleted, or they would be written after.
     */
    internal suspend fun accountIsLeaving() {
        dismissReturned()
        recorder.settle()
        recorder.forget()
    }

    // Going back

    /**
     * A way back just taken, for the "Undo" beside it.
     *
     * @property heard where the audiobook was, and [read] the page: a book with
     *   both has a place in each.
     * @property at when, by [now].
     */
    data class Returned(val bookUuid: String, val to: HistoryPlace, val heard: HistoryPlace?, val read: HistoryPlace?, val at: Double)

    private var offerEnds: Job? = null

    var returned: Returned? by mutableStateOf(null)
        private set

    /** The book a way back was asked for in and not found, to say so. */
    var couldNotReturn: String? by mutableStateOf(null)
        private set

    /** Whether there is a server to reach just now. */
    val isOnline: Boolean get() = app.reachability.isOnline.value

    /** [goBack], on the app's own scope: the sheet it was asked from is closing. */
    fun goBackSoon(bookUuid: String, to: HistoryPlace) {
        dismissReturned()
        app.scope.launch {
            if (goBack(bookUuid, to)) return@launch
            couldNotReturn = bookUuid
            endOfferInTime()
        }
    }

    private fun endOfferInTime() {
        offerEnds?.cancel()
        offerEnds = app.scope.launch {
            delay(OFFER_MILLIS.toLong())
            returned = null
            couldNotReturn = null
        }
    }

    /** Whether a place not found in the audiobook may yet be in the book's pages, which are not open to look in. */
    fun mayBeInThePages(bookUuid: String): Boolean =
        app.listeningBook?.let { it.uuid == bookUuid && it.isReadable } == true && app.openReader(bookUuid) == null

    fun undoSoon() {
        app.scope.launch { undo() }
    }

    /** Where the audiobook of a book is now, if it is in the player. */
    private fun heardPlace(bookUuid: String): HistoryPlace? {
        val listening = app.listening ?: return null
        return app.listeningBook?.takeIf { it.uuid == bookUuid }?.let { place(listening, it) }
    }

    /** Where its page is, if it is open. */
    private fun readPlace(bookUuid: String): HistoryPlace? {
        val reader = app.openReader(bookUuid) ?: return null
        return if (reader.isPlaying) reader.historyPlaceOfVoice() else reader.placeToSave()?.let(reader::historyPlace)
    }

    /**
     * Takes the book back to a place in its history, and leaves a way to undo
     * it: the reader chose the place, and it is saved as chosen.
     *
     * @return false when the book would not go there.
     */
    suspend fun goBack(bookUuid: String, to: HistoryPlace): Boolean {
        val heard = heardPlace(bookUuid)
        val read = readPlace(bookUuid)
        // An audiobook left paused stays in the player while its reader turns
        // pages: the place they are leaving is the one in front of them.
        val isAudiobooks = heard != null && (app.listening?.player?.isPlaying == true || !app.isReading(bookUuid))
        val from = (if (isAudiobooks) heard ?: read else read ?: heard) ?: return false
        val mode = if (isAudiobooks || app.openReader(bookUuid)?.isPlaying == true) modeOfVoice(bookUuid) else HistoryMode.READING
        val source = if (mode == HistoryMode.READING) HistorySource.DEVICE else source()
        if (!move(bookUuid, heard = to, read = to)) return false
        recorder.wentBack(bookUuid, from, mode, source)
        playing(bookUuid)?.let { (coordinator, book) -> rateChanged(coordinator, book, isPlaying = true) }
        returned = Returned(bookUuid, to, heard, read, now())
        endOfferInTime()
        return true
    }

    /** Puts the book where it was before the last way back, which then never was. */
    suspend fun undo() {
        val last = returned ?: return
        dismissReturned()
        // A device asleep counts no time, and its clock does.
        if (now() - last.at > OFFER_MILLIS) return
        if (move(last.bookUuid, last.heard, last.read)) recorder.tookBackGoingBack(last.bookUuid, playing(last.bookUuid) != null)
    }

    /** What is playing a book aloud now, if anything is. */
    private fun playing(bookUuid: String): Pair<PlaybackDriving, Book>? {
        val listening = app.listening
        val book = app.listeningBook
        if (listening != null && book?.uuid == bookUuid) return if (listening.player.isPlaying) listening to book else null
        val reader = app.openReader(bookUuid) ?: return null
        return reader.readalong?.takeIf { it.player.isPlaying }?.let { it to reader.book }
    }

    fun dismissReturned() {
        offerEnds?.cancel()
        returned = null
        couldNotReturn = null
    }

    /** Moves the audiobook, and the page where it is open: the two would otherwise save over each other. */
    private suspend fun move(bookUuid: String, heard: HistoryPlace?, read: HistoryPlace?): Boolean {
        isGoingBack = true
        try {
            val hasHeard = heard != null && app.listeningBook?.uuid == bookUuid && app.returnListening(heard)
            val hasRead = read != null && app.openReader(bookUuid)?.goBack(read) == true
            return hasHeard || hasRead
        } finally {
            isGoingBack = false
        }
    }

    companion object {
        /**
         * How long the offer to undo stands. The words on screen go sooner.
         * This is for the ones that went with their screen, and would be there
         * again when the book is next opened, with a place long left.
         */
        const val OFFER_MILLIS: Double = 60.0 * 1000
    }
}
