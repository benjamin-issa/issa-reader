package com.benjaminissa.issareader.core.sync

import java.util.Locale
import kotlin.math.abs
import kotlin.math.roundToInt

/** One line under a session: a place to go back to, and what happened there. */
data class HistoryMoment(
    val event: HistoryEvent,
    /** For a pause that was followed by a start: how long it lasted, in seconds. */
    val pausedFor: Double? = null,
) {
    val id: Long get() = event.id
    val at: Double get() = event.at
    val place: HistoryPlace get() = event.place

    /** A place kept every five minutes, which says when and where and nothing else. */
    val isQuiet: Boolean get() = event.kind == HistoryEvent.Kind.TICK
}

/**
 * A stretch of reading or listening, or one thing the server did.
 *
 * @property moments newest first.
 */
data class HistorySession(
    val kind: Kind,
    val source: HistorySource,
    val moments: List<HistoryMoment>,
) {
    enum class Kind {
        READ,
        LISTENED,
        READ_ALONG,

        /** Another device's place arrived. */
        SERVER,

        /** The server's place was older, and this device kept its own. */
        KEPT,
        WENT_BACK,
    }

    val id: Long get() = moments.last().id
    val start: Double get() = moments.last().at
    val end: Double get() = moments.first().at
    val usedSleepTimer: Boolean
        get() = moments.any { it.event.kind == HistoryEvent.Kind.SLEEP_SET || it.event.kind == HistoryEvent.Kind.SLEEP_ENDED }
}

/**
 * A book's lines, put together the way its reader would tell them: "I listened
 * for an hour last night, and the sleep timer stopped it."
 */
object HistorySessions {
    /** A book left alone for longer than this was put down. */
    const val PAUSE_MILLIS: Double = 5.0 * 60 * 1000

    /** And a page left open for longer than this with no move made on it: the time a slow page takes, and more. */
    const val SILENCE_MILLIS: Double = 12.0 * 60 * 1000

    /**
     * The longest a sitting goes without a line, where the reader chose to
     * have few of them kept. More than this is a night in between.
     */
    const val NIGHT_MILLIS: Double = 4.0 * 60 * 60 * 1000

    /** A pause shorter than this is the audio changing files, or a slip of the thumb. */
    const val BLINK_MILLIS: Double = 5.0 * 1000

    /** @return the sessions, newest first. */
    fun of(events: List<HistoryEvent>): List<HistorySession> {
        val sessions = mutableListOf<HistorySession>()
        var open = mutableListOf<HistoryEvent>()
        fun close() {
            session(open)?.let(sessions::add)
            open = mutableListOf()
        }
        for (event in events.sortedWith(compareBy({ it.at }, { it.id }))) {
            val last = open.lastOrNull()
            if (last != null && !belongTogether(last, event)) close()
            open.add(event)
        }
        close()
        return sessions.asReversed()
    }

    private fun kind(event: HistoryEvent): HistorySession.Kind = when (event.kind) {
        HistoryEvent.Kind.SERVER_PLACE, HistoryEvent.Kind.PLACE_BEFORE -> HistorySession.Kind.SERVER
        HistoryEvent.Kind.KEPT_PLACE, HistoryEvent.Kind.SERVER_OLDER -> HistorySession.Kind.KEPT
        HistoryEvent.Kind.WENT_BACK -> HistorySession.Kind.WENT_BACK
        else -> when (event.mode) {
            HistoryMode.READING -> HistorySession.Kind.READ
            HistoryMode.LISTENING -> HistorySession.Kind.LISTENED
            HistoryMode.READING_ALONG -> HistorySession.Kind.READ_ALONG
        }
    }

    private fun belongTogether(last: HistoryEvent, next: HistoryEvent): Boolean {
        val before = kind(last)
        val after = kind(next)
        val gap = next.at - last.at
        return when (after) {
            // The two halves of one arrival are written together.
            HistorySession.Kind.SERVER, HistorySession.Kind.KEPT -> before == after && gap < 1000
            HistorySession.Kind.WENT_BACK -> false
            else -> {
                // What the server did, and a way back, end where they end.
                // Reading along is reading with the voice on, and listening with
                // the page up: the voice stops and starts, and the phone goes
                // into a pocket, as its reader pleases.
                val same = before in SITTINGS && (before == after || HistorySession.Kind.READ_ALONG in setOf(before, after))
                last.source == next.source && same && when {
                    last.kind in STOPS -> gap <= PAUSE_MILLIS
                    // Begun again with no word of its having stopped: the app
                    // went away in between.
                    (next.kind == HistoryEvent.Kind.STARTED && before == after) || next.kind == HistoryEvent.Kind.OPENED -> gap <= PAUSE_MILLIS
                    // Audio that was going is still the same audio, however
                    // few lines the reader chose to have kept of it.
                    last.mode != HistoryMode.READING -> gap <= NIGHT_MILLIS
                    // A book closed was read until then, unless its quiet
                    // places are kept and had stopped coming.
                    next.kind == HistoryEvent.Kind.CLOSED && last.kind != HistoryEvent.Kind.TICK -> gap <= NIGHT_MILLIS
                    else -> gap <= SILENCE_MILLIS
                }
            }
        }
    }

    private val SITTINGS = setOf(HistorySession.Kind.READ, HistorySession.Kind.LISTENED, HistorySession.Kind.READ_ALONG)
    private val STOPS = setOf(HistoryEvent.Kind.PAUSED, HistoryEvent.Kind.CLOSED, HistoryEvent.Kind.SLEEP_ENDED)

    /** One session, its short pauses folded into one line each. Null for a book opened and shut again. */
    private fun session(events: List<HistoryEvent>): HistorySession? {
        val first = events.firstOrNull() ?: return null
        val moments = mutableListOf<HistoryMoment>()
        for ((index, event) in events.withIndex()) {
            val previous = events.getOrNull(index - 1)
            if (event.kind == HistoryEvent.Kind.STARTED && previous?.kind == HistoryEvent.Kind.PAUSED) {
                moments.removeAt(moments.lastIndex)
                val gap = event.at - previous.at
                if (gap >= BLINK_MILLIS) moments.add(HistoryMoment(previous, pausedFor = gap / 1000))
                continue
            }
            moments.add(HistoryMoment(event))
        }
        val opensOnly = events.all { it.kind == HistoryEvent.Kind.OPENED || it.kind == HistoryEvent.Kind.CLOSED }
        if (moments.isEmpty() || (opensOnly && samePlace(events.first().place, events.last().place))) return null
        return HistorySession(kindOf(events), first.source, moments.asReversed())
    }

    /** What most of a session was: listening that began with a glance at the page is listening. */
    private fun kindOf(events: List<HistoryEvent>): HistorySession.Kind {
        val own = kind(events.first())
        if (own !in setOf(HistorySession.Kind.READ, HistorySession.Kind.LISTENED, HistorySession.Kind.READ_ALONG)) return own
        val heard = events.count { it.mode == HistoryMode.LISTENING }
        val along = events.count { it.mode == HistoryMode.READING_ALONG }
        return when {
            heard == 0 && along == 0 -> HistorySession.Kind.READ
            heard >= along -> HistorySession.Kind.LISTENED
            else -> HistorySession.Kind.READ_ALONG
        }
    }

    private fun samePlace(one: HistoryPlace, other: HistoryPlace): Boolean {
        val a = one.progress ?: return one == other
        val b = other.progress ?: return false
        return abs(a - b) < 0.0005
    }

    /**
     * Where the reader last set a sleep timer that has since run out, while
     * going back there is still the likely thing to want.
     *
     * Not once they have gone back, or listened on for as long as makes a line,
     * or set another; and not after a day.
     */
    fun sleepTimerPlace(events: List<HistoryEvent>, now: Double): HistoryEvent? {
        val ordered = events.sortedWith(compareBy({ it.at }, { it.id }))
        val ended = ordered.lastOrNull { it.kind == HistoryEvent.Kind.SLEEP_ENDED } ?: return null
        if (now - ended.at > SLEEP_OFFER_MILLIS) return null
        val movedOn = setOf(
            HistoryEvent.Kind.TICK, HistoryEvent.Kind.WENT_BACK, HistoryEvent.Kind.SLEEP_SET, HistoryEvent.Kind.SERVER_PLACE,
        )
        if (ordered.any { (it.at > ended.at || (it.at == ended.at && it.id > ended.id)) && it.kind in movedOn }) return null
        return ordered.lastOrNull { it.kind == HistoryEvent.Kind.SLEEP_SET && it.at <= ended.at }
    }

    /** How long the way back to a sleep timer's place is offered. */
    const val SLEEP_OFFER_MILLIS: Double = 24.0 * 60 * 60 * 1000
}

/**
 * What the history says, in the words of the design. Times of day are left to
 * the screen, which knows the reader's clock.
 */
object HistoryWords {
    /**
     * A session's title.
     *
     * @param device what this one is called: "this phone".
     * @param car what drives it in a car: "Android Auto".
     * @param watch what the reader's watch is called: "your watch".
     */
    fun title(session: HistorySession, device: String, car: String, watch: String = "your watch"): String {
        val where = when (session.source) {
            HistorySource.CAR -> "with $car"
            HistorySource.WATCH -> "on $watch"
            HistorySource.DEVICE, HistorySource.OTHER -> "on $device"
        }
        return when (session.kind) {
            HistorySession.Kind.READ -> "Read $where"
            HistorySession.Kind.LISTENED -> "Listened $where"
            HistorySession.Kind.READ_ALONG -> "Read along $where"
            HistorySession.Kind.SERVER -> if (session.source == HistorySource.WATCH) "Listened on $watch" else "Updated from the server"
            HistorySession.Kind.KEPT -> "Server had an older place"
            HistorySession.Kind.WENT_BACK -> "You went back"
        }
    }

    /** What follows the time in a session's second line, if anything does. */
    fun aside(session: HistorySession): String? = when (session.kind) {
        HistorySession.Kind.SERVER -> if (session.source == HistorySource.OTHER) "another device" else null
        HistorySession.Kind.KEPT -> "kept yours"
        else -> null
    }

    /** A line's title; empty for a quiet one. */
    fun title(moment: HistoryMoment): String = when (moment.event.kind) {
        HistoryEvent.Kind.STARTED -> "Started"
        HistoryEvent.Kind.PAUSED -> moment.pausedFor?.let { "Paused for ${length(it)}" } ?: "Paused"
        HistoryEvent.Kind.OPENED -> "Opened the book"
        HistoryEvent.Kind.CLOSED -> "Closed the book"
        HistoryEvent.Kind.BEFORE_SKIP -> {
            val seconds = moment.event.seconds ?: 0.0
            "Before skipping ${if (seconds < 0) "back" else "ahead"} ${length(abs(seconds))}"
        }
        HistoryEvent.Kind.BEFORE_MOVE -> moment.event.name?.let { "Before going to ${shortChapter(it) ?: it}" } ?: "Before moving"
        HistoryEvent.Kind.SLEEP_SET ->
            moment.event.seconds?.let { "Sleep timer set, ${(it / 60).roundToInt()} min" } ?: "Sleep timer set, end of chapter"
        HistoryEvent.Kind.SLEEP_ENDED -> "Sleep timer ended"
        HistoryEvent.Kind.TICK -> ""
        HistoryEvent.Kind.SERVER_PLACE -> "New place"
        HistoryEvent.Kind.PLACE_BEFORE, HistoryEvent.Kind.WENT_BACK -> "Your place before"
        HistoryEvent.Kind.KEPT_PLACE -> "Kept your place"
        HistoryEvent.Kind.SERVER_OLDER -> "Place on the server"
    }

    /** "45 s", "2 min", "1 hr 5 min": near enough for a pause or a skip. */
    fun length(seconds: Double): String {
        if (seconds < 100) return "${seconds.roundToInt()} s"
        val minutes = (seconds / 60).roundToInt()
        if (minutes < 60) return "$minutes min"
        return if (minutes % 60 == 0) "${minutes / 60} hr" else "${minutes / 60} hr ${minutes % 60} min"
    }

    /** "Ch. 11 · 4:12", "Ch. 8 · p. 61", "The Voyage · 29%". */
    fun place(place: HistoryPlace): String {
        val chapter = place.chapter?.let { shortChapter(it) ?: clipped(it, MOST_OF_A_NAME) }
        val within = when {
            place.clock != null -> clock(place.clock)
            place.page != null -> "p. ${place.page}"
            place.progress != null -> percent(place.progress)
            else -> null
        }
        return listOfNotNull(chapter, within).joinToString(" · ").ifEmpty { "This place" }
    }

    /** The chapters a session went through: "Ch. 10 to 13". By how far through the book, where they have no numbers. */
    fun span(session: HistorySession): String {
        if (session.kind == HistorySession.Kind.WENT_BACK) return ""
        val to = session.moments.first().place
        // The place kept is the one that counts, and not the way from the old one.
        val from = if (session.kind == HistorySession.Kind.KEPT) to else session.moments.last().place
        val a = from.chapter?.let(::shortChapter)
        val b = to.chapter?.let(::shortChapter)
        if (a != null && b != null) return if (a == b) a else "$a to ${b.removePrefix(CHAPTER)}"
        val p = from.progress
        val q = to.progress
        if (p == null || q == null) return ""
        val first = percent(minOf(p, q))
        val last = percent(maxOf(p, q))
        return if (first == last) first else "$first to $last"
    }

    private const val CHAPTER = "Ch. "
    private const val MOST_OF_A_NAME = 22

    private val named = Regex(
        "^(?:chapter|ch\\.?)\\s+([0-9]{1,4}|(?:xc|xl|l?x{0,3})(?:ix|iv|v?i{0,3})(?<=[ivxlc]))\\b",
        RegexOption.IGNORE_CASE,
    )
    private val numbered = Regex("^([0-9]{1,3})(?:$|\\s*[.:)\\u2013\\u2014-]\\s)")

    /** "Ch. 11" for "Chapter 11: What I Heard in the Apple Barrel" and for "11. What I Heard"; null for a chapter with no number. */
    fun shortChapter(title: String): String? {
        val trimmed = title.trim()
        val number = (named.find(trimmed) ?: numbered.find(trimmed))?.groupValues?.get(1) ?: return null
        return CHAPTER + number.uppercase(Locale.ROOT)
    }

    private fun clipped(text: String, most: Int): String {
        val trimmed = text.trim()
        return if (trimmed.length <= most) trimmed else trimmed.take(most - 1).trimEnd() + "\u2026"
    }

    private fun percent(progress: Double): String = "${(progress * 100).roundToInt()}%"

    /** "4:12", "1:04:12". */
    fun clock(seconds: Double): String {
        val total = if (seconds.isFinite()) maxOf(0.0, seconds).toLong() else 0
        return if (total >= 3600) {
            String.format(Locale.ROOT, "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
        } else {
            String.format(Locale.ROOT, "%d:%02d", total / 60, total % 60)
        }
    }
}
