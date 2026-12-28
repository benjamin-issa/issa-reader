package com.benjaminissa.issareader.app.ui.history

import com.benjaminissa.issareader.core.model.ReadiumLocator
import com.benjaminissa.issareader.core.sync.HistoryEvent
import com.benjaminissa.issareader.core.sync.HistoryEvent.Kind
import com.benjaminissa.issareader.core.sync.HistoryMode
import com.benjaminissa.issareader.core.sync.HistoryPlace
import com.benjaminissa.issareader.core.sync.HistorySource
import java.time.LocalDateTime
import java.time.ZoneId

/** The design's own two days with *Treasure Island*. */
internal object HistorySamples {
    const val BOOK = "77777777-7777-4777-8777-777777777777"

    fun time(day: Int, hour: Int, minute: Int): Double =
        LocalDateTime.of(2026, 12, day, hour, minute).atZone(ZoneId.systemDefault()).toInstant().toEpochMilli().toDouble()

    /** The morning after. */
    val now = time(29, 7, 40)

    fun place(chapter: Int, clock: Double? = null, page: String? = null) = HistoryPlace(
        ReadiumLocator("OEBPS/c$chapter.xhtml", "application/xhtml+xml", locations = ReadiumLocator.Locations(totalProgression = chapter / 34.0)),
        audioHref = clock?.let { "t$chapter.mp3" },
        audioOffset = clock,
        chapter = "Chapter $chapter",
        clock = clock,
        page = page,
        progress = chapter / 34.0,
    )

    private var next = 0L

    private fun event(
        at: Double, kind: Kind, place: HistoryPlace, mode: HistoryMode = HistoryMode.LISTENING,
        source: HistorySource = HistorySource.DEVICE, seconds: Double? = null, name: String? = null,
    ) = HistoryEvent(BOOK, at, kind, place, mode, source, seconds, name, id = ++next)

    val events: List<HistoryEvent> by lazy {
        buildList {
            val read = HistoryMode.READING
            add(event(time(27, 16, 40), Kind.PLACE_BEFORE, place(3, 150.0), source = HistorySource.WATCH))
            add(event(time(27, 16, 40), Kind.SERVER_PLACE, place(5, 245.0), source = HistorySource.WATCH))
            val car = HistorySource.CAR
            add(event(time(28, 17, 24), Kind.STARTED, place(5, 245.0), source = car))
            add(event(time(28, 17, 29), Kind.TICK, place(5, 545.0), source = car))
            add(event(time(28, 17, 34), Kind.TICK, place(6, 65.0), source = car))
            add(event(time(28, 17, 58), Kind.PAUSED, place(7, 700.0), source = car))
            add(event(time(28, 18, 12), Kind.PLACE_BEFORE, place(7, 700.0), read, HistorySource.OTHER))
            add(event(time(28, 18, 12), Kind.SERVER_PLACE, place(8, page = "61"), read, HistorySource.OTHER))
            add(event(time(28, 20, 5), Kind.OPENED, place(8, page = "61"), read))
            add(event(time(28, 20, 10), Kind.TICK, place(8, page = "63"), read))
            add(event(time(28, 20, 19), Kind.BEFORE_MOVE, place(8, page = "66"), read, name = "Chapter 9"))
            add(event(time(28, 20, 24), Kind.TICK, place(9, page = "74"), read))
            add(event(time(28, 20, 31), Kind.CLOSED, place(10, page = "78"), read))
            add(event(time(28, 22, 41), Kind.STARTED, place(10, 297.0)))
            add(event(time(28, 22, 46), Kind.TICK, place(10, 597.0)))
            add(event(time(28, 22, 49), Kind.PAUSED, place(10, 777.0)))
            add(event(time(28, 22, 51), Kind.STARTED, place(10, 777.0)))
            add(event(time(28, 22, 54), Kind.BEFORE_SKIP, place(11, 117.0), seconds = -45.0))
            add(event(time(28, 22, 57), Kind.SLEEP_SET, place(11, 252.0), seconds = 1_800.0))
            add(event(time(28, 23, 2), Kind.TICK, place(11, 552.0)))
            add(event(time(28, 23, 7), Kind.TICK, place(11, 852.0)))
            add(event(time(28, 23, 12), Kind.TICK, place(12, 252.0)))
            add(event(time(28, 23, 27), Kind.SLEEP_ENDED, place(13, 372.0)))
        }
    }

    /** The one sync the server won and this device did not take. */
    val kept: List<HistoryEvent> by lazy {
        listOf(
            event(time(28, 18, 12), Kind.SERVER_OLDER, place(3, page = "24"), HistoryMode.READING, HistorySource.OTHER),
            event(time(28, 18, 12), Kind.KEPT_PLACE, place(8, page = "61"), HistoryMode.READING, HistorySource.OTHER),
        )
    }
}
