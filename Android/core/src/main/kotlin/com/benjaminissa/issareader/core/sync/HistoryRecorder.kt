package com.benjaminissa.issareader.core.sync

import com.benjaminissa.issareader.core.diagnostics.IssaLog
import com.benjaminissa.issareader.core.store.LibraryStore
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlin.math.abs
import kotlin.math.sign

/**
 * Writes down where the reader was, whenever they might want to go back.
 *
 * Told of everything and keeps what matters: a start that found the book
 * already playing is no start, a second skip made on the heels of the first is
 * the same skip going further, and a place only a few seconds on from the last
 * line is not a line of its own.
 *
 * One line of rows for one store at a time, in the order they happened, however
 * long the disk takes. Main-thread only, as its callers are.
 *
 * @param store where a book's lines are kept: the server's own file for a
 *   server's book, the device's for the reader's own. Null when there is none,
 *   and then nothing is kept.
 * @param keeping what the reader has chosen to have kept, read each time.
 * @param now the time, in milliseconds since 1970.
 * @param onChange told once a book's lines have changed, for a list on screen.
 */
class HistoryRecorder(
    private val scope: CoroutineScope,
    private val store: (bookUuid: String) -> LibraryStore?,
    private val keeping: () -> HistoryKeeping,
    private val now: () -> Double = { ProgressService.now() },
    private val onChange: (bookUuid: String) -> Unit = {},
) {
    /** A row that may yet be added to: the skip or the jump just made. */
    private class Row(var event: HistoryEvent, var id: Long = 0)

    /** What one book was last heard doing. */
    private class Book {
        var isPlaying = false
        var lastAt: Double? = null
        var lastProgress: Double? = null
        var move: Row? = null
    }

    private val books = mutableMapOf<String, Book>()
    private var tail: Job? = null

    private fun book(uuid: String) = books.getOrPut(uuid) { Book() }

    // What the reader did

    fun started(bookUuid: String, mode: HistoryMode, source: HistorySource, place: HistoryPlace) {
        val book = book(bookUuid)
        if (book.isPlaying) return
        book.isPlaying = true
        keep(HistoryEvent(bookUuid, now(), HistoryEvent.Kind.STARTED, place, mode, source))
    }

    fun paused(bookUuid: String, mode: HistoryMode, source: HistorySource, place: HistoryPlace) {
        val book = book(bookUuid)
        if (!book.isPlaying) return
        book.isPlaying = false
        keep(HistoryEvent(bookUuid, now(), HistoryEvent.Kind.PAUSED, place, mode, source))
    }

    /** @return to be told where that was more exactly: a page's number can take a moment to be known. */
    fun opened(bookUuid: String, place: HistoryPlace): (HistoryPlace) -> Unit {
        val row = keep(HistoryEvent(bookUuid, now(), HistoryEvent.Kind.OPENED, place)) ?: return {}
        return { exactly ->
            row.event = row.event.copy(place = exactly)
            amend(row)
        }
    }

    fun closed(bookUuid: String, place: HistoryPlace) {
        keep(HistoryEvent(bookUuid, now(), HistoryEvent.Kind.CLOSED, place))
    }

    /**
     * The place a skip is about to leave.
     *
     * Skips pressed one after another the same way are one: the place is the
     * one before the first of them, and the distance all of them together.
     */
    fun skipping(bookUuid: String, seconds: Double, mode: HistoryMode, source: HistorySource, place: HistoryPlace) {
        val book = book(bookUuid)
        val at = now()
        val last = book.move
        val lastSeconds = last?.event?.seconds
        if (last != null && lastSeconds != null && lastSeconds.sign == seconds.sign && at - (book.lastAt ?: 0.0) < TOGETHER_MILLIS) {
            book.lastAt = at
            last.event = last.event.copy(seconds = lastSeconds + seconds)
            amend(last)
            return
        }
        keep(HistoryEvent(bookUuid, at, HistoryEvent.Kind.BEFORE_SKIP, place, mode, source, seconds = seconds), amendable = true)
    }

    /**
     * The place a jump is about to leave.
     *
     * A jump into another chapter lands twice, on the chapter and then on the
     * place in it, and a scrubber dragged back and forth is one search for a
     * place: what counts is where the reader was before any of it.
     *
     * @param destination where to, to follow "Before going to"; null for a drag
     *   along the scrubber, which has no name for where it ends.
     */
    fun moving(bookUuid: String, destination: String?, mode: HistoryMode, source: HistorySource, place: HistoryPlace) {
        val book = book(bookUuid)
        val at = now()
        val last = book.move
        if (last != null && last.event.kind == HistoryEvent.Kind.BEFORE_MOVE && at - (book.lastAt ?: 0.0) < TOGETHER_MILLIS) {
            book.lastAt = at
            if (destination != null && destination != last.event.name) {
                last.event = last.event.copy(name = destination)
                amend(last)
            }
            return
        }
        keep(HistoryEvent(bookUuid, at, HistoryEvent.Kind.BEFORE_MOVE, place, mode, source, name = destination), amendable = true)
    }

    /** @param seconds how long for, or null for the end of the chapter. */
    fun sleepTimerSet(bookUuid: String, seconds: Double?, mode: HistoryMode, source: HistorySource, place: HistoryPlace) {
        keep(HistoryEvent(bookUuid, now(), HistoryEvent.Kind.SLEEP_SET, place, mode, source, seconds = seconds))
    }

    /** The timer ran out, which is also what stopped the book: that is one line and not two. */
    fun sleepTimerEnded(bookUuid: String, mode: HistoryMode, source: HistorySource, place: HistoryPlace) {
        val kept = keeping()
        if (!kept.sleepTimer) return paused(bookUuid, mode, source, place)
        book(bookUuid).isPlaying = false
        keep(HistoryEvent(bookUuid, now(), HistoryEvent.Kind.SLEEP_ENDED, place, mode, source))
    }

    /** Where the book is now: a line, once it has moved for five minutes with none. */
    fun passing(bookUuid: String, mode: HistoryMode, source: HistorySource, place: HistoryPlace) {
        val book = book(bookUuid)
        val at = now()
        val last = book.lastAt
        if (last == null) {
            // The first word of this book since the app started, with its
            // start not kept: five minutes from here.
            book.lastAt = at
            book.lastProgress = place.progress
            return
        }
        if (at - last < TICK_MILLIS) return
        val before = book.lastProgress
        val progress = place.progress
        if (before != null && progress != null && abs(progress - before) < 1e-9) return
        keep(HistoryEvent(bookUuid, at, HistoryEvent.Kind.TICK, place, mode, source))
    }

    // What the server did

    /**
     * Another device's place took over from the one here.
     *
     * @param before the place it took over from, null when there was none.
     */
    fun serverMoved(bookUuid: String, to: HistoryPlace, before: HistoryPlace?, source: HistorySource = HistorySource.OTHER) {
        val at = now()
        if (before != null) keep(HistoryEvent(bookUuid, at, HistoryEvent.Kind.PLACE_BEFORE, before, source = source))
        keep(HistoryEvent(bookUuid, at, HistoryEvent.Kind.SERVER_PLACE, to, source = source))
    }

    /** The server turned out to hold an older place than this device, which kept its own. */
    fun keptOwnPlace(bookUuid: String, kept: HistoryPlace, theirs: HistoryPlace) {
        val at = now()
        keep(HistoryEvent(bookUuid, at, HistoryEvent.Kind.SERVER_OLDER, theirs, source = HistorySource.OTHER))
        keep(HistoryEvent(bookUuid, at, HistoryEvent.Kind.KEPT_PLACE, kept, source = HistorySource.OTHER))
    }

    // Going back

    /**
     * The reader went back to a place in the list, from this one.
     *
     * A voice that went with them is said to start there, by the [started]
     * that follows: what they hear from now on is a sitting of its own.
     */
    fun wentBack(bookUuid: String, from: HistoryPlace, mode: HistoryMode, source: HistorySource) {
        keep(HistoryEvent(bookUuid, now(), HistoryEvent.Kind.WENT_BACK, from, mode, source))
        book(bookUuid).isPlaying = false
    }

    /**
     * They changed their mind: the last way back never was, nor the start at
     * the end of it.
     *
     * @param isPlaying whether the voice goes on, where they were before.
     */
    fun tookBackGoingBack(bookUuid: String, isPlaying: Boolean) {
        book(bookUuid).isPlaying = isPlaying
        enqueue(bookUuid) { store ->
            val lines = store.history(bookUuid)
            val went = lines.lastOrNull { it.kind == HistoryEvent.Kind.WENT_BACK } ?: return@enqueue
            store.deleteHistory(went.id)
            for (line in lines) if (line.id > went.id && line.kind == HistoryEvent.Kind.STARTED) store.deleteHistory(line.id)
        }
    }

    /** Forgets what one book, or every book, was doing, when its lines have been deleted. */
    fun forget(bookUuid: String? = null) {
        val books = if (bookUuid == null) books.values else listOfNotNull(books[bookUuid])
        for (book in books) book.move = null
    }

    /** Waits for everything told so far to be on disk. */
    suspend fun settle() {
        tail?.join()
    }

    // Keeping

    private fun keep(event: HistoryEvent, amendable: Boolean = false): Row? {
        val book = book(event.bookUuid)
        // A different line ends the skip or the jump: the next one is its own.
        book.move = null
        if (!keeping().keeps(event.kind)) return null
        // Another device's news says nothing of when this one last wrote.
        if (event.kind !in SERVERS_KINDS) {
            book.lastAt = event.at
            book.lastProgress = event.place.progress
        }
        val row = Row(event)
        if (amendable) book.move = row
        enqueue(event.bookUuid) { store ->
            row.id = store.addHistory(row.event)
            if (event.kind == HistoryEvent.Kind.STARTED || event.kind == HistoryEvent.Kind.OPENED) {
                store.pruneHistory(before = event.at - KEPT_MILLIS, perBook = MOST_PER_BOOK)
            }
        }
        return row
    }

    private fun amend(row: Row) {
        enqueue(row.event.bookUuid) { store -> if (row.id != 0L) store.updateHistory(row.event.copy(id = row.id)) }
    }

    private fun enqueue(bookUuid: String, work: suspend (LibraryStore) -> Unit) {
        val store = store(bookUuid) ?: return
        val previous = tail
        tail = scope.launch {
            previous?.join()
            try {
                work(store)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                // A line lost is a line lost: nothing the reader does waits on it.
                IssaLog.failure("history not kept", e, mapOf("book" to bookUuid))
                return@launch
            }
            onChange(bookUuid)
        }
    }

    companion object {
        /** A quiet place is kept this often. */
        const val TICK_MILLIS: Double = 5.0 * 60 * 1000

        /** Presses this close together are one. */
        const val TOGETHER_MILLIS: Double = 10.0 * 1000

        /** How long a line is kept. */
        const val KEPT_MILLIS: Double = 30.0 * 24 * 60 * 60 * 1000

        /** The most lines kept for one book: more than eighty hours of listening. */
        const val MOST_PER_BOOK: Int = 1000

        private val SERVERS_KINDS = setOf(
            HistoryEvent.Kind.SERVER_PLACE, HistoryEvent.Kind.PLACE_BEFORE,
            HistoryEvent.Kind.KEPT_PLACE, HistoryEvent.Kind.SERVER_OLDER,
        )
    }
}
