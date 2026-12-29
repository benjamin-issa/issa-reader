package com.benjaminissa.issareader.app.ask

import com.benjaminissa.issareader.app.ask.EmbeddingPolicy.Priority
import com.benjaminissa.issareader.app.ask.EmbeddingPolicy.Thermal
import com.benjaminissa.issareader.ask.AskIndexStore.EmbeddingScope
import com.benjaminissa.issareader.ask.BookSource
import com.benjaminissa.issareader.ask.EmbeddingFault
import com.benjaminissa.issareader.ask.ParatextPolicy
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.currentTime
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.withContext
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.coroutines.ContinuationInterceptor
import kotlin.coroutines.EmptyCoroutineContext

/**
 * The loop that indexes the open book: Swift's `EmbeddingSchedulerTests`, and
 * the rest of what the scheduler promises.
 *
 * Driven against a scripted index on a clock the test moves, with batches
 * that wait where the model would be working — the only place a loop spends
 * long enough for a stop and a restart to overlap.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class EmbeddingSchedulerTest {
    private val alice: BookSource = AskHarness.source("first-book")
    private fun book(uuid: String): BookSource = alice.copy(bookUuid = uuid)

    /** The books a test indexes, so a per-book action is never tried on the first of them alone. */
    private val first = book("first-book")
    private val second = book("second-book")
    private val third = book("third-book")

    private class Rig(scope: TestScope, val work: FakeEmbeddingWork, val model: FakeSearchModel, val environment: FakeEnvironment) {
        var mayIndex = true
        var embedderReady = true
        val marks = ArrayList<Set<String>>()
        val priorities = ArrayList<Priority>()
        val scheduler = EmbeddingScheduler(
            scope = scope.backgroundScope,
            work = work,
            model = model,
            activeEmbedder = { if (embedderReady) model.embedder else null },
            environment = environment,
            mayIndex = { mayIndex },
            onIndexingBooksChanged = { marks += it },
            batchContext = { priority ->
                priorities += priority
                EmptyCoroutineContext
            },
            nanoTime = { scope.currentTime * 1_000_000 },
        )

        /** The mark as the reader's bar would draw it now. */
        val marked: Set<String> get() = marks.lastOrNull() ?: emptySet()

        /** Makes every batch wait until the test lets it go. */
        fun holdBatches() {
            work.hold = { CompletableDeferred() }
        }

        fun release(index: Int) = work.holds[index].complete(Unit)
    }

    private fun TestScope.rig(
        read: Int = 64,
        ahead: Int = 64,
        books: List<BookSource> = listOf(first, second, third),
        environment: FakeEnvironment = FakeEnvironment(),
    ): Rig {
        val work = FakeEmbeddingWork()
        for (book in books) {
            work.readPending[book.bookUuid] = read
            work.aheadPending[book.bookUuid] = ahead
        }
        return Rig(this, work, FakeSearchModel(installed = true), environment)
    }

    private fun scopes(rig: Rig) = rig.work.batches.map { it.second }

    // One loop

    @Test
    fun `however often it is woken there is one loop, and one batch at a time`() = runTest {
        val rig = rig()
        rig.holdBatches()
        rig.scheduler.activateBook(third, chapterIndex = 3)
        runCurrent()
        assertTrue(rig.scheduler.isDriverRunning)
        assertEquals(1, rig.work.holds.size)

        // A chapter turned, the sheet opened, the charger pulled, the model said ready again.
        rig.scheduler.activateBook(third, chapterIndex = 4)
        rig.scheduler.askSheetOpened(third.bookUuid)
        rig.environment.announce()
        rig.scheduler.modelBecameReady()
        rig.scheduler.appDidBecomeActive()
        runCurrent()

        assertEquals("a second loop was started beside the first", 1, rig.work.holds.size)
        assertEquals(listOf(third.bookUuid), rig.work.batches.map { it.first })
    }

    @Test
    fun `a wake that comes as the loop finds nothing left is not lost`() = runTest {
        val rig = rig(read = 0, ahead = 0)
        // "Skip intros and previews" turned off just after the book was counted as done.
        rig.work.onCounted = {
            rig.work.onCounted = null
            rig.work.aheadPending[third.bookUuid] = 8
            rig.scheduler.modelBecameReady()
        }
        rig.scheduler.activateBook(third, chapterIndex = 3)
        runCurrent()
        assertEquals(listOf(third.bookUuid), rig.work.batches.map { it.first })
    }

    @Test
    fun `a wake that comes while a batch settles nothing starts the loop again, once`() = runTest {
        val rig = rig(read = 0, ahead = 8)
        rig.holdBatches()
        rig.work.settlesNothing = true
        rig.scheduler.activateBook(third, chapterIndex = 3)
        runCurrent()
        rig.scheduler.activateBook(third, chapterIndex = 3)
        rig.release(0)
        runCurrent()
        assertEquals(2, rig.work.batches.size)
        rig.release(1)
        runCurrent()
        assertFalse(rig.scheduler.isDriverRunning)
        assertEquals("nobody asked a third time", 2, rig.work.batches.size)
    }

    @Test
    fun `stopping the driver cancels the batch it was running, and nothing more is embedded`() = runTest {
        val rig = rig()
        rig.holdBatches()
        rig.scheduler.activateBook(second, chapterIndex = 3)
        runCurrent()
        assertEquals(1, rig.work.batches.size)

        // A memory warning: the model is about to be unloaded, and the batch
        // in flight must be told to stop, not left to load it again.
        rig.scheduler.handleMemoryWarning(hasWorkingJob = false)
        assertFalse(rig.scheduler.isDriverRunning)
        runCurrent()
        assertEquals("the stop has to be carried into the batch", 1, rig.work.cancelledBatches)
        assertEquals(1, rig.model.unloads.get())

        advanceTimeBy(600_000)
        runCurrent()
        assertEquals("a stopped loop asked for another batch", 1, rig.work.batches.size)
    }

    /**
     * The handle is the second loop's. Cleared by the first on its way out, a
     * third could start beside the second and a stop would have nothing to
     * cancel.
     */
    @Test
    fun `a stopped loop that exits late leaves its successor's handle alone`() = runTest {
        val rig = rig()
        rig.holdBatches()
        // The first loop's batch cannot be interrupted, as one writing its
        // vectors cannot: it is still on its way out when the second starts.
        val firstBatch = CompletableDeferred<Unit>()
        val uncancellable = UncancellableFirstBatch(rig.work, firstBatch)
        val scheduler = EmbeddingScheduler(
            scope = backgroundScope,
            work = uncancellable,
            model = rig.model,
            activeEmbedder = { rig.model.embedder },
            environment = rig.environment,
            batchContext = { EmptyCoroutineContext },
            nanoTime = { currentTime * 1_000_000 },
        )

        scheduler.activateBook(third, chapterIndex = 3)
        runCurrent()
        assertEquals(1, uncancellable.begun)

        // Stopped, and a second started in its place while the first is still
        // on its way out: the book closed and opened again.
        scheduler.deactivateBook(third.bookUuid)
        scheduler.activateBook(third, chapterIndex = 3)
        runCurrent()
        assertTrue(scheduler.isDriverRunning)
        assertEquals("the second loop is inside a batch of its own", 2, uncancellable.begun)

        // The first loop's batch ends, and the loop with it.
        firstBatch.complete(Unit)
        runCurrent()
        assertTrue("the running loop's handle was cleared by the one it replaced", scheduler.isDriverRunning)

        // And a stop still has the second loop to reach.
        val before = rig.work.cancelledBatches
        scheduler.deactivateBook(third.bookUuid)
        runCurrent()
        assertEquals(before + 1, rig.work.cancelledBatches)
        assertFalse(scheduler.isDriverRunning)

        // Nor does a third start beside anything: opened again, there is one loop.
        scheduler.activateBook(third, chapterIndex = 3)
        runCurrent()
        assertEquals(3, uncancellable.begun)
    }

    /** The first batch runs where a cancellation cannot reach it; the rest go to [work] as they are. */
    private class UncancellableFirstBatch(private val work: FakeEmbeddingWork, private val firstBatch: CompletableDeferred<Unit>) : EmbeddingWork by work {
        var begun = 0

        override suspend fun embedNextBatch(
            bookUuid: String,
            embedder: com.benjaminissa.issareader.ask.EmbeddingModel,
            scope: EmbeddingScope,
            maxSpans: Int,
            paratext: ParatextPolicy,
        ): Int {
            begun += 1
            if (begun == 1) {
                withContext(NonCancellable) { firstBatch.await() }
                return 0
            }
            return work.embedNextBatch(bookUuid, embedder, scope, maxSpans, paratext)
        }
    }

    // A model that cannot embed

    @Test
    fun `a batch that throws pauses the loop until something wakes it`() = runTest {
        val rig = rig()
        rig.work.batchThrows = EmbeddingFault.Unavailable()
        rig.scheduler.activateBook(second, chapterIndex = 3)
        runCurrent()

        assertFalse("the loop should have given up", rig.scheduler.isDriverRunning)
        assertEquals(1, rig.work.batches.size)
        // And stays given up: catch-up has no rest, and asking again would spin.
        advanceTimeBy(600_000)
        runCurrent()
        assertEquals(1, rig.work.batches.size)

        // A chapter turned is a reason to try once more, and only once.
        rig.scheduler.activateBook(second, chapterIndex = 4)
        runCurrent()
        assertEquals(2, rig.work.batches.size)
        assertFalse(rig.scheduler.isDriverRunning)
    }

    @Test
    fun `two bursts running that settle nothing end catch-up`() = runTest {
        val rig = rig()
        rig.work.settlesNothing = true
        rig.scheduler.activateBook(third, chapterIndex = 3)
        runCurrent()

        assertEquals("one is an index replaced under the batch; two is a loop that cannot move", 2, rig.work.batches.size)
        assertFalse(rig.scheduler.isDriverRunning)
        advanceTimeBy(600_000)
        runCurrent()
        assertEquals(2, rig.work.batches.size)
    }

    @Test
    fun `a burst that settles something starts the count of empty ones again`() = runTest {
        val rig = rig(read = 24, ahead = 0)
        rig.holdBatches()
        rig.scheduler.activateBook(second, chapterIndex = 3)
        runCurrent()

        // Nothing, then eight spans, then nothing: never two empty bursts running.
        rig.work.settlesNothing = true
        rig.release(0)
        runCurrent()
        rig.work.settlesNothing = false
        rig.release(1)
        runCurrent()
        rig.work.settlesNothing = true
        rig.release(2)
        runCurrent()
        assertTrue("one empty burst after a full one ended the loop", rig.scheduler.isDriverRunning)
        rig.release(3)
        runCurrent()
        assertFalse(rig.scheduler.isDriverRunning)
        assertEquals(4, rig.work.batches.size)
    }

    @Test
    fun `look-ahead that settles nothing leaves at once, and is not tried another way`() = runTest {
        val rig = rig(read = 0, ahead = 16)
        rig.work.settlesNothing = true
        rig.scheduler.activateBook(third, chapterIndex = 5)
        runCurrent()

        assertEquals(listOf(EmbeddingScope.AfterSpine(5)), scopes(rig))
        assertFalse(rig.scheduler.isDriverRunning)
    }

    // The two tiers

    @Test
    fun `the chapters read are caught up without a rest, then the rest of the book in bursts with rests between`() = runTest {
        val rig = rig(read = 16, ahead = 24)
        rig.scheduler.activateBook(third, chapterIndex = 7)
        runCurrent()

        // On the charger: two batches of eight up to the reader's chapter at
        // once, and the first batch of the unread chapters straight after.
        assertEquals(
            listOf(EmbeddingScope.UpToSpine(7), EmbeddingScope.UpToSpine(7), EmbeddingScope.AfterSpine(7)),
            scopes(rig),
        )
        assertEquals(listOf(8, 8, 8), rig.work.batches.map { it.third })
        assertEquals(0, currentTime)

        // Then 400 ms between bursts.
        advanceTimeBy(399)
        runCurrent()
        assertEquals(3, rig.work.batches.size)
        advanceTimeBy(1)
        runCurrent()
        assertEquals(4, rig.work.batches.size)
        advanceTimeBy(400)
        runCurrent()
        assertEquals(5, rig.work.batches.size)

        // The book is finished: the loop ends by itself.
        advanceTimeBy(400)
        runCurrent()
        assertFalse(rig.scheduler.isDriverRunning)
        assertEquals(0, rig.work.aheadPending.getValue(third.bookUuid))
        assertEquals(listOf(Priority.UTILITY), rig.priorities.distinct())
        // Only the book in the reader was touched, though three were pending.
        assertEquals(setOf(third.bookUuid), rig.work.batches.map { it.first }.toSet())
        assertEquals(16, rig.work.readPending.getValue(first.bookUuid))
        assertEquals(24, rig.work.aheadPending.getValue(second.bookUuid))
    }

    @Test
    fun `on battery the unread chapters are indexed four spans at a time, two and a half seconds apart, in the background`() = runTest {
        val environment = FakeEnvironment(power = EmbeddingPolicy.PowerReading(isCharging = false, batteryLevel = 0.7f))
        val rig = rig(read = 0, ahead = 12, environment = environment)
        rig.scheduler.activateBook(second, chapterIndex = 2)
        runCurrent()
        assertEquals(listOf(4), rig.work.batches.map { it.third })

        advanceTimeBy(2_499)
        runCurrent()
        assertEquals(1, rig.work.batches.size)
        advanceTimeBy(1)
        runCurrent()
        assertEquals(2, rig.work.batches.size)
        assertEquals(listOf(Priority.BACKGROUND, Priority.BACKGROUND), rig.priorities)
    }

    @Test
    fun `a chapter turned moves catch-up's target and wakes a loop that was resting`() = runTest {
        val environment = FakeEnvironment(power = EmbeddingPolicy.PowerReading(isCharging = false, batteryLevel = 0.7f))
        val rig = rig(read = 0, ahead = 40, environment = environment)
        rig.scheduler.activateBook(third, chapterIndex = 2)
        runCurrent()
        assertEquals(listOf<EmbeddingScope>(EmbeddingScope.AfterSpine(2)), scopes(rig))

        // Resting for two and a half seconds; the reader turns into chapter 3.
        advanceTimeBy(100)
        rig.work.readPending[third.bookUuid] = 8
        rig.scheduler.activateBook(third, chapterIndex = 3)
        runCurrent()
        // The chapter just entered first, and only then on with the unread ones.
        assertEquals(listOf(EmbeddingScope.AfterSpine(2), EmbeddingScope.UpToSpine(3), EmbeddingScope.AfterSpine(3)), scopes(rig))
        assertEquals("the rest was cut short for the chapter the reader is now in", 100, currentTime)
    }

    // Heat, and power

    @Test
    fun `for a minute after the phone warmed the unread chapters wait, and then go on`() = runTest {
        val rig = rig(read = 0, ahead = 16)
        // Warmer, then cool again at once.
        rig.environment.thermal = Thermal.FAIR
        rig.environment.announce()
        rig.environment.thermal = Thermal.NOMINAL
        rig.environment.announce()

        rig.scheduler.activateBook(second, chapterIndex = 2)
        runCurrent()
        assertTrue("waiting, not gone", rig.scheduler.isDriverRunning)
        assertEquals(0, rig.work.batches.size)

        advanceTimeBy(59_999)
        runCurrent()
        assertEquals(0, rig.work.batches.size)
        advanceTimeBy(1)
        runCurrent()
        assertEquals(1, rig.work.batches.size)
    }

    @Test
    fun `a phone that cooled without first warming waits for nothing`() = runTest {
        val environment = FakeEnvironment(thermal = Thermal.SERIOUS)
        val rig = rig(read = 0, ahead = 16, environment = environment)
        rig.scheduler.activateBook(second, chapterIndex = 2)
        runCurrent()
        assertFalse("too hot: paused until the phone says otherwise", rig.scheduler.isDriverRunning)

        environment.thermal = Thermal.NOMINAL
        environment.announce()
        runCurrent()
        assertEquals(1, rig.work.batches.size)
    }

    @Test
    fun `Battery Saver pauses the loop, and the charger going in starts it again`() = runTest {
        val environment = FakeEnvironment(isPowerSaveMode = true, power = EmbeddingPolicy.PowerReading(isCharging = false, batteryLevel = 0.5f))
        val rig = rig(read = 8, ahead = 0, environment = environment)
        rig.scheduler.activateBook(third, chapterIndex = 2)
        runCurrent()
        assertFalse(rig.scheduler.isDriverRunning)
        assertEquals(0, rig.work.batches.size)

        environment.power = EmbeddingPolicy.PowerReading(isCharging = true, batteryLevel = 0.5f)
        environment.announce()
        runCurrent()
        assertEquals(listOf(4), rig.work.batches.map { it.third })
    }

    @Test
    fun `the Ask sheet open on the book being indexed loads the model and gives catch-up the reader's priority`() = runTest {
        val rig = rig(read = 24, ahead = 0)
        rig.holdBatches()
        rig.scheduler.activateBook(third, chapterIndex = 3)
        runCurrent()
        assertEquals(listOf(Priority.UTILITY), rig.priorities)

        // Another book's sheet is no reason to hurry this one.
        rig.scheduler.askSheetOpened(first.bookUuid)
        runCurrent()
        assertEquals(1, rig.model.prewarms.get())
        rig.release(0)
        runCurrent()
        assertEquals(listOf(Priority.UTILITY, Priority.UTILITY), rig.priorities)

        // Its own is.
        rig.scheduler.askSheetOpened(third.bookUuid)
        rig.release(1)
        runCurrent()
        assertEquals(listOf(Priority.UTILITY, Priority.UTILITY, Priority.USER_INITIATED), rig.priorities)
        assertEquals(setOf(third.bookUuid), rig.work.batches.map { it.first }.toSet())
    }

    @Test
    fun `the reader's priority is for the sheet of the book in the reader, whichever book that is`() = runTest {
        val rig = rig(read = 8, ahead = 0)
        rig.scheduler.askSheetOpened(second.bookUuid)
        rig.scheduler.activateBook(second, chapterIndex = 3)
        runCurrent()
        assertEquals(listOf(Priority.USER_INITIATED), rig.priorities)
        assertEquals(second.bookUuid, rig.work.batches.single().first)
    }

    // An answer being worked out on the phone

    @Test
    fun `the phone's own model answering pauses the loop, and its finishing wakes it`() = runTest {
        val rig = rig(read = 32, ahead = 0)
        rig.holdBatches()
        rig.scheduler.activateBook(second, chapterIndex = 3)
        runCurrent()

        rig.scheduler.updateAskJobState(onDeviceRunning = true, anyJobRunning = true)
        // The batch in flight finishes; no other follows it.
        rig.release(0)
        runCurrent()
        advanceTimeBy(20_000)
        runCurrent()
        assertEquals(1, rig.work.batches.size)
        assertTrue("waiting for the answer, not gone", rig.scheduler.isDriverRunning)

        rig.scheduler.updateAskJobState(onDeviceRunning = false, anyJobRunning = false)
        runCurrent()
        assertEquals("woken at once, not when the wait ran out", 2, rig.work.batches.size)
        assertEquals(20_000, currentTime)
    }

    // What decides whether a book is indexed at all

    @Test
    fun `no loop starts while the gate is shut, and one that is running ends at its next pass`() = runTest {
        val rig = rig(read = 32, ahead = 0)
        rig.mayIndex = false
        rig.scheduler.activateBook(third, chapterIndex = 3)
        runCurrent()
        assertFalse(rig.scheduler.isDriverRunning)
        assertEquals(0, rig.work.batches.size)
        assertEquals("the index is not even built for a book nobody can ask about", emptyList<String>(), rig.work.prepared)

        rig.mayIndex = true
        rig.holdBatches()
        rig.scheduler.activateBook(third, chapterIndex = 3)
        runCurrent()
        assertEquals(1, rig.work.batches.size)

        // Ask switched off with a batch in flight, and nobody told the scheduler.
        rig.mayIndex = false
        rig.release(0)
        runCurrent()
        assertFalse(rig.scheduler.isDriverRunning)
        assertEquals(1, rig.work.batches.size)
    }

    @Test
    fun `nothing is indexed without an embedder, and the model becoming ready starts it`() = runTest {
        val rig = rig(read = 8, ahead = 0)
        rig.embedderReady = false
        rig.scheduler.activateBook(second, chapterIndex = 3)
        runCurrent()
        assertFalse(rig.scheduler.isDriverRunning)

        rig.embedderReady = true
        rig.scheduler.modelBecameReady()
        runCurrent()
        assertEquals(listOf(second.bookUuid), rig.work.batches.map { it.first })
    }

    @Test
    fun `the model being removed stops the loop and its batch`() = runTest {
        val rig = rig()
        rig.holdBatches()
        rig.scheduler.activateBook(third, chapterIndex = 3)
        runCurrent()

        rig.embedderReady = false
        rig.scheduler.modelRemoved()
        runCurrent()
        assertFalse(rig.scheduler.isDriverRunning)
        assertEquals(1, rig.work.cancelledBatches)
    }

    // One book of several

    @Test
    fun `closing a book that is not the one being indexed leaves the loop alone`() = runTest {
        val rig = rig()
        rig.holdBatches()
        rig.scheduler.activateBook(third, chapterIndex = 3)
        runCurrent()

        rig.scheduler.deactivateBook(first.bookUuid)
        rig.scheduler.deactivateBook(second.bookUuid)
        runCurrent()
        assertTrue(rig.scheduler.isDriverRunning)
        assertEquals(third.bookUuid, rig.scheduler.activeBookUuid)
        assertEquals(0, rig.work.cancelledBatches)

        rig.scheduler.deactivateBook(third.bookUuid)
        runCurrent()
        assertFalse(rig.scheduler.isDriverRunning)
        assertEquals(1, rig.work.cancelledBatches)
        assertEquals(null, rig.scheduler.activeBookUuid)
    }

    @Test
    fun `opening another book stops the first book's batch and indexes the one now open`() = runTest {
        val rig = rig()
        rig.holdBatches()
        rig.scheduler.activateBook(first, chapterIndex = 3)
        runCurrent()
        rig.scheduler.deactivateBook(first.bookUuid)
        rig.scheduler.activateBook(third, chapterIndex = 1)
        runCurrent()

        assertEquals(1, rig.work.cancelledBatches)
        assertEquals(listOf(first.bookUuid, third.bookUuid), rig.work.batches.map { it.first })
        assertEquals(EmbeddingScope.UpToSpine(1), scopes(rig).last())
    }

    @Test
    fun `an account leaving stops its book's loop, and a book of the device's own goes on`() = runTest {
        val rig = rig()
        rig.holdBatches()

        // The device's own book, last of the ones kept.
        rig.scheduler.activateBook(third, chapterIndex = 3)
        runCurrent()
        rig.scheduler.purgeBooks(kept = setOf(second.bookUuid, third.bookUuid))
        runCurrent()
        assertTrue(rig.scheduler.isDriverRunning)
        assertEquals(0, rig.work.cancelledBatches)

        // The account's.
        rig.scheduler.purgeBooks(kept = setOf(first.bookUuid, second.bookUuid))
        runCurrent()
        assertFalse(rig.scheduler.isDriverRunning)
        assertEquals(1, rig.work.cancelledBatches)
        assertEquals(null, rig.scheduler.activeBookUuid)
    }

    // The reader's mark

    @Test
    fun `the mark shows only once catch-up has run for 450 ms, and for the book in the reader`() = runTest {
        val rig = rig()
        rig.holdBatches()
        rig.scheduler.activateBook(third, chapterIndex = 3)
        runCurrent()

        advanceTimeBy(449)
        runCurrent()
        assertEquals(emptySet<String>(), rig.marked)
        advanceTimeBy(1)
        runCurrent()
        assertEquals(setOf(third.bookUuid), rig.marked)

        // Gone the moment the reader leaves the book.
        rig.scheduler.deactivateBook(third.bookUuid)
        assertEquals(emptySet<String>(), rig.marked)
    }

    @Test
    fun `a catch-up that finishes sooner never shows it`() = runTest {
        val rig = rig(read = 16, ahead = 0)
        rig.scheduler.activateBook(second, chapterIndex = 3)
        runCurrent()
        assertFalse(rig.scheduler.isDriverRunning)
        advanceTimeBy(5_000)
        runCurrent()
        assertEquals("the mark flashed for a book that was already done", emptyList<Set<String>>(), rig.marks)
    }

    @Test
    fun `the unread chapters are indexed with no mark at all`() = runTest {
        val rig = rig(read = 0, ahead = 64)
        rig.holdBatches()
        rig.scheduler.activateBook(third, chapterIndex = 3)
        runCurrent()
        advanceTimeBy(5_000)
        runCurrent()
        assertTrue(rig.scheduler.isDriverRunning)
        assertEquals(emptyList<Set<String>>(), rig.marks)
    }

    @Test
    fun `the mark goes when catch-up is done and look-ahead begins`() = runTest {
        val rig = rig(read = 8, ahead = 64)
        rig.holdBatches()
        rig.scheduler.activateBook(second, chapterIndex = 3)
        runCurrent()
        advanceTimeBy(450)
        runCurrent()
        assertEquals(setOf(second.bookUuid), rig.marked)

        rig.release(0)
        runCurrent()
        assertEquals(EmbeddingScope.AfterSpine(3), scopes(rig).last())
        assertEquals(emptySet<String>(), rig.marked)
    }

    @Test
    fun `the mark never shows while the phone's own model is answering`() = runTest {
        val rig = rig()
        rig.holdBatches()
        rig.scheduler.activateBook(third, chapterIndex = 3)
        runCurrent()
        advanceTimeBy(200)
        rig.scheduler.updateAskJobState(onDeviceRunning = true, anyJobRunning = true)
        advanceTimeBy(5_000)
        runCurrent()
        assertEquals(emptyList<Set<String>>(), rig.marks)

        // And one that was showing goes as the answer begins.
        rig.scheduler.updateAskJobState(onDeviceRunning = false, anyJobRunning = false)
        rig.release(0)
        runCurrent()
        advanceTimeBy(450)
        runCurrent()
        assertEquals(setOf(third.bookUuid), rig.marked)
        rig.scheduler.updateAskJobState(onDeviceRunning = true, anyJobRunning = true)
        assertEquals(emptySet<String>(), rig.marked)
    }

    // Memory

    @Test
    fun `the model is unloaded a minute after the last work, and not before`() = runTest {
        val rig = rig(read = 8, ahead = 0)
        rig.model.isResident = true
        rig.scheduler.activateBook(second, chapterIndex = 3)
        runCurrent()
        assertFalse(rig.scheduler.isDriverRunning)
        assertTrue(rig.scheduler.isIdleUnloadScheduled)

        advanceTimeBy(59_999)
        runCurrent()
        assertTrue(rig.model.isResident)
        advanceTimeBy(1)
        runCurrent()
        assertFalse(rig.model.isResident)
        assertEquals("let go when idle, not pulled out from under a caller", 0, rig.model.unloads.get())
    }

    @Test
    fun `a model a question used meanwhile is given another minute`() = runTest {
        val rig = rig(read = 8, ahead = 0)
        rig.model.isResident = true
        rig.model.idle = false
        rig.scheduler.activateBook(third, chapterIndex = 3)
        runCurrent()

        advanceTimeBy(60_000)
        runCurrent()
        assertTrue(rig.model.isResident)
        assertTrue("asked again in a minute", rig.scheduler.isIdleUnloadScheduled)

        rig.model.idle = true
        advanceTimeBy(60_000)
        runCurrent()
        assertFalse(rig.model.isResident)
        assertFalse(rig.scheduler.isIdleUnloadScheduled)
    }

    @Test
    fun `the model stays loaded while the Ask sheet is open, and the minute starts when it closes`() = runTest {
        val rig = rig(read = 0, ahead = 0)
        rig.scheduler.activateBook(second, chapterIndex = 3)
        rig.scheduler.askSheetOpened(second.bookUuid)
        runCurrent()
        assertTrue("loaded while the reader types", rig.model.isResident)
        assertEquals(1, rig.model.prewarms.get())

        advanceTimeBy(600_000)
        runCurrent()
        assertTrue(rig.model.isResident)

        rig.scheduler.askSheetClosed(second.bookUuid)
        advanceTimeBy(60_000)
        runCurrent()
        assertFalse(rig.model.isResident)
    }

    @Test
    fun `work starting again cancels the minute`() = runTest {
        val rig = rig(read = 8, ahead = 0)
        rig.model.isResident = true
        rig.scheduler.activateBook(third, chapterIndex = 3)
        runCurrent()
        assertTrue(rig.scheduler.isIdleUnloadScheduled)

        advanceTimeBy(30_000)
        rig.work.readPending[third.bookUuid] = 8
        rig.holdBatches()
        rig.scheduler.activateBook(third, chapterIndex = 4)
        runCurrent()
        advanceTimeBy(120_000)
        runCurrent()
        assertTrue("unloaded under a batch", rig.model.isResident)
        assertEquals(0, rig.model.idleUnloads.get())
    }

    @Test
    fun `memory pressure with a question in flight drops the vectors and spares the model the question is using`() = runTest {
        val rig = rig()
        rig.holdBatches()
        rig.model.isResident = true
        rig.model.idle = false
        rig.scheduler.activateBook(second, chapterIndex = 3)
        runCurrent()

        rig.scheduler.handleMemoryWarning(hasWorkingJob = true)
        runCurrent()
        assertFalse(rig.scheduler.isDriverRunning)
        assertEquals(1, rig.work.cancelledBatches)
        assertEquals(1, rig.work.cacheClears)
        assertEquals("not pulled out from under the question", 0, rig.model.unloads.get())
        assertTrue(rig.model.isResident)
        assertEquals("asked to go if nothing is using it this instant", 1, rig.model.idleUnloads.get())
    }

    @Test
    fun `memory pressure with nothing in flight unloads the model and drops the vectors`() = runTest {
        val rig = rig()
        rig.model.isResident = true
        rig.scheduler.handleMemoryWarning(hasWorkingJob = false)
        runCurrent()
        assertFalse(rig.model.isResident)
        assertEquals(1, rig.model.unloads.get())
        assertEquals(1, rig.work.cacheClears)
        assertFalse(rig.scheduler.isIdleUnloadScheduled)
    }

    // Leaving the app

    @Test
    fun `going to the background stops the loop and unloads the model, and coming back starts it again`() = runTest {
        val rig = rig()
        rig.holdBatches()
        rig.model.isResident = true
        rig.scheduler.activateBook(third, chapterIndex = 3)
        runCurrent()

        rig.scheduler.appDidEnterBackground(hasWorkingJob = false)
        runCurrent()
        assertFalse(rig.scheduler.isDriverRunning)
        assertEquals(1, rig.work.cancelledBatches)
        assertFalse(rig.model.isResident)

        // Nothing wakes it while the app is away.
        rig.scheduler.activateBook(third, chapterIndex = 4)
        rig.environment.announce()
        rig.scheduler.modelBecameReady()
        runCurrent()
        assertFalse(rig.scheduler.isDriverRunning)

        rig.scheduler.appDidBecomeActive()
        runCurrent()
        assertTrue(rig.scheduler.isDriverRunning)
        assertEquals(third.bookUuid, rig.work.batches.last().first)
        assertEquals(EmbeddingScope.UpToSpine(4), scopes(rig).last())
    }

    @Test
    fun `a question still working keeps the model when the app goes away, and its finishing lets it go`() = runTest {
        val rig = rig()
        rig.model.isResident = true
        rig.scheduler.appDidEnterBackground(hasWorkingJob = true)
        runCurrent()
        assertTrue(rig.model.isResident)

        rig.scheduler.updateAskJobState(onDeviceRunning = false, anyJobRunning = true)
        assertTrue("another question is still going", rig.model.isResident)
        rig.scheduler.updateAskJobState(onDeviceRunning = false, anyJobRunning = false)
        assertFalse(rig.model.isResident)
    }

    @Test
    fun `a model that was loading as the app left is unloaded when it finishes`() = runTest {
        val rig = rig(read = 0, ahead = 0)
        rig.scheduler.askSheetOpened(second.bookUuid)
        // Left before the load ran: it is cancelled, and loads nothing.
        rig.scheduler.appDidEnterBackground(hasWorkingJob = false)
        runCurrent()
        assertEquals(0, rig.model.prewarms.get())
        assertFalse(rig.model.isResident)
    }

    // The earlier books of a series (1.11.0)

    private val fourth = book("fourth-book")

    /**
     * A rig with [open] in the reader and the others the earlier volumes of
     * its series, each with [pending] spans still to embed.
     */
    private fun TestScope.seriesRig(open: BookSource, read: Int, ahead: Int, pending: Int, vararg earlier: BookSource): Rig {
        val rig = rig(read = 0, ahead = 0, books = emptyList())
        rig.work.readPending[open.bookUuid] = read
        rig.work.aheadPending[open.bookUuid] = ahead
        for (volume in earlier) rig.work.readPending[volume.bookUuid] = pending
        return rig
    }

    @Test
    fun `earlier volumes are embedded after the chapters read and before the unread ones, newest first and each to its end`() = runTest {
        val rig = seriesRig(fourth, read = 8, ahead = 8, pending = 16, first, second, third)
        // Newest first: Book 3, then 2, then 1.
        rig.scheduler.setEarlierVolumes(listOf(third, second, first), fourth.bookUuid)
        rig.scheduler.activateBook(fourth, chapterIndex = 5)
        runCurrent()

        // The chapters read at once, and the newest earlier book's first batch straight after.
        assertEquals(listOf(fourth.bookUuid to EmbeddingScope.UpToSpine(5), third.bookUuid to EmbeddingScope.All), rig.work.batches.map { it.first to it.second })
        // Then at the unread chapters' pace: 400 ms between bursts, on the charger.
        advanceTimeBy(399)
        runCurrent()
        assertEquals(2, rig.work.batches.size)
        advanceTimeBy(1)
        runCurrent()
        assertEquals(3, rig.work.batches.size)

        advanceTimeBy(10_000)
        runCurrent()
        assertFalse(rig.scheduler.isDriverRunning)
        assertEquals(
            "each earlier book to its end before the next is begun, and the open book's unread chapters last",
            listOf(
                fourth.bookUuid, third.bookUuid, third.bookUuid, second.bookUuid, second.bookUuid, first.bookUuid, first.bookUuid, fourth.bookUuid,
            ),
            rig.work.batches.map { it.first },
        )
        assertEquals(EmbeddingScope.AfterSpine(5), rig.work.batches.last().second)
        // An earlier book's front and back matter is left out whatever the reader's switch says; the open book's is the reader's to say.
        for ((batch, paratext) in rig.work.batches.zip(rig.work.batchParatext)) {
            assertEquals(batch.first, if (batch.first == fourth.bookUuid) ParatextPolicy.READER_SETTING else ParatextPolicy.FORCED, paratext)
        }
        assertEquals(setOf(third.bookUuid, second.bookUuid, first.bookUuid), rig.work.forcedCounts.toSet())
        assertTrue("an earlier book's index is built before it is counted", rig.work.prepared.containsAll(listOf(third.bookUuid, second.bookUuid, first.bookUuid)))
        for (volume in listOf(first, second, third)) assertEquals(0, rig.work.readPending.getValue(volume.bookUuid))
        // Never at the reader's own priority, and never with the reader's mark.
        assertEquals(listOf(Priority.UTILITY), rig.priorities.distinct())
        assertTrue(rig.marks.all { it.isEmpty() })
    }

    @Test
    fun `on battery the earlier books are embedded as the unread chapters are, and not at all on a warm phone`() = runTest {
        val environment = FakeEnvironment(power = EmbeddingPolicy.PowerReading(isCharging = false, batteryLevel = 0.7f))
        val rig = rig(read = 0, ahead = 0, books = emptyList(), environment = environment)
        rig.work.readPending[second.bookUuid] = 8
        rig.scheduler.setEarlierVolumes(listOf(second), third.bookUuid)
        rig.scheduler.activateBook(third, chapterIndex = 2)
        runCurrent()
        assertEquals(listOf(Triple(second.bookUuid, EmbeddingScope.All, 4)), rig.work.batches)
        assertEquals(listOf(Priority.BACKGROUND), rig.priorities)
        advanceTimeBy(2_499)
        runCurrent()
        assertEquals(1, rig.work.batches.size)

        // Warm: paused, as the unread chapters would be, until the phone says it has cooled.
        environment.thermal = Thermal.FAIR
        advanceTimeBy(1)
        runCurrent()
        assertEquals(1, rig.work.batches.size)
        assertFalse(rig.scheduler.isDriverRunning)
        environment.thermal = Thermal.NOMINAL
        environment.announce()
        advanceTimeBy(100_000)
        runCurrent()
        assertEquals(0, rig.work.readPending.getValue(second.bookUuid))
    }

    /** The middle one of three, by name: the one whose download went, and no other. */
    @Test
    fun `an earlier book whose download goes is stopped in its batch, and the others go on`() = runTest {
        val rig = seriesRig(fourth, read = 0, ahead = 0, pending = 8, first, second, third)
        rig.scheduler.setEarlierVolumes(listOf(third, second, first), fourth.bookUuid)
        rig.holdBatches()
        rig.scheduler.activateBook(fourth, chapterIndex = 1)
        runCurrent()
        assertEquals(listOf(third.bookUuid), rig.work.batches.map { it.first })
        rig.release(0)
        advanceTimeBy(400)
        runCurrent()
        assertEquals(listOf(third.bookUuid, second.bookUuid), rig.work.batches.map { it.first })

        // Book 2's download is deleted while its batch is inside the model.
        val preparedBefore = rig.work.prepared.count { it == second.bookUuid }
        rig.scheduler.removeBook(second.bookUuid)
        runCurrent()
        assertEquals("the batch in flight has to go with the book", 1, rig.work.cancelledBatches)
        assertEquals(listOf(third.bookUuid, first.bookUuid), rig.scheduler.earlierVolumes(fourth.bookUuid))
        assertTrue("the loop goes on with what is left", rig.scheduler.isDriverRunning)
        assertEquals(first.bookUuid, rig.work.batches.last().first)
        rig.release(2)
        advanceTimeBy(10_000)
        runCurrent()
        assertEquals("a deleted download had its index built again", preparedBefore, rig.work.prepared.count { it == second.bookUuid })
        assertEquals(8, rig.work.readPending.getValue(second.bookUuid))
        assertEquals(0, rig.work.readPending.getValue(first.bookUuid))
        assertEquals(fourth.bookUuid, rig.scheduler.activeBookUuid)
    }

    @Test
    fun `taking the earlier books away stops the one being embedded, and the open book goes on`() = runTest {
        val rig = seriesRig(third, read = 0, ahead = 8, pending = 8, first, second)
        rig.scheduler.setEarlierVolumes(listOf(second, first), third.bookUuid)
        rig.holdBatches()
        rig.scheduler.activateBook(third, chapterIndex = 1)
        runCurrent()
        assertEquals(listOf(second.bookUuid), rig.work.batches.map { it.first })

        // The reader chose the phone's own model: no series, so nothing of the earlier books.
        rig.scheduler.setEarlierVolumes(emptyList(), third.bookUuid)
        runCurrent()
        assertEquals(1, rig.work.cancelledBatches)
        assertTrue(rig.scheduler.earlierVolumes(third.bookUuid).isEmpty())
        assertEquals(third.bookUuid to EmbeddingScope.AfterSpine(1), rig.work.batches.last().let { it.first to it.second })
        rig.release(1)
        advanceTimeBy(10_000)
        runCurrent()
        assertEquals("Book 1 was never begun", 8, rig.work.readPending.getValue(first.bookUuid))

        // Told the same list again, nothing is stopped or started.
        val batches = rig.work.batches.size
        rig.scheduler.setEarlierVolumes(emptyList(), third.bookUuid)
        runCurrent()
        assertEquals(batches, rig.work.batches.size)
    }

    @Test
    fun `an earlier book that will not index, or cannot be embedded, is passed over for the others`() = runTest {
        val rig = seriesRig(fourth, read = 0, ahead = 8, pending = 8, first, second, third)
        rig.work.unpreparable += third.bookUuid
        rig.work.unembeddable += second.bookUuid
        rig.scheduler.setEarlierVolumes(listOf(third, second, first), fourth.bookUuid)
        rig.scheduler.activateBook(fourth, chapterIndex = 1)
        advanceTimeBy(10_000)
        runCurrent()

        // Book 3 never reached the model; Book 2 was tried once; Book 1 and the open book were finished.
        assertEquals(listOf(second.bookUuid, first.bookUuid, fourth.bookUuid), rig.work.batches.map { it.first })
        assertEquals(0, rig.work.readPending.getValue(first.bookUuid))
        assertEquals(0, rig.work.aheadPending.getValue(fourth.bookUuid))
        assertFalse(rig.scheduler.isDriverRunning)
    }

    @Test
    fun `earlier books belong to the book they were found for, and go when it does`() = runTest {
        val rig = seriesRig(third, read = 0, ahead = 0, pending = 8, first, second)
        // Another book's earlier volumes, while this one is open: nothing of them is embedded.
        rig.scheduler.setEarlierVolumes(listOf(first), fourth.bookUuid)
        rig.scheduler.activateBook(third, chapterIndex = 1)
        runCurrent()
        assertTrue(rig.work.batches.isEmpty())

        // The open book itself, and a book named twice, are not its own earlier volumes.
        rig.scheduler.setEarlierVolumes(listOf(third, second, second, first), third.bookUuid)
        assertEquals(listOf(second.bookUuid, first.bookUuid), rig.scheduler.earlierVolumes(third.bookUuid))
        runCurrent()
        assertEquals(second.bookUuid, rig.work.batches.single().first)

        // An account leaving takes its books: the device's own stays, here the last of the two.
        rig.scheduler.purgeBooks(setOf(third.bookUuid, first.bookUuid))
        assertEquals(listOf(first.bookUuid), rig.scheduler.earlierVolumes(third.bookUuid))
        assertTrue(rig.scheduler.earlierVolumes(fourth.bookUuid).isEmpty())

        // And the reader closing the book forgets them.
        rig.scheduler.deactivateBook(third.bookUuid)
        assertTrue(rig.scheduler.earlierVolumes(third.bookUuid).isEmpty())
    }

    @Test
    fun `coming back to the app with the Ask sheet open loads the model again`() = runTest {
        val rig = rig(read = 0, ahead = 0)
        rig.scheduler.activateBook(second, chapterIndex = 1)
        rig.scheduler.askSheetOpened(second.bookUuid)
        runCurrent()
        assertEquals(1, rig.model.prewarms.get())

        rig.scheduler.appDidEnterBackground(hasWorkingJob = false)
        runCurrent()
        assertFalse(rig.model.isResident)
        rig.scheduler.appDidBecomeActive()
        runCurrent()
        assertEquals("a question asked now would have gone without the search model", 2, rig.model.prewarms.get())
        assertTrue(rig.model.isResident)

        // With no sheet open there is no question coming to load it for.
        rig.scheduler.askSheetClosed(second.bookUuid)
        rig.scheduler.appDidEnterBackground(hasWorkingJob = false)
        rig.scheduler.appDidBecomeActive()
        runCurrent()
        assertEquals(2, rig.model.prewarms.get())
    }

    // Closing

    @Test
    fun `closing stops listening to the phone and everything in flight`() = runTest {
        val rig = rig()
        rig.holdBatches()
        rig.scheduler.activateBook(third, chapterIndex = 3)
        runCurrent()

        rig.scheduler.close()
        runCurrent()
        assertTrue(rig.environment.closed)
        assertFalse(rig.scheduler.isDriverRunning)
        assertEquals(1, rig.work.cancelledBatches)
    }

    // Where a batch runs

    @Test
    fun `a batch runs off the main thread, at a priority its pace chose`() {
        for (priority in Priority.entries) {
            val context = EmbeddingScheduler.lowPriorityContext(priority)
            assertSame(Dispatchers.Default, context[ContinuationInterceptor])
            assertNotNull("no thread priority for $priority", context[ThreadPriority])
        }
    }
}
