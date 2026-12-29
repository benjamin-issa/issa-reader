package com.benjaminissa.issareader.core.sync

import com.benjaminissa.issareader.core.model.AudioAnchor
import com.benjaminissa.issareader.core.model.ReadiumLocator
import kotlinx.serialization.Serializable

/**
 * A place in a book, kept well enough to go back to and to name.
 *
 * The locator and the audio file with its offset are what the app already
 * opens a book by, so going back asks nothing new of either engine. The rest
 * is what the reader is shown, taken down at the time: a chapter's name and
 * how far into it need the open book, which a list of old places has not got.
 *
 * @property chapter the chapter's name, as the reader saw it.
 * @property clock seconds into that chapter, or into the book when no chapter
 *   is known. For a place that was heard.
 * @property page the page's number as the reader saw it, for a place that was read.
 * @property progress how far through the book, 0 to 1, on the locator's own scale.
 */
@Serializable
data class HistoryPlace(
    val locator: ReadiumLocator,
    val audioHref: String? = null,
    val audioOffset: Double? = null,
    val chapter: String? = null,
    val clock: Double? = null,
    val page: String? = null,
    val progress: Double? = null,
) {
    /** The exact point in the audio, stamped as written [now] in seconds so that nothing older overrules it. */
    fun anchor(now: Double): AudioAnchor? {
        val href = audioHref ?: return null
        return AudioAnchor(audioHref = href, offset = audioOffset ?: return null, writtenAt = now)
    }
}

/** Where a moment happened, as far as this device can tell. */
@Serializable
enum class HistorySource {
    /** On this device, by its own screen, headphones or lock screen. */
    DEVICE,

    /** On this device, driven from the car. */
    CAR,

    /** The reader's watch, listening by itself. */
    WATCH,

    /** Anything else signed in to the same server, which does not say what. */
    OTHER,
}

/** What the reader was doing with the book. */
@Serializable
enum class HistoryMode {
    READING,
    LISTENING,

    /** The narration, with the page open in front of the reader. */
    READING_ALONG,
}

/**
 * One line of a book's sync history: something happened, here.
 *
 * Kept on the device and never sent. See [HistoryRecorder] for what makes one
 * and [HistorySessions] for how they are shown.
 *
 * @property at when, in milliseconds since 1970.
 * @property seconds how far a skip went, negative for back; how long a sleep
 *   timer was set for, null for the end of the chapter.
 * @property name where a jump was going, to follow "Before going to".
 */
@Serializable
data class HistoryEvent(
    val bookUuid: String,
    val at: Double,
    val kind: Kind,
    val place: HistoryPlace,
    val mode: HistoryMode = HistoryMode.READING,
    val source: HistorySource = HistorySource.DEVICE,
    val seconds: Double? = null,
    val name: String? = null,
    /** The row it is kept in; 0 until it has been. */
    val id: Long = 0,
) {
    @Serializable
    enum class Kind {
        STARTED,
        PAUSED,
        OPENED,
        CLOSED,

        /** The place left by a skip. */
        BEFORE_SKIP,

        /** The place left by a jump: a chapter, a page, a scrub, a search result. */
        BEFORE_MOVE,
        SLEEP_SET,
        SLEEP_ENDED,

        /** Where the book had got to, five minutes on from the last line. */
        TICK,

        /** The server's place took over from the one here. */
        SERVER_PLACE,

        /** The place here that it took over from. */
        PLACE_BEFORE,

        /** The server's place was older, and this device kept its own. */
        KEPT_PLACE,

        /** The older place the server had. */
        SERVER_OLDER,

        /** The reader went back to a place in this list, and this is where they left from. */
        WENT_BACK,
    }
}

/** What the reader has chosen to have kept. All of it, until they say otherwise. */
data class HistoryKeeping(
    val keeps: Boolean = true,
    val starts: Boolean = true,
    val moves: Boolean = true,
    val sleepTimer: Boolean = true,
    val ticks: Boolean = true,
) {
    fun keeps(kind: HistoryEvent.Kind): Boolean = keeps && when (kind) {
        HistoryEvent.Kind.STARTED, HistoryEvent.Kind.PAUSED, HistoryEvent.Kind.OPENED, HistoryEvent.Kind.CLOSED -> starts
        HistoryEvent.Kind.BEFORE_SKIP, HistoryEvent.Kind.BEFORE_MOVE -> moves
        HistoryEvent.Kind.SLEEP_SET, HistoryEvent.Kind.SLEEP_ENDED -> sleepTimer
        HistoryEvent.Kind.TICK -> ticks
        // What another device did to this one's place, and the way back from
        // a way back, are what the page is for.
        HistoryEvent.Kind.SERVER_PLACE, HistoryEvent.Kind.PLACE_BEFORE, HistoryEvent.Kind.KEPT_PLACE,
        HistoryEvent.Kind.SERVER_OLDER, HistoryEvent.Kind.WENT_BACK,
        -> true
    }
}
