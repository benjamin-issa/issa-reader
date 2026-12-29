package com.benjaminissa.issareader.app.ask

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.BatteryManager
import android.os.PowerManager
import android.os.Process
import androidx.core.content.ContextCompat
import com.benjaminissa.issareader.ask.AskIndexStore
import com.benjaminissa.issareader.ask.BookSource
import com.benjaminissa.issareader.ask.EmbeddingModel
import com.benjaminissa.issareader.ask.ParatextPolicy
import com.benjaminissa.issareader.core.diagnostics.IssaLog
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.ThreadContextElement
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.yield
import kotlin.coroutines.AbstractCoroutineContextElement
import kotlin.coroutines.CoroutineContext
import kotlin.time.Duration
import kotlin.time.Duration.Companion.milliseconds
import kotlin.time.Duration.Companion.nanoseconds
import kotlin.time.Duration.Companion.seconds

/**
 * The pacing rules for indexing a book for the search model: Swift's
 * `EmbeddingPolicy`, number for number.
 *
 * Apart from [EmbeddingScheduler] so every combination of heat, battery,
 * charging, Battery Saver, an open Ask sheet, a long catch-up and a slowed
 * model can be held to its number with no phone in hand.
 */
object EmbeddingPolicy {
    enum class Tier {
        /** The chapters up to and including the one the reader is in. */
        CATCH_UP,

        /**
         * The downloaded earlier books of the open book's series, finished
         * newest first with their front and back matter left out, so a series
         * question finds every one of them by meaning.
         */
        EARLIER_VOLUMES,

        /** The unread chapters after it. */
        LOOK_AHEAD,
    }

    /**
     * How hot the phone is, in the four steps the rules are written in.
     * `ProcessInfo.ThermalState`, from Android's seven.
     */
    enum class Thermal {
        NOMINAL,
        FAIR,
        SERIOUS,
        CRITICAL,
        ;

        companion object {
            /**
             * `PowerManager.currentThermalStatus`: none and light are nominal,
             * moderate is fair, severe is serious, and critical, emergency and
             * shutdown are all critical. A status this build does not know is
             * taken for the worst, as Swift pauses on an unknown state.
             */
            fun of(status: Int): Thermal = when (status) {
                PowerManager.THERMAL_STATUS_NONE, PowerManager.THERMAL_STATUS_LIGHT -> NOMINAL
                PowerManager.THERMAL_STATUS_MODERATE -> FAIR
                PowerManager.THERMAL_STATUS_SEVERE -> SERIOUS
                else -> CRITICAL
            }
        }
    }

    /** How much of the processor a batch may ask for: Swift's task priorities. */
    enum class Priority { USER_INITIATED, UTILITY, BACKGROUND }

    /** Where the power is coming from, and how much of it is left. */
    data class PowerReading(val isCharging: Boolean = false, val batteryLevel: Float? = null) {
        companion object {
            /**
             * A reading from the fields of `ACTION_BATTERY_CHANGED`.
             *
             * On the mains is what the pacing asks, so a phone that is plugged
             * in and holding its charge below full (a battery-protection
             * limit reports "not charging") counts as charging.
             *
             * @param level and [scale] as the system gives them; negative when it does not say.
             */
            fun of(status: Int, plugged: Int, level: Int, scale: Int): PowerReading = PowerReading(
                isCharging = plugged != 0 ||
                    status == BatteryManager.BATTERY_STATUS_CHARGING || status == BatteryManager.BATTERY_STATUS_FULL,
                batteryLevel = if (level >= 0 && scale > 0) (level.toFloat() / scale).coerceIn(0f, 1f) else null,
            )
        }
    }

    data class DeviceConditions(
        val thermal: Thermal = Thermal.NOMINAL,
        /** Battery Saver: Low Power Mode. */
        val isPowerSaveMode: Boolean = false,
        val isCharging: Boolean = false,
        /** 0 to 1 when the phone says how full its battery is; null when it does not. */
        val batteryLevel: Float? = null,
        val askSheetOpen: Boolean = false,
        val onDeviceAskRunning: Boolean = false,
        /** Seconds spent catching up without a rest. */
        val sustainedCatchUpSeconds: Double = 0.0,
        /** How much slower a span is than the pace first measured; above 2 the processor is being shared. */
        val slowdownFactor: Double = 1.0,
        /** True for a minute after the phone got hotter, so the unread chapters let it cool. */
        val inThermalHysteresis: Boolean = false,
    ) {
        val isLowBatteryUnplugged: Boolean
            get() {
                val level = batteryLevel ?: return false
                return !isCharging && level >= 0f && level < 0.20f
            }
    }

    data class Pace(val batchSize: Int, val cooldown: Duration, val priority: Priority)

    /**
     * How long catch-up runs flat out on battery before it steps down to
     * about half the time, so a long catch-up in the middle of a book stays
     * cool before the phone reports any heat.
     */
    const val SUSTAINED_BURST_LIMIT_SECONDS: Double = 10.0

    /** How long after the last work the model (about 300 MB loaded) is unloaded. */
    val idleUnloadDelay: Duration = 60.seconds

    /** How long catch-up runs before the reader's mark shows, so a chapter's worth never flashes it. */
    val spinnerDebounceDelay: Duration = 450.milliseconds

    /** How long the unread chapters wait after the phone got hotter. */
    const val THERMAL_HYSTERESIS_SECONDS: Double = 60.0

    /**
     * How many bursts in a row may settle nothing before the loop gives up
     * until something wakes it. One is allowed: an index rebuilt under a
     * batch writes nothing, and the next pass finds the new one. Two is a
     * loop with pending spans it cannot move, which with no cooldown would
     * spin a core for as long as the book stayed open.
     */
    const val ZERO_PROGRESS_LIMIT: Int = 2

    /**
     * The batch size, the rest between bursts and the priority for [tier]
     * under [conditions], or null when indexing should pause.
     */
    fun pace(tier: Tier, conditions: DeviceConditions): Pace? {
        // An answer being worked out on this phone has the processor to itself.
        if (conditions.onDeviceAskRunning) return null

        when (conditions.thermal) {
            Thermal.CRITICAL -> return null
            Thermal.SERIOUS -> {
                // Only a cautious catch-up, and only for a reader who opened Ask.
                if (tier != Tier.CATCH_UP || !conditions.askSheetOpen) return null
                return Pace(4, 500.milliseconds, Priority.USER_INITIATED)
            }
            Thermal.FAIR -> {
                if (tier != Tier.CATCH_UP) return null
                if (conditions.askSheetOpen) return Pace(4, 400.milliseconds, Priority.USER_INITIATED)
                if (conditions.isPowerSaveMode) return null
                if (conditions.isLowBatteryUnplugged) return null
                return Pace(4, if (conditions.isCharging) 800.milliseconds else 1_500.milliseconds, Priority.UTILITY)
            }
            Thermal.NOMINAL -> Unit
        }

        if (conditions.isPowerSaveMode) {
            if (tier != Tier.CATCH_UP) return null
            if (conditions.askSheetOpen) return Pace(4, 200.milliseconds, Priority.USER_INITIATED)
            if (conditions.isCharging) return Pace(4, 500.milliseconds, Priority.UTILITY)
            return null
        }

        if (conditions.isLowBatteryUnplugged) {
            if (tier != Tier.CATCH_UP) return null
            if (conditions.askSheetOpen) return Pace(4, 200.milliseconds, Priority.USER_INITIATED)
            return Pace(4, 1.seconds, Priority.UTILITY)
        }

        return when (tier) {
            Tier.CATCH_UP -> when {
                conditions.askSheetOpen -> Pace(8, Duration.ZERO, Priority.USER_INITIATED)
                conditions.isCharging -> Pace(8, Duration.ZERO, Priority.UTILITY)
                conditions.sustainedCatchUpSeconds >= SUSTAINED_BURST_LIMIT_SECONDS -> Pace(4, 200.milliseconds, Priority.UTILITY)
                else -> Pace(8, Duration.ZERO, Priority.UTILITY)
            }
            Tier.LOOK_AHEAD, Tier.EARLIER_VOLUMES -> {
                if (conditions.inThermalHysteresis) return null
                var cooldown = if (conditions.isCharging) 400.milliseconds else 2_500.milliseconds
                if (conditions.slowdownFactor > 2.0) cooldown = minOf(15.seconds, cooldown * 2)
                if (conditions.isCharging) Pace(8, cooldown, Priority.UTILITY) else Pace(4, cooldown, Priority.BACKGROUND)
            }
        }
    }
}

/**
 * What the phone says about heat and power, and when it changes: the inputs
 * of [EmbeddingPolicy] that are Android's to give.
 */
interface EmbeddingEnvironment {
    val thermal: EmbeddingPolicy.Thermal
    val isPowerSaveMode: Boolean
    val power: EmbeddingPolicy.PowerReading

    /**
     * Calls [onChange] on the main thread whenever one of them may have
     * changed — the phone warming or cooling, Battery Saver, the charger
     * going in or coming out — until the result is closed.
     */
    fun observe(onChange: () -> Unit): AutoCloseable

    /** A phone that is cool, charged enough and says nothing: for a coordinator built without one. */
    object Steady : EmbeddingEnvironment {
        override val thermal: EmbeddingPolicy.Thermal get() = EmbeddingPolicy.Thermal.NOMINAL
        override val isPowerSaveMode: Boolean get() = false
        override val power: EmbeddingPolicy.PowerReading get() = EmbeddingPolicy.PowerReading()
        override fun observe(onChange: () -> Unit): AutoCloseable = AutoCloseable { }
    }
}

/**
 * The phone itself: `PowerManager` for heat and Battery Saver, and the sticky
 * battery broadcast for the charger and the charge.
 *
 * The charge is read when it is asked for and not listened to: the loop asks
 * before every burst, and the one change that has to *start* a paused loop —
 * the charger going in — has a broadcast of its own.
 */
class AndroidEmbeddingEnvironment(context: Context) : EmbeddingEnvironment {
    private val context = context.applicationContext
    private val powerManager: PowerManager? = this.context.getSystemService(PowerManager::class.java)

    override val thermal: EmbeddingPolicy.Thermal
        get() = EmbeddingPolicy.Thermal.of(
            runCatching { powerManager?.currentThermalStatus }.getOrNull() ?: PowerManager.THERMAL_STATUS_NONE,
        )

    override val isPowerSaveMode: Boolean get() = powerManager?.isPowerSaveMode == true

    override val power: EmbeddingPolicy.PowerReading
        get() {
            // Sticky: registering with no receiver hands back the last one sent.
            val battery = runCatching { context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED)) }.getOrNull()
                ?: return EmbeddingPolicy.PowerReading()
            return EmbeddingPolicy.PowerReading.of(
                status = battery.getIntExtra(BatteryManager.EXTRA_STATUS, -1),
                plugged = battery.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0),
                level = battery.getIntExtra(BatteryManager.EXTRA_LEVEL, -1),
                scale = battery.getIntExtra(BatteryManager.EXTRA_SCALE, -1),
            )
        }

    override fun observe(onChange: () -> Unit): AutoCloseable {
        // Told on the main thread. Neither registration may take the app
        // down with it: this runs as the app starts, for a feature that is
        // optional, and a phone that will not say when it warms is only
        // asked again before each burst.
        val thermalListener = PowerManager.OnThermalStatusChangedListener { onChange() }
        val listening = runCatching { powerManager?.addThermalStatusListener(thermalListener) }.isSuccess
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) = onChange()
        }
        val filter = IntentFilter().apply {
            addAction(PowerManager.ACTION_POWER_SAVE_MODE_CHANGED)
            addAction(Intent.ACTION_POWER_CONNECTED)
            addAction(Intent.ACTION_POWER_DISCONNECTED)
        }
        // The system's own broadcasts only, which a receiver that is not
        // exported still gets.
        val receiving = runCatching {
            ContextCompat.registerReceiver(context, receiver, filter, ContextCompat.RECEIVER_NOT_EXPORTED)
        }.isSuccess
        return AutoCloseable {
            if (listening) runCatching { powerManager?.removeThermalStatusListener(thermalListener) }
            if (receiving) runCatching { context.unregisterReceiver(receiver) }
        }
    }
}

/**
 * What the scheduler asks of a book's index, behind an interface so its loop
 * can be driven by a script: the real one is [AskIndexStore].
 */
interface EmbeddingWork {
    /** Builds the book's index if it is missing or stale. */
    suspend fun prepare(source: BookSource)

    /**
     * @param paratext how the book's front and back matter is counted: the
     *   reader's setting for the open book, always left out for an earlier
     *   volume of its series.
     */
    suspend fun progress(
        bookUuid: String,
        modelId: String,
        upToSpine: Int?,
        ensureSpans: Boolean,
        paratext: ParatextPolicy = ParatextPolicy.READER_SETTING,
    ): AskIndexStore.EmbeddingProgress

    /** One batch: how many spans it finished. Throws when the model cannot embed. */
    suspend fun embedNextBatch(
        bookUuid: String,
        embedder: EmbeddingModel,
        scope: AskIndexStore.EmbeddingScope,
        maxSpans: Int,
        paratext: ParatextPolicy = ParatextPolicy.READER_SETTING,
    ): Int

    /** Drops every decoded vector from memory. */
    suspend fun clearSpanCaches()
}

/** The real work, over the app's one index store. */
class StoreEmbeddingWork(
    private val store: AskIndexStore,
    private val prepareIndex: suspend (BookSource) -> Unit,
) : EmbeddingWork {
    override suspend fun prepare(source: BookSource) = prepareIndex(source)

    override suspend fun progress(
        bookUuid: String,
        modelId: String,
        upToSpine: Int?,
        ensureSpans: Boolean,
        paratext: ParatextPolicy,
    ): AskIndexStore.EmbeddingProgress = store.embeddingProgress(bookUuid, modelId, upToSpine, ensureSpans, paratext)

    override suspend fun embedNextBatch(
        bookUuid: String,
        embedder: EmbeddingModel,
        scope: AskIndexStore.EmbeddingScope,
        maxSpans: Int,
        paratext: ParatextPolicy,
    ): Int = store.embedNextBatch(bookUuid, embedder, scope, maxSpans, paratext)

    override suspend fun clearSpanCaches() = store.clearAllSpanCaches()
}

/**
 * Indexes the book open in the reader for the search model, in the foreground
 * and no faster than the phone can afford: Swift's `EmbeddingScheduler`.
 *
 * - **Catch-up** runs hard through the chapters up to the reader's, with a
 *   debounced mark beside the reader's sparkle, stepping down after ten
 *   seconds on battery and speeding up when the Ask sheet opens.
 * - **Earlier series volumes.** Once the chapters read are caught up, the
 *   downloaded earlier books of the series are embedded quietly — newest
 *   first, each to its end, with their front and back matter left out — at
 *   look-ahead's pace and with no mark.
 * - **Look-ahead** then finishes the unread chapters quietly, in small bursts
 *   with long rests on battery and briskly on the charger, with no mark.
 * - **Memory.** The model is loaded as the Ask sheet opens, and unloaded a
 *   minute after the last work, at once when the app goes to the background
 *   with no question in flight, and at once when the system asks for memory.
 *
 * One loop at a time ([driver]). What it holds to, each of which shipped
 * broken once on the iPhone:
 *
 * - **A loop tidies up only after itself.** A stopped loop is usually inside
 *   a batch and exits late, when another may have been started in its place.
 *   It clears the handle, the mark and the idle timer only while the handle
 *   is still its own; cleared regardless, a third loop could start beside the
 *   second and a stop had nothing to cancel.
 * - **A stop reaches the batch.** The batch runs inside the loop's own
 *   coroutine, so cancelling the loop cancels it, and a cancelled batch never
 *   loads the model the stop has just unloaded.
 * - **A model that cannot embed pauses the loop.** A batch that throws ends
 *   it until something wakes it; and so do two bursts running that settle
 *   nothing ([EmbeddingPolicy.ZERO_PROGRESS_LIMIT]). Catch-up has no rest
 *   between bursts, so asking again would spin.
 *
 * Main-thread only: every member is called on [scope]'s dispatcher, and the
 * batches themselves run off it ([batchContext]).
 *
 * @param model the installed model, for loading it ahead and letting it go;
 *   null where a suite hands over only an embedder.
 * @param activeEmbedder the embedder while the model is ready, else null.
 * @param mayIndex whether a book is indexed at all just now: Ask switched on
 *   and something to answer with. Asked before a loop starts and on every
 *   pass of one, so a loop never outlives it.
 * @param batchContext where a batch runs, by the priority its pace asks for.
 * @param nanoTime a clock that only goes forward.
 */
class EmbeddingScheduler(
    private val scope: CoroutineScope,
    private val work: EmbeddingWork,
    private val model: SearchModel?,
    private val activeEmbedder: () -> EmbeddingModel?,
    private val environment: EmbeddingEnvironment = EmbeddingEnvironment.Steady,
    private val mayIndex: () -> Boolean = { true },
    private val onIndexingBooksChanged: (Set<String>) -> Unit = {},
    private val batchContext: (EmbeddingPolicy.Priority) -> CoroutineContext = ::lowPriorityContext,
    private val nanoTime: () -> Long = System::nanoTime,
) : AutoCloseable {
    private class ActiveBook(val source: BookSource, val currentSpine: Int, val preparation: Job?)

    private var activeBook: ActiveBook? = null

    /**
     * The downloaded earlier volumes of a series, by the uuid of the book
     * that is open, newest first (Book N-1, N-2, … 1), so the most recent
     * book is finished first.
     */
    private val earlierVolumesByBook = HashMap<String, List<BookSource>>()

    /**
     * The earlier volume being prepared or embedded, so that removing its
     * download in the middle of a batch stops the loop at once.
     */
    private var embeddingEarlierUuid: String? = null
    private val openAskSheets = mutableSetOf<String>()
    private var isAppActive = true
    private var isOnDeviceAskRunning = false

    /** The one loop, and the handle a stop cancels. Cleared by [stopDriver], or by the loop itself as it ends — never by a loop that was replaced. */
    private var driver: Job? = null

    /**
     * A wake since the loop's last pass began. A loop may be past the point
     * where that pass would have seen what the wake was for, so one that ends
     * with this set is started again.
     */
    private var isWoken = false

    /** The loop's rest between bursts, cancelled to wake it early. */
    private var sleeper: Job? = null
    private var prewarm: Job? = null
    private var idleUnload: Job? = null
    private var spinnerDebounce: Job? = null

    private var indexingBooks: Set<String> = emptySet()
        set(value) {
            if (field == value) return
            field = value
            onIndexingBooksChanged(value)
        }

    private var lastThermal: EmbeddingPolicy.Thermal = environment.thermal
    private var thermalHysteresisUntil: Long? = null
    private var baselineMsPerSpan: Double? = null
    private var lastSlowdownFactor = 1.0
    private var sustainedCatchUpStart: Long? = null

    private val observation: AutoCloseable = environment.observe { handleEnvironmentChange() }

    /** Stops listening to the phone, and everything in flight. */
    override fun close() {
        observation.close()
        stopDriver()
        cancelPrewarm()
        cancelIdleUnload()
        clearSpinner()
    }

    // For tests, and for the coordinator's own

    /** Whether a loop is believed to be running: the handle the mark and [stopDriver] both go by. */
    val isDriverRunning: Boolean get() = driver != null

    /** The book being indexed, if any. */
    val activeBookUuid: String? get() = activeBook?.source?.bookUuid

    /** Whether the idle timer is running. */
    internal val isIdleUnloadScheduled: Boolean get() = idleUnload != null

    // What happens to the book, the sheet, the app and the phone

    /**
     * The book in the reader, and the chapter the reader is in. Called again
     * for every chapter turned, which is what moves catch-up's target.
     *
     * @param preparation the index build the Ask sheet started, if one is
     *   running, waited for and not raced.
     */
    fun activateBook(source: BookSource, chapterIndex: Int, preparation: Job? = null) {
        val bookChanged = activeBook?.source?.bookUuid != source.bookUuid
        activeBook = ActiveBook(source, chapterIndex, preparation)
        if (bookChanged) {
            sustainedCatchUpStart = null
            clearSpinner()
        }
        ensureDriverRunningOrWake()
    }

    fun deactivateBook(bookUuid: String) {
        if (activeBook?.source?.bookUuid == bookUuid) clearActiveBook()
        earlierVolumesByBook.remove(bookUuid)
        openAskSheets.remove(bookUuid)
    }

    private fun clearActiveBook() {
        activeBook = null
        sustainedCatchUpStart = null
        stopDriver()
        clearSpinner()
        scheduleIdleUnloadIfIdle()
    }

    /**
     * Starts the loop again when the earlier volume it was embedding is no
     * longer one it may: stopping it is what takes the batch in flight with it.
     */
    private fun restartDriverIfEmbeddingEarlier(isGone: (String) -> Boolean) {
        val earlier = embeddingEarlierUuid ?: return
        if (!isGone(earlier)) return
        stopDriver()
        ensureDriverRunningOrWake()
    }

    /** The reader is about to ask: the model is loaded while they type, and catch-up is given priority. */
    fun askSheetOpened(bookUuid: String) {
        openAskSheets.add(bookUuid)
        cancelIdleUnload()
        prewarmModel()
        ensureDriverRunningOrWake()
    }

    fun askSheetClosed(bookUuid: String) {
        openAskSheets.remove(bookUuid)
        if (driver != null) wakeSleep() else scheduleIdleUnloadIfIdle()
    }

    /**
     * @param onDeviceRunning whether the phone's own model is working out an answer.
     * @param anyJobRunning whether any question is in flight, to a provider included.
     */
    fun updateAskJobState(onDeviceRunning: Boolean, anyJobRunning: Boolean) {
        isOnDeviceAskRunning = onDeviceRunning
        if (onDeviceRunning) {
            cancelIdleUnload()
            wakeSleep()
            clearSpinner()
        } else if (!isAppActive) {
            // The last question finished after the app went to the background.
            if (!anyJobRunning) unloadNow(includingCaches = false)
        } else {
            ensureDriverRunningOrWake()
            scheduleIdleUnloadIfIdle()
        }
    }

    fun appDidBecomeActive() {
        isAppActive = true
        // A sheet left open across the trip away: the model, unloaded as the
        // app went, is loaded again before the reader's next question.
        if (openAskSheets.isNotEmpty()) prewarmModel()
        ensureDriverRunningOrWake()
    }

    fun appDidEnterBackground(hasWorkingJob: Boolean) {
        isAppActive = false
        stopDriver()
        cancelPrewarm()
        cancelIdleUnload()
        clearSpinner()
        if (!hasWorkingJob) unloadNow(includingCaches = false)
    }

    /** The phone got hotter or cooler, Battery Saver changed, or the charger did. */
    fun handleEnvironmentChange() {
        val now = environment.thermal
        if (now > lastThermal) thermalHysteresisUntil = nanoTime() + (EmbeddingPolicy.THERMAL_HYSTERESIS_SECONDS * 1e9).toLong()
        lastThermal = now
        ensureDriverRunningOrWake()
    }

    /**
     * The system wants memory back. The loop stops and the decoded vectors
     * go; the model goes too unless a question is using it this instant
     * (which then finishes on it, and the idle timer takes it after).
     */
    fun handleMemoryWarning(hasWorkingJob: Boolean) {
        stopDriver()
        cancelPrewarm()
        cancelIdleUnload()
        clearSpinner()
        if (!hasWorkingJob) {
            unloadNow(includingCaches = true)
        } else {
            model?.unloadIfIdle(Duration.ZERO)
            scope.launch { work.clearSpanCaches() }
            scheduleIdleUnloadIfIdle()
        }
    }

    fun modelBecameReady() {
        ensureDriverRunningOrWake()
    }

    fun modelRemoved() {
        stopDriver()
        cancelPrewarm()
        cancelIdleUnload()
        clearSpinner()
    }

    /**
     * The downloaded earlier volumes of [currentBookUuid]'s series, newest
     * first so Book N-1 is the first to be found by meaning. An empty list
     * clears them, and stops a batch of one that is in flight.
     */
    fun setEarlierVolumes(sources: List<BookSource>, currentBookUuid: String) {
        val seen = hashSetOf(currentBookUuid)
        val unique = sources.filter { seen.add(it.bookUuid) }
        val previousUuids = earlierVolumesByBook[currentBookUuid].orEmpty().map { it.bookUuid }
        val nextUuids = unique.map { it.bookUuid }
        if (previousUuids == nextUuids) return

        if (unique.isEmpty()) earlierVolumesByBook.remove(currentBookUuid) else earlierVolumesByBook[currentBookUuid] = unique
        if (activeBook?.source?.bookUuid != currentBookUuid) return
        restartDriverIfEmbeddingEarlier { it !in nextUuids }
        if (unique.isNotEmpty()) ensureDriverRunningOrWake()
    }

    /**
     * Forgets [bookUuid] as the open book and as an earlier volume of any
     * other, so deleting a download never builds its index again.
     */
    fun removeBook(bookUuid: String) {
        indexingBooks = indexingBooks - bookUuid
        keepEarlierVolumes { it != bookUuid }
        deactivateBook(bookUuid)
        restartDriverIfEmbeddingEarlier { it == bookUuid }
    }

    /** An account left: only [kept] — the device's own books — may still be indexed. */
    fun purgeBooks(kept: Set<String>) {
        openAskSheets.retainAll(kept)
        indexingBooks = indexingBooks.filterTo(HashSet()) { it in kept }
        keepEarlierVolumes { it in kept }
        val active = activeBook
        if (active != null && active.source.bookUuid !in kept) clearActiveBook()
        restartDriverIfEmbeddingEarlier { it !in kept }
    }

    /** Drops every earlier volume, and every open book's list of them, that [isKept] turns away. */
    private fun keepEarlierVolumes(isKept: (String) -> Boolean) {
        val remaining = earlierVolumesByBook
            .filterKeys(isKept)
            .mapValues { (_, volumes) -> volumes.filter { isKept(it.bookUuid) } }
            .filterValues { it.isNotEmpty() }
        earlierVolumesByBook.clear()
        earlierVolumesByBook.putAll(remaining)
    }

    /** The earlier volumes registered for [bookUuid], newest first. For tests. */
    internal fun earlierVolumes(bookUuid: String): List<String> = earlierVolumesByBook[bookUuid].orEmpty().map { it.bookUuid }

    // The loop

    private fun ensureDriverRunningOrWake() {
        if (!isAppActive || activeBook == null || !mayIndex() || activeEmbedder() == null) return
        if (driver != null) {
            isWoken = true
            wakeSleep()
            return
        }
        // Lazily, so the handle is this loop's before a line of it runs.
        val loop = scope.launch(start = CoroutineStart.LAZY) { runLoop() }
        driver = loop
        loop.start()
    }

    private fun stopDriver() {
        sleeper?.cancel()
        sleeper = null
        // Cancelled, and no longer the current loop whether or not another is
        // started: what it does on its way out is not this scheduler's state
        // to change any more.
        driver?.cancel()
        driver = null
        embeddingEarlierUuid = null
    }

    private fun wakeSleep() {
        sleeper?.cancel()
        sleeper = null
    }

    private suspend fun runLoop() {
        val self = currentCoroutineContext()[Job]
        var sessionBook: String? = null
        var sessionWritten = 0
        var sessionStart: Long? = null
        // The earlier volumes this loop has finished, or passed over.
        val completedEarlier = HashSet<String>()
        try {
            var zeroProgressBursts = 0
            while (true) {
                // A loop over work that never suspends still lets the main thread go.
                yield()
                isWoken = false
                embeddingEarlierUuid = null
                if (!isAppActive || !mayIndex()) break
                val book = activeBook ?: break
                val embedder = activeEmbedder() ?: break

                val uuid = book.source.bookUuid
                if (sessionBook != uuid) {
                    logSession(sessionBook, sessionWritten, sessionStart)
                    sessionBook = uuid
                    sessionWritten = 0
                    sessionStart = null
                    sustainedCatchUpStart = null
                    completedEarlier.clear()
                }

                book.preparation?.join()
                currentCoroutineContext().ensureActive()

                try {
                    work.prepare(book.source)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (error: Throwable) {
                    IssaLog.info("ask background embedding paused", mapOf("kind" to error.javaClass.simpleName))
                    break
                }
                currentCoroutineContext().ensureActive()

                // Read again: the reader may have turned a chapter while the index was built.
                val current = activeBook
                if (current == null || current.source.bookUuid != uuid) continue
                val targetSpine = current.currentSpine

                val read: AskIndexStore.EmbeddingProgress
                val whole: AskIndexStore.EmbeddingProgress
                try {
                    read = work.progress(uuid, embedder.modelId, targetSpine, ensureSpans = true)
                    whole = work.progress(uuid, embedder.modelId, null, ensureSpans = false)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (error: Throwable) {
                    break
                }
                // Stopped while the counts were read: nothing below is this
                // loop's to do, the mark least of all.
                currentCoroutineContext().ensureActive()

                val readMissing = maxOf(0, read.total - read.embedded)
                val bookMissing = maxOf(0, whole.total - whole.embedded)
                val nextEarlier = earlierVolumesByBook[uuid].orEmpty().firstOrNull { it.bookUuid !in completedEarlier }

                val tier = when {
                    readMissing > 0 -> EmbeddingPolicy.Tier.CATCH_UP
                    nextEarlier != null -> EmbeddingPolicy.Tier.EARLIER_VOLUMES
                    bookMissing > 0 -> EmbeddingPolicy.Tier.LOOK_AHEAD
                    else -> {
                        // The book, and any earlier books of its series, are done.
                        clearSpinner()
                        sustainedCatchUpStart = null
                        break
                    }
                }
                if (tier != EmbeddingPolicy.Tier.CATCH_UP) {
                    clearSpinner()
                    sustainedCatchUpStart = null
                } else if (sustainedCatchUpStart == null) {
                    sustainedCatchUpStart = nanoTime()
                }

                val conditions = currentConditions()
                val pace = EmbeddingPolicy.pace(tier, conditions)
                if (pace == null) {
                    clearSpinner()
                    sustainedCatchUpStart = null
                    if (conditions.onDeviceAskRunning) {
                        // Until the answer is done, which wakes this.
                        interruptibleSleep(30.seconds)
                        continue
                    }
                    val until = thermalHysteresisUntil
                    if (conditions.inThermalHysteresis && until != null) {
                        val remaining = (until - nanoTime()).nanoseconds
                        if (remaining > Duration.ZERO) {
                            interruptibleSleep(remaining)
                            continue
                        }
                    }
                    // Paused for heat, Battery Saver or a low battery: the
                    // phone's own changes start a loop again.
                    break
                }

                cancelIdleUnload()

                val targetUuid: String
                val batch: AskIndexStore.EmbeddingScope
                val paratext: ParatextPolicy
                if (tier == EmbeddingPolicy.Tier.EARLIER_VOLUMES && nextEarlier != null) {
                    embeddingEarlierUuid = nextEarlier.bookUuid
                    val isPending = try {
                        work.prepare(nextEarlier)
                        currentCoroutineContext().ensureActive()
                        val progress = work.progress(
                            nextEarlier.bookUuid, embedder.modelId, null, ensureSpans = true, paratext = ParatextPolicy.FORCED,
                        )
                        currentCoroutineContext().ensureActive()
                        progress.embedded < progress.total
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (error: Throwable) {
                        logEarlierVolumeSkipped(error)
                        false
                    }
                    if (!isPending) {
                        completedEarlier.add(nextEarlier.bookUuid)
                        continue
                    }
                    targetUuid = nextEarlier.bookUuid
                    batch = AskIndexStore.EmbeddingScope.All
                    paratext = ParatextPolicy.FORCED
                } else {
                    if (tier == EmbeddingPolicy.Tier.CATCH_UP) scheduleSpinnerIfNeeded(uuid, readMissing)
                    targetUuid = uuid
                    batch = if (tier == EmbeddingPolicy.Tier.CATCH_UP) {
                        AskIndexStore.EmbeddingScope.UpToSpine(targetSpine)
                    } else {
                        AskIndexStore.EmbeddingScope.AfterSpine(targetSpine)
                    }
                    paratext = ParatextPolicy.READER_SETTING
                }

                val burstStart = nanoTime()
                val written = try {
                    runBurst(targetUuid, embedder, batch, pace, paratext)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (error: Throwable) {
                    if (targetUuid != uuid) {
                        // One earlier volume that cannot be embedded is passed
                        // over for this run; the open book and the others
                        // carry on.
                        logEarlierVolumeSkipped(error)
                        completedEarlier.add(targetUuid)
                        continue
                    }
                    // A batch that throws is a model that cannot embed (a span
                    // it merely cannot embed is set aside by the store, and
                    // counted). Pause and leave: never the same batch again.
                    IssaLog.info("ask background embedding paused", mapOf("kind" to error.javaClass.simpleName))
                    break
                }
                currentCoroutineContext().ensureActive()

                if (written > 0) {
                    zeroProgressBursts = 0
                    if (targetUuid == uuid) {
                        if (sessionStart == null) sessionStart = burstStart
                        sessionWritten += written
                    }
                    updateThroughputBaseline(written, nanoTime() - burstStart)
                } else if (tier == EmbeddingPolicy.Tier.EARLIER_VOLUMES) {
                    // Counted as pending and nothing settled: this volume is
                    // left for another run, and the next one is tried.
                    completedEarlier.add(targetUuid)
                    continue
                } else if (tier == EmbeddingPolicy.Tier.LOOK_AHEAD) {
                    // Spans counted as pending and none of them settled: the
                    // index went or was replaced under the batch. Nothing
                    // more is tried; whatever next wakes the loop counts
                    // again, and a reader who went back is caught up by the
                    // first tier on that pass.
                    break
                } else {
                    // Catch-up with spans pending and none settled: an index
                    // replaced under the batch, once. Twice running is a loop
                    // that cannot move, and with no rest at this pace it
                    // would spin.
                    zeroProgressBursts += 1
                    if (zeroProgressBursts >= EmbeddingPolicy.ZERO_PROGRESS_LIMIT) {
                        IssaLog.info("ask background embedding paused", mapOf("kind" to "no progress"))
                        break
                    }
                }

                if (pace.cooldown > Duration.ZERO) interruptibleSleep(pace.cooldown)
            }
        } finally {
            logSession(sessionBook, sessionWritten, sessionStart)
            // Only a loop that ended by itself tidies up. One that was stopped
            // has been tidied up after already, by whoever stopped it, and the
            // handle, the mark and the idle timer may by now belong to the
            // loop that replaced it.
            if (driver === self) {
                driver = null
                embeddingEarlierUuid = null
                clearSpinner()
                if (isWoken) ensureDriverRunningOrWake()
                scheduleIdleUnloadIfIdle()
            }
        }
    }

    private fun logEarlierVolumeSkipped(error: Throwable) {
        IssaLog.info("ask earlier-volume embedding skipped", mapOf("kind" to error.javaClass.simpleName))
    }

    /**
     * One burst, off the main thread at its pace's priority, inside the
     * loop's own coroutine: a loop that is stopped takes its batch with it,
     * and a batch that was cancelled embeds nothing more.
     */
    private suspend fun runBurst(
        bookUuid: String,
        embedder: EmbeddingModel,
        batch: AskIndexStore.EmbeddingScope,
        pace: EmbeddingPolicy.Pace,
        paratext: ParatextPolicy,
    ): Int = withContext(batchContext(pace.priority)) { work.embedNextBatch(bookUuid, embedder, batch, pace.batchSize, paratext) }

    /** Rests for [duration], or until [wakeSleep]. A loop that is stopped while resting leaves at once. */
    private suspend fun interruptibleSleep(duration: Duration) = coroutineScope {
        val nap = launch { delay(duration) }
        sleeper = nap
        nap.join()
        if (sleeper === nap) sleeper = null
    }

    // Conditions

    private fun currentConditions(): EmbeddingPolicy.DeviceConditions {
        val now = nanoTime()
        val power = environment.power
        val until = thermalHysteresisUntil
        val inHysteresis = until != null && now < until
        if (until != null && !inHysteresis) thermalHysteresisUntil = null
        val active = activeBook
        return EmbeddingPolicy.DeviceConditions(
            thermal = environment.thermal,
            isPowerSaveMode = environment.isPowerSaveMode,
            isCharging = power.isCharging,
            batteryLevel = power.batteryLevel,
            askSheetOpen = if (active != null) active.source.bookUuid in openAskSheets else openAskSheets.isNotEmpty(),
            onDeviceAskRunning = isOnDeviceAskRunning,
            sustainedCatchUpSeconds = sustainedCatchUpStart?.let { (now - it) / 1e9 } ?: 0.0,
            slowdownFactor = lastSlowdownFactor,
            inThermalHysteresis = inHysteresis,
        )
    }

    private fun updateThroughputBaseline(written: Int, elapsedNanos: Long) {
        if (written <= 0) return
        val msPerSpan = elapsedNanos / 1e6 / written
        // Not the first load, which is seconds for one span and no measure of the pace.
        if (msPerSpan <= 1.0 || msPerSpan >= 1_000.0) return
        val baseline = baselineMsPerSpan
        if (baseline == null) {
            baselineMsPerSpan = msPerSpan
            lastSlowdownFactor = 1.0
            return
        }
        lastSlowdownFactor = msPerSpan / maxOf(baseline, 1.0)
        // Follows a faster pace down slowly, and never a slower one up.
        if (msPerSpan < baseline) baselineMsPerSpan = baseline * 0.8 + msPerSpan * 0.2
    }

    /** One line for a run of indexing, with counts and times only: never the book. */
    private fun logSession(bookUuid: String?, written: Int, start: Long?) {
        if (bookUuid == null || written <= 0 || start == null) return
        val ms = (nanoTime() - start) / 1_000_000
        IssaLog.info(
            "ask background embeddings finished",
            mapOf("written" to written.toString(), "ms" to ms.toString(), "msPerSpan" to (ms / written).toString()),
        )
    }

    // The reader's mark

    private fun scheduleSpinnerIfNeeded(bookUuid: String, readMissing: Int) {
        if (readMissing <= 0) {
            clearSpinner()
            return
        }
        if (bookUuid in indexingBooks || spinnerDebounce != null) return
        lateinit var task: Job
        task = scope.launch(start = CoroutineStart.LAZY) {
            delay(EmbeddingPolicy.spinnerDebounceDelay)
            if (spinnerDebounce !== task) return@launch
            spinnerDebounce = null
            if (driver != null && activeBook?.source?.bookUuid == bookUuid && !isOnDeviceAskRunning) {
                indexingBooks = indexingBooks + bookUuid
            }
        }
        spinnerDebounce = task
        task.start()
    }

    private fun clearSpinner() {
        spinnerDebounce?.cancel()
        spinnerDebounce = null
        if (indexingBooks.isNotEmpty()) indexingBooks = emptySet()
    }

    // Loading the model ahead, and letting it go

    private fun prewarmModel() {
        val model = model ?: return
        if (!isAppActive || activeEmbedder() == null || prewarm != null) return
        cancelIdleUnload()
        lateinit var task: Job
        task = scope.launch(start = CoroutineStart.LAZY) {
            try {
                model.prewarm()
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (error: Throwable) {
                IssaLog.info("ask embedding prewarm skipped", mapOf("kind" to error.javaClass.simpleName))
            }
            // A prewarm that was cancelled finishes late, and must not clear
            // the handle of the one started after it.
            if (prewarm !== task) return@launch
            prewarm = null
            if (!isAppActive && !isOnDeviceAskRunning) unloadNow(includingCaches = false) else scheduleIdleUnloadIfIdle()
        }
        prewarm = task
        task.start()
    }

    private fun cancelPrewarm() {
        prewarm?.cancel()
        prewarm = null
    }

    private val isIdle: Boolean
        get() = driver == null && openAskSheets.isEmpty() && !isOnDeviceAskRunning && prewarm == null

    private fun scheduleIdleUnloadIfIdle() {
        val model = model ?: return
        if (!isIdle) return
        cancelIdleUnload()
        lateinit var task: Job
        task = scope.launch(start = CoroutineStart.LAZY) {
            delay(EmbeddingPolicy.idleUnloadDelay)
            if (idleUnload !== task) return@launch
            idleUnload = null
            if (!isIdle) return@launch
            // Used meanwhile by a question to a provider, which this
            // scheduler does not count: wait the same again, not unload
            // under it.
            if (!model.unloadIfIdle(EmbeddingPolicy.idleUnloadDelay) && model.isResident) scheduleIdleUnloadIfIdle()
        }
        idleUnload = task
        task.start()
    }

    private fun cancelIdleUnload() {
        idleUnload?.cancel()
        idleUnload = null
    }

    private fun unloadNow(includingCaches: Boolean) {
        cancelPrewarm()
        cancelIdleUnload()
        model?.unload()
        if (includingCaches) scope.launch { work.clearSpanCaches() }
    }

    companion object {
        /**
         * Where a batch runs: off the main thread, on a thread made less
         * urgent for as long as the batch has it. The model does its work on
         * a thread of its own, and the element goes there with the call, so
         * the inference itself is what is slowed down.
         */
        fun lowPriorityContext(priority: EmbeddingPolicy.Priority): CoroutineContext = Dispatchers.Default + ThreadPriority(
            when (priority) {
                EmbeddingPolicy.Priority.USER_INITIATED -> Process.THREAD_PRIORITY_DEFAULT
                // Between the two: yields to the page and the player, without
                // being confined to the small cores.
                EmbeddingPolicy.Priority.UTILITY -> Process.THREAD_PRIORITY_DEFAULT + 5 * Process.THREAD_PRIORITY_LESS_FAVORABLE
                EmbeddingPolicy.Priority.BACKGROUND -> Process.THREAD_PRIORITY_BACKGROUND
            },
        )
    }
}

/**
 * Runs a coroutine's work at a thread priority, on whichever thread it is
 * resumed, and puts the thread back as it was when the coroutine leaves it.
 */
internal class ThreadPriority(private val priority: Int) : ThreadContextElement<Int?>, AbstractCoroutineContextElement(Key) {
    companion object Key : CoroutineContext.Key<ThreadPriority>

    override fun updateThreadContext(context: CoroutineContext): Int? = runCatching {
        val tid = Process.myTid()
        Process.getThreadPriority(tid).also { Process.setThreadPriority(tid, priority) }
    }.getOrNull()

    override fun restoreThreadContext(context: CoroutineContext, oldState: Int?) {
        if (oldState != null) runCatching { Process.setThreadPriority(Process.myTid(), oldState) }
    }
}
