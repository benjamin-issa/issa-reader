package com.benjaminissa.issareader.core.sync

import com.benjaminissa.issareader.core.model.ReadiumLocator
import com.benjaminissa.issareader.core.store.LibraryStore
import com.benjaminissa.issareader.core.sync.HistoryEvent.Kind
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/** What the history keeps, how it is told, and that it goes when it should. */
class HistoryTest {
    @get:Rule
    val folder = TemporaryFolder()

    private val uuid = "treasure-island"
    private val minute = 60_000.0

    /** 10:41 one evening. */
    private val evening = 1_798_500_060_000.0

    private fun place(chapter: Int, clock: Double? = null, page: String? = null, progress: Double = chapter / 34.0 + (clock ?: 0.0) / 100_000) =
        HistoryPlace(
            ReadiumLocator(href = "OEBPS/ch$chapter.xhtml", type = "application/xhtml+xml", locations = ReadiumLocator.Locations(totalProgression = progress)),
            audioHref = clock?.let { "OEBPS/audio/$chapter.mp3" }, audioOffset = clock,
            chapter = "Chapter $chapter: A Name", clock = clock, page = page, progress = progress,
        )

    private fun event(
        kind: Kind, minutes: Double, place: HistoryPlace,
        mode: HistoryMode = HistoryMode.LISTENING, source: HistorySource = HistorySource.DEVICE,
        seconds: Double? = null, name: String? = null,
    ) = HistoryEvent(uuid, evening + minutes * minute, kind, place, mode, source, seconds, name, id = (minutes * 100).toLong() + kind.ordinal + 1)

    // Told as sessions

    /**
     * A book left on its page at night and closed in the morning was not read
     * all night, and a skip at breakfast is not last night's listening.
     */
    @Test
    fun `a night in between ends the session`() {
        val read = HistorySessions.of(
            listOf(
                event(Kind.OPENED, 0.0, place(5, progress = 0.2), mode = HistoryMode.READING),
                event(Kind.TICK, 10.0, place(5, progress = 0.22), mode = HistoryMode.READING),
                event(Kind.CLOSED, 540.0, place(5, progress = 0.23), mode = HistoryMode.READING),
            ),
        )
        assertEquals(listOf(evening + 10 * minute), read.map { it.end })
        val heard = HistorySessions.of(
            listOf(
                event(Kind.STARTED, 0.0, place(5, 245.0)),
                event(Kind.PAUSED, 20.0, place(5, 1_445.0)),
                event(Kind.BEFORE_SKIP, 21.0, place(5, 1_445.0), seconds = -30.0),
                event(Kind.BEFORE_SKIP, 540.0, place(5, 1_415.0), seconds = -30.0),
                event(Kind.TICK, 545.0, place(5, 1_685.0)),
            ),
        )
        assertEquals(listOf(evening + 540 * minute, evening), heard.map { it.start })
    }

    /** Reading along belongs with reading and with listening, and with nothing else: a way back is its own, whatever follows it. */
    @Test
    fun `reading along after going back is a session of its own`() {
        for ((kind, title) in listOf(Kind.WENT_BACK to "You went back", Kind.SERVER_PLACE to "Updated from the server")) {
            val sessions = HistorySessions.of(
                listOf(
                    event(kind, 0.0, place(5, 245.0)),
                    event(Kind.STARTED, 0.1, place(5, 245.0), mode = HistoryMode.READING_ALONG),
                    event(Kind.TICK, 5.0, place(5, 545.0), mode = HistoryMode.READING_ALONG),
                ),
            )
            assertEquals(listOf("Read along on this phone", title), sessions.map { HistoryWords.title(it, "this phone", "Android Auto") })
        }
    }

    /** The evening of the design: listened, skipped back, set the timer, and fell asleep. */
    @Test
    fun `an evening's listening is one session, newest line first`() {
        val sessions = HistorySessions.of(
            listOf(
                event(Kind.STARTED, 0.0, place(10, 297.0)),
                event(Kind.TICK, 5.0, place(10, 597.0)),
                event(Kind.PAUSED, 8.0, place(10, 777.0)),
                event(Kind.STARTED, 10.0, place(10, 777.0)),
                event(Kind.BEFORE_SKIP, 13.0, place(11, 117.0), seconds = -45.0),
                event(Kind.SLEEP_SET, 16.0, place(11, 252.0), seconds = 1800.0),
                event(Kind.TICK, 21.0, place(11, 552.0)),
                event(Kind.SLEEP_ENDED, 46.0, place(13, 372.0)),
            ).shuffled(java.util.Random(4)),
        )
        val session = sessions.single()
        assertEquals("Listened on this phone", HistoryWords.title(session, "this phone", "Android Auto"))
        assertEquals("Ch. 10 to 13", HistoryWords.span(session))
        assertTrue(session.usedSleepTimer)
        assertEquals(evening, session.start, 0.0)
        assertEquals(evening + 46 * minute, session.end, 0.0)
        assertEquals(
            listOf(
                "Sleep timer ended @ Ch. 13 · 6:12",
                " @ Ch. 11 · 9:12",
                "Sleep timer set, 30 min @ Ch. 11 · 4:12",
                "Before skipping back 45 s @ Ch. 11 · 1:57",
                "Paused for 2 min @ Ch. 10 · 12:57",
                " @ Ch. 10 · 9:57",
                "Started @ Ch. 10 · 4:57",
            ),
            session.moments.map { "${HistoryWords.title(it)} @ ${HistoryWords.place(it.place)}" },
        )
    }

    @Test
    fun `a longer pause, another surface and the server each begin a session of their own`() {
        val sessions = HistorySessions.of(
            listOf(
                event(Kind.STARTED, 0.0, place(5, 245.0), source = HistorySource.CAR),
                event(Kind.PAUSED, 4.0, place(5, 485.0), source = HistorySource.CAR),
                event(Kind.STARTED, 6.0, place(5, 485.0)),
                event(Kind.PAUSED, 9.0, place(5, 665.0)),
                event(Kind.STARTED, 14.5, place(5, 665.0)),
                event(Kind.PLACE_BEFORE, 16.0, place(5, 755.0), source = HistorySource.OTHER),
                event(Kind.SERVER_PLACE, 16.0, place(8, page = "61"), source = HistorySource.OTHER),
                event(Kind.TICK, 17.0, place(8, 20.0)),
                event(Kind.WENT_BACK, 18.0, place(8, 80.0)),
            ).mapIndexed { index, event -> event.copy(id = index + 1L) },
        )
        assertEquals(
            listOf(
                "You went back", "Listened on this phone", "Updated from the server",
                "Listened on this phone", "Listened on this phone", "Listened with Android Auto",
            ),
            sessions.map { HistoryWords.title(it, "this phone", "Android Auto") },
        )
        assertEquals(listOf("New place", "Your place before"), sessions[2].moments.map(HistoryWords::title))
        assertEquals("Ch. 5 to 8", HistoryWords.span(sessions[2]))
        assertEquals("another device", HistoryWords.aside(sessions[2]))
    }

    /** With only the timer kept, or the app gone without a word. */
    @Test
    fun `audio still going is one session however few lines are kept, and a new start is a new one`() {
        val going = listOf(
            event(Kind.SLEEP_SET, 16.0, place(11, 252.0), seconds = 1800.0),
            event(Kind.SLEEP_ENDED, 46.0, place(13, 372.0)),
        )
        assertEquals(1, HistorySessions.of(going).size)
        val cutShort = listOf(event(Kind.STARTED, 0.0, place(10, 297.0)), event(Kind.STARTED, 600.0, place(10, 297.0)))
        assertEquals(2, HistorySessions.of(cutShort).size)
        val leftOpen = listOf(
            event(Kind.OPENED, 0.0, place(8, page = "61"), HistoryMode.READING),
            event(Kind.TICK, 5.0, place(8, page = "63"), HistoryMode.READING),
            event(Kind.TICK, 60.0, place(8, page = "64", progress = 0.3), HistoryMode.READING),
        )
        assertEquals(2, HistorySessions.of(leftOpen).size)
        assertEquals(1, HistorySessions.of(listOf(leftOpen.first(), leftOpen.last().copy(kind = Kind.CLOSED))).size)
    }

    @Test
    fun `reading along is one session with the reading around it, and a file change is no pause`() {
        val sessions = HistorySessions.of(
            listOf(
                event(Kind.OPENED, 0.0, place(8, page = "61"), HistoryMode.READING),
                event(Kind.STARTED, 1.0, place(8, 30.0), HistoryMode.READING_ALONG),
                event(Kind.PAUSED, 3.0, place(8, 150.0), HistoryMode.READING_ALONG),
                event(Kind.STARTED, 3.02, place(9, 0.0), HistoryMode.READING_ALONG),
                event(Kind.CLOSED, 6.0, place(9, page = "66"), HistoryMode.READING),
            ),
        )
        assertEquals("Read along on this phone", HistoryWords.title(sessions.single(), "this phone", "Android Auto"))
        assertEquals(listOf("Closed the book", "Started", "Opened the book"), sessions.single().moments.map(HistoryWords::title))
    }

    @Test
    fun `a book opened and shut again is not worth a line`() {
        val here = place(8, page = "61")
        assertEquals(
            emptyList<Any>(),
            HistorySessions.of(listOf(event(Kind.OPENED, 0.0, here, HistoryMode.READING), event(Kind.CLOSED, 0.5, here, HistoryMode.READING))),
        )
    }

    @Test
    fun `an older place on the server is told with the one that was kept`() {
        val session = HistorySessions.of(
            listOf(
                event(Kind.SERVER_OLDER, 1.0, place(3, page = "24"), source = HistorySource.OTHER),
                event(Kind.KEPT_PLACE, 1.0, place(8, page = "61"), source = HistorySource.OTHER),
            ).mapIndexed { index, event -> event.copy(id = index + 1L) },
        ).single()
        assertEquals("Server had an older place", HistoryWords.title(session, "this phone", "Android Auto"))
        assertEquals("kept yours", HistoryWords.aside(session))
        assertEquals("Ch. 8", HistoryWords.span(session))
        assertEquals(
            listOf("Kept your place @ Ch. 8 · p. 61", "Place on the server @ Ch. 3 · p. 24"),
            session.moments.map { "${HistoryWords.title(it)} @ ${HistoryWords.place(it.place)}" },
        )
    }

    @Test
    fun `chapters are named by their number when they have one`() {
        val names = mapOf(
            "Chapter 11: What I Heard in the Apple Barrel" to "Ch. 11", "CHAPTER XIV" to "Ch. XIV", "Ch. 3" to "Ch. 3",
            "11. What I Heard" to "Ch. 11", "7" to "Ch. 7", "The Voyage" to null, "1984" to null, "20,000 Leagues" to null,
            "Chapter Eleven" to null, "Chapter Civil War" to null,
        )
        for ((name, expected) in names) assertEquals(name, expected, HistoryWords.shortChapter(name))
        val unnumbered = place(4, 72.0).copy(chapter = "The Sea Chest and What Was in It")
        assertEquals("The Sea Chest and Wha… · 1:12", HistoryWords.place(unnumbered))
        assertEquals("29%", HistoryWords.place(unnumbered.copy(chapter = null, clock = null, progress = 0.29)))
        assertEquals("1:04:12", HistoryWords.clock(3852.4))
    }

    // The way back to a sleep timer

    @Test
    fun `the way back to a sleep timer is offered until the listener has moved on`() {
        val night = listOf(
            event(Kind.STARTED, 0.0, place(10, 297.0)),
            event(Kind.SLEEP_SET, 16.0, place(11, 252.0), seconds = 1800.0),
            event(Kind.SLEEP_ENDED, 46.0, place(13, 372.0)),
        )
        val morning = evening + 9 * 60 * minute
        assertEquals(place(11, 252.0), HistorySessions.sleepTimerPlace(night, morning)?.place)
        val listeningAgain = night + event(Kind.STARTED, 540.0, place(13, 372.0))
        assertEquals(place(11, 252.0), HistorySessions.sleepTimerPlace(listeningAgain, morning)?.place)
        for (moved in listOf(Kind.TICK, Kind.WENT_BACK, Kind.SLEEP_SET)) {
            assertNull("$moved", HistorySessions.sleepTimerPlace(listeningAgain + event(moved, 546.0, place(13, 700.0)), morning))
        }
        assertNull(HistorySessions.sleepTimerPlace(night, evening + 26 * 60 * minute))
        assertNull(HistorySessions.sleepTimerPlace(night.dropLast(1), morning))
    }

    // Written down

    private class Clock(var now: Double)

    private fun store() = LibraryStore("https://library.example", folder.newFolder())

    @Test
    fun `skips pressed one after another are one, from before the first`() = runTest {
        val store = store()
        val clock = Clock(evening)
        val recorder = HistoryRecorder(this, { store }, { HistoryKeeping() }, { clock.now })
        fun skip(seconds: Double, after: Double, clockInChapter: Double) {
            clock.now += after
            recorder.skipping(uuid, seconds, HistoryMode.LISTENING, HistorySource.DEVICE, place(11, clockInChapter))
        }
        recorder.started(uuid, HistoryMode.LISTENING, HistorySource.DEVICE, place(11, 100.0))
        skip(-15.0, 1000.0, 117.0)
        skip(-15.0, 1000.0, 102.0)
        skip(-15.0, 1000.0, 87.0)
        skip(30.0, 1000.0, 72.0)
        skip(30.0, 60_000.0, 162.0)
        recorder.settle()
        val kept = store.history(uuid).filter { it.kind == Kind.BEFORE_SKIP }
        assertEquals(listOf(-45.0, 30.0, 30.0), kept.map { it.seconds })
        assertEquals(listOf(117.0, 72.0, 162.0), kept.map { it.place.clock })
        store.close()
    }

    @Test
    fun `a jump that lands twice keeps the place before both, and where it was going`() = runTest {
        val store = store()
        val clock = Clock(evening)
        val recorder = HistoryRecorder(this, { store }, { HistoryKeeping() }, { clock.now })
        recorder.moving(uuid, "Chapter 9: Powder and Arms", HistoryMode.READING, HistorySource.DEVICE, place(8, page = "66"))
        clock.now += 40
        recorder.moving(uuid, "a bookmark", HistoryMode.READING, HistorySource.DEVICE, place(9, page = "70"))
        recorder.settle()
        val kept = store.history(uuid).single()
        assertEquals("66", kept.place.page)
        assertEquals("Before going to a bookmark", HistoryWords.title(HistoryMoment(kept)))
        store.close()
    }

    @Test
    fun `a quiet place is kept every five minutes, and only for a book that has moved`() = runTest {
        val store = store()
        val clock = Clock(evening)
        val recorder = HistoryRecorder(this, { store }, { HistoryKeeping() }, { clock.now })
        recorder.started(uuid, HistoryMode.LISTENING, HistorySource.DEVICE, place(10, 0.0))
        // The writer's tick, every fifteen seconds for eleven minutes.
        repeat(44) { step ->
            clock.now += 15_000
            recorder.passing(uuid, HistoryMode.LISTENING, HistorySource.DEVICE, place(10, (step + 1) * 15.0))
        }
        recorder.started(uuid, HistoryMode.LISTENING, HistorySource.DEVICE, place(10, 660.0))
        clock.now += 10 * minute
        recorder.passing(uuid, HistoryMode.LISTENING, HistorySource.DEVICE, place(10, 600.0))
        recorder.settle()
        assertEquals(listOf(Kind.STARTED, Kind.TICK, Kind.TICK), store.history(uuid).map { it.kind })
        assertEquals(listOf(0.0, 300.0, 600.0), store.history(uuid).map { it.place.clock })
        store.close()
    }

    @Test
    fun `the sleep timer's end is one line, and a stop when timers are not kept`() = runTest {
        for (kept in listOf(true, false)) {
            val store = store()
            val recorder = HistoryRecorder(this, { store }, { HistoryKeeping(sleepTimer = kept) }, { evening })
            recorder.started(uuid, HistoryMode.LISTENING, HistorySource.DEVICE, place(10, 0.0))
            recorder.sleepTimerSet(uuid, 1800.0, HistoryMode.LISTENING, HistorySource.DEVICE, place(10, 10.0))
            recorder.sleepTimerEnded(uuid, HistoryMode.LISTENING, HistorySource.DEVICE, place(12, 10.0))
            recorder.paused(uuid, HistoryMode.LISTENING, HistorySource.DEVICE, place(12, 10.0))
            recorder.settle()
            assertEquals(
                if (kept) listOf(Kind.STARTED, Kind.SLEEP_SET, Kind.SLEEP_ENDED) else listOf(Kind.STARTED, Kind.PAUSED),
                store.history(uuid).map { it.kind },
            )
            store.close()
        }
    }

    @Test
    fun `nothing is kept that the reader has turned off`() = runTest {
        val store = store()
        val clock = Clock(evening)
        var keeping = HistoryKeeping(starts = false, moves = false, sleepTimer = false, ticks = false)
        val recorder = HistoryRecorder(this, { store }, { keeping }, { clock.now })
        fun everything() {
            recorder.opened(uuid, place(8, page = "61"))
            recorder.started(uuid, HistoryMode.LISTENING, HistorySource.DEVICE, place(10, 0.0))
            recorder.skipping(uuid, 30.0, HistoryMode.LISTENING, HistorySource.DEVICE, place(10, 1.0))
            recorder.moving(uuid, null, HistoryMode.LISTENING, HistorySource.DEVICE, place(10, 2.0))
            recorder.sleepTimerSet(uuid, null, HistoryMode.LISTENING, HistorySource.DEVICE, place(10, 3.0))
            recorder.passing(uuid, HistoryMode.LISTENING, HistorySource.DEVICE, place(10, 4.0))
            clock.now += 6 * minute
            recorder.passing(uuid, HistoryMode.LISTENING, HistorySource.DEVICE, place(10, 5.0))
            recorder.paused(uuid, HistoryMode.LISTENING, HistorySource.DEVICE, place(10, 6.0))
            recorder.serverMoved(uuid, place(12, 0.0), place(10, 6.0))
        }
        everything()
        recorder.settle()
        // "Places from your other devices are kept too."
        assertEquals(listOf(Kind.PLACE_BEFORE, Kind.SERVER_PLACE), store.history(uuid).map { it.kind })
        store.clearHistory()
        keeping = HistoryKeeping(keeps = false)
        everything()
        recorder.settle()
        assertEquals(emptyList<Any>(), store.history(uuid))
        store.close()
    }

    @Test
    fun `changing one's mind takes the way back out of the list`() = runTest {
        val store = store()
        val recorder = HistoryRecorder(this, { store }, { HistoryKeeping() }, { evening })
        recorder.started(uuid, HistoryMode.LISTENING, HistorySource.DEVICE, place(10, 0.0))
        recorder.wentBack(uuid, place(13, 372.0), HistoryMode.LISTENING, HistorySource.DEVICE)
        recorder.tookBackGoingBack(uuid, isPlaying = false)
        recorder.settle()
        assertEquals(listOf(Kind.STARTED), store.history(uuid).map { it.kind })
        store.close()
    }

    // Kept, and not for ever

    @Test
    fun `a line comes back as it was written, for its own book`() = runBlocking {
        val store = store()
        val first = event(Kind.BEFORE_SKIP, 1.0, place(11, 117.0), seconds = -45.0)
        val id = store.addHistory(first)
        store.addHistory(first.copy(bookUuid = "another-book"))
        assertEquals(listOf(first.copy(id = id)), store.history(uuid))
        store.updateHistory(first.copy(id = id, seconds = -60.0))
        assertEquals(listOf(-60.0), store.history(uuid).map { it.seconds })
        assertEquals(listOf(-45.0), store.history("another-book").map { it.seconds })
        store.clearHistory(uuid)
        assertEquals(emptyList<Any>(), store.history(uuid))
        assertEquals(1, store.history("another-book").size)
        store.close()
    }

    @Test
    fun `old lines go after thirty days, and a book keeps only so many`() = runBlocking {
        val store = store()
        for (minutes in 0..9) store.addHistory(event(Kind.TICK, minutes.toDouble(), place(10, minutes * 60.0)))
        store.addHistory(event(Kind.TICK, 0.0, place(1, 0.0)).copy(bookUuid = "another-book"))
        store.pruneHistory(before = evening + 2 * minute, perBook = 5)
        assertEquals((5..9).map { it * 60.0 }, store.history(uuid).map { it.place.clock })
        assertEquals(emptyList<Any>(), store.history("another-book"))
        store.close()
    }

    /** With the history turned off no line is added, and the old ones still go. */
    @Test
    fun `a library opened again has let go of what is older than thirty days`() = runBlocking {
        val directory = folder.newFolder()
        val day = 24 * 60 * minute
        val now = ProgressService.now()
        LibraryStore("https://library.example", directory).use { store ->
            for (days in listOf(31, 29)) {
                store.addHistory(event(Kind.TICK, 0.0, place(10, days.toDouble())).copy(at = now - days * day))
            }
        }
        LibraryStore("https://library.example", directory).use { store ->
            assertEquals(listOf(29.0), store.history(uuid).map { it.place.clock })
        }
    }

    @Test
    fun `the history goes with the account it was made on`() = runBlocking {
        val store = store()
        store.addHistory(event(Kind.TICK, 1.0, place(10, 60.0)))
        store.setServerPlaces(mapOf(uuid to evening), at = evening + 1)
        assertEquals(LibraryStore.ServerPlace(evening, evening + 1), store.serverPlaces()[uuid])
        store.clearAccountData()
        assertEquals(emptyList<Any>(), store.history(uuid))
        assertTrue(store.serverPlaces().isEmpty())
        store.close()
    }
}
