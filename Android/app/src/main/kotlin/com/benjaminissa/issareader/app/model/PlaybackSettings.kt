package com.benjaminissa.issareader.app.model

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.benjaminissa.issareader.core.IssaJson
import com.benjaminissa.issareader.core.KeyValueStore
import com.benjaminissa.issareader.core.diagnostics.IssaLog
import com.benjaminissa.issareader.core.sync.HistoryKeeping
import com.benjaminissa.issareader.playback.CommandMap
import com.benjaminissa.issareader.playback.ControlSurface
import com.benjaminissa.issareader.playback.PlaybackRate
import com.benjaminissa.issareader.playback.ProgressScope
import com.benjaminissa.issareader.playback.VolumeTrim
import com.benjaminissa.issareader.render.EInkNarrationMark
import com.benjaminissa.issareader.render.PageLayout
import com.benjaminissa.issareader.render.PageTurnStyle
import com.benjaminissa.issareader.render.ReaderStyle
import com.benjaminissa.issareader.render.ReaderStyleOverride
import com.benjaminissa.issareader.render.ReaderTheme
import kotlinx.serialization.KSerializer
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.builtins.MapSerializer
import kotlinx.serialization.builtins.serializer

/**
 * Persisted playback and reading preferences.
 *
 * Swift keeps these in the App Group's defaults so the widget reads the same
 * values; Android's widget reads only the snapshot, so they live in the app's
 * own [KeyValueStore] — the same keys and the same JSON shapes, so a value
 * written by one client is read the same way by the other's code.
 *
 * Observable: every preference is Compose snapshot state, so a settings screen
 * redraws as it moves; a non-Compose consumer (the media session's command map)
 * uses `snapshotFlow`. Main-thread only, as the Swift class is `@MainActor`.
 *
 * @param centre where an account's exit is announced (see [SignOutCentre]):
 *   injectable so a test posting it reaches only its own instance.
 */
class PlaybackSettings(
    private val defaults: KeyValueStore,
    centre: SignOutCentre = SignOutCentre.default,
) {
    private var commandMapState by mutableStateOf(load(CommandMap.serializer(), COMMAND_MAP_KEY) ?: CommandMap())
    var commandMap: CommandMap
        get() = commandMapState
        set(value) {
            commandMapState = value
            persist(CommandMap.serializer(), value, COMMAND_MAP_KEY)
            playbackChanged()
        }

    private var readerStyleState by mutableStateOf(load(ReaderStyle.serializer(), READER_STYLE_KEY) ?: ReaderStyle())
    var readerStyle: ReaderStyle
        get() = readerStyleState
        set(value) {
            readerStyleState = value
            persist(ReaderStyle.serializer(), value, READER_STYLE_KEY)
        }

    /**
     * Clamped on the way in and on the way out.
     *
     * It accepted anything: the bound speed controls walked to 5.0×, a value no
     * menu offers and the transport renders as "5×", and `storedRate > 0` let
     * it back in on the next launch — so a rate reached by holding a button
     * was persisted with no control able to show or undo it. Clamp, then
     * persist the clamped value, in one pass.
     */
    private var playbackRateState by mutableStateOf(
        defaults.getString(RATE_KEY)?.toDoubleOrNull()?.takeIf { it > 0 }?.let(PlaybackRate::clamped) ?: 1.0,
    )
    var playbackRate: Double
        get() = playbackRateState
        set(value) {
            val legal = PlaybackRate.clamped(value)
            playbackRateState = legal
            defaults.putString(RATE_KEY, legal.toString())
        }

    /**
     * Whether a progress bar stands for the whole book or the current chapter.
     *
     * Stored as a raw string beside [playbackRate] rather than folded into
     * [readerStyle] or [commandMap]: the first re-paginates the open book on
     * any change, and the second re-registers every remote command. This is a
     * display choice and should cost nothing.
     *
     * Absent until the picker is first moved, so the fallback moves everyone
     * who never chose and leaves alone everyone who did.
     */
    private var progressScopeState by mutableStateOf(
        defaults.getString(PROGRESS_SCOPE_KEY)?.let { raw -> ProgressScope.entries.firstOrNull { it.rawValue == raw } }
            ?: ProgressScope.CHAPTER,
    )
    var progressScope: ProgressScope
        get() = progressScopeState
        set(value) {
            progressScopeState = value
            defaults.putString(PROGRESS_SCOPE_KEY, value.rawValue)
            playbackChanged()
        }

    /**
     * Whether the reader offers to answer questions about the book.
     *
     * Off until asked for (an absent key reads false), and beside
     * [progressScope] rather than in [readerStyle]: turning a toolbar button
     * on or off should not cost the reader their place.
     */
    private var askEnabledState by mutableStateOf(defaults.getBoolean(ASK_ENABLED_KEY))
    var askEnabled: Boolean
        get() = askEnabledState
        set(value) {
            askEnabledState = value
            defaults.putBoolean(ASK_ENABLED_KEY, value)
        }

    /**
     * Where a new question starts, when the reader chose: `"device"`, or one
     * of their own providers by its raw name (`ProviderKind.rawValue`). Null
     * until they choose, which starts questions on the phone where it can
     * answer.
     *
     * A name and nothing else; the key is sealed in no-backup storage. A
     * default naming a place that is not on — a provider whose key has since
     * gone, or one the reader switched off — is passed over where it is read
     * (`AskDefaults`), not here, because these preferences travel in a backup
     * and keys do not.
     *
     * Read after [migrateAskDefaults] has carried the setting it replaces
     * over: the constructor runs that before this property is initialised.
     */
    private var askDefaultAnswererState by mutableStateOf(migratedAskDefault(defaults))
    var askDefaultAnswerer: String?
        get() = askDefaultAnswererState
        set(value) {
            askDefaultAnswererState = value
            defaults.putString(ASK_DEFAULT_ANSWERER_KEY, value)
        }

    /**
     * The reader's own providers they have switched off, by raw name. A
     * provider stays connected while it is off; it is only left out of the
     * places a question can go. A provider newly connected is on.
     */
    private var askProvidersOffState by mutableStateOf(load(stringListSerializer, ASK_PROVIDERS_OFF_KEY) ?: emptyList())
    var askProvidersOff: List<String>
        get() = askProvidersOffState
        set(value) {
            askProvidersOffState = value
            persist(stringListSerializer, value, ASK_PROVIDERS_OFF_KEY)
        }

    /**
     * Whether the reader closed the Ask sheet's prompt to connect an account
     * of their own. Once closed, it is not shown again.
     */
    private var askSetupNudgeDismissedState by mutableStateOf(defaults.getBoolean(ASK_SETUP_NUDGE_DISMISSED_KEY))
    var askSetupNudgeDismissed: Boolean
        get() = askSetupNudgeDismissedState
        set(value) {
            askSetupNudgeDismissedState = value
            defaults.putBoolean(ASK_SETUP_NUDGE_DISMISSED_KEY, value)
        }

    /**
     * The books for which the reader closed the Ask sheet's offer to download
     * the earlier books of the series. Per book, so the next book of the
     * series offers them again if they are still missing.
     */
    private var askSeriesDownloadDismissedState by mutableStateOf(load(stringListSerializer, ASK_SERIES_DOWNLOAD_DISMISSED_KEY) ?: emptyList())
    var askSeriesDownloadDismissed: List<String>
        get() = askSeriesDownloadDismissedState
        set(value) {
            askSeriesDownloadDismissedState = value
            persist(stringListSerializer, value, ASK_SERIES_DOWNLOAD_DISMISSED_KEY)
        }

    fun isSeriesDownloadDismissed(bookUuid: String): Boolean = bookUuid.isNotEmpty() && bookUuid in askSeriesDownloadDismissed

    fun dismissSeriesDownload(bookUuid: String) {
        if (bookUuid.isEmpty() || bookUuid in askSeriesDownloadDismissed) return
        askSeriesDownloadDismissed = askSeriesDownloadDismissed + bookUuid
    }

    /**
     * "Ask across a series" (1.12.1): whether a question can read the
     * earlier books of a series, and so whether their ebooks are fetched,
     * unseen, when a later book of the series lands (`SeriesEbookPlan`). On
     * unless the reader turns it off: an absent key reads as on. Off, the Ask
     * sheet offers no series question, and every hidden copy goes.
     */
    private var askSeriesState by mutableStateOf(defaults.getBooleanOrNull(ASK_SERIES_KEY) ?: true)
    var askSeries: Boolean
        get() = askSeriesState
        set(value) {
            askSeriesState = value
            defaults.putBoolean(ASK_SERIES_KEY, value)
        }

    /**
     * The books whose hidden copy the reader removed from Downloads &
     * storage: never fetched unseen again for this account. Cleared on
     * sign-out.
     */
    private var askSeriesHiddenRemovedState by mutableStateOf(load(stringListSerializer, ASK_SERIES_HIDDEN_REMOVED_KEY) ?: emptyList())
    var askSeriesHiddenRemoved: List<String>
        get() = askSeriesHiddenRemovedState
        set(value) {
            askSeriesHiddenRemovedState = value
            persist(stringListSerializer, value, ASK_SERIES_HIDDEN_REMOVED_KEY)
        }

    /**
     * The hidden fetches still to make, in the order they are made: planned
     * and waiting their turn, held for Wi-Fi, or failed and waiting to be
     * tried again. Kept, so a relaunch carries on where the last run left
     * off. Cleared on sign-out.
     */
    private var askSeriesHiddenPendingState by mutableStateOf(load(stringListSerializer, ASK_SERIES_HIDDEN_PENDING_KEY) ?: emptyList())
    var askSeriesHiddenPending: List<String>
        get() = askSeriesHiddenPendingState
        set(value) {
            askSeriesHiddenPendingState = value
            persist(stringListSerializer, value, ASK_SERIES_HIDDEN_PENDING_KEY)
        }

    /**
     * Whether Ask leaves a book's classified front- and back-matter paratext
     * out of what a question reads (introductions, character lists,
     * glossaries, next-book previews). On unless the reader turns it off: an
     * absent key reads as on.
     */
    private var askSkipParatextState by mutableStateOf(defaults.getBooleanOrNull(ASK_SKIP_PARATEXT_KEY) ?: true)
    var askSkipParatext: Boolean
        get() = askSkipParatextState
        set(value) {
            askSkipParatextState = value
            defaults.putBoolean(ASK_SKIP_PARATEXT_KEY, value)
        }

    /**
     * How a turned page moves: Slide, Cover, Curl or None. Slide unless the
     * reader chose otherwise — including a value this build cannot read,
     * which a later build might one day write.
     */
    private var pageTurnState by mutableStateOf(
        defaults.getString(PAGE_TURN_KEY)?.let(PageTurnStyle::fromRawValue) ?: PageTurnStyle.SLIDE,
    )
    var pageTurn: PageTurnStyle
        get() = pageTurnState
        set(value) {
            pageTurnState = value
            defaults.putString(PAGE_TURN_KEY, value.rawValue)
        }

    /**
     * Whether a chapter is cut into pages or is one long page to scroll. Pages
     * unless the reader chose otherwise, and for a word this build does not
     * know.
     *
     * Beside [pageTurn], which it leaves as it was for whoever goes back to
     * pages, and out of [readerStyle], whose changes set the chapter again.
     */
    private var pageLayoutState by mutableStateOf(PageLayout.fromStored(defaults.getString(PAGE_LAYOUT_KEY)))
    var pageLayout: PageLayout
        get() = pageLayoutState
        set(value) {
            pageLayoutState = value
            defaults.putString(PAGE_LAYOUT_KEY, value.rawValue)
        }

    /** Whether chapters scroll on this screen now: chosen, and not an E Ink one, which would draw every step of it. */
    val chaptersScroll: Boolean get() = pageLayout == PageLayout.SCROLL && !einkMode

    /**
     * Whether the reader prints the book's title in small type under the
     * footer's controls, where the navigation bar leaves a band to hold it.
     *
     * Beside [pageTurn] and out of [readerStyle] for the same reason: the title
     * is drawn in the band the system's navigation bar holds, which the page's
     * size already counts, so showing or hiding it cannot move a line, and it
     * should cost the reader nothing, least of all their place.
     *
     * On unless the reader turned it off: an absent key is the default, not a
     * choice, so [KeyValueStore.getBoolean] (which reads absent as off) is not
     * what reads it, and nothing is stored until the switch is first moved.
     */
    private var showsBookTitleState by mutableStateOf(defaults.getBooleanOrNull(SHOWS_BOOK_TITLE_KEY) ?: true)
    var showsBookTitle: Boolean
        get() = showsBookTitleState
        set(value) {
            showsBookTitleState = value
            defaults.putBoolean(SHOWS_BOOK_TITLE_KEY, value)
        }

    /**
     * Whether the book's own links are marked and can be followed: a footnote
     * opened over the page, a link to elsewhere in the book, a web page opened
     * in the browser. On unless the reader turned it off, and out of
     * [readerStyle] for the same reasons as [showsBookTitle]: it is not how a
     * page is set, and no book has one of its own.
     */
    private var followsLinksState by mutableStateOf(defaults.getBooleanOrNull(FOLLOWS_LINKS_KEY) ?: true)
    var followsLinks: Boolean
        get() = followsLinksState
        set(value) {
            followsLinksState = value
            defaults.putBoolean(FOLLOWS_LINKS_KEY, value)
        }

    /**
     * Whether the menu over a selection offers Look Up. On unless the reader
     * turned it off, read and kept as [showsBookTitle] is.
     */
    private var showsLookUpState by mutableStateOf(defaults.getBooleanOrNull(SHOWS_LOOK_UP_KEY) ?: true)
    var showsLookUp: Boolean
        get() = showsLookUpState
        set(value) {
            showsLookUpState = value
            defaults.putBoolean(SHOWS_LOOK_UP_KEY, value)
        }

    /**
     * Whether each book keeps a sync history: where the reader has been in it, on
     * this device, for thirty days. On unless the reader turned it off, read and
     * kept as [showsBookTitle] is. The four after it are what goes into it.
     */
    private var keepsHistoryState by mutableStateOf(defaults.getBooleanOrNull(KEEPS_HISTORY_KEY) ?: true)
    var keepsHistory: Boolean
        get() = keepsHistoryState
        set(value) {
            keepsHistoryState = value
            defaults.putBoolean(KEEPS_HISTORY_KEY, value)
        }

    /** Starts and pauses, and a book opened and closed. */
    private var historyStartsState by mutableStateOf(defaults.getBooleanOrNull(HISTORY_STARTS_KEY) ?: true)
    var historyStarts: Boolean
        get() = historyStartsState
        set(value) {
            historyStartsState = value
            defaults.putBoolean(HISTORY_STARTS_KEY, value)
        }

    /** The place before a skip, a jump or a drag along the scrubber. */
    private var historyMovesState by mutableStateOf(defaults.getBooleanOrNull(HISTORY_MOVES_KEY) ?: true)
    var historyMoves: Boolean
        get() = historyMovesState
        set(value) {
            historyMovesState = value
            defaults.putBoolean(HISTORY_MOVES_KEY, value)
        }

    /** Where a sleep timer was set, and where it ran out. */
    private var historySleepTimerState by mutableStateOf(defaults.getBooleanOrNull(HISTORY_SLEEP_TIMER_KEY) ?: true)
    var historySleepTimer: Boolean
        get() = historySleepTimerState
        set(value) {
            historySleepTimerState = value
            defaults.putBoolean(HISTORY_SLEEP_TIMER_KEY, value)
        }

    /** A quiet place every five minutes. */
    private var historyTicksState by mutableStateOf(defaults.getBooleanOrNull(HISTORY_TICKS_KEY) ?: true)
    var historyTicks: Boolean
        get() = historyTicksState
        set(value) {
            historyTicksState = value
            defaults.putBoolean(HISTORY_TICKS_KEY, value)
        }

    /** The five of them, as the recorder reads them. */
    val historyKeeping: HistoryKeeping
        get() = HistoryKeeping(
            keeps = keepsHistory, starts = historyStarts, moves = historyMoves,
            sleepTimer = historySleepTimer, ticks = historyTicks,
        )

    /**
     * Whether the app draws for an E Ink screen: black and white, without
     * animation. Off until asked for (an absent key reads false), and never
     * turned on by detection: the Palma 2 Pro is a colour panel.
     *
     * Beside [pageTurn] and out of [readerStyle], whose shape Swift shares and
     * whose changes re-paginate the open book. The page colour, highlighter and
     * page turn it overrides stay stored, so turning it off restores them.
     */
    private var einkModeState by mutableStateOf(defaults.getBoolean(EINK_MODE_KEY))
    var einkMode: Boolean
        get() = einkModeState
        set(value) {
            einkModeState = value
            defaults.putBoolean(EINK_MODE_KEY, value)
        }

    /**
     * How [einkMode] marks the sentence being read aloud. Underline unless the
     * reader chose otherwise, including a value this build cannot read.
     */
    private var einkNarrationMarkState by mutableStateOf(
        defaults.getString(EINK_NARRATION_MARK_KEY)?.let(EInkNarrationMark::fromRawValue) ?: EInkNarrationMark.UNDERLINE,
    )
    var einkNarrationMark: EInkNarrationMark
        get() = einkNarrationMarkState
        set(value) {
            einkNarrationMarkState = value
            defaults.putString(EINK_NARRATION_MARK_KEY, value.rawValue)
        }

    /**
     * Per-book departures from [readerStyle], keyed by book uuid. Device-local
     * and deliberately not synced: a size that suits a phone is wrong on a
     * television.
     */
    var bookStyles: Map<String, ReaderStyleOverride> by mutableStateOf(
        load(bookStylesSerializer, BOOK_STYLES_KEY) ?: emptyMap(),
    )
        private set

    private fun replaceBookStyles(value: Map<String, ReaderStyleOverride>) {
        bookStyles = value
        persist(bookStylesSerializer, value, BOOK_STYLES_KEY)
    }

    /**
     * How far each book departs from the level it was recorded at, in
     * decibels, keyed by book uuid. Only departures are stored, so a book
     * returned to "as recorded" leaves nothing behind.
     */
    var bookVolumeTrims: Map<String, Int> by mutableStateOf(emptyMap())
        private set

    private fun replaceBookVolumeTrims(value: Map<String, Int>) {
        bookVolumeTrims = value
        persist(trimsSerializer, value, BOOK_VOLUME_DECIBELS_KEY)
    }

    private val signOutObservation: AutoCloseable

    private val playbackObservers = mutableListOf<() -> Unit>()

    /**
     * Calls [listener] after every change to [commandMap] or [progressScope]:
     * what the system's transport is built from, and what its numbers mean.
     * Swift's `NowPlayingController` observed the two through `@Observable`;
     * a plain listener keeps the media session in step whether or not any
     * screen is composed.
     */
    fun observePlayback(listener: () -> Unit): AutoCloseable {
        playbackObservers.add(listener)
        return AutoCloseable { playbackObservers.remove(listener) }
    }

    private fun playbackChanged() {
        for (observer in playbackObservers.toList()) observer()
    }

    init {
        val volumes = volumeTrims()
        bookVolumeTrims = volumes.first
        moveOffTheOldDefaultFace()
        // Assignments in a constructor are not persisted by the setters above,
        // so the levels this build just converted are written back by hand —
        // once, and only when they came from the old key.
        if (volumes.second) persist(trimsSerializer, bookVolumeTrims, BOOK_VOLUME_DECIBELS_KEY)
        signOutObservation = centre.observe { kept ->
            // Everything but the device's own books, which are not the
            // account's to take.
            replaceBookStyles(bookStyles.filterKeys { it in kept })
            replaceBookVolumeTrims(bookVolumeTrims.filterKeys { it in kept })
            askSeriesDownloadDismissed = askSeriesDownloadDismissed.filter { it in kept }
            // The account's own books, and none of them the device's.
            askSeriesHiddenRemoved = emptyList()
            askSeriesHiddenPending = emptyList()
            // The old key as well: per-book state keyed by a book uuid, and
            // leaving the previous account's levels in a key a shipped build
            // still reads is the same leak one downgrade away.
            defaults.remove(BOOK_VOLUMES_KEY)
        }
    }

    /** Stops listening for sign-outs. The app's instance lives for the process; a test's is closed. */
    fun close() = signOutObservation.close()

    /**
     * This build's levels, and whether they had to be converted to get here.
     *
     * Decibels from their own key; where that is absent, the percentages a
     * build up to 1.1.0 (32) wrote are converted through the multiplier they
     * always stood for. Sanitised on the way out — a level nothing on screen
     * can show or undo is the defect [playbackRate] carries a clamp for — and
     * entries that sanitise to zero are dropped.
     */
    private fun volumeTrims(): Pair<Map<String, Int>, Boolean> {
        load(trimsSerializer, BOOK_VOLUME_DECIBELS_KEY)?.let { stored ->
            return stored.mapNotNull { (key, value) -> legalTrim(value)?.let { key to it } }.toMap() to false
        }
        val legacy = load(trimsSerializer, BOOK_VOLUMES_KEY) ?: return emptyMap<String, Int>() to false
        return legacy.mapNotNull { (key, value) ->
            legalTrim(VolumeTrim.decibels(forLegacyPercent = value))?.let { key to it }
        }.toMap() to true
    }

    /**
     * Moves anyone still on the previous default reading face onto the new
     * one, once. The flag makes this a move and not a policy — pick Newsreader
     * afterwards and it stays picked.
     */
    private fun moveOffTheOldDefaultFace() {
        if (defaults.getBoolean(FACE_MIGRATION_KEY)) return
        defaults.putBoolean(FACE_MIGRATION_KEY, true)
        val movedStyle = readerStyle.replacingLegacyDefaultFace()
        val movedBooks = bookStyles.mapValues { it.value.replacingLegacyDefaultFace() }
        if (movedStyle == readerStyle && movedBooks == bookStyles) return
        readerStyle = movedStyle
        replaceBookStyles(movedBooks)
    }

    /** The style to set this book in: the global settings, with the book's own choices laid over them. */
    fun style(bookUuid: String): ReaderStyle = readerStyle.applying(bookStyles[bookUuid])

    /** What the page is drawn in: [style], or E-Ink mode's page over it, which stays in memory and never in what is stored. */
    fun pageStyle(bookUuid: String): ReaderStyle = style(bookUuid).let { if (einkMode) it.copy(theme = ReaderTheme.EINK) else it }

    /** The page's colour before there is a book to ask about. */
    val pageTheme: ReaderTheme get() = if (einkMode) ReaderTheme.EINK else readerStyle.theme

    fun override(bookUuid: String): ReaderStyleOverride? = bookStyles[bookUuid]

    /**
     * Records what this book departs from the defaults in. An override with
     * nothing left in it is removed, so a book returned to the defaults
     * follows them from then on.
     */
    fun setOverride(override: ReaderStyleOverride?, bookUuid: String) {
        replaceBookStyles(
            if (override != null && !override.isEmpty) bookStyles + (bookUuid to override) else bookStyles - bookUuid,
        )
    }

    /** Forgets one book's style and level, for a book the reader removed from this device. */
    fun forgetBook(bookUuid: String) {
        if (bookStyles.containsKey(bookUuid)) replaceBookStyles(bookStyles - bookUuid)
        if (bookVolumeTrims.containsKey(bookUuid)) replaceBookVolumeTrims(bookVolumeTrims - bookUuid)
    }

    /** How far this book departs from the recorded level, in decibels; zero for nearly all. */
    fun volumeTrim(bookUuid: String): Int = bookVolumeTrims[bookUuid] ?: 0

    /** Records this book's level; zero removes the entry, on [setOverride]'s rule. */
    fun setVolumeTrim(decibels: Int, bookUuid: String) {
        val legal = legalTrim(decibels)
        replaceBookVolumeTrims(if (legal != null) bookVolumeTrims + (bookUuid to legal) else bookVolumeTrims - bookUuid)
    }

    /** Restores the shipped bindings for one surface: the escape hatch after experimenting into a corner. */
    fun resetBindings(surface: ControlSurface) {
        val defaults = CommandMap.defaultBindings[surface] ?: return
        commandMap = commandMap.copy(bindings = commandMap.bindings + (surface to defaults))
    }

    private fun <T> persist(serializer: KSerializer<T>, value: T, key: String) {
        val text = runCatching { IssaJson.encodeToString(serializer, value) }.getOrNull() ?: return
        defaults.putString(key, text)
    }

    private fun <T> load(serializer: KSerializer<T>, key: String): T? {
        val text = defaults.getString(key) ?: return null
        return runCatching { IssaJson.decodeFromString(serializer, text) }.getOrNull()
    }

    companion object {
        const val COMMAND_MAP_KEY = "issa.commandMap"
        const val READER_STYLE_KEY = "issa.readerStyle"
        const val BOOK_STYLES_KEY = "issa.bookStyles"

        /**
         * Percentages, written by builds up to 1.1.0 (32) and read once by
         * this one. Never written again, and deliberately left where it is.
         */
        const val BOOK_VOLUMES_KEY = "issa.bookVolumes"

        /** Decibels: a key of its own so the two builds cannot read each other's numbers as their own units. */
        const val BOOK_VOLUME_DECIBELS_KEY = "issa.bookVolumeDecibels"
        const val RATE_KEY = "issa.playbackRate"
        const val PROGRESS_SCOPE_KEY = "issa.progressScope"
        const val ASK_ENABLED_KEY = "issa.askAboutBook"
        const val ASK_DEFAULT_ANSWERER_KEY = "issa.ask.defaultAnswerer"
        const val ASK_PROVIDERS_OFF_KEY = "issa.ask.providersOff"
        const val ASK_SETUP_NUDGE_DISMISSED_KEY = "issa.ask.setupNudgeDismissed"
        const val ASK_SERIES_DOWNLOAD_DISMISSED_KEY = "issa.ask.seriesDownloadDismissed"
        const val ASK_SKIP_PARATEXT_KEY = "issa.ask.skipParatext"
        const val ASK_SERIES_KEY = "issa.ask.series"
        const val ASK_SERIES_HIDDEN_REMOVED_KEY = "issa.ask.seriesHiddenRemoved"
        const val ASK_SERIES_HIDDEN_PENDING_KEY = "issa.ask.seriesHiddenPending"

        /**
         * Written by builds up to 1.9.0 (13): the provider a question started
         * on. Read once, by [migrateAskDefaults], and removed.
         */
        const val LEGACY_DEFAULT_PROVIDER_KEY = "issa.ask.defaultProvider"

        /** That [keepAskAccount] has had its one look at this install. */
        const val ASK_ACCOUNT_KEPT_KEY = "issa.ask.accountKept"
        const val PAGE_TURN_KEY = "issa.pageTurn"
        const val PAGE_LAYOUT_KEY = "issa.pageLayout"
        const val SHOWS_BOOK_TITLE_KEY = "issa.showBookTitle"
        const val FOLLOWS_LINKS_KEY = "issa.followLinks"
        const val SHOWS_LOOK_UP_KEY = "issa.showLookUp"
        const val KEEPS_HISTORY_KEY = "issa.history"
        const val HISTORY_STARTS_KEY = "issa.history.starts"
        const val HISTORY_MOVES_KEY = "issa.history.moves"
        const val HISTORY_SLEEP_TIMER_KEY = "issa.history.sleepTimer"
        const val HISTORY_TICKS_KEY = "issa.history.ticks"
        const val EINK_MODE_KEY = "issa.einkMode"
        const val EINK_NARRATION_MARK_KEY = "issa.einkNarrationMark"
        const val FACE_MIGRATION_KEY = "issa.migratedDefaultFaceToLiterata"

        private val bookStylesSerializer = MapSerializer(String.serializer(), ReaderStyleOverride.serializer())
        private val trimsSerializer = MapSerializer(String.serializer(), Int.serializer())
        private val stringListSerializer = ListSerializer(String.serializer())

        /**
         * Carries the setting that decided where a question started, in
         * builds up to 1.9.0 (13), over to the one that replaces it. Once: the
         * old key is removed as it finishes, so a second launch finds nothing
         * to do.
         *
         * A reader who made a provider their default keeps it; a default
         * already written by this build is left alone. Swift's carries Apple's
         * servers over as well, which Android never had. Static so a test can
         * run it on a store of its own, twice.
         */
        fun migrateAskDefaults(store: KeyValueStore) {
            val provider = store.getString(LEGACY_DEFAULT_PROVIDER_KEY) ?: return
            if (store.getString(ASK_DEFAULT_ANSWERER_KEY) == null && provider.isNotEmpty()) {
                store.putString(ASK_DEFAULT_ANSWERER_KEY, provider)
            }
            store.remove(LEGACY_DEFAULT_PROVIDER_KEY)
        }

        /**
         * Keeps a reader on the account that has been answering them (1.13.0).
         *
         * With nothing chosen, a question starts on the phone wherever Gemini
         * Nano can answer. In every release build before 1.13.0 it never
         * could — its start-up was broken (`ask-android/consumer-rules.pro`) —
         * so a reader with an account was asking that account, chosen or not.
         * The repair alone would move their next question to another model
         * without a word. Their account is written down as their choice
         * instead, where it is one tap to change.
         *
         * Once per install, whatever it finds: [install] is the store the
         * backup rules leave out. Only an app updated in place has a past to
         * keep; on a fresh install the phone goes on being where a question
         * starts, and so it does for an account connected after this has run
         * by a reader who left "make default" off. A choice already made, the
         * phone included, is left alone.
         *
         * Unless the choice is an account the reader has since switched off:
         * their questions had moved on to the next account, and would now go
         * to the phone, which is asked before any other account. That next
         * account is written down in its place. One that is on and only does
         * not read back just now is left: it will.
         *
         * @param account the account that answers now, by the name
         *   [askDefaultAnswerer] stores; null when none is on.
         */
        fun keepAskAccount(settings: PlaybackSettings, install: KeyValueStore, isInPlaceUpgrade: () -> Boolean, account: () -> String?) {
            if (install.getBoolean(ASK_ACCOUNT_KEPT_KEY)) return
            val stored = settings.askDefaultAnswerer
            if ((stored == null || stored in settings.askProvidersOff) && isInPlaceUpgrade()) {
                account()?.let {
                    settings.askDefaultAnswerer = it
                    IssaLog.info("ask account kept as the default", mapOf("provider" to it))
                }
            }
            install.putBoolean(ASK_ACCOUNT_KEPT_KEY, true)
        }

        /** The stored default, read after the old setting has been carried over. */
        private fun migratedAskDefault(store: KeyValueStore): String? {
            migrateAskDefaults(store)
            return store.getString(ASK_DEFAULT_ANSWERER_KEY)
        }

        /** A stored level snapped onto the ladder, or null for a book at the recorded level after all. */
        internal fun legalTrim(stored: Int): Int? = VolumeTrim.clamped(stored).takeIf { it != 0 }
    }
}

/**
 * Telling a reader their book cannot be made louder: the half of the volume
 * slider that cannot be delivered, said rather than silently lost. Three states,
 * not two — null is "nothing loaded yet", and captioning that would put the
 * warning under every book for the moment before its tracks resolve.
 */
object VolumeTrimReach {
    /** Whether the louder half of the slider can actually be heard: only a player that has answered no says no. */
    fun canBeLouder(carriesGain: Boolean?): Boolean = carriesGain != false

    /** The line under the slider, or null when there is nothing to explain. */
    fun caption(carriesGain: Boolean?): String? {
        if (canBeLouder(carriesGain)) return null
        return "This book can only be made quieter. It is being streamed, and only a downloaded file can be played louder than it was recorded."
    }

    /**
     * What TalkBack reads as the slider's value: the caption folded in, and
     * only where the level asks for more than can be delivered.
     */
    fun spoken(decibels: Int, carriesGain: Boolean?): String {
        val level = VolumeTrim.spoken(decibels)
        if (canBeLouder(carriesGain) || VolumeTrim.clamped(decibels) <= 0) return level
        return "$level, but this book can only be made quieter"
    }
}
