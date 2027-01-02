package com.benjaminissa.issareader.app.model

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.app.reader.placeTitle
import com.benjaminissa.issareader.app.reader.ReaderPersistence
import com.benjaminissa.issareader.app.reader.ReaderServices
import com.benjaminissa.issareader.app.reader.publish
import com.benjaminissa.issareader.core.BoundedWait
import com.benjaminissa.issareader.core.IssaJson
import com.benjaminissa.issareader.core.KeyValueStore
import com.benjaminissa.issareader.core.Session
import com.benjaminissa.issareader.core.StorageRoot
import com.benjaminissa.issareader.core.auth.TokenPersisting
import com.benjaminissa.issareader.core.diagnostics.IssaLog
import com.benjaminissa.issareader.core.download.BookContentService
import com.benjaminissa.issareader.core.download.DownloadManager
import com.benjaminissa.issareader.core.download.DownloadsInventory
import com.benjaminissa.issareader.core.model.Annotation
import com.benjaminissa.issareader.core.model.AudioAnchor
import com.benjaminissa.issareader.core.model.AudiobookManifest
import com.benjaminissa.issareader.core.model.BookFormat
import com.benjaminissa.issareader.core.model.PersonalRating
import com.benjaminissa.issareader.core.model.RatingDimension
import com.benjaminissa.issareader.core.model.StandInMapping
import com.benjaminissa.issareader.core.model.Book
import com.benjaminissa.issareader.core.model.ReadiumLocator
import com.benjaminissa.issareader.core.model.Status
import com.benjaminissa.issareader.core.model.StoredPosition
import com.benjaminissa.issareader.core.model.User
import com.benjaminissa.issareader.core.model.asProgression
import com.benjaminissa.issareader.core.networking.ApiClient
import com.benjaminissa.issareader.core.networking.AudiobookService
import com.benjaminissa.issareader.core.networking.MonitoredReachability
import com.benjaminissa.issareader.core.networking.Reachability
import com.benjaminissa.issareader.core.networking.ServerAddress
import com.benjaminissa.issareader.core.networking.StorytellerError
import com.benjaminissa.issareader.core.store.LibraryStore
import com.benjaminissa.issareader.core.sync.HistoryPlace
import com.benjaminissa.issareader.core.sync.HistoryRecorder
import com.benjaminissa.issareader.core.sync.LibraryArrangement
import com.benjaminissa.issareader.core.sync.LibraryDerivation
import com.benjaminissa.issareader.core.sync.LibraryFacets
import com.benjaminissa.issareader.core.sync.LibraryRails
import com.benjaminissa.issareader.core.sync.LibraryService
import com.benjaminissa.issareader.core.sync.MutationDrain
import com.benjaminissa.issareader.core.sync.MutationQueue
import com.benjaminissa.issareader.core.sync.PositionGuard
import com.benjaminissa.issareader.core.sync.PositionOrigin
import com.benjaminissa.issareader.core.sync.ProgressService
import com.benjaminissa.issareader.core.sync.ReadingHome
import com.benjaminissa.issareader.core.sync.SeriesEbookPlan
import com.benjaminissa.issareader.core.sync.ShelfModel
import com.benjaminissa.issareader.core.sync.StatusAdvance
import com.benjaminissa.issareader.epub.SmilTimeline
import com.benjaminissa.issareader.playback.AudioExtraction
import com.benjaminissa.issareader.playback.AudioPlayer
import com.benjaminissa.issareader.playback.AudiobookChapter
import com.benjaminissa.issareader.playback.AudiobookCoordinator
import com.benjaminissa.issareader.playback.ChapterNaming
import com.benjaminissa.issareader.playback.ChunkDurations
import com.benjaminissa.issareader.playback.ChunkManifest
import com.benjaminissa.issareader.playback.ControlSurface
import com.benjaminissa.issareader.playback.ListeningHandoff
import com.benjaminissa.issareader.playback.ListeningResume
import com.benjaminissa.issareader.playback.PlaybackDriving
import com.benjaminissa.issareader.playback.ReadaloudSource
import com.benjaminissa.issareader.playback.ReadalongCoordinator
import com.benjaminissa.issareader.playback.VolumeTrim
import com.benjaminissa.issareader.playback.displayChapterTitle
import com.benjaminissa.issareader.core.networking.TokenProviding
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.KSerializer
import kotlinx.serialization.builtins.MapSerializer
import kotlinx.serialization.builtins.serializer
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.File
import java.net.URI
import java.util.Locale
import java.util.concurrent.TimeUnit
import kotlin.math.abs
import kotlin.math.min
import kotlin.time.Duration
import kotlin.time.Duration.Companion.minutes
import kotlin.time.Duration.Companion.seconds

/**
 * Something that keeps a per-book index the account's books must take with
 * them: the Ask machinery, which is ported separately and hands itself over
 * at launch. Swift's `AppModel.ask`.
 */
fun interface BookIndexes {
    fun remove(bookUuid: String)

    /**
     * What fetching the earlier books of a series needs of Ask (1.12.1), or
     * null where there is none: a test's indexes, which ask nothing.
     */
    val seriesEbooks: SeriesEbookHost? get() = null
}

/**
 * Ask's side of the hidden copies for Ask across a series (1.12.1): whether
 * a question across a series could be asked, and the two lists kept with
 * the reader's settings. The app model fetches and removes the copies
 * (`SeriesEbookPlan` decides which); Ask owns the switch and the lists.
 */
interface SeriesEbookHost {
    /** Whether Ask is on. */
    val askOn: Boolean

    /** Whether "Ask across a series" is on. */
    val seriesOn: Boolean

    /**
     * Whether a place that reads more than one book is on: one of the
     * reader's own accounts (Gemini Nano answers about one book). Signing in
     * and the server's permission are the app model's to add.
     */
    val seriesPlaceOn: Boolean

    /** The books whose hidden copy the reader removed by hand, which stay removed. */
    var removedByHand: List<String>

    /** The hidden fetches still to make, in order: waiting, held for Wi-Fi, or failed and to be tried again. */
    var pending: List<String>

    /** Told when the reader turns "Ask across a series" off: every hidden copy then goes. */
    var onSeriesTurnedOff: (() -> Unit)?
}

/**
 * Something that keeps the library in the launcher: [ShortcutPublisher]. An
 * account's exit clears it.
 */
interface LibraryShortcuts {
    suspend fun clear()
}

/**
 * Top-level app state: which server we are talking to, whether we are signed
 * in, and the catalogue once we are.
 *
 * One class, as in Swift: its race fixes depend on a single owner. Observable
 * through Compose snapshot state — the screens read its properties directly,
 * and a non-Compose consumer (the media session, the car) uses `snapshotFlow`.
 * Main-thread confined, as the Swift class is `@MainActor`: every member is
 * called on [scope]'s dispatcher, which is the main thread in the app and a
 * single thread of the test's own in the suites.
 *
 * @param keychain where tokens are kept: the Keystore in the app.
 * @param defaults the small preferences: the last server, the account per
 *   server, the library's arrangement and mode, the downloads' switches.
 * @param notificationCentre where an account's exit is announced. The app's
 *   own by default; a test hands over a centre of its own, so its sign-out
 *   cannot reach another suite's settings.
 * @param scope the main thread's: where the work Swift ran in an unstructured
 *   `Task` runs.
 * @param makeSession builds the session `connect` adopts; a test's goes over a
 *   transport of its own.
 * @param makeDownloads builds the download manager when `connect` finds none.
 *   The app hands one over at launch ([useDownloads]), because its WorkManager
 *   backend has to exist before any worker runs.
 */
class AppModel(
    private val keychain: TokenPersisting,
    private val defaults: KeyValueStore,
    private val notificationCentre: SignOutCentre = SignOutCentre.default,
    val reachability: Reachability = MonitoredReachability(),
    internal val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.Main),
    private val makeSession: (URI) -> Session = { Session(it, keychain) },
    private val makeDownloads: ((URI, TokenProviding) -> DownloadManager)? = null,
    /** The client the reachability probe goes through; a test's answers for a server that is not there. */
    private val probeClient: OkHttpClient = ApiClient.sharedHttpClient,
) {
    enum class Phase {
        /**
         * Before anything has been decided. Distinct from [CHOOSE_SERVER],
         * which means "this reader has no server": conflating the two
         * committed the sign-in form to the first frame of every launch.
         */
        LAUNCHING,
        CHOOSE_SERVER,
        SIGNING_IN,
        READY,

        /** The token expired mid-use. The server is remembered, so signing in again is one tap. */
        EXPIRED,
    }

    var phase: Phase by mutableStateOf(Phase.LAUNCHING)
    var serverAddress: String by mutableStateOf(defaults.getString(LAST_SERVER_KEY) ?: "")

    /** Whether anyone has signed in on this install: what the sign-in form's greeting turns on ([SignInHistory]). */
    val hasSignedInBefore: Boolean get() = SignInHistory.hasSignedInBefore(defaults)
    var session: Session? by mutableStateOf(null)

    /**
     * The plain-HTTP address the sign-in screen offers, when the stored HTTPS
     * one gave no answer and this device holds a sign-in for the other (see
     * [ServerAddress.cleartextOffer]). Nothing is sent there until the reader
     * taps the button that says it is not encrypted: [acceptCleartextOffer].
     */
    var cleartextOffer: ServerAddress.CleartextOffer? by mutableStateOf(null)
        private set

    /**
     * Rebuilt explicitly by whatever changes the catalogue: a position write
     * mutates one element, and re-faceting the whole library on every
     * debounced save — every two seconds while narrating — was the cost of
     * doing it on every assignment. [recordPosition] recomputes only what a
     * position can move.
     */
    var books: List<Book> by mutableStateOf(emptyList())

    private var downloadedUuidsState by mutableStateOf(emptySet<String>())

    /**
     * Books with at least one file on disk *and* not on their way off it.
     *
     * A removal waiting out its undo window is subtracted, because for those
     * six seconds this set was the app's only answer to "is this on the
     * device", and the shelf, the offline filter, the car's catalogue and the
     * reader all went on offering a file about to be deleted underneath them.
     * Only when the pending removal is the book's *last* edition.
     *
     * Assigned the disk's answer on every foreground, car connection and
     * finished download, nearly always to the set it already was: only a
     * change is worth the rebuild.
     */
    var downloadedUuids: Set<String>
        get() = downloadedUuidsState
        private set(value) {
            if (value == downloadedUuidsState) return
            downloadedUuidsState = value
            rebuildDerived()
        }

    /**
     * What the last directory read actually found, before the undo window is
     * applied: every book with a file, a hidden copy for Ask across a series
     * included. What reconciliation goes by, so the question index goes with
     * the copy it was made from.
     */
    private var downloadedOnDisk: Set<String> = emptySet()

    /**
     * The same, less the books whose only file is a hidden copy (1.12.1):
     * what [downloadedUuids] is made from, so the shelf, its count, the
     * Reading tab, the book page and the car never see one.
     */
    private var downloadedVisibleOnDisk: Set<String> = emptySet()

    /**
     * Books whose read-along or audiobook is on the device and staying there.
     *
     * The car's set. [downloadedUuids] holds a book as soon as any edition is
     * here, and an ebook plays nothing: a book downloaded only to read — a
     * whole series of them, in one tap from the Ask sheet — stood on Android
     * Auto's Downloaded tab, where it could only stream. From the same
     * directory read as the set above, with the undo window applied per
     * edition: a book whose read-along is inside the window leaves this set
     * even while its ebook keeps it in that one.
     *
     * Nothing but the car watches it, every refresh assigns it, and nearly
     * all of them assign what was already there: the state compares the two
     * sets and tells the car's lists to reload only for one that differs.
     */
    var downloadedAudioUuids: Set<String> by mutableStateOf(emptySet())
        private set

    /** The disk's own answer behind [downloadedAudioUuids], as [downloadedOnDisk] is behind [downloadedUuids]. */
    private var downloadedAudioOnDisk: Set<String> = emptySet()

    /**
     * Bumped every time the app has reason to think the Books directory has
     * changed, for the screens that walk it themselves: a count cannot see one
     * edition of a two-edition book going.
     */
    var downloadsRevision: Int by mutableIntStateOf(0)
        private set

    /** The shelves this server defines. Fetched once per sign-in. */
    var statuses: List<Status> by mutableStateOf(emptyList())

    /** What this user thinks of each book: stars, category scores, review. Keyed by book. */
    var ratings: Map<String, PersonalRating> by mutableStateOf(emptyMap())

    /**
     * The categories this user scores books in, on a server that has them. They
     * are chosen on Storyteller's website.
     */
    var ratingDimensions: List<RatingDimension>? by mutableStateOf(null)

    /** This user's shelves, on a server that has them. */
    val shelves = ShelfModel()

    /** The parts of a rating changed and not yet in the queue, by book. See [setPersonalRating]. */
    private val ratingChanges = mutableMapOf<String, Set<PersonalRating.Field>>()
    var loadError: String? by mutableStateOf(null)

    /**
     * The last catalogue to arrive: whose it was, by its account's generation,
     * and how many of the rows it listed could not be read. Null until one has
     * this launch, and again after a refresh that failed. By generation so
     * that leaving an account withdraws it with no reset to forget.
     */
    private var lastCatalogue: LastCatalogue? by mutableStateOf(null)

    private data class LastCatalogue(val generation: Int, val unreadable: Int)

    /**
     * How many books the server listed that this client could not read. The
     * shelf says so (`UnreadableBooksNotice`): a kept copy looks like any
     * other book, and on a first sync there is no copy to show.
     */
    val unreadableBookCount: Int
        get() = lastCatalogue?.takeIf { it.generation == catalogueGeneration }?.unreadable ?: 0

    /**
     * Whether this device can say what is *not* in the library.
     *
     * Absent from [books] is not the same claim as gone from the server: a
     * launch shows what was cached, a failed refresh goes on showing it, and
     * a catalogue with a row it could not read may have left out a book the
     * reader still owns, with no copy here to stand in for it. So this asks
     * for a whole catalogue, this launch, for this account. Nothing that
     * offers to delete a file for having no book behind it may run on less.
     */
    val knowsWholeLibrary: Boolean
        get() = books.isNotEmpty() && loadError == null &&
            lastCatalogue?.generation == catalogueGeneration && lastCatalogue?.unreadable == 0

    /** What a shelf with no books to show has to say about why. */
    sealed interface LibraryLoad {
        data object Loading : LibraryLoad

        data class Failed(val reason: String) : LibraryLoad

        /**
         * Nothing is on its way and nothing went wrong, so an empty shelf is
         * really empty, or there are books to show.
         */
        data object Settled : LibraryLoad
    }

    /** One answer for every shelf (`LibraryLoadOverlay`). */
    val libraryLoad: LibraryLoad
        get() {
            if (books.isNotEmpty()) return LibraryLoad.Settled
            if (isLoadingLibrary) return LibraryLoad.Loading
            return loadError?.let { LibraryLoad.Failed(it) } ?: LibraryLoad.Settled
        }

    /**
     * Whether a library refresh is in flight for the account signed in now. A
     * count rather than a flag: with two in flight the first to come back
     * took the spinner down while the other was still fetching.
     */
    val isLoadingLibrary: Boolean get() = libraryRefreshesInFlight > 0

    /**
     * The book with this uuid, once the library can say: a launch restoring a
     * reader asks before the stored library has been read, and an absent book
     * then is not a missing one. Waits while the app is launching or signing
     * in, and while the shelf has yet to be filled or is being refreshed;
     * null only once the library has had its say, or there is no account to
     * have one.
     */
    suspend fun awaitServerBook(uuid: String): Book? {
        fun found(): Book? = bookByUuid[uuid] ?: books.firstOrNull { it.uuid == uuid }
        snapshotFlow {
            found() != null && session != null ||
                phase == Phase.CHOOSE_SERVER || phase == Phase.EXPIRED ||
                (phase == Phase.READY && !isLoadingLibrary && (catalogueApplied || loadError != null))
        }.first { it }
        return found()
    }

    /**
     * The refreshes [isLoadingLibrary] counts: each counted in for the account
     * it fetches for, and out only while that account is still signed in.
     */
    internal var libraryRefreshesInFlight: Int by mutableIntStateOf(0)
        private set

    /** Derived rails, computed from the single catalogue fetch, for the callers that still want them whole. */
    val derivation: LibraryDerivation get() = LibraryDerivation(books)

    /** Shelf and tag counts for the library header. Rebuilt when the catalogue or the downloaded set changes. */
    var facets: LibraryFacets by mutableStateOf(LibraryFacets.empty)
        private set

    /** The Browse screen's rails. */
    var rails: LibraryRails by mutableStateOf(LibraryRails.empty)
        private set

    /** Where the reader has been in each book, and the way back. */
    val history: BookHistory = BookHistory(this)

    /** The Reading tab, rebuilt whenever a position moves. */
    var readingHome: ReadingHome by mutableStateOf(ReadingHome.empty)
        private set

    /** The on-device catalogue. Present as soon as a server is chosen. */
    var store: LibraryStore? by mutableStateOf(null)
        private set
    private var mutations: MutationQueue? = null
    private var listeningProgressTask: Job? = null

    /** Whether the fifteen-second position writer is armed. */
    internal val isWritingListeningPosition: Boolean get() = listeningProgressTask != null
    private var isConnecting = false

    /**
     * The session `connect` built whose stored token the server has not yet
     * been asked about. Nothing queued goes out with it until it has been.
     */
    private var unidentifiedSession: Session? = null

    /** The session of the server `connect` is leaving, between that exit and the new session being installed. */
    private var departingSession: Session? = null

    /** Streams books to disk in the background. */
    var downloads: DownloadManager? by mutableStateOf(null)
        private set

    /** Queued writes still waiting for a connection, for the sync row. */
    var pendingWrites: Int by mutableIntStateOf(0)
        private set

    /**
     * The launch restore, started rather than awaited, and not bound to any
     * screen's lifetime: the restore moves `phase`, and a phase change that
     * tears down the screen that started it killed the restore with it. Once
     * per launch.
     */
    fun startRestore() {
        if (restoreTask != null) return
        restoreTask = scope.launch { restoreIfPossible() }
    }

    /** Held so [startRestore] can tell "already ran" from "never ran". Never cancelled. */
    private var restoreTask: Job? = null

    /** Reconnects to the last server on launch when a token is already stored. */
    suspend fun restoreIfPossible() {
        if (serverAddress.isEmpty() || (phase != Phase.LAUNCHING && phase != Phase.CHOOSE_SERVER)) {
            // Nothing stored: a first run, so stop holding the launch state.
            if (phase == Phase.LAUNCHING) phase = Phase.CHOOSE_SERVER
            return
        }
        connect(serverAddress)
    }

    suspend fun connect(address: String) {
        // Re-entrancy guard: two overlapping connects each built a session and
        // a download manager.
        if (isConnecting) return
        isConnecting = true
        try {
            // Cleared up front: a failed connect to a new address left the
            // previous attempt's sentence beside the previous server's name.
            loadError = null
            cleartextOffer = null
            val candidates = candidateServerUrls(address)
            if (candidates.isEmpty()) {
                loadError = "That doesn't look like a server address."
                // Not left at LAUNCHING, which renders as a blank screen with
                // no controls.
                if (phase == Phase.LAUNCHING) phase = Phase.CHOOSE_SERVER
                return
            }
            // An address different from the stored one is adopted only after
            // something answered at it, even when it is the only candidate.
            val sameAsStored = address.trim() == serverAddress.trim()
            // A device left holding a dead HTTPS address over a sign-in filed
            // under the same host's plain-HTTP one: offered on the sign-in
            // screen, and nothing else happens until the reader takes it.
            // Asked before the probe below, and only of the stored address,
            // so a healthy device pays two keychain reads and no probe.
            if (sameAsStored) {
                val offer = ServerAddress.cleartextOffer(
                    address,
                    serverAddress,
                    keychain,
                    wasSignedInAt = { url -> defaults.getString(accountKey(url)) != null },
                ) { url -> probeStatus(url, PROBE_TIMEOUT_SECONDS, probeClient, followRedirects = false) }
                if (offer != null) {
                    IssaLog.warning(
                        "stored https address gave no answer; offering the http sign-in",
                        mapOf("tried" to offer.tried.toString(), "offered" to offer.offered.toString()),
                    )
                    cleartextOffer = offer
                    if (phase != Phase.READY) phase = Phase.CHOOSE_SERVER
                    return
                }
            }
            val answered = firstReachable(candidates, probesAlone = !sameAsStored, client = probeClient)
            // No candidate answered. The server this device already holds a
            // sign-in for may simply be out of reach, so its shelf is shown
            // from the store and nothing about it is rewritten; with no such
            // server, there is nothing to connect to.
            // Only for the stored address: one typed afresh that cannot be reached
            // has nothing to show, and opening it would pair its session with the
            // stored server's address. The keychain is asked directly, not through
            // a session built per candidate.
            var url = answered?.url
                ?: candidates.firstOrNull { sameAsStored && keychain.read(it.toString()) != null }
                ?: run {
                    loadError = unreachableMessage(candidates)
                    IssaLog.warning("no server answered", mapOf("tried" to candidates.joinToString(" ")))
                    if (phase == Phase.LAUNCHING) phase = Phase.CHOOSE_SERVER
                    return
                }
            // Where the plain-HTTP address leads, rather than that address: what
            // this device keeps for the one is the other's from here on.
            if (answered != null && answered.url != answered.asked && !carryOver(answered.asked, answered.url, inUse = sameAsStored)) {
                url = answered.asked
            }
            // Before anything below is replaced, while `session` still says
            // which server the state in memory came from.
            prepareForServer(url)
            // The resolved address, not the raw text — except a bare host that
            // only answered over cleartext, which keeps the typed text so the
            // next launch tries HTTPS first.
            // Only an address that answered is worth remembering: a candidate
            // that did not would replace the one this device's sign-in is
            // filed under.
            if (answered != null) {
                val resolved = ServerAddress.addressToStore(address, url)
                defaults.putString(LAST_SERVER_KEY, resolved)
                serverAddress = resolved
            }
            // A lone stored address was taken at its word above, so where it
            // leads is asked once its shelf is on screen.
            openSession(url, asksWhereItLeads = sameAsStored && candidates.size == 1)
        } finally {
            isConnecting = false
        }
    }

    /**
     * Takes the [cleartextOffer]: the reader tapped the button that says the
     * address is not encrypted, and so chose that server. The address is
     * stored at once, as the bare host, so the device is where it would be had
     * the old overwrite never happened: HTTPS tried first, plain HTTP after,
     * and the form saying "Not encrypted". Then it connects with the sign-in
     * saved there, through the same stored-session path a launch takes.
     *
     * Stored before the server is asked anything, so a saved sign-in that has
     * lapsed, or a server that does not answer, leaves the reader on the form
     * at the right address rather than stranded again on the dead one, and an
     * identity call that fails once cannot leave the session on one address
     * and every stream URL on the other.
     */
    suspend fun acceptCleartextOffer() {
        val offer = takeCleartextOffer() ?: return
        connectTakenOffer(offer)
    }

    /**
     * The first half of [acceptCleartextOffer], for a screen that shows the
     * new address before it connects: stores the bare host and gives up the
     * offer. Null when there is no offer or a connect is already running.
     */
    fun takeCleartextOffer(): ServerAddress.CleartextOffer? {
        val offer = cleartextOffer ?: return null
        if (isConnecting) return null
        cleartextOffer = null
        loadError = null
        val resolved = ServerAddress.addressToStore(ServerAddress.bare(offer.tried), offer.offered)
        defaults.putString(LAST_SERVER_KEY, resolved)
        serverAddress = resolved
        IssaLog.warning(
            "the reader chose the http sign-in; stored the bare host",
            mapOf("tried" to offer.tried.toString(), "offered" to offer.offered.toString()),
        )
        return offer
    }

    /** The second half of [acceptCleartextOffer]: the saved sign-in at the http address, through the stored-session path. */
    suspend fun connectTakenOffer(offer: ServerAddress.CleartextOffer) {
        if (isConnecting) return
        isConnecting = true
        try {
            prepareForServer(offer.offered)
            var signedIn = false
            openSession(offer.offered, asksWhereItLeads = true) { signedIn = true }
            val session = session ?: return
            if (signedIn) {
                IssaLog.info("the http sign-in was accepted", mapOf("server" to offer.offered.toString()))
                return
            }
            IssaLog.warning(
                "the http sign-in was not accepted",
                mapOf("server" to offer.offered.toString(), "state" to session.state.value.javaClass.simpleName),
            )
            // A server that did not answer has said so already, naming the
            // address. A refused sign-in says it here, and the reader signs in
            // afresh from the form, not from a session-ended notice.
            val refused = session.state.value.let { it is Session.State.Expired || it is Session.State.SignedOut }
            if (refused) {
                loadError = savedSignInRefusedMessage(offer.offered)
                if (phase == Phase.EXPIRED || phase == Phase.READY) phase = Phase.CHOOSE_SERVER
            }
        } finally {
            isConnecting = false
        }
    }

    /**
     * Builds the session for [url], shows what is kept for it, and restores
     * its stored sign-in. [onSignedIn] runs once the server has accepted that
     * sign-in, before the library opens. [asksWhereItLeads] when nothing has
     * yet asked whether [url] leads to HTTPS.
     */
    private suspend fun openSession(url: URI, asksWhereItLeads: Boolean, onSignedIn: (() -> Unit)? = null) {
        val session = makeSession(url)
        this.session = session
        departingSession = null
        // Its token is the keychain's, and nobody has asked whose it is yet.
        unidentifiedSession = session

        // The local store first, and what is already known on screen: a
        // reader opening the app on a train should see their shelf.
        val replacedStore = store
        store = runCatching { LibraryStore(libraryKey(url)) }.getOrNull()
        closeStore(replacedStore)
        runCatching { store?.ratings() }.getOrNull()?.takeIf { it.isNotEmpty() }?.let { ratings = it }
        defaults.getString(accountKey(url))?.let { account -> runCatching { store?.setAccount(account) } }
        // What the libraries of other servers kept goes in time too, whether
        // or not they are ever opened again.
        store?.let { store -> scope.launch { store.clearHistoryElsewhere(before = ProgressService.now() - HistoryRecorder.KEPT_MILLIS) } }
        // A session again means the widget may be written again.
        currentBookPublisher.resume()
        reopenMutationQueue()
        // Only for someone who is actually signed in: the cached shelf on
        // the strength of the database alone left the whole library
        // readable after sign-out.
        val hasCredential = session.hasStoredCredential()
        val store = store
        if (store != null && hasCredential) {
            val cached = runCatching { store.allBooks() }.getOrNull()
            if (!cached.isNullOrEmpty()) {
                books = cached
                catalogueApplied = true
                rebuildDerived()
                phase = Phase.READY
            }
        }

        // After the shelf is on screen. The manager already alive is kept
        // and re-pointed: its backend is owned for the process.
        val downloads = downloads
        if (downloads != null) {
            downloads.reconfigure(url, session.tokenProvider)
        } else {
            this.downloads = makeDownloads?.invoke(url, session.tokenProvider)
        }
        this.downloads?.let(::installDownloadHooks)
        refreshDownloadedSet()
        scope.launch {
            this@AppModel.downloads?.reattach()
            // Only now can a marker with no file be told from a fetch carried
            // over from the last run, which reattaching has just adopted.
            seriesFetchesReattached()
        }
        // Not between the shelf and the downloads. A widget or a link opens its
        // book as soon as the shelf is there, and a book that is not on the
        // device needs `downloads`: a suspension in between let it ask too
        // soon, and the reader was told that the session had ended.
        if (store != null && hasCredential) openPersonal(session, store)

        if (asksWhereItLeads) followToHttps()
        resumeStoredSession(onSignedIn)
    }

    /**
     * Moves the session to HTTPS where the server's plain-HTTP address now
     * leads there, before anything is sent with the sign-in: a redirect would
     * drop it (`ServerAddress.movedToHttps`). The library stays as it is, on
     * screen and on disk.
     */
    private suspend fun followToHttps() {
        val old = session ?: return
        if (old.serverUrl.scheme?.lowercase() != "http") return
        if (phase != Phase.READY) phase = Phase.SIGNING_IN
        val url = probe(old.serverUrl, PROBE_TIMEOUT_SECONDS, probeClient)?.movedTo ?: return
        // A sign-out, or a connect elsewhere, while it was being asked.
        if (session !== old || !carryOver(old.serverUrl, url, inUse = true)) return
        defaults.putString(LAST_SERVER_KEY, url.toString())
        serverAddress = url.toString()
        val session = makeSession(url)
        this.session = session
        unidentifiedSession = session
        reopenMutationQueue()
        downloads?.reconfigure(url, session.tokenProvider)
    }

    /**
     * Files what this device keeps for a server's plain-HTTP address under the
     * HTTPS one it leads to: the sign-in, whose it is, and the library, with
     * its highlights and unsent places. The library's file is not moved, only
     * named for both.
     *
     * @param inUse whether [from] is the server in use, whose sign-in and
     *   library then stand over any kept for [to].
     * @return false when the sign-in could not be saved, and nothing changed.
     */
    private fun carryOver(from: URI, to: URI, inUse: Boolean): Boolean {
        val token = keychain.read(from.toString())
        if (token != null && (inUse || keychain.read(to.toString()) == null) && !keychain.write(token, to.toString())) {
            IssaLog.error("could not save the sign-in under the https address", mapOf("server" to to.toString()))
            return false
        }
        val account = defaults.getString(accountKey(from))
        if (account != null && (inUse || defaults.getString(accountKey(to)) == null)) {
            defaults.putString(libraryNameKey(to), libraryKey(from))
            defaults.putString(accountKey(to), account)
        }
        if (token != null) keychain.delete(from.toString())
        IssaLog.info("the http address leads to https; using that", mapOf("from" to from.toString(), "to" to to.toString()))
        return true
    }

    /** What the library kept for [url] is filed under: the address itself, unless it was first another (see [carryOver]). */
    private fun libraryKey(url: URI): String = defaults.getString(libraryNameKey(url)) ?: url.toString()

    /**
     * Leaves the previous server's account behind, when `connect` is moving to
     * a different server — by the key its store and its account are filed
     * under. A first connect has nothing to leave, and a connect to the same
     * server is the same library.
     */
    internal suspend fun prepareForServer(url: URI) {
        val current = session ?: return
        if (libraryKey(current.serverUrl) == libraryKey(url)) return
        IssaLog.info("leaving server", mapOf("from" to current.serverUrl.toString(), "to" to url.toString()))
        // Before the exit moves the fence: a refresh started in the window
        // would take this session and the fence as it already stood.
        departingSession = current
        leaveAccount(AccountExit.SERVER_SWITCH, nowPlayingController)
    }

    /**
     * Restores the token stored for this server, and decides where that
     * leaves the reader — asking the hand-over question `adopt` asks, because
     * a stored token is no better known than one just handed over.
     */
    internal suspend fun resumeStoredSession(onSignedIn: (() -> Unit)? = null) {
        val session = session ?: return
        if (phase != Phase.READY) phase = Phase.SIGNING_IN
        // Paused across the identity call: until the server has said whose
        // token this is, nothing queued may go out with it.
        val paused = mutations
        paused?.pauseDraining()
        session.restore()
        // Read once: the hand-over suspends.
        val state = session.state.value
        // Only for the session still in use.
        if (this.session === session && state is Session.State.SignedIn) {
            accountResolved(state.user, session.serverUrl)
            identified(session)
        }
        paused?.resumeDraining()
        if (this.session !== session) return
        when (state) {
            is Session.State.SignedIn -> {
                onSignedIn?.invoke()
                enterLibrary()
            }
            is Session.State.Failed -> {
                // A cached shelf is still worth showing; say why it may be stale.
                loadError = state.reason
                if (phase != Phase.READY) phase = Phase.CHOOSE_SERVER
            }
            // With the cached shelf up, restore just rejected the stored token:
            // `EXPIRED` keeps the server and makes signing in again one tap.
            else -> phase = if (phase == Phase.READY) Phase.EXPIRED else Phase.CHOOSE_SERVER
        }
    }

    suspend fun adopt(token: String) {
        val session = session ?: run {
            IssaLog.error("adopted a token with no session")
            loadError = "Connect to your server before signing in."
            phase = Phase.CHOOSE_SERVER
            return
        }
        // No drain may be running while the bearer changes hands: a drain
        // reads the token afresh for every request, and the new token is
        // installed before the identity call says whose it is.
        val paused = mutations
        paused?.pauseDraining()
        session.adopt(token)
        val state = session.state.value
        if (this.session === session && state is Session.State.SignedIn) {
            accountResolved(state.user, session.serverUrl)
            identified(session)
            forgetCleartextSignIn(session.serverUrl)
        }
        // Before `enterLibrary`, whose refresh drains what the same account
        // left queued.
        paused?.resumeDraining()
        if (this.session !== session) return
        when (state) {
            is Session.State.SignedIn -> enterLibrary()
            is Session.State.Failed -> {
                // The grant worked and the token is kept; only the identity
                // call failed. Saying so is the whole fix.
                loadError = state.reason
                phase = Phase.CHOOSE_SERVER
            }
            else -> {
                // The server refused the token: a real outcome, and one that
                // must not look like the app doing nothing.
                IssaLog.error("adopted token was not accepted", mapOf("state" to state.toString()))
                loadError = "Your server didn't accept that sign-in. Try again, or use a device code."
                phase = Phase.CHOOSE_SERVER
            }
        }
    }

    /**
     * What happens once the server has said whose token this is: is the
     * identity it resolves to the one this server was last signed in as?
     *
     * Every route that learns an identity asks here, before anything of the
     * account's is shown or sent. A mismatch is not refused — a second reader
     * on a household tablet is legitimate — but the state in memory belongs to
     * the previous account, and goes.
     */
    private suspend fun accountResolved(user: User, server: URI) {
        val previous = defaults.getString(accountKey(server)) ?: return
        if (previous == user.id) return
        IssaLog.warning(
            "token resolves to a different account",
            mapOf("server" to server.toString(), "from" to previous, "to" to user.id),
        )
        leaveAccount(AccountExit.ACCOUNT_SWITCH, nowPlayingController)
    }

    /**
     * A reader who has signed in over HTTPS leaves no sign-in behind under the
     * same host's plain-HTTP address: a token from the cleartext era would
     * otherwise sit on the device for as long as the server honours it. Only
     * deleted here, never revoked: revoking it would send it in the clear.
     */
    private fun forgetCleartextSignIn(server: URI) {
        val http = ServerAddress.cleartextTwin(server) ?: return
        if (keychain.read(http.toString()) == null) return
        if (keychain.delete(http.toString())) {
            IssaLog.info("deleted the sign-in saved under the http address", mapOf("server" to http.toString()))
        } else {
            IssaLog.error("couldn't delete the sign-in saved under the http address", mapOf("server" to http.toString()))
        }
    }

    /** The server has said whose token [session] holds: what is queued may go out with it from here on. */
    private fun identified(session: Session) {
        if (unidentifiedSession === session) unidentifiedSession = null
    }

    /**
     * Signs out and leaves nothing behind.
     *
     * @param keepDownloads books already on the device are expensive to fetch
     *   again, so the choice is offered rather than assumed.
     */
    suspend fun signOut(keepDownloads: Boolean = false, nowPlaying: NowPlayingController? = null) {
        // Before anything else: a removal inside its undo window is a decision
        // already made, and a timer firing after the account has gone would
        // delete a file belonging to whoever signs in next.
        commitPendingRemoval()
        // What is still queued is sent now, while the token can still carry it:
        // leaving the account empties the queue, and a status, rating or place
        // not yet sent would be lost with it. Bounded, so a server that does not
        // answer, or no signal, delays signing out by seconds and no more.
        // The open readers' last pages and the listening position go first, as the
        // background flush does them; the work runs on the model's own scope, since
        // what it touches is confined to main, and only the waiting is bounded.
        // A limit of zero sends nothing and waits for nothing: the exit follows at once.
        if (signOutSendLimit > Duration.ZERO) BoundedWait.run(signOutSendLimit, scope) { flushOpenReaders() }
        session?.signOut()
        leaveAccount(AccountExit.SIGN_OUT, nowPlaying)

        // What only a sign-out lets go of.
        closeStore(store)
        store = null
        session = null
        if (!keepDownloads) {
            // By name, these two and nothing else: `Local/`, where the books
            // the reader added from their own files live, is the device's.
            // (Android registers a book's own faces from its archive in memory,
            // so no extracted `Fonts/` survive a download to be swept here.)
            for (folder in listOf("Books", "Audio")) File(storageRoot, folder).deleteRecursively()
            downloadedOnDisk = emptySet()
            downloadedAudioOnDisk = emptySet()
            downloadedUuids = emptySet()
            downloadedAudioUuids = emptySet()
        }
        phase = Phase.CHOOSE_SERVER
    }

    /** How long [signOut] waits for the queue to be sent. A test seam. */
    internal var signOutSendLimit: Duration = 5.seconds

    /** Why an account's state is being let go of, for [leaveAccount]. */
    private enum class AccountExit {
        /** The reader signed out. */
        SIGN_OUT,

        /** A token resolved to an account other than the one this server was last signed in as. */
        ACCOUNT_SWITCH,

        /** `connect` is moving to a different server: that account has not signed out. */
        SERVER_SWITCH,
    }

    /**
     * Lets go of everything held in memory that belongs to the account being
     * left — and to no other.
     *
     * One method for every way out, because the ways out differ only in what
     * they keep. The order is part of the contract: the fence first, before
     * anything suspends; then whatever could still make a sound; then memory,
     * all of it before the first suspension; and only then the queue, the
     * store and the rest of the device. The books the reader added from their
     * own files are the device's, and each step that would take one says so.
     */
    private suspend fun leaveAccount(exit: AccountExit, nowPlaying: NowPlayingController?) {
        // 1. The fence, before anything suspends: every detached catalogue
        // write checks it.
        catalogueGeneration += 1

        // 2. A removal still inside its undo window, carried out now: the
        // timer holding it knows nothing of accounts.
        commitPendingRemoval()

        // 3. A listening start that has claimed a book but not yet attached
        // it, and its extraction; and the hand-off's claim.
        startingListening = null
        listeningExtraction?.cancel()
        handingOffBook = null

        // 4. Anything audible, and anything listening for it, before the
        // stopping is announced. Not a book from the reader's own files that
        // is narrating: it is the device's, and the lock screen is its.
        val narratingLocal = narratingBookUuid?.let { readers[it] }?.isLocal == true
        stopListening(if (narratingLocal) null else nowPlaying)
        releaseServerReaders()

        // 5. Memory, all of it before anything below suspends.
        // The high-water marks are keyed by book uuid, and the same server
        // hands the same uuids to a different account.
        positionGuards = mutableMapOf()
        refusalsLogged.clear()
        books = emptyList()
        // The flag falls after the rebuild, which is what tells the widget's publisher the library emptied;
        // reset first, it would keep the departing catalogue and session until clear().
        rebuildDerived()
        catalogueApplied = false
        statuses = emptyList()
        autoFiledBookUuids.clear()
        localWrites.removeAll()
        ratings = emptyMap()
        ratingChanges.clear()
        ratingDimensions = null
        shelves.close()
        loadError = null
        libraryRefreshesInFlight = 0
        downloadRefusals = emptyMap()
        pendingBook = null
        readerRequest = null
        // And "continue reading" asked while this account's token had lapsed.
        intentInbox.bookId = null
        // A re-identify still out for a session this exit lets go of — not on
        // an account switch, which is the session staying.
        if (exit != AccountExit.ACCOUNT_SWITCH) reidentifying = null
        // Unless the reader on screen is a book from the reader's own files.
        visibleReaderUuid?.let { visible -> if (readers[visible]?.isLocal != true) setVisibleReaderUuid(null) }
        listeningError = null

        // 6. The write queue, retired and put out of reach before its table is
        // emptied: a write already on its way in could otherwise land after
        // the DELETE and drain under the arriving account's bearer.
        val retiring = mutations
        mutations = null
        pendingWrites = 0
        retiring?.let(::retire)

        // 7. The store's copy of the account. Annotations are device-local and
        // stay. Not on a server switch: that file is the server's being left.
        history.accountIsLeaving()
        if (exit != AccountExit.SERVER_SWITCH) runCatching { store?.clearAccountData() }

        // 8. What the rest of the app keeps per book — reader styles, volume
        // trims, question indexes — told through the centre, carrying the
        // device's own books, once the local library's list is in.
        if (exit != AccountExit.SERVER_SWITCH) {
            localBooksLoaded()
            val kept = localBookUuids() + readers.values.filter { it.isLocal }.map { it.book.uuid } + localBookFolders()
            notificationCentre.post(kept)
        }

        // 9. Transfers, covers, the widget and the launcher's shortcuts. The
        // manager itself stays: its backend is owned for the process.
        downloads?.stop()
        // The hidden fetch the stop just ended, and the ones still to make:
        // they were for the account that is leaving.
        seriesFetching?.let(BookContentService::unmarkSeriesHidden)
        seriesFetching = null
        seriesFailedSinceFront.clear()
        ask?.seriesEbooks?.pending = emptyList()
        seriesFetchFailures = emptyMap()
        coverCache().clear()
        currentBookPublisher.clear()
        shortcuts?.clear()

        // 10. The downloaded set, read again from the disk rather than emptied:
        // the files are the device's.
        refreshDownloadedSet()
    }

    /** The books the reader added from their own files, by the folders they keep under `Local/`. */
    private fun localBookFolders(): Set<String> {
        val entries = File(storageRoot, "Local").listFiles() ?: return emptySet()
        return entries.map { it.name }.filterNot { it.startsWith(".") }.toSet()
    }

    /**
     * Closes a store the app has let go of, rather than leaving its connection
     * to the collector: an open one keeps contending for the file's locks.
     *
     * Off the main thread, because closing waits for a transaction still in
     * flight on it. Every caller reaches the store through `runCatching`, so a
     * departed account's refresh or save that finds it closed gives up, as it
     * should.
     */
    private fun closeStore(store: LibraryStore?) {
        store ?: return
        scope.launch(Dispatchers.IO) { runCatching { store.close() } }
    }

    /** Retires a queue, and closes its connection once whatever holds its drain lock has let go. */
    private fun retire(queue: MutationQueue) {
        queue.retire()
        scope.launch {
            queue.pauseDraining()
            queue.resumeDraining()
            runCatching { queue.close() }
        }
    }

    /**
     * Builds the write queue over the store `connect` has just opened, and
     * retires the one it replaces — once the new one is in place, so no write
     * finds neither.
     */
    internal fun reopenMutationQueue() {
        val replaced = mutations
        mutations = null
        // The queue belongs with the store, not with the credential.
        ensureMutationQueue()
        replaced?.let(::retire)
    }

    /** The write queue in use, for the tests that ask whether a replaced queue was retired. */
    internal val currentMutationQueue: MutationQueue? get() = mutations

    /**
     * Opens the durable write queue, if it is not open already. Called from
     * both `connect` and `enterLibrary`: between them they are every route.
     */
    private fun ensureMutationQueue() {
        if (mutations != null) return
        val store = store ?: return
        mutations = runCatching { MutationQueue(store) }.getOrNull()
        if (mutations == null) IssaLog.warning("mutation queue unavailable", mapOf("server" to serverAddress))
    }

    /** Takes [store] as the catalogue and opens its write queue, as `connect` does. A test seam. */
    internal fun useStore(store: LibraryStore) {
        this.store = store
        mutations = null
        ensureMutationQueue()
    }

    private suspend fun enterLibrary() {
        // Writes must be durable before the library — and so the reader — is reachable.
        ensureMutationQueue()
        recordSignedInAccount()
        // From here on the sign-in form says "Welcome back."
        SignInHistory.noteSignedIn(defaults)
        phase = Phase.READY
        refreshLibrary()
    }

    /**
     * Names the signed-in account to the store, and remembers it as the
     * account this server was last signed in as.
     */
    private suspend fun recordSignedInAccount() {
        val session = session ?: return
        val state = session.state.value as? Session.State.SignedIn ?: return
        // The widget's writer, which every account exit suspends; here
        // because this is every route that ends with an account signed in.
        currentBookPublisher.resume()
        runCatching { store?.setAccount(state.user.id) }
        defaults.putString(accountKey(session.serverUrl), state.user.id)
    }

    /**
     * Bumped whenever the catalogue stops belonging to this account: the fence
     * every write that can outlive its account checks. Observable, so a
     * reader screen of an account that has left closes ([hasLeft]).
     */
    var catalogueGeneration: Int by mutableIntStateOf(0)
        private set

    /**
     * Re-seeds the write guards when the server's position moved backwards —
     * a book restarted on another device — so the derived writes from the
     * restarted place are not refused for the rest of the process.
     */
    internal fun reseedGuards(catalogue: List<Book>) {
        for (book in catalogue) {
            val locator = book.position?.locator ?: continue
            val progress = locator.totalProgression ?: continue
            val key = positionGuardKey(book.uuid, locator.isAudioScaled)
            val guardState = positionGuards[key] ?: continue
            if (progress >= guardState.highWater) continue
            // The hold travels with the mark.
            positionGuards[key] = seededGuard(book, locator.isAudioScaled, progress, guardState.awaitingChoice)
        }
    }

    /**
     * Watches for the token going stale while the app is in use. Re-reads
     * `session` each pass, since `connect` replaces it.
     */
    suspend fun watchForExpiry() {
        while (currentCoroutineContext().isActive) {
            if (session?.state?.value == Session.State.Expired && phase == Phase.READY) {
                phase = Phase.EXPIRED
                loadError = null
            }
            delay(2_000)
        }
    }

    /**
     * A retry a reader asked for, on the model's scope. Never the screen's: the
     * refresh turns a failure into a spinner, which takes the screen's "Try
     * again" and its scope off the screen, and that cancelled the retry.
     */
    fun retryLibrary() {
        scope.launch { refreshLibrary() }
    }

    suspend fun refreshLibrary() {
        val session = session ?: return
        // Not for a server `connect` is leaving: its exit has moved the fence.
        if (session === departingSession) return
        var countedFor = catalogueGeneration
        libraryRefreshesInFlight += 1
        try {
            // Whose session this is, if the last time the server was asked it
            // gave no answer.
            if (!reidentifyIfFailed(session)) return
            // A re-identify that handed the device to another account started
            // the count again: count this one for the account it now fetches for.
            if (catalogueGeneration != countedFor) {
                countedFor = catalogueGeneration
                libraryRefreshesInFlight += 1
            }
            // Whose catalogue this is, and what this device has written that
            // the answer may not include — both before the request is sent.
            val generation = catalogueGeneration
            val fence = unsentFence()
            val askedAt = ProgressService.now()
            try {
                val service = LibraryService(session.client)
                // Everything fetched into locals and published in one go.
                val catalogue = service.catalogue()
                val fetched = catalogue.books
                val fetchedStatuses = runCatchingCancellable { service.statuses() } ?: statuses
                val fetchedRatings = runCatchingCancellable { service.myRatings() } ?: ratings
                // The in-memory half of the fence, for the session it was asked with.
                if (catalogueGeneration != generation || this.session !== session) return

                // Reconciled, not assigned: a refetch that predates a write
                // still in the queue carries a stale position, and a status
                // this device wrote and the server may not hold yet is kept.
                val known = LinkedHashMap<String, Book>()
                for (book in books) known.putIfAbsent(book.uuid, book)
                // A book the server listed and this client could not read stays
                // as it was. Left out, it would leave the shelf as if deleted,
                // and a position recorded for a book not in `books` is dropped,
                // so a chapter finished while its read-along was being redone
                // would be lost. Its server state goes stale until it can be
                // read again, which is the smaller loss.
                val fresh = fetched.map { fresh ->
                    val mine = known[fresh.uuid] ?: return@map fresh
                    mine.reconciled(fresh, keepingStatus = keepsLocal(MutationQueue.Kind.STATUS, fresh.uuid, fence))
                }
                val merged = catalogue.shelf(fresh, books)
                val before = books
                books = merged
                heedServersPlaces(before, merged)
                history.serverAnswered(before, answer = fetched, after = merged, askedAt)
                catalogueApplied = true
                lastCatalogue = LastCatalogue(generation, catalogue.failures.size)
                reseedGuards(merged)
                rebuildDerived()
                statuses = fetchedStatuses
                // Ratings reconciled against the queue, from the same fence.
                val mergedRatings = fetchedRatings.toMutableMap()
                for (uuid in fence.ratings + localWrites.books(MutationQueue.Kind.RATING, fence.mark)) {
                    val local = ratings[uuid]
                    if (local != null) mergedRatings[uuid] = local else mergedRatings.remove(uuid)
                }
                ratings = mergedRatings
                loadError = null
                IssaLog.info("library refreshed", mapOf("books" to fetched.size.toString()))
                // Hidden fetches waiting for the catalogue to say what their
                // books are, and a clean-up owed while it could not.
                if (seriesCleanUpOwed) removeUnneededSeriesCopies()
                pumpSeriesEbooks()
                // A refresh that worked is the proof the server is there.
                scope.launch { backfillAudiobookManifests(session, generation) }
                scope.launch { refreshPersonal(session, generation) }

                // Off the refresh gesture entirely, and behind the same fence:
                // a full catalogue rewrite and a drain have no business holding
                // the spinner open, and a refresh racing a sign-out must not
                // write the departed account's catalogue back.
                val ratingsToPersist = mergedRatings.toMap()
                scope.launch {
                    if (catalogueGeneration != generation || this@AppModel.session !== session) return@launch
                    // What was read. A kept book's row is left as it is: it may
                    // hold a position newer than this copy, and with its own
                    // row unreadable no later refresh would put that right.
                    runCatching { store?.replaceCatalogue(fresh, catalogue.unreadable, prunes = !catalogue.hasUnnamedRows) }
                    if (catalogueGeneration != generation) return@launch
                    runCatching { store?.replaceRatings(ratingsToPersist) }
                    if (catalogueGeneration != generation) return@launch
                    sendSettledPlaces(before, merged)
                    if (catalogueGeneration != generation) return@launch
                    drainPendingWrites()
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                IssaLog.failure("library refresh", e, mapOf("server" to serverAddress))
                // A failed refresh is not an empty library when something is cached.
                val cached = if (books.isEmpty()) runCatching { store?.allBooks() }.getOrNull() ?: emptyList() else emptyList()
                // Nothing for an account that has since arrived.
                if (catalogueGeneration != generation || this.session !== session) return
                if (cached.isNotEmpty()) {
                    books = cached
                    catalogueApplied = true
                    rebuildDerived()
                }
                lastCatalogue = null
                loadError = if (books.isEmpty()) message(e) else null
            }
        } finally {
            if (catalogueGeneration == countedFor) libraryRefreshesInFlight -= 1
        }
    }

    /**
     * The re-identify in flight, and the session it is asking about, which a
     * refresh of that same session waits for rather than asking again.
     */
    private var reidentifying: Pair<Session, Deferred<Unit>>? = null

    /**
     * Asks the server again whose token this is, when the last time it was
     * asked got no answer — and says whether the refresh should go on. In a
     * task of its own, so a refresh cancelled part-way cannot strand the
     * session half signed in.
     *
     * @return false when there is nothing to fetch for.
     */
    private suspend fun reidentifyIfFailed(session: Session): Boolean {
        val current = reidentifying
        if (current != null && current.first === session) {
            current.second.await()
        } else if (session.state.value is Session.State.Failed) {
            val asking = scope.async { reidentify(session) }
            reidentifying = session to asking
            // Released when the asking ends, not when this caller gets its
            // answer: a refresh cancelled while waiting would otherwise leave a
            // finished question in the slot, and every later refresh would take
            // its stale answer instead of asking again. Only its own: another
            // session's may have taken the slot since.
            asking.invokeOnCompletion { if (reidentifying?.second === asking) reidentifying = null }
            asking.await()
        } else {
            return true
        }
        if (this.session !== session) return false
        return when (session.state.value) {
            Session.State.Expired, Session.State.SignedOut -> false
            else -> true
        }
    }

    /** The identity call, the hand-over and what follows from the answer. */
    private suspend fun reidentify(session: Session) {
        val paused = mutations
        paused?.pauseDraining()
        session.restore()
        val state = session.state.value
        if (this.session === session && state is Session.State.SignedIn) {
            accountResolved(state.user, session.serverUrl)
            identified(session)
        }
        paused?.resumeDraining()
        if (this.session !== session) return
        when (state) {
            is Session.State.SignedIn -> {
                ensureMutationQueue()
                recordSignedInAccount()
            }
            Session.State.Expired, Session.State.SignedOut -> {
                // The server refused the token: the notice that keeps the
                // server is the honest screen.
                phase = Phase.EXPIRED
                loadError = null
            }
            else -> Unit
        }
    }

    /**
     * Sends anything written while there was no connection — not while nobody
     * knows whose token the session holds.
     *
     * @param waitingForInFlight wait for a drain already running rather than
     *   declining: only the exit path, where there is no next enqueue.
     */
    suspend fun drainPendingWrites(waitingForInFlight: Boolean = false) {
        val session = session ?: return
        val mutations = mutations ?: return
        if (!identityIsKnown(session)) {
            // Every queued page turn, status and rating ends here, and while the
            // network stays up nothing else asks the server again: a launch
            // that could not reach it would hold them until a relaunch. Asked
            // again, at most once a minute, and only asked: what is sent after
            // an answer is sent by the refresh, through this same gate.
            retryIdentityIfFailed()
            return
        }
        val generation = catalogueGeneration
        runCatchingCancellable { MutationDrain(mutations, session.client).drain(waitingForInFlight) }
        // A drain that outlived its account's exit belongs to a queue that is gone.
        if (catalogueGeneration != generation) return
        pendingWrites = runCatchingCancellable { mutations.count() } ?: 0
    }

    /**
     * Whether the server has said whose token [session] holds — or, for a
     * session no identity route has been through, at least not said that it
     * could not tell.
     */
    private fun identityIsKnown(session: Session): Boolean {
        if (unidentifiedSession === session) return false
        return when (session.state.value) {
            is Session.State.Failed, Session.State.SigningIn -> false
            else -> true
        }
    }

    /**
     * The network is back: send what waited for it — unless nobody has asked
     * whose token the session holds, when the refresh goes first.
     */
    internal suspend fun cameBackOnline() {
        val session = session
        if (session != null && phase == Phase.READY && session.state.value is Session.State.Failed) {
            refreshLibrary()
        } else {
            drainPendingWrites()
            checkKeptPlaces()
        }
    }

    /**
     * The least time between two [retryIdentityIfFailed] questions, so a
     * server that cannot be reached is asked whose sign-in this is at most
     * once a minute however many writes are queued. A test seam.
     */
    internal var identityRetryCooldown: Duration = 60.seconds

    /** When the last identity retry began, on [elapsedMillis]'s clock; null before the first. A test seam. */
    internal var lastIdentityRetryMillis: Long? = null

    /** A clock that only goes forward, in milliseconds, for the waits measured here. A test seam. */
    internal var elapsedMillis: () -> Long = { System.nanoTime() / 1_000_000 }

    /**
     * Asks the server again whose sign-in this is, when the last time it was
     * asked got no answer and the network has not dropped since: a launch on
     * cellular out of reach of a home server, or on Wi-Fi with no route to it.
     * [cameBackOnline] only hears of the network coming back, so in that case
     * nothing else asked again, and every queued write waited for a relaunch.
     *
     * Started, not awaited. Only for a session whose identity call failed —
     * one still signing in, or one sign-in has yet to ask about, has its own
     * way on — with the library showing, and not for the server `connect` is
     * leaving. At most once per [identityRetryCooldown], counted from when the
     * question is asked, so an unreachable server sees one identity request a
     * minute and nothing more. An answer goes on as a refresh does: a
     * different account is handed over first, through [reidentifyIfFailed],
     * and what was queued is sent by [refreshLibrary]'s own drain, behind its
     * fence and the identity gate.
     */
    internal fun retryIdentityIfFailed() {
        val session = session ?: return
        if (session.state.value !is Session.State.Failed) return
        if (phase != Phase.READY || session === departingSession) return
        val now = elapsedMillis()
        val last = lastIdentityRetryMillis
        if (last != null && now - last < identityRetryCooldown.inWholeMilliseconds) return
        lastIdentityRetryMillis = now
        IssaLog.info("asking the server again whose sign-in this is", mapOf("server" to session.serverUrl.toString()))
        scope.launch {
            reidentifyIfFailed(session)
            // Still failed: nothing is fetched, and the next question waits its turn.
            if (this@AppModel.session !== session || session.state.value !is Session.State.SignedIn) return@launch
            refreshLibrary()
        }
    }

    /** The status and rating writes a server's answer may not include yet, as they stood before the request. */
    private class UnsentFence(
        /** Where [localWrites] stood. A write begun after this may not be in the answer either. */
        val mark: Int,
        val statuses: Set<String>,
        val ratings: Set<String>,
    )

    /**
     * Takes the fence, before the fetch it guards: the mark and the writes in
     * flight first, with nothing suspending between them, then one read of
     * the queue for both kinds.
     */
    private suspend fun unsentFence(): UnsentFence {
        val mark = localWrites.mark
        val statuses = localWrites.inFlight(MutationQueue.Kind.STATUS).toMutableSet()
        val ratings = localWrites.inFlight(MutationQueue.Kind.RATING).toMutableSet()
        for (row in runCatchingCancellable { mutations?.pending() } ?: emptyList()) {
            when (row.kind) {
                MutationQueue.Kind.STATUS -> statuses.add(row.bookUuid)
                MutationQueue.Kind.RATING -> ratings.add(row.bookUuid)
                MutationQueue.Kind.POSITION -> Unit
            }
        }
        return UnsentFence(mark, statuses, ratings)
    }

    /**
     * Whether a merge must keep this device's value over the server's: the
     * write was unsent when the fence was taken, or has begun since.
     */
    private fun keepsLocal(kind: MutationQueue.Kind, bookUuid: String, fence: UnsentFence): Boolean {
        val unsent = when (kind) {
            MutationQueue.Kind.STATUS -> fence.statuses
            MutationQueue.Kind.RATING -> fence.ratings
            MutationQueue.Kind.POSITION -> emptySet()
        }
        return bookUuid in unsent || bookUuid in localWrites.books(kind, fence.mark)
    }

    /**
     * Records a write locally, then attempts it. The queue is written first so
     * losing the connection mid-request still leaves the intent recorded.
     */
    suspend fun <T> enqueue(kind: MutationQueue.Kind, bookUuid: String, payload: T, serializer: KSerializer<T>, supersedes: Double? = null) {
        // Both halves logged: a write that vanishes here leaves no other trace.
        val mutations = mutations ?: run {
            IssaLog.warning("write dropped: no queue", mapOf("book" to bookUuid, "kind" to kind.rawValue))
            return
        }
        val data = runCatching { IssaJson.encodeToString(serializer, payload).encodeToByteArray() }.getOrNull() ?: run {
            IssaLog.warning("write dropped: not encodable", mapOf("book" to bookUuid, "kind" to kind.rawValue))
            return
        }
        try {
            // A rating by its own way in, which keeps what an earlier one still
            // waiting had to say.
            val recorded = if (payload is MutationDrain.RatingPayload) {
                mutations.enqueueRating(payload, bookUuid)
            } else {
                mutations.enqueue(kind, bookUuid, data, supersedes)
            }
            if (!recorded) {
                IssaLog.info("write superseded by a queued newer one", mapOf("book" to bookUuid, "kind" to kind.rawValue))
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            IssaLog.failure("write dropped: queue refused it", e, mapOf("book" to bookUuid, "kind" to kind.rawValue))
            return
        }
        pendingWrites = runCatchingCancellable { mutations.count() } ?: 0
        drainPendingWrites()
    }

    // Arranging the library

    private var arrangementState by mutableStateOf(LibraryArrangement.restored(defaults))

    /** How the shelf is sorted and filtered. Persisted: a reader who sorts by author means it next launch too. */
    var arrangement: LibraryArrangement
        get() = arrangementState
        set(value) {
            arrangementState = value
            value.store(defaults)
            rebuildArranged()
        }

    /** The library as arranged, which is what every shelf view should show. Stored rather than computed. */
    var arrangedBooks: List<Book> by mutableStateOf(emptyList())
        private set

    /** Author name to their books, for the book screen's "More by…" rail. Memoised: authors do not change with a page turn. */
    var booksByAuthor: Map<String, List<Book>> by mutableStateOf(emptyMap())
        private set
    var booksByNarrator: Map<String, List<Book>> by mutableStateOf(emptyMap())
        private set

    /** Tag name to its books, each once. */
    var booksByTag: Map<String, List<Book>> by mutableStateOf(emptyMap())
        private set

    /** The catalogue by uuid: rebuilt with the position-dependent state, because a position change must show. */
    var bookByUuid: Map<String, Book> by mutableStateOf(emptyMap())
        private set

    /** How many times everything derived from the catalogue was rebuilt, for the tests that pin when it is not. */
    internal var derivedRebuilds = 0
        private set

    /**
     * Whether [books] is a catalogue yet: a cached or a server's has been applied since this account
     * arrived. `init` rebuilds before either, with nothing in [books], and the widget's list is not to
     * be reconciled against that: a launch offline would lose the list and its art. A loaded catalogue
     * that is genuinely empty still counts.
     */
    internal var catalogueApplied = false

    /** Recomputes everything derived from the catalogue. */
    internal fun rebuildDerived() {
        derivedRebuilds += 1
        facets = LibraryFacets(books, downloadedUuids)
        rails = LibraryRails(books)
        val derivation = LibraryDerivation(books)
        booksByAuthor = derivation.byAuthor
        booksByNarrator = derivation.byNarrator
        booksByTag = rails.byTag
        rebuildAfterPositionChange()
    }

    /** The part of the above a position can move: the Continue card, the Reading tab's order, the arrangement. */
    private fun rebuildAfterPositionChange() {
        readingHome = ReadingHome(books, rails)
        // The widget's other books come from the same pass over the library.
        if (catalogueApplied) currentBookPublisher.libraryChanged(books, session)
        val byUuid = LinkedHashMap<String, Book>()
        for (book in books) byUuid.putIfAbsent(book.uuid, book)
        bookByUuid = byUuid
        rebuildArranged()
    }

    /** Whether the Library shows its browse rails or the flat, sortable grid. Not part of the arrangement. */
    enum class LibraryMode(val rawValue: String) { BROWSE("browse"), ALL("all") }

    private var libraryModeState by mutableStateOf(
        defaults.getString(LIBRARY_MODE_KEY)?.let { raw -> LibraryMode.entries.firstOrNull { it.rawValue == raw } }
            ?: LibraryMode.BROWSE,
    )
    var libraryMode: LibraryMode
        get() = libraryModeState
        set(value) {
            libraryModeState = value
            defaults.putString(LIBRARY_MODE_KEY, value.rawValue)
        }

    /**
     * Opens the flat grid on one shelf — what every "See all" does. One
     * assignment to the arrangement; the tags are cleared, because a shelf
     * asked for by name is that shelf.
     */
    fun showAllBooks(shelf: LibraryArrangement.Shelf, tags: Set<String> = emptySet(), sort: LibraryArrangement.Sort? = null) {
        arrangement = LibraryArrangement(
            sort = sort ?: arrangement.sort,
            ascending = if (sort == null) arrangement.ascending else false,
            shelf = shelf,
            tags = tags,
        )
        libraryMode = LibraryMode.ALL
    }

    private fun rebuildArranged() {
        val downloaded = downloadedUuids
        arrangedBooks = arrangement.apply(books) { it.uuid in downloaded }
    }

    /**
     * Deletes one downloaded edition, everything that came with it, and the
     * record that it was ever downloading: the book page's Remove download,
     * which has no undo window. The removal is real at once, so the hidden
     * copies for Ask across a series no book still needs go with it
     * (1.12.1), as they do when a removal's window closes.
     */
    fun removeDownload(book: Book, format: BookContentService.Format) {
        removeDownload(book.uuid, format)
        removeUnneededSeriesCopies()
    }

    /**
     * The same, named by uuid, for a file whose book is no longer in the
     * catalogue. No session needed: this is a file being deleted.
     */
    fun removeDownload(bookUuid: String, format: BookContentService.Format) {
        // Before a byte is touched: the EPUB a reader is narrating from goes
        // in this call.
        stopPlayback(bookUuid, format)
        val job = DownloadManager.Job(bookUuid, format)
        // Cancel, then clear — and both before the file is touched, or a
        // transfer still arriving puts the book back a minute later.
        downloads?.cancel(job)
        downloads?.clear(job)
        downloadRefusals = downloadRefusals - job
        BookContentService.removeDownload(bookUuid, format)
        releaseDerivedFiles(bookUuid, format)
        refreshDownloadedSet(job)
    }

    /**
     * Stops a transfer that has not finished, and takes nothing else with it:
     * the X on a transfer row is not a book removal.
     */
    fun cancelDownload(job: DownloadManager.Job) {
        downloads?.cancel(job)
        downloads?.clear(job)
        downloadRefusals = downloadRefusals - job
        stopPlayback(job.bookUuid, job.format)
        BookContentService.removeDownload(job.bookUuid, job.format)
        refreshDownloadedSet(job)
    }

    /**
     * Everything a download leaves behind on disk once its file has gone.
     * Idempotent, and run after the file is deleted, so the check below is a
     * question about the disk.
     */
    private fun releaseDerivedFiles(bookUuid: String, format: BookContentService.Format?) {
        // Narration extracted from the read-along. Revoked before the
        // removal, never after: the removal would wait on the extraction's lock.
        if (format == null || format == BookContentService.Format.READALOUD) {
            readers[bookUuid]?.cancelNarrationExtraction()
            AudioExtraction.removeExtractedAudio(bookUuid)
        }
        // The rest belongs to the book, not the edition: only when the last
        // edition carrying its text has gone.
        if (BookContentService.hasDownloadedText(bookUuid)) return
        // The question index is derived from the file that has just gone.
        ask?.remove(bookUuid)
    }

    /**
     * Silences whatever is playing a book whose files are about to be deleted
     * — knowing which file is going, so deleting the ebook of a book whose
     * audiobook is streaming leaves the drive alone.
     *
     * @param format the edition being removed, or null for the reconciliation
     *   sweep, which cannot tell which file went.
     */
    private fun stopPlayback(bookUuid: String, format: BookContentService.Format?) {
        if (listeningBook?.uuid == bookUuid && removalSilencesListening(listeningFormat, format)) {
            stopListening(nowPlayingController)
        }
        if (narratingBookUuid == bookUuid && removalSilencesNarration(format)) stopNarration()
        // And the hand-off in flight, which owns neither yet: dropping the
        // claim is what makes it stand down.
        if (handingOffBook == bookUuid && removalSilencesNarration(format)) handingOffBook = null
        // And a start that has claimed the book but not yet attached it, with
        // its extraction, which would otherwise inflate the book back.
        val starting = startingListening
        if (starting != null && starting.first == bookUuid && removalSilencesListening(starting.second, format)) {
            startingListening = null
            listeningExtraction?.cancel()
        }
    }

    /**
     * Re-reads which books have files on disk, and cleans up after any that
     * went without being removed. A directory this cannot read leaves both
     * the set and the sweep alone: an unreadable directory is a fact about
     * this moment, not about the disk.
     */
    fun refreshDownloadedSet() = refreshDownloadedSet(null)

    /**
     * @param removal the edition `removeDownload` has just deleted, whose
     *   book's playback that removal has already settled.
     */
    private fun refreshDownloadedSet(removal: DownloadManager.Job?) {
        val previous = downloadedOnDisk
        // By edition, so the one read answers both "which books are here" and
        // "which of them can be played with no signal".
        val editions = try {
            BookContentService.downloadedEditions()
        } catch (_: Exception) {
            IssaLog.warning("could not read the downloads directory; keeping the last set", mapOf("kept" to previous.size.toString()))
            return
        }
        val hidden = sweepSeriesMarkers(runCatching { BookContentService.seriesHiddenUuids() }.getOrDefault(seriesHiddenUuids), editions)
        seriesHiddenUuids = hidden
        downloadedOnDisk = editions.keys
        downloadedVisibleOnDisk = SeriesEbookPlan.visible(editions, hidden).keys
        downloadedAudioOnDisk = DownloadsInventory.booksWithAudio(editions)
        applyPendingRemovalToDownloadedSet()
        downloadsRevision += 1
        // Against the disk's own reading: a removal in its undo window has
        // deliberately lost no file yet.
        reconcileDownloads(previous, removal)
    }

    /**
     * Recomputes [downloadedUuids] and [downloadedAudioUuids] from the disk's
     * answer and the open window.
     *
     * The same three `stat`s answer for both sets. The book leaves the first
     * when the window holds its last edition, and the second when it holds
     * its last edition with audio: a read-along on its way out is off the
     * car's shelf at once, whether or not the ebook beside it is staying.
     */
    private fun applyPendingRemovalToDownloadedSet() {
        val pending = pendingRemoval ?: run {
            downloadedUuids = downloadedVisibleOnDisk
            downloadedAudioUuids = downloadedAudioOnDisk
            return
        }
        val remaining = visibleFormats(pending.bookUuid) - pending.format
        downloadedUuids = if (remaining.isEmpty()) downloadedVisibleOnDisk - pending.bookUuid else downloadedVisibleOnDisk
        downloadedAudioUuids = if (remaining.any { it.carriesAudio }) downloadedAudioOnDisk else downloadedAudioOnDisk - pending.bookUuid
    }

    /**
     * Whether Listen plays this book from the read-along on the device.
     *
     * By the file, not the server's status: a re-alignment says PROCESSING for
     * as long as it runs, while the finished read-along here plays as well as
     * it did, and the server's manifest would lose the reader's place.
     */
    fun playsOwnChunks(book: Book): Boolean =
        book.readaloud != null && isDownloaded(book, BookContentService.Format.READALOUD)

    /**
     * The edition Read opens, and so the one a cancel has to stop.
     *
     * Through [isDownloaded], not the disk: a read-along inside its undo
     * window is on its way out, and choosing it would send the open down the
     * download path, which takes the removal back. The ebook the same: one
     * being removed is not a reason to pass over the read-along the server
     * would otherwise be asked for. And a book last listened to opens where
     * its audio place can be found exactly, which the ebook cannot do.
     */
    fun readingFormat(book: Book): BookContentService.Format? = BookContentService.preferredReadingFormat(
        book,
        readaloudOnDevice = isDownloaded(book, BookContentService.Format.READALOUD),
        ebookOnDevice = isDownloaded(book, BookContentService.Format.EBOOK),
        placeIsAudioScaled = BookContentService.placeIsAudioScaled(book),
    )

    /**
     * Whether this edition is on the device and staying there: the
     * per-edition question, which sees a removal decided but not yet carried
     * out.
     */
    fun isDownloaded(book: Book, format: BookContentService.Format): Boolean = isDownloaded(book.uuid, format)

    fun isDownloaded(bookUuid: String, format: BookContentService.Format): Boolean {
        val pending = pendingRemoval
        if (pending != null && pending.bookUuid == bookUuid && pending.format == format) return false
        return format in visibleFormats(bookUuid)
    }

    /**
     * The editions of a book on the disk that a reader can see: all of them
     * but a hidden copy for Ask across a series, whose ebook is there for
     * Ask alone (1.12.1). The disk's answer, as [isDownloaded] wants it.
     */
    private fun visibleFormats(bookUuid: String): Set<BookContentService.Format> {
        val formats = BookContentService.downloadedFormats(bookUuid)
        if (BookContentService.Format.EBOOK !in formats || !BookContentService.isSeriesHidden(bookUuid)) return formats
        return formats - BookContentService.Format.EBOOK
    }

    /**
     * Runs the rest of a removal for every book whose files went behind the
     * app's back — a restore, a failed move, a file removed underneath us. It
     * is also what keeps a car honest: the offline shelf filters on
     * [downloadedAudioUuids], which the same read fills.
     */
    internal fun reconcileDownloads(previouslyDownloaded: Set<String>, removal: DownloadManager.Job? = null) {
        val departed = DownloadsInventory.departed(previouslyDownloaded, downloadedOnDisk)
        if (departed.isEmpty()) return
        for (bookUuid in departed) {
            // Except for the book a removal has just taken its last edition
            // from: that removal stopped exactly what was reading it.
            if (removal?.bookUuid != bookUuid) stopPlayback(bookUuid, null)
            releaseDerivedFiles(bookUuid, null)
        }
        IssaLog.info("reconciled downloads", mapOf("gone" to departed.size.toString()))
    }

    // Removing a download the reader can take back

    /** A removal waiting out its undo window. */
    data class PendingRemoval(
        val bookUuid: String,
        val format: BookContentService.Format,
        /** For the toast — "Removed Dracula" — because the row it came from is gone. */
        val title: String,
        /** Whether it is a hidden copy for Ask across a series, removed by hand (1.12.1). */
        val seriesCopy: Boolean = false,
    ) {
        val id: String get() = "$bookUuid-${format.rawValue}"
    }

    private var pendingRemovalState by mutableStateOf<PendingRemoval?>(null)

    /**
     * The one removal that can still be taken back. Every write recomputes the
     * downloaded set, so no surface spends the window offering a file that is
     * about to be deleted.
     */
    var pendingRemoval: PendingRemoval?
        get() = pendingRemovalState
        private set(value) {
            pendingRemovalState = value
            applyPendingRemovalToDownloadedSet()
        }
    private var pendingRemovalTask: Job? = null

    /**
     * Hides an edition now and deletes it when the undo window closes:
     * deferred rather than undone, so an undo never starts a download. The
     * timer lives here rather than in a row that can scroll away. If the app
     * is killed inside the window the removal simply does not happen.
     */
    fun removeDownload(
        bookUuid: String,
        format: BookContentService.Format,
        title: String,
        undoWindowMillis: Long = REMOVAL_UNDO_WINDOW_MILLIS,
        seriesCopy: Boolean = false,
    ) {
        commitPendingRemoval()
        pendingRemoval = PendingRemoval(bookUuid, format, title, seriesCopy)
        // Said out loud, because the row simply vanishes.
        announce("Removed $title. Undo is available.")
        pendingRemovalTask = scope.launch {
            delay(undoWindowMillis)
            commitPendingRemoval()
        }
    }

    /** How the app says something to a screen reader: `View.announceForAccessibility`, wired by the activity. */
    var announce: (String) -> Unit = {}

    /**
     * Takes back a pending removal when the very edition it is holding starts
     * downloading again: starting a download is the clearest statement that it
     * should be on the device.
     *
     * @return whether there was one to take back.
     */
    private fun cancelPendingRemoval(job: DownloadManager.Job): Boolean {
        val pending = pendingRemoval ?: return false
        if (pending.bookUuid != job.bookUuid || pending.format != job.format) return false
        undoPendingRemoval()
        return true
    }

    /** Puts the row back. Nothing was deleted, so there is nothing to fetch. */
    fun undoPendingRemoval() {
        pendingRemovalTask?.cancel()
        pendingRemovalTask = null
        val pending = pendingRemoval
        pendingRemoval = null
        // A hidden copy removed by hand and taken back is not removed after all.
        if (pending?.seriesCopy == true) ask?.seriesEbooks?.let { it.removedByHand = it.removedByHand - pending.bookUuid }
    }

    /** Deletes what the window was holding, now. */
    fun commitPendingRemoval() {
        pendingRemovalTask?.cancel()
        pendingRemovalTask = null
        val pending = pendingRemoval ?: return
        pendingRemoval = null
        removeDownload(pending.bookUuid, pending.format)
        // Once the removal is real, never while it can be taken back: the
        // hidden copies no book the reader can still see needs go with it.
        removeUnneededSeriesCopies()
    }

    // Hidden copies for Ask across a series (1.12.1)
    //
    // When a book of a series lands, the ebooks of its earlier books come
    // with it, unseen, so a question across the series can read them
    // (`SeriesEbookPlan` decides which). A copy is the ebook's ordinary file
    // with a marker beside it (`BookContentService.seriesHiddenMarker`),
    // written before the fetch starts. Everything a reader reads from goes by
    // [downloadedUuids] and [isDownloaded], which leave it out; Ask's series
    // shelf goes by [isOnDeviceForAsk], which counts it; Downloads & storage
    // lists it under its own heading.

    /**
     * The books whose ebook is a hidden copy, or on its way to being one: a
     * marker is beside it. What every reader-facing list of transfers and
     * per-edition state leaves out.
     */
    var seriesHiddenUuids: Set<String> by mutableStateOf(emptySet())
        private set

    /** The hidden fetch in flight, one at a time. */
    private var seriesFetching: String? = null

    /** Hidden fetches that failed since the app last came to the front: tried again then, not before. */
    private val seriesFailedSinceFront = mutableSetOf<String>()

    /**
     * How many times each hidden fetch on the list has failed, kept across
     * launches beside the list itself, so a fetch the server can never
     * answer leaves the list after [SERIES_FETCH_ATTEMPTS] rather than being
     * made again at every return to the front. Only books still on the list
     * are kept. A wait for Wi-Fi is not a failure.
     */
    private var seriesFetchFailures: Map<String, Int>
        get() {
            val text = defaults.getString(SERIES_FETCH_FAILURES_KEY) ?: return emptyMap()
            return runCatching { IssaJson.decodeFromString(SERIES_FETCH_FAILURES_SERIALIZER, text) }.getOrDefault(emptyMap())
        }
        set(value) {
            val listed = ask?.seriesEbooks?.pending.orEmpty().toSet()
            val kept = value.filterKeys { it in listed }
            if (kept.isEmpty()) {
                defaults.remove(SERIES_FETCH_FAILURES_KEY)
            } else {
                defaults.putString(SERIES_FETCH_FAILURES_KEY, IssaJson.encodeToString(SERIES_FETCH_FAILURES_SERIALIZER, kept))
            }
        }

    /**
     * Whether the transfers the last run left are known: until then a marker
     * with no file may be a fetch about to be adopted, and nothing is swept
     * or started.
     */
    private var seriesReattached = false

    /** Whether a clean-up was owed while the catalogue could not say what is still needed. */
    private var seriesCleanUpOwed = false

    /** The manager whose failures [watchSeriesFetches] is following. */
    private var watchedDownloads: DownloadManager? = null

    /** Whether [job] is a hidden copy's fetch, which no reader-facing list shows. */
    fun isSeriesFetch(job: DownloadManager.Job): Boolean =
        job.format == BookContentService.Format.EBOOK && job.bookUuid in seriesHiddenUuids

    /** [job]'s state as a reader may see it: none for a hidden copy's fetch. */
    fun visibleDownloadState(job: DownloadManager.Job): DownloadManager.State? =
        if (isSeriesFetch(job)) null else downloads?.state(job)

    /** [states] less every hidden copy's fetch: what a screen drawing transfers is handed. */
    fun visibleDownloadStates(states: Map<DownloadManager.Job, DownloadManager.State>): Map<DownloadManager.Job, DownloadManager.State> =
        if (seriesHiddenUuids.isEmpty()) states else states.filterKeys { !isSeriesFetch(it) }

    /**
     * Whether a book's edition is on the device for Ask to read: as
     * [isDownloaded], but counting a hidden copy, which is there for Ask.
     */
    fun isOnDeviceForAsk(bookUuid: String, format: BookContentService.Format): Boolean {
        val pending = pendingRemoval
        if (pending != null && pending.bookUuid == bookUuid && pending.format == format) return false
        return format in BookContentService.downloadedFormats(bookUuid)
    }

    /**
     * Whether [book]'s ebook is here to open, a hidden copy included, which
     * opening makes an ordinary download. For the reader's fallback when the
     * read-along it wanted could not be fetched: the copy is the book, and
     * opening it is wanting it for itself.
     */
    fun takeEbookForReading(book: Book): Boolean {
        if (!isOnDeviceForAsk(book.uuid, BookContentService.Format.EBOOK)) return false
        promoteSeriesCopy(book.uuid)
        return true
    }

    /**
     * Makes a hidden copy an ordinary download: its marker goes, its file (or
     * the fetch in flight) stays and becomes the reader's own.
     *
     * @return whether there was a hidden copy to promote.
     */
    private fun promoteSeriesCopy(bookUuid: String): Boolean {
        if (!BookContentService.isSeriesHidden(bookUuid)) return false
        BookContentService.unmarkSeriesHidden(bookUuid)
        seriesHiddenUuids = seriesHiddenUuids - bookUuid
        ask?.seriesEbooks?.let { host -> if (bookUuid in host.pending) host.pending = host.pending - bookUuid }
        IssaLog.info("series ebook promoted", mapOf("inFlight" to (seriesFetching == bookUuid).toString()))
        refreshDownloadedSet()
        if (seriesFetching == bookUuid) {
            // Adopted: the transfer goes on as the reader's, and the next hidden fetch may start.
            seriesFetching = null
            pumpSeriesEbooks()
        }
        return true
    }

    /**
     * Whether a download of [bookUuid] the reader asked for is still theirs
     * to finish: an edition on its way or held for Wi-Fi, or its ebook
     * paused, or failed with Downloads offering to try again. Such a book is
     * left alone, neither planned nor fetched unseen. Started as a hidden
     * fetch, the reader's own transfer would resume (from where it stopped)
     * as a quiet one: its row would leave Downloads, its file would land
     * hidden, and a clean-up could later delete what the reader asked for.
     */
    private fun isTheReadersDownload(bookUuid: String): Boolean {
        val downloads = downloads ?: return false
        return BookContentService.Format.entries.any { format ->
            val job = DownloadManager.Job(bookUuid, format)
            val state = downloads.state(job)
            state?.isActive == true || downloadRefusals[job] != null ||
                (format == BookContentService.Format.EBOOK && state != null && state != DownloadManager.State.Finished && !isSeriesFetch(job))
        }
    }

    /** Where a book's text is on the device, a hidden copy included: what the plan counts as already here. */
    private fun textOnDevice(book: Book): File? {
        for (format in listOf(BookContentService.Format.READALOUD, BookContentService.Format.EBOOK)) {
            if (isOnDeviceForAsk(book.uuid, format)) return BookContentService.localUrl(BookContentService.defaultDirectory(), book.uuid, format)
        }
        return null
    }

    /** Whether a question across a series could be asked by this account now. */
    private fun seriesGate(host: SeriesEbookHost): SeriesEbookPlan.Gate {
        val signedIn = session?.state?.value as? Session.State.SignedIn
        return SeriesEbookPlan.Gate(
            askOn = host.askOn,
            seriesOn = host.seriesOn,
            seriesPlaceOn = host.seriesPlaceOn,
            signedIn = signedIn != null,
            mayDownload = signedIn?.user?.permissions?.bookDownload != false,
        )
    }

    /**
     * A download the reader can see has landed: a read-along makes the
     * book's hidden copy redundant, and the earlier books of its series are
     * planned. Rule 1: only here, for a visible download, whenever its
     * finish is delivered; never a scan at launch.
     */
    private fun seriesBookLanded(job: DownloadManager.Job) {
        val bookUuid = job.bookUuid
        if (job.format == BookContentService.Format.READALOUD && BookContentService.isSeriesHidden(bookUuid)) {
            IssaLog.info("series ebook redundant beside its read-along", emptyMap())
            removeDownload(bookUuid, BookContentService.Format.EBOOK)
        }
        val host = ask?.seriesEbooks ?: return
        val downloads = downloads ?: return
        val book = bookByUuid[bookUuid] ?: return
        val planned = host.pending.toSet() + listOfNotNull(seriesFetching)
        val plan = SeriesEbookPlan.plan(
            landed = book,
            landedWasHidden = false,
            catalogue = books,
            // A session still being restored counts here: a book that landed
            // while the app was away is told as the next launch opens its
            // session, before the server has said who it is. The fetches
            // wait on the list until it has ([pumpSeriesEbooks] asks).
            gate = seriesGate(host).let { if (session != null) it.copy(signedIn = true) else it },
            textOnDevice = ::textOnDevice,
            removedByHand = host.removedByHand.toSet(),
            planned = planned,
            wifiOnly = downloads.wifiOnly,
            metered = isOnMeteredNetwork,
        )
        // A book whose ebook the reader is downloading, or paused, or saw
        // fail, is theirs: never planned.
        val fetches = plan.fetches.filterNot { isTheReadersDownload(it.book.uuid) }
        if (fetches.isEmpty()) return
        IssaLog.info("series ebooks planned", mapOf("count" to fetches.size.toString(), "held" to plan.held.toString()))
        // Planned afresh, counted afresh.
        if (seriesFetchFailures.isNotEmpty()) seriesFetchFailures = seriesFetchFailures - fetches.map { it.book.uuid }.toSet()
        host.pending = host.pending + fetches.map { it.book.uuid }
        pumpSeriesEbooks()
    }

    /** A hidden fetch finished: its book leaves the list, and the next one may start. */
    private fun seriesFetchFinished(bookUuid: String) {
        ask?.seriesEbooks?.let { host -> if (bookUuid in host.pending) host.pending = host.pending - bookUuid }
        if (seriesFetching == bookUuid) seriesFetching = null
        pumpSeriesEbooks()
    }

    /**
     * Follows [manager]'s states for the hidden fetch in flight: one that
     * fails takes its marker and its partial file with it, and waits on the
     * list to be tried again when the app is next in front.
     */
    private fun watchSeriesFetches(manager: DownloadManager) {
        if (watchedDownloads === manager) return
        watchedDownloads = manager
        scope.launch {
            manager.states.collect { states ->
                val current = seriesFetching ?: return@collect
                val state = states[DownloadManager.Job(current, BookContentService.Format.EBOOK)]
                if (state is DownloadManager.State.Failed) seriesFetchFailed(current, state.reason)
            }
        }
    }

    private fun seriesFetchFailed(bookUuid: String, reason: String) {
        if (seriesFetching == bookUuid) seriesFetching = null
        val job = DownloadManager.Job(bookUuid, BookContentService.Format.EBOOK)
        // The partial goes, and the state with it: no row anywhere shows it.
        downloads?.cancel(job)
        downloads?.clear(job)
        BookContentService.unmarkSeriesHidden(bookUuid)
        seriesHiddenUuids = seriesHiddenUuids - bookUuid
        // Counted across launches: after the last attempt the book leaves
        // the list, and the Ask sheet's card offers it again, as it does any
        // book not on its way.
        val failures = (seriesFetchFailures[bookUuid] ?: 0) + 1
        if (failures >= SERIES_FETCH_ATTEMPTS) {
            seriesFailedSinceFront -= bookUuid
            ask?.seriesEbooks?.let { host -> if (bookUuid in host.pending) host.pending = host.pending - bookUuid }
            seriesFetchFailures = seriesFetchFailures - bookUuid
            IssaLog.info("series ebook fetch failed again; off the list", mapOf("reason" to reason, "failures" to failures.toString()))
        } else {
            seriesFailedSinceFront += bookUuid
            seriesFetchFailures = seriesFetchFailures + (bookUuid to failures)
            IssaLog.info("series ebook fetch failed; tried again in front", mapOf("reason" to reason, "failures" to failures.toString()))
        }
        pumpSeriesEbooks()
    }

    /**
     * The transfers the last run left are known: a fetch it started and
     * WorkManager carried on is this run's to follow, and a marker with no
     * file and no fetch is swept.
     */
    internal fun seriesFetchesReattached() {
        seriesReattached = true
        val markers = runCatching { BookContentService.seriesHiddenUuids() }.getOrDefault(emptySet())
        for (bookUuid in markers) {
            if (BookContentService.Format.EBOOK in BookContentService.downloadedFormats(bookUuid)) continue
            if (downloads?.state(DownloadManager.Job(bookUuid, BookContentService.Format.EBOOK))?.isActive == true) {
                if (seriesFetching == null) seriesFetching = bookUuid
                continue
            }
            BookContentService.unmarkSeriesHidden(bookUuid)
        }
        refreshDownloadedSet()
        pumpSeriesEbooks()
    }

    /**
     * Sweeps the markers a refresh of the disk found with no file and no
     * fetch: a fetch that ended without a word, or a copy whose file went.
     *
     * @return the markers left.
     */
    private fun sweepSeriesMarkers(hidden: Set<String>, editions: Map<String, Set<BookContentService.Format>>): Set<String> {
        if (!seriesReattached || hidden.isEmpty()) return hidden
        val swept = hidden.filter { bookUuid ->
            BookContentService.Format.EBOOK !in editions[bookUuid].orEmpty() && bookUuid != seriesFetching &&
                downloads?.state(DownloadManager.Job(bookUuid, BookContentService.Format.EBOOK))?.isActive != true
        }
        for (bookUuid in swept) BookContentService.unmarkSeriesHidden(bookUuid)
        return hidden - swept.toSet()
    }

    /**
     * Starts the next hidden fetch on the list, if one may start: none is in
     * flight, the gate is open, the network allows it, there is room, and
     * the book is in the catalogue. One at a time, in the list's order.
     */
    internal fun pumpSeriesEbooks() {
        val host = ask?.seriesEbooks ?: return
        val downloads = downloads ?: return
        if (!seriesReattached) return
        seriesFetching?.let { current ->
            if (downloads.state(DownloadManager.Job(current, BookContentService.Format.EBOOK))?.isActive == true) return
            seriesFetching = null
        }
        if (!seriesGate(host).isOpen) return
        val remaining = host.pending.toMutableList()
        try {
            for (bookUuid in host.pending) {
                if (bookUuid in seriesFailedSinceFront) continue
                val book = bookByUuid[bookUuid] ?: continue
                val bytes = SeriesEbookPlan.fetchableBytes(book)
                // Already here, or a download the reader asked for and has
                // still to finish: nothing to fetch unseen.
                if (bytes == null || isTheReadersDownload(bookUuid) || textOnDevice(book) != null || bookUuid in host.removedByHand) {
                    remaining.remove(bookUuid)
                    continue
                }
                // Held: with Wi-Fi only on, every hidden fetch waits for Wi-Fi.
                if (SeriesEbookPlan.holds(downloads.wifiOnly, isOnMeteredNetwork)) return
                // The disk itself, the moment before the mark, not what the
                // reader is shown: an ebook whose removal can still be taken
                // back is theirs, and marked it would come back hidden on Undo.
                if (BookContentService.Format.EBOOK in BookContentService.downloadedFormats(bookUuid)) {
                    remaining.remove(bookUuid)
                    continue
                }
                if (!DownloadManager.hasRoom(bytes)) {
                    IssaLog.info("series ebook skipped: not enough room", mapOf("bytes" to bytes.toString()))
                    remaining.remove(bookUuid)
                    continue
                }
                // The marker first, so the copy is hidden however it lands.
                if (!BookContentService.markSeriesHidden(bookUuid)) {
                    IssaLog.warning("series ebook skipped: marker not written", emptyMap())
                    remaining.remove(bookUuid)
                    continue
                }
                seriesHiddenUuids = seriesHiddenUuids + bookUuid
                seriesFetching = bookUuid
                // Undispatched, so the job is queued before anything else on
                // this thread can find a marker with neither file nor fetch.
                scope.launch(start = CoroutineStart.UNDISPATCHED) {
                    downloads.start(DownloadManager.Job(bookUuid, BookContentService.Format.EBOOK), bytes, quiet = true)
                }
                return
            }
        } finally {
            if (remaining != host.pending) host.pending = remaining
        }
    }

    /**
     * A hidden fetch still to finish, as Downloads & storage lists it under
     * "For Ask across a series": its book, and the transfer's state while it
     * is on its way (null while it waits its turn, or for Wi-Fi).
     */
    data class SeriesFetch(val book: Book, val state: DownloadManager.State?)

    /**
     * The hidden fetches still to finish, in the order they are made: the one
     * on its way first, then the list. Shown on Downloads & storage only,
     * where each can be removed ([removeSeriesFetch]); a copy that has landed
     * is a row of the inventory's instead.
     */
    val seriesFetches: List<SeriesFetch>
        get() {
            val host = ask?.seriesEbooks ?: return emptyList()
            val order = (listOfNotNull(seriesFetching) + host.pending).distinct()
            return order.mapNotNull { bookUuid ->
                val book = bookByUuid[bookUuid] ?: return@mapNotNull null
                if (BookContentService.Format.EBOOK in BookContentService.downloadedFormats(bookUuid)) return@mapNotNull null
                val state = downloads?.state(DownloadManager.Job(bookUuid, BookContentService.Format.EBOOK))?.takeIf { bookUuid == seriesFetching }
                SeriesFetch(book, state)
            }
        }

    /** Whether the hidden fetches are held for Wi-Fi now: "Download over Wi-Fi only" on, on a metered connection. */
    val seriesFetchesHeld: Boolean get() = SeriesEbookPlan.holds(downloads?.wifiOnly == true, isOnMeteredNetwork)

    /**
     * Removes a hidden fetch still to finish, by hand: it leaves the list, a
     * transfer on its way stops and its marker goes, and the book is
     * remembered, so it is not fetched unseen again.
     */
    fun removeSeriesFetch(bookUuid: String) {
        val host = ask?.seriesEbooks
        if (host != null) {
            if (bookUuid !in host.removedByHand) host.removedByHand = host.removedByHand + bookUuid
            if (bookUuid in host.pending) host.pending = host.pending - bookUuid
        }
        seriesFailedSinceFront -= bookUuid
        if (seriesFetching == bookUuid) {
            seriesFetching = null
            removeDownload(bookUuid, BookContentService.Format.EBOOK)
        }
        pumpSeriesEbooks()
    }

    /**
     * Removes a hidden copy by hand, from Downloads & storage, with the undo
     * window every removal has. The book is remembered, so it is not fetched
     * unseen again; Undo forgets that too.
     */
    fun removeSeriesCopy(bookUuid: String, title: String, undoWindowMillis: Long = REMOVAL_UNDO_WINDOW_MILLIS) {
        commitPendingRemoval()
        ask?.seriesEbooks?.let { host -> if (bookUuid !in host.removedByHand) host.removedByHand = host.removedByHand + bookUuid }
        removeDownload(bookUuid, BookContentService.Format.EBOOK, title, undoWindowMillis, seriesCopy = true)
    }

    /**
     * Removes the hidden copies, and the fetches still to make, that no
     * downloaded book the reader can see still needs. Skipped while the
     * catalogue cannot say what a book's series is, and owed until it can.
     */
    private fun removeUnneededSeriesCopies() {
        if (!knowsWholeLibrary) {
            seriesCleanUpOwed = seriesHiddenUuids.isNotEmpty() || ask?.seriesEbooks?.pending?.isNotEmpty() == true
            return
        }
        seriesCleanUpOwed = false
        // The books the reader can see as the disk has them, one whose
        // removal is still in its undo window included: Undo must find the
        // copies its book needs, and that removal's own commit runs this again.
        val visible = downloadedVisibleOnDisk
        val whole = seriesHiddenUuids.filter { BookContentService.Format.EBOOK in BookContentService.downloadedFormats(it) }.toSet()
        val unneeded = SeriesEbookPlan.unneeded(whole, books, visible)
        val host = ask?.seriesEbooks
        val waiting = host?.pending.orEmpty().toSet() + listOfNotNull(seriesFetching)
        val notWanted = SeriesEbookPlan.unneeded(waiting, books, visible)
        if (host != null && notWanted.isNotEmpty()) host.pending = host.pending - notWanted
        val current = seriesFetching
        if (current != null && current in notWanted) {
            seriesFetching = null
            removeDownload(current, BookContentService.Format.EBOOK)
        }
        for (bookUuid in unneeded) removeDownload(bookUuid, BookContentService.Format.EBOOK)
        if (unneeded.isNotEmpty() || notWanted.isNotEmpty()) {
            IssaLog.info("series ebooks no longer needed", mapOf("copies" to unneeded.size.toString(), "waiting" to notWanted.size.toString()))
        }
    }

    /** "Ask across a series" went off: every hidden copy goes, and every fetch still to make. */
    private fun removeEverySeriesCopy() {
        ask?.seriesEbooks?.pending = emptyList()
        seriesFetchFailures = emptyMap()
        seriesFailedSinceFront.clear()
        val current = seriesFetching
        seriesFetching = null
        val hidden = runCatching { BookContentService.seriesHiddenUuids() }.getOrDefault(seriesHiddenUuids)
        for (bookUuid in hidden + listOfNotNull(current)) removeDownload(bookUuid, BookContentService.Format.EBOOK)
        if (hidden.isNotEmpty()) IssaLog.info("series ebooks removed with the switch", mapOf("count" to hidden.size.toString()))
    }

    // Deep links

    /**
     * A book something outside the app asked for, and what it asked for. A
     * widget tap, a shortcut and an `issareader://` link mean "carry on with
     * this book".
     */
    data class PendingBook(val uuid: String, val destination: Destination) {
        enum class Destination { READ, DETAILS }
    }

    var pendingBook: PendingBook? by mutableStateOf(null)
        private set

    /** Set when a read request resolves to a book that has text, and consumed by that book's screen. */
    private var readerRequest: String? = null

    fun requestBook(uuid: String, destination: PendingBook.Destination) {
        pendingBook = PendingBook(uuid, destination)
    }

    /**
     * What a tapped "Your answer is ready" opens: the Ask machinery's router,
     * handed over at launch, which asks for the book's reader and its sheet.
     * Swift's `AskNotificationDelegate`, reached through a link here because
     * an Android notification opens the activity rather than calling a
     * delegate.
     */
    var answerLinks: ((String) -> Unit)? = null

    /**
     * Accepts `issareader://book/{uuid}`, `issareader://ask/{uuid}` (an Ask
     * notification: the book, with its answer's sheet) and
     * `issareader://continue` — the latter is Android's "Continue reading":
     * the book the widget shows.
     *
     * `issareader://openai-auth/done` is where the browser is sent when a
     * ChatGPT sign-in is over. Arriving is all it is for: the link brought the
     * app forward, and the sign-in's answer came by its own way
     * (`OpenAiBrowserAuth`), so nothing in the link is read.
     */
    fun open(url: URI): Boolean {
        if (url.scheme != "issareader") return false
        val components = (url.path ?: "").split('/').filter { it.isNotEmpty() }
        return when (url.host) {
            "book" -> {
                val uuid = components.firstOrNull() ?: return false
                requestBook(uuid, PendingBook.Destination.READ)
                true
            }
            "ask" -> {
                val uuid = components.firstOrNull() ?: return false
                // With nothing to route it, the book at least opens.
                answerLinks?.invoke(uuid) ?: requestBook(uuid, PendingBook.Destination.READ)
                true
            }
            "openai-auth" -> true
            "continue" -> {
                val notice = intentInbox.continueReading()
                if (notice != null) {
                    loadError = loadError ?: notice
                    false
                } else {
                    intentInbox.deliver(this)
                    true
                }
            }
            else -> false
        }
    }

    /**
     * The book a pending link refers to, once the library can answer. Asking
     * to read a book with no text falls back to its page.
     */
    fun consumePendingBook(): Pair<Book, PendingBook.Destination>? {
        val pending = pendingBook ?: return null
        val book = books.firstOrNull { it.uuid == pending.uuid } ?: return null
        pendingBook = null
        val destination = if (pending.destination == PendingBook.Destination.READ && book.isReadable) {
            PendingBook.Destination.READ
        } else {
            PendingBook.Destination.DETAILS
        }
        if (destination == PendingBook.Destination.READ) readerRequest = book.uuid
        return book to destination
    }

    /** Drops a pending request without acting on it: for a link to the book whose reader is already on screen. */
    fun discardPendingBook() {
        pendingBook = null
    }

    /** Arms the one-shot reader request for a book whose page is about to be pushed, as a deep link does. */
    fun requestReader(book: Book): Boolean {
        if (!book.isReadable) return false
        readerRequest = book.uuid
        return true
    }

    /** Whether this book's screen should open the reader as it appears. One-shot. */
    fun consumeReaderRequest(book: Book): Boolean {
        if (readerRequest != book.uuid) return false
        readerRequest = null
        return true
    }

    // Annotations

    /** Saves a mark. Local only: the server has no annotations endpoint in any version. */
    fun save(annotation: Annotation) {
        val store = store
        scope.launch { runCatching { store?.save(annotation) } }
    }

    fun delete(annotation: Annotation) {
        val store = store
        scope.launch { runCatching { store?.deleteAnnotation(annotation.id) } }
    }

    suspend fun annotations(bookUuid: String): List<Annotation> = runCatchingCancellable { store?.annotations(bookUuid) } ?: emptyList()

    suspend fun allAnnotations(): List<Annotation> = runCatchingCancellable { store?.allAnnotations() } ?: emptyList()

    /**
     * The audiobook currently playing, if any. Held here rather than in a
     * screen, because playback has to outlive the screen that started it.
     */
    var listening: AudiobookCoordinator? by mutableStateOf(null)
        private set
    var listeningBook: Book? by mutableStateOf(null)
        private set

    /**
     * Which downloaded edition the engine in the slot is reading, or null when
     * it reads nothing on this device: the only thing that lets a removal stop
     * the engine reading what went.
     */
    internal var listeningFormat: BookContentService.Format? = null
        private set
    var listeningError: String? by mutableStateOf(null)
        private set

    /** Which surface is driving playback right now. */
    private var controlSurfaceState by mutableStateOf(ControlSurface.PHONE)
    val controlSurface: ControlSurface get() = controlSurfaceState

    /**
     * Pushed in by the Android Auto bridge as the car comes and goes. The car
     * going away is itself a reason to reconsider the hand-off.
     */
    fun setControlSurface(surface: ControlSurface) {
        if (controlSurface == surface) return
        controlSurfaceState = surface
        if (surface == ControlSurface.PHONE) considerListeningHandoff(ListeningHandoff.Trigger.CAR_DISCONNECTED)
    }

    /** Re-entrancy guard: the triggers overlap. */
    private var isHandingOff = false

    /**
     * The book a hand-off is in the middle of moving, held across the one
     * suspension that makes this hard: a removal clears it, and the
     * hand-off's own transfer does not.
     */
    private var handingOffBook: String? = null

    /** Whether this book is in the middle of changing engines: the reader's play button waits. */
    fun isHandingOffToReader(bookUuid: String): Boolean = handingOffBook == bookUuid

    /**
     * Cheap enough to call from anywhere a trigger fires.
     *
     * @param duringStart whether the caller is the start itself, at the point
     *   where it has finished.
     */
    private fun considerListeningHandoff(trigger: ListeningHandoff.Trigger, duringStart: Boolean = false) {
        if (listening == null || isHandingOff || (!duringStart && isStartingListening)) return
        scope.launch { handOffListeningToReader(trigger) }
    }

    /**
     * Moves a book playing through the audiobook engine onto the reader that
     * is looking at it: the end of a drive.
     *
     * @return what was decided, so a test can name it.
     */
    internal suspend fun handOffListeningToReader(trigger: ListeningHandoff.Trigger): ListeningHandoff.Decision {
        if (isHandingOff) return ListeningHandoff.Decision.Skipped(ListeningHandoff.Skip.ALREADY_HANDING_OFF)
        isHandingOff = true
        try {
            val coordinator = listening
            val model = visibleReaderUuid?.let { readers[it] }
            // The audio clock's own guard, asked rather than re-derived.
            val held = listeningBook?.let { positionGuards[positionGuardKey(it.uuid, true)]?.awaitingChoice } ?: false
            val decision = ListeningHandoff.decide(
                listeningBookUuid = listeningBook?.uuid,
                visibleBookUuid = visibleReaderUuid,
                surface = controlSurface,
                isForeground = isForeground,
                resumeWasUnresolved = held,
                anchor = coordinator?.currentAnchor,
                isPlaying = coordinator?.player?.isPlaying ?: false,
                epubPackage = model?.epubPackage,
                timeline = model?.timeline,
                hasReadalong = model?.readalong != null,
            )
            if (decision !is ListeningHandoff.Decision.HandOff) {
                val skip = (decision as? ListeningHandoff.Decision.Skipped)?.skip
                if (skip != null && skip != ListeningHandoff.Skip.NOT_LISTENING) {
                    IssaLog.info(
                        "listening hand-off skipped",
                        mapOf("book" to (listeningBook?.title ?: "none"), "trigger" to trigger.rawValue, "reason" to skip.rawValue),
                    )
                }
                return decision
            }
            val target = decision.target
            val book = listeningBook
            if (coordinator == null || model == null || book == null) return decision

            // Before anything moves: two engines must not write positions for
            // one novel.
            listeningProgressTask?.cancel()
            listeningProgressTask = null
            coordinator.player.pause()

            // The claim, before the one suspension in this method.
            handingOffBook = book.uuid
            val token = coordinator.player.startToken()
            val took = model.resumeNarration(target.entry, target.wasPlaying)
            if (!took) {
                // Only to an engine that still owns the book.
                if (listening !== coordinator || handingOffBook != book.uuid) {
                    slotChangedHands(book, coordinator, "handOffFailed")
                    return ListeningHandoff.Decision.Skipped(ListeningHandoff.Skip.SLOT_CHANGED_HANDS)
                }
                // The sentence's audio is not on disk: give the book back to the
                // car engine rather than leave the listener in silence.
                IssaLog.warning(
                    "listening hand-off failed",
                    mapOf(
                        "book" to book.title, "trigger" to trigger.rawValue, "reason" to "audioFileMissing",
                        "fragment" to target.entry.fragmentId, "audioHref" to target.entry.audioHref,
                    ),
                )
                // A start's tail: unless a pause or an interruption landed during the attempt.
                if (target.wasPlaying) coordinator.player.playUnlessOvertaken(token)
                // The writer, whatever the car was doing.
                watchListeningProgress(book, coordinator)
                return ListeningHandoff.Decision.Skipped(ListeningHandoff.Skip.AUDIO_FILE_MISSING)
            }

            // On the playing path the slot legitimately empties as part of this
            // method's own transfer; on the paused path an empty slot is
            // somebody else's work.
            val slotIsOurs = if (target.wasPlaying) listening == null || listening === coordinator else listening === coordinator
            if (!slotIsOurs || handingOffBook != book.uuid) {
                model.readalong?.player?.pause()
                if (narratingBookUuid == book.uuid) stopNarration()
                slotChangedHands(book, coordinator, "handedOff")
                return ListeningHandoff.Decision.Skipped(ListeningHandoff.Skip.SLOT_CHANGED_HANDS)
            }

            // The transfer `narrationDidStart` makes, explicitly, on both paths.
            narrationDidStart(book.uuid)
            if (listening === coordinator) stopListening(nowPlayingController)

            IssaLog.info(
                "listening handed off to reader",
                mapOf(
                    "book" to book.title, "trigger" to trigger.rawValue, "fragment" to target.entry.fragmentId,
                    "chapter" to target.spineIndex.toString(), "atOffset" to format1(target.anchor.offset),
                    "wasPlaying" to target.wasPlaying.toString(),
                ),
            )
            updateScreenAwake()
            return decision
        } finally {
            isHandingOff = false
            handingOffBook = null
        }
    }

    /** Puts a coordinator in the listening slot and nothing else. A test seam. */
    internal fun installListening(
        coordinator: AudiobookCoordinator,
        book: Book,
        format: BookContentService.Format? = BookContentService.Format.READALOUD,
        timeline: SmilTimeline? = null,
    ) {
        listeningTimeline = timeline
        listening = coordinator
        listeningBook = book
        listeningFormat = format
    }

    /**
     * Every open book's reader model, one per book, keyed by uuid. Held here
     * because the reader outlives its screen: audio carrying on after the
     * screen is gone is the point.
     */
    private var readers: Map<String, ReaderModel> by mutableStateOf(emptyMap())

    private var visibleReaderUuidState by mutableStateOf<String?>(null)

    /**
     * How many sheets have something in them that is not saved yet. The page under
     * one stays where it is while it does: a page that goes takes its sheet with
     * it, and the words in it.
     */
    var sheetsHeld by mutableIntStateOf(0)

    /**
     * The book whose reader is on screen right now, or null. A book on screen
     * is what holds the display awake, so every write recomputes.
     */
    val visibleReaderUuid: String? get() = visibleReaderUuidState

    /** The reader on screen right now, or null. */
    val visibleReader: ReaderModel? get() = visibleReaderUuid?.let { readers[it] }

    /**
     * Play or pause *this book*, from its reader: the reader's narration, or
     * the audiobook engine — which Android Auto drives — when it has the book.
     * Not while a hand-off is taking the book from the audiobook to the page:
     * that coordinator is about to be discarded.
     */
    suspend fun togglePlaybackForThisBook(model: ReaderModel) {
        if (isHandingOffToReader(model.book.uuid)) return
        val playing = listening
        if (playing != null && listeningBook?.uuid == model.book.uuid) {
            if (playing.player.isPlaying) playing.player.pause() else playing.resume()
            return
        }
        model.togglePlayback()
    }

    private fun setVisibleReaderUuid(value: String?) {
        if (visibleReaderUuidState == value) return
        visibleReaderUuidState = value
        updateScreenAwake()
    }

    /**
     * An appearing reader claims the slot; a disappearing one releases it only
     * if it still holds it.
     */
    fun setReaderVisible(uuid: String, visible: Boolean) {
        if (visible) {
            setVisibleReaderUuid(uuid)
            // The screen is back; the model no longer leaves with narration.
            closedWhileNarrating.remove(uuid)
            // A book opened after the sleep timer ran out is the reader awake again.
            sleepTimerRanOut = false
        } else if (visibleReaderUuid == uuid) {
            setVisibleReaderUuid(null)
        }
        updateScreenAwake()
        // A reader arriving on the book the car is playing is the commonest way a drive ends.
        if (visible) considerListeningHandoff(ListeningHandoff.Trigger.READER_VISIBLE)
        // After the hand-off, which owns the place of a book the audiobook has.
        // A model kept while it narrated comes back with the place it had, and
        // the book may have been read on since on another device.
        if (visible) readers[uuid]?.let(::considerLatestPlace)
    }

    /**
     * How long a reader's check waits for the server's newest place before it
     * carries on with its own. A test seam.
     */
    internal var latestPlaceWait: Duration = 3.seconds

    /** How a reader is asked to check for a newer place: its own check. A test seam, so the triggers can be tested apart from it. */
    internal var latestPlaceCheck: (ReaderModel) -> Unit = { it.checkLatestPlace() }

    /**
     * Asks an open reader whether another device has saved a newer place,
     * when there is a server to ask and the place is the reader's to decide.
     * Not offline, not for a book outside the catalogue (a book from the
     * reader's own files among them), not for a reader an account has left,
     * not while it is still opening, which resolves the place itself, and not
     * while the audiobook engine has the book or is handing it to the reader:
     * the hand-off owns the place then. The reader declines for its own
     * reasons too: narration playing, a check or a question already up, or a
     * check too recent.
     */
    private fun considerLatestPlace(model: ReaderModel) {
        val uuid = model.book.uuid
        // Not while nobody knows whose sign-in this is: a token adopted after a
        // failed identity call can be another account's, and its answer would
        // be offered as this reader's place.
        val session = session ?: return
        if (model.isLocal || !identityIsKnown(session) || catalogueBook(uuid) == null) return
        if (!reachability.isOnline.value || hasLeft(model)) return
        if (listeningBook?.uuid == uuid || startingListeningBook == uuid || isHandingOffToReader(uuid)) return
        if (model.phase != ReaderModel.Phase.Ready) return
        latestPlaceCheck(model)
    }

    /** The catalogue's own copy of a book, the one a refresh brings up to date. */
    private fun catalogueBook(uuid: String): Book? = books.firstOrNull { it.uuid == uuid }

    /**
     * Whether the app is frontmost, pushed in by the process lifecycle. Starts
     * true because the model is built while the app is coming up.
     */
    private var isForeground = true

    /** The single holder of the display decision. */
    val screenAwake: ScreenAwakeAssertion = ScreenAwakeAssertion()

    /** Whether the display is being held awake for an open book right now. */
    val keepsScreenAwake: Boolean get() = screenAwake.isHeld

    /** Whether the sleep timer has run out since the reader last opened a book, pressed play or picked the phone up. */
    private var sleepTimerRanOut = false

    /** Told by [NowPlayingController] when its sleep timer runs out. */
    internal fun sleepTimerDidExpire() {
        sleepTimerRanOut = true
        updateScreenAwake()
    }

    /** Told when the app goes to and comes back from the background. */
    fun setForeground(foreground: Boolean) {
        if (isForeground == foreground) return
        isForeground = foreground
        if (foreground) sleepTimerRanOut = false
        updateScreenAwake()
        if (foreground) {
            // First, so a book the car's audiobook has is the hand-off's, and
            // the reader's check below passes it by.
            considerListeningHandoff(ListeningHandoff.Trigger.FOREGROUND)
            retryIdentityIfFailed()
            // Every reader on screen, whose book may have been read on
            // elsewhere while the app was away.
            for (model in readers.values.toList()) if (model.isOnScreen) considerLatestPlace(model)
            // A hidden fetch that failed is tried again now, and not before.
            seriesFailedSinceFront.clear()
            pumpSeriesEbooks()
        }
    }

    /** Recomputes whether the display should be held awake, and holds or releases it. */
    private fun updateScreenAwake() {
        val narrated = if (listening == null) narratingBookUuid else null
        screenAwake.apply(
            ScreenAwake.shouldKeepAwake(
                policy = ScreenAwake.platformPolicy,
                isPlaying = playback?.player?.isPlaying ?: false,
                isReaderVisible = visibleReaderUuid != null,
                followsText = narrated != null && narrated == visibleReaderUuid,
                isForeground = isForeground,
                sleepTimerRanOut = sleepTimerRanOut,
            ),
        )
    }

    /**
     * Which open book, if any, owns the active narration and Now Playing:
     * distinct from a model merely existing in [readers].
     */
    private var narratingBookUuid: String? by mutableStateOf(null)

    /** Books whose reader screen closed while they were still narrating, let go of when their narration ends. */
    private val closedWhileNarrating = mutableSetOf<String>()

    /** The model backing whichever book is currently narrating: what Android Auto's chapter list reads. */
    val reader: ReaderModel? get() = narratingBookUuid?.let { readers[it] }

    /**
     * The model of a book whose reader is open — or still narrating — by its
     * uuid, for a screen that holds only the uuid: the Ask sheet.
     */
    fun openReader(bookUuid: String): ReaderModel? = readers[bookUuid]

    /** The Now Playing surface, handed over at launch. Its sleep timer running out lets an open book's screen lock. */
    var nowPlayingController: NowPlayingController? = null
        set(value) {
            field = value
            value?.onSleepTimerExpired = { sleepTimerDidExpire() }
        }

    /**
     * The question machinery, handed over at launch: deleting a download
     * takes that book's index with it, and the series switch going off takes
     * every hidden copy with it (1.12.1).
     */
    var ask: BookIndexes? = null
        set(value) {
            field = value
            value?.seriesEbooks?.onSeriesTurnedOff = { removeEverySeriesCopy() }
        }

    /** The books the reader added from their own files, by uuid. Handed over at launch. */
    var localBookUuids: () -> Set<String> = { emptySet() }

    /** Returns once the local library has read its store. An account's exit waits for it. */
    var localBooksLoaded: suspend () -> Unit = {}

    /** The folder "Sign out and delete downloads" deletes from. A test seam. */
    internal var storageRoot: File = StorageRoot.url

    /** The widget's one writer. The app hands its own over at launch. */
    var currentBookPublisher: CurrentBookPublisher = CurrentBookPublisher(scope)

    /** Where "continue reading" leaves its book. */
    var intentInbox: AppIntentInbox = AppIntentInbox.shared

    /** The launcher's shortcuts, cleared on an account's exit. */
    var shortcuts: LibraryShortcuts? = null

    /** The cover cache, cleared on an account's exit. */
    var coverCache: () -> CoverCache = { CoverCache.shared }

    /** What a reader needs that is not about the book: fonts, its engine, its thread. Handed over at launch. */
    var readerServices: ReaderServices? = null

    /** Whatever is playing, of either kind. Null when nothing is. */
    val playback: PlaybackDriving?
        get() = listening ?: reader?.readalong

    /** The chapter playing now, named the way the book names it. */
    val playbackChapterTitle: String?
        get() {
            reader?.placeTitle?.let { if (ChapterNaming.isDisplayable(it)) return it }
            return playback?.displayChapterTitle
        }

    val playbackBook: Book?
        get() = if (listening != null) listeningBook else reader?.book

    /**
     * The model for an open book, created once per book and kept. This is
     * where its hooks are installed — permanently, and fenced to the account
     * it was opened under, so a reader an account has left writes and
     * publishes nothing.
     */
    fun reader(book: Book, session: Session): ReaderModel {
        readers[book.uuid]?.let { return it }
        val model = ReaderModel(book, session, requireReaderServices())
        model.downloadHost = this
        val bookUuid = book.uuid
        val generation = catalogueGeneration
        model.enqueuePosition = { locator, timestamp, origin ->
            if (catalogueGeneration != generation) false else writePosition(locator, timestamp, bookUuid, origin)
        }
        model.recordAudioAnchor = { anchor ->
            if (catalogueGeneration == generation) runCatchingCancellable { store?.setAudioAnchor(anchor, bookUuid) }
        }
        model.loadAudioAnchor = {
            if (catalogueGeneration != generation) null else runCatchingCancellable { store?.audioAnchor(bookUuid) }
        }
        model.loadStoredAnnotations = { if (catalogueGeneration != generation) emptyList() else annotations(bookUuid) }
        model.onSaveAnnotation = { if (catalogueGeneration == generation) save(it) }
        model.onDeleteAnnotation = { if (catalogueGeneration == generation) delete(it) }
        // Not awaited, since settling can send a place and the page is waiting
        // to open; but begun at once, so the book has the answer before the
        // reader can turn a page. Taken in after one, it would overrule a page
        // turned by someone who had already been shown it.
        model.onServerPlace = { theirs ->
            if (catalogueGeneration == generation) {
                history.serverPlaced(bookUuid, theirs)
                scope.launch(start = CoroutineStart.UNDISPATCHED) { settlePlace(bookUuid, theirs) }
            }
        }
        model.placeIsUnchecked = { catalogueGeneration == generation && placeIsUnchecked(bookUuid) }
        model.publishReading = { snapshot ->
            if (catalogueGeneration == generation) snapshot.publish(book, session, currentBookPublisher)
        }
        // The newest place the server holds, through the app's own copy of the
        // book: the refresh brings that copy and the position guards up to date
        // as it goes. A request that fails leaves the copy as it was, which is
        // not newer than anything the reader knows, so the reader carries on.
        // Nothing after the wait: the request is left to finish on its own.
        model.fetchLatestPosition = {
            if (catalogueGeneration != generation) {
                null
            } else {
                val answered = BoundedWait.run(latestPlaceWait, scope) { refresh(book) }
                if (!answered || catalogueGeneration != generation) null else catalogueBook(bookUuid)?.position
            }
        }
        model.accountGeneration = generation
        installSharedHooks(model, generation)
        readers = readers + (bookUuid to model)
        return model
    }

    /**
     * The model for a book the reader added from their own files: kept in the
     * same [readers], with its writes going to [persistence] — the device's
     * store — and never to the server's queue, store or catalogue.
     */
    fun reader(book: Book, persistence: ReaderPersistence): ReaderModel {
        readers[book.uuid]?.let { return it }
        val model = ReaderModel(book, ReaderModel.Source.Local(persistence.files(book.uuid)), requireReaderServices())
        val bookUuid = book.uuid
        model.enqueuePosition = { locator, timestamp, origin -> persistence.writePosition(locator, timestamp, origin, bookUuid) }
        model.recordAudioAnchor = { persistence.recordAudioAnchor(it, bookUuid) }
        model.loadAudioAnchor = { persistence.audioAnchor(bookUuid) }
        model.loadStoredPosition = { persistence.storedPosition(bookUuid) }
        model.loadStoredAnnotations = { persistence.annotations(bookUuid) }
        model.onSaveAnnotation = { persistence.save(it) }
        model.onDeleteAnnotation = { persistence.delete(it) }
        // No account's fence: the book is the device's.
        installSharedHooks(model, null)
        readers = readers + (bookUuid to model)
        persistence.didOpen(bookUuid)
        return model
    }

    private fun requireReaderServices(): ReaderServices =
        checkNotNull(readerServices) { "AppModel.readerServices was never handed over" }

    /** The models currently held, for the tests and the exit flush. */
    internal val openReaders: Map<String, ReaderModel> get() = readers

    /**
     * Lets go of a book from the reader's own files that is being removed:
     * narration stopped, extraction revoked, pending save dropped.
     */
    fun releaseLocalBook(bookUuid: String) {
        // Forgotten first: `stopNarration` saves a model whose screen closed,
        // and a book being removed must not save.
        closedWhileNarrating.remove(bookUuid)
        if (narratingBookUuid == bookUuid) stopNarration()
        val model = readers[bookUuid] ?: return
        readers = readers - bookUuid
        model.cancelNarrationExtraction()
        model.cancelPendingSave()
        model.readalong?.player?.pause()
        if (visibleReaderUuid == bookUuid) setVisibleReaderUuid(null)
    }

    /**
     * The hooks every open book gets whatever it came from: which reader is on
     * screen, and the narration it may start.
     *
     * @param generation the account fence a server book's reader was opened
     *   under, or null for a book from the reader's own files. A reader the
     *   account has left cannot narrate.
     */
    private fun installSharedHooks(model: ReaderModel, generation: Int?) {
        val bookUuid = model.book.uuid
        // Fenced to the account, as the saves are. A book of the reader's own
        // has no fence.
        model.history = history.ofReader(bookUuid) { generation == null || catalogueGeneration == generation }
        model.onVisibilityChanged = { visible -> setReaderVisible(bookUuid, visible) }
        // Every route into playback ends at the player's rate, so watching
        // that catches all of them.
        model.onNarrationReady = { coordinator ->
            coordinator.player.setRateObserver(coordinator) { rate ->
                if (rate > 0 && generation != null && catalogueGeneration != generation) {
                    // From inside `play()`'s own notification.
                    coordinator.player.pause()
                    return@setRateObserver
                }
                if (rate > 0) {
                    // The voice playing here is the live place: a question about
                    // another device's goes, and the saves it held are let go,
                    // or an hour of listening would wait behind an unanswered alert.
                    model.voiceStarted()
                    // Play pressed after the sleep timer ran out: the reader is back.
                    sleepTimerRanOut = false
                    narrationDidStart(bookUuid)
                }
                // Zero is the release signal, and the only one that reaches
                // every way a read-along stops.
                updateScreenAwake()
                if (rate <= 0) model.voiceStopped()
            }
            // On a cold open the extraction finishes long after the screen
            // appeared.
            considerListeningHandoff(ListeningHandoff.Trigger.READER_READY)
        }
    }

    /** Whether [model] is a reader an account has left: what a reader's screen closes on. */
    fun hasLeft(model: ReaderModel): Boolean {
        val opened = model.accountGeneration ?: return false
        return opened != catalogueGeneration
    }

    /**
     * Lets one book's reader go once its own screen has left it and it is not
     * the one narrating. Identity is checked, so a later model for the same
     * book is not evicted.
     */
    fun readerDidClose(model: ReaderModel) {
        if (readers[model.book.uuid] !== model) return
        if (narratingBookUuid == model.book.uuid) {
            closedWhileNarrating.add(model.book.uuid)
            return
        }
        readers = readers - model.book.uuid
        model.release()
    }

    /**
     * Writes out every open book's position, then sends whatever is queued:
     * for the app going to the background, where the reader is not dismissed
     * and the debounce's tail would otherwise wait for a relaunch.
     */
    suspend fun flushOpenReaders() {
        // The log first, before anything here can wait on the network.
        logFlush()
        for (model in readers.values.toList()) model.saveProgress()
        // And the audiobook, which has no reader model.
        writeListeningPositionNow()
        drainPendingWrites(waitingForInFlight = true)
        logFlush()
    }

    /** How [flushOpenReaders] flushes the log. A test seam. */
    internal var logFlush: suspend () -> Unit = { withContext(Dispatchers.IO) { IssaLog.flush() } }

    /**
     * Releases every open reader of the account being left, and stops
     * narration if one of them is narrating. Not a book from the reader's own
     * files.
     */
    private fun releaseServerReaders() {
        val departing = readers.filterValues { !it.isLocal }.keys
        // Dropped before narration stops: no last save for the account being left.
        closedWhileNarrating.removeAll(departing)
        narratingBookUuid?.let { if (it in departing) stopNarration() }
        for (uuid in departing) {
            val model = readers[uuid] ?: continue
            readers = readers - uuid
            model.cancelPendingSave()
            // Its saves stay held: the screen closes on the exit anyway.
            model.withdrawLatestPlaceCheck(releasingHold = false)
            model.readalong?.player?.pause()
        }
    }

    /** Silences narration and gives up the lock screen, if it held it. */
    fun stopNarration() {
        val uuid = narratingBookUuid ?: return
        narratingBookUuid = null
        readers[uuid]?.readalong?.player?.pause()
        nowPlayingController?.attach(null, null)
        releaseIfScreenClosed(uuid)
        updateScreenAwake()
    }

    /** Lets go of a model whose screen already closed, now that its narration has ended, with one last save. */
    private fun releaseIfScreenClosed(uuid: String) {
        if (!closedWhileNarrating.remove(uuid)) return
        val model = readers[uuid] ?: return
        readers = readers - uuid
        scope.launch {
            model.saveProgress()
            model.release()
        }
    }

    /**
     * Called when one open book's narration actually begins: playback is
     * exclusive, enforced at the moment a different book starts.
     */
    private fun narrationDidStart(bookUuid: String) {
        // Fires on every play, and most change nothing.
        if (narratingBookUuid == bookUuid) return
        val model = readers[bookUuid] ?: return
        val coordinator = model.readalong ?: return
        narratingBookUuid?.let { previous ->
            if (previous != bookUuid) {
                readers[previous]?.readalong?.player?.pause()
                releaseIfScreenClosed(previous)
            }
        }
        if (listening != null) stopListening(null)
        narratingBookUuid = bookUuid
        // A local book's art is the cover cut at import, read off the disk.
        val source = model.source
        val artworkFile = if (source is ReaderModel.Source.Local && model.book.localCopy?.hasCover == true) source.files.cover else null
        nowPlayingController?.attach(
            coordinator = coordinator,
            book = model.book,
            session = model.readerSession,
            artworkFile = artworkFile,
            chapterTitle = { model.placeTitle },
        )
        updateScreenAwake()
    }

    /** Re-entrancy guard for [startListening]: a double tap ran it twice — two engines, two voices. */
    private var isStartingListening = false

    /** The coroutine of the start in flight, so a start for another book can supersede it. */
    private var startingListeningJob: Job? = null

    /**
     * The book a start has claimed but not yet attached, and which download it
     * expects to be reading by the time it does: what a removal has to see.
     */
    private var startingListening: Pair<String, BookContentService.Format?>? = null

    /** The chunk extraction a start is waiting on, the only handle there is on it. */
    private var listeningExtraction: Job? = null

    /** Which book a start has claimed. A test seam. */
    internal val startingListeningBook: String? get() = startingListening?.first

    /** Stages a claim without the start behind it. A test seam. */
    internal fun claimListeningStart(book: Book, format: BookContentService.Format?) {
        startingListening = book.uuid to format
    }

    /** Whether the start that claimed this book still holds it, under the account it began for. */
    private fun startStillClaimed(book: Book, generation: Int): Boolean {
        if (startingListening?.first != book.uuid || catalogueGeneration != generation) {
            IssaLog.info("listening start stood down", mapOf("book" to book.title))
            return false
        }
        return true
    }

    /**
     * How long a listening start waits for the server to say where the book
     * was left before it starts from the place this device holds. One
     * second: a start is something the listener is waiting on. A test seam.
     */
    internal var listeningPlaceWait: Duration = 1.seconds

    /**
     * How long the engine in the slot has to have been paused before pressing
     * Listen on its book again asks the server where the book was left: long
     * enough to have been read on somewhere else. A test seam.
     */
    internal var listeningPauseWorthChecking: Duration = 5.minutes

    /**
     * When the engine in the slot was paused, on [elapsedMillis]'s clock: null
     * while it plays, and the first pause's time while it stays paused.
     */
    private var listeningPausedAt: Long? = null

    /** Whether the engine in the slot has been paused for [listeningPauseWorthChecking] or more. */
    private fun hasRestedLongEnough(coordinator: AudiobookCoordinator): Boolean {
        if (coordinator.player.isPlaying) return false
        val since = listeningPausedAt ?: return false
        return elapsedMillis() - since >= listeningPauseWorthChecking.inWholeMilliseconds
    }

    /**
     * A listening start's question to the server, where the book was left,
     * asked while the start gets its audio ready and answered by [refresh]
     * into the app's own copy of the book.
     */
    private class ListeningPlaceQuestion {
        /** The bounded wait for the answer: true when it came in time. */
        lateinit var waiting: Deferred<Boolean>

        /** Whether the answer moved the app's copy of the place: a write this device never made. */
        var moved = false

        /** Whether the move has been acted on, so a second join does not act again. */
        var adopted = false
    }

    /**
     * Whether a start may ask the server where its book was left: signed in,
     * online, and a book of the catalogue's, the only kind a refresh can
     * bring up to date.
     */
    private fun mayAskListeningPlace(book: Book): Boolean =
        book.localCopy == null && session?.let { identityIsKnown(it) } == true && reachability.isOnline.value &&
            catalogueBook(book.uuid) != null

    /**
     * Asks the server where [book] was left, now, and waits for the answer for
     * at most [wait] once joined ([answeredListeningPlace]). The request is
     * never cancelled: an answer after the wait still brings the app's copy up
     * to date, harmlessly.
     */
    private fun askListeningPlace(book: Book, wait: Duration): ListeningPlaceQuestion {
        val question = ListeningPlaceQuestion()
        question.waiting = scope.async {
            BoundedWait.run(wait, scope) {
                val before = catalogueBook(book.uuid)?.position?.timestamp
                refresh(book)
                val after = catalogueBook(book.uuid)?.position?.timestamp
                if (after != null && after != before) question.moved = true
            }
        }
        return question
    }

    /**
     * The book as the server's answer left it, once [question] has had its
     * time: the app's copy, which a newer place has been adopted into, or
     * [book] itself when nothing was asked. Everything downstream — the
     * resume ladder, the position guard — then reads the newest place.
     *
     * A newer place adopted here also clears the other clock's high-water
     * mark, as a chosen write does in [admitPosition]: a text place read on
     * another device that is earlier than where this device last listened
     * would otherwise have every listening write refused until the listener
     * scrubbed. The same clock's mark was lowered by the refresh itself.
     */
    private suspend fun answeredListeningPlace(book: Book, question: ListeningPlaceQuestion?): Book {
        question ?: return book
        question.waiting.await()
        val fresh = catalogueBook(book.uuid) ?: return book
        if (question.moved && !question.adopted) {
            question.adopted = true
            fresh.position?.locator?.let { locator ->
                val other = positionGuardKey(fresh.uuid, !locator.isAudioScaled)
                positionGuards[other]?.let { positionGuards[other] = it.forgettingItsMark() }
            }
            IssaLog.info(
                "listening starts from a newer place the server holds",
                mapOf(
                    "book" to fresh.title,
                    "storedScale" to if (fresh.position?.locator?.isAudioScaled == true) "audio" else "text",
                    "storedProgress" to format4(fresh.progress ?: -1.0),
                ),
            )
        }
        return fresh
    }

    /**
     * Starts a plain audiobook: fetch the manifest, resume where the server says we were, and hand it to Now Playing.
     *
     * The server is asked where the book was left first (F007), for at most
     * [listeningPlaceWait], alongside the manifest fetch or the chunk
     * extraction, so another device's newer place is where it starts.
     *
     * @param waitForServer false for Play pressed on a headset or a car's
     *   Bluetooth with the app not running, whose start runs under the
     *   platform's deadline for a media service to come forward: the question
     *   is still asked, and its answer used only if it has already arrived.
     */
    suspend fun startListening(
        requested: Book,
        nowPlaying: NowPlayingController,
        settings: PlaybackSettings,
        waitForServer: Boolean = true,
    ) {
        // A repeat for the book being started is dropped, not queued. A start
        // for another book supersedes the one in flight: it is cancelled (its
        // cleanup runs before this goes on), or the second tap would do nothing
        // while the first book began to play seconds later.
        while (isStartingListening) {
            if (startingListening?.first == requested.uuid) return
            val inFlight = startingListeningJob ?: return
            inFlight.cancelAndJoin()
        }
        isStartingListening = true
        startingListeningJob = currentCoroutineContext()[Job]
        startingListening = requested.uuid to null
        // Rebound to the app's copy once the server has been asked where it was left.
        var book = requested
        var question: ListeningPlaceQuestion? = null
        try {
            val generation = catalogueGeneration
            // Each attempt speaks only for itself: the car reads this back.
            listeningError = null
            val session = session
            val url = ServerAddress.normalize(serverAddress)
            if (session == null || url == null) {
                listeningError = "Not signed in yet."
                return
            }
            // One player at a time.
            stopNarration()
            val current = listening
            if (listeningBook?.uuid == book.uuid && current != null) {
                // Paused long enough to have been read on elsewhere: asked
                // before resuming. A place that moved is started afresh below,
                // and the writer is stopped without writing the old one.
                if (waitForServer && hasRestedLongEnough(current) && mayAskListeningPlace(book)) {
                    val asked = askListeningPlace(book, listeningPlaceWait)
                    asked.waiting.await()
                    if (listening !== current || catalogueGeneration != generation) {
                        IssaLog.info("listening start stood down", mapOf("book" to book.title))
                        return
                    }
                    if (asked.moved) question = asked
                }
                if (question == null) {
                    // Through `resume`, which reopens a file that would not play.
                    current.resume()
                    // Nothing else republishes on a resume.
                    publishListeningSnapshot(book, current)
                    return
                }
                IssaLog.info("a newer place arrived during a long pause; starting again from it", mapOf("book" to book.title))
            }
            if (listening != null) stopListening(nowPlaying)
            listeningError = null
            // Alongside whatever the start waits on next. A start with no time
            // to spare asks all the same: an answer that is in by the join is used.
            if (question == null && mayAskListeningPlace(book)) {
                question = askListeningPlace(book, if (waitForServer) listeningPlaceWait else Duration.ZERO)
            }
            val content = BookContentService(session.client)
            // An aligned read-along already on the device plays from its own
            // narration chunks, through a manifest synthesised over them, so the
            // two engines share a track list by construction. Downloaded only.
            if (playsOwnChunks(book)) {
                startingListening = book.uuid to BookContentService.Format.READALOUD
                val built = synthesisedListening(book, content)
                if (built != null) {
                    // Where the server says the book was left, once its question
                    // has had its time: the extraction usually took longer.
                    book = answeredListeningPlace(book, question)
                    // The likeliest place for a removal to land, and the disk is
                    // asked again for the undo window's sake.
                    if (!startStillClaimed(book, generation) || !isDownloaded(book, BookContentService.Format.READALOUD)) return
                    val attached = attachListening(
                        built.manifest, AudiobookCoordinator.Source.Files(built.files), built.chapters, built.timeline,
                        ListeningResume.ManifestKind.SYNTHESISED, book, nowPlaying, settings,
                    )
                    // `wouldNotPlay` is the only outcome with anywhere left to go.
                    if (attached != ListeningAttachment.WOULD_NOT_PLAY) return
                    IssaLog.warning("chunk playback would not start; trying the server's manifest", mapOf("book" to book.title))
                    stopListening(nowPlaying)
                    listeningError = null
                }
            }
            // An account exit while the extraction ran: what comes next would be
            // a request for the departed account's book.
            if (catalogueGeneration != generation) {
                IssaLog.info("listening start stood down", mapOf("book" to book.title))
                return
            }
            val service = AudiobookService(session.client, url, session.tokenProvider)
            try {
                val kept = audiobookManifest(book, service, content)
                val manifest = kept.manifest
                if (!startStillClaimed(book, generation)) return
                if (manifest.playableTracks.isEmpty()) {
                    listeningError = "This audiobook has no playable tracks on the server."
                    return
                }
                // The download stands in for the manifest only when the manifest
                // has exactly one playable track; through the model, so an
                // audiobook inside its undo window is streamed instead.
                val playableAsOneFile = manifest.playableTracks.size == 1 && isDownloaded(book, BookContentService.Format.AUDIOBOOK)
                startingListening = book.uuid to if (playableAsOneFile) BookContentService.Format.AUDIOBOOK else null
                val source = if (playableAsOneFile) {
                    AudiobookCoordinator.Source.Local(content.localUrl(book, BookContentService.Format.AUDIOBOOK))
                } else {
                    // The token travels both as a bearer and as the cookie the
                    // server's audio routes accept: the player makes its own
                    // requests.
                    val base = service.trackBase(book.uuid).toString()
                    val token = session.tokenProvider.currentToken()
                    if (token != null) AudiobookCoordinator.Source.streaming(base, token) else AudiobookCoordinator.Source.Streaming(base, emptyMap())
                }
                // As above: the manifest fetch usually took longer than the question.
                book = answeredListeningPlace(book, question)
                if (!startStillClaimed(book, generation)) return
                val attached = attachListening(
                    manifest, source, emptyList(), null, ListeningResume.ManifestKind.ORIGINAL, book, nowPlaying, settings,
                    standIn = kept.standIn,
                )
                // A start that produced no audio must not leave the book in the
                // slot: this is the fall-back.
                if (attached == ListeningAttachment.WOULD_NOT_PLAY) stopListening(nowPlaying)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                IssaLog.failure("start listening", e, mapOf("book" to book.title))
                if (catalogueGeneration != generation) return
                listeningError = message(e)
            }
        } finally {
            // Only the waiting: the request itself finishes on its own.
            question?.waiting?.cancel()
            isStartingListening = false
            startingListeningJob = null
            startingListening = null
        }
    }

    /** Keeps a finished audiobook's manifest beside it, while the server is there to give it. Best effort. */
    private suspend fun keepAudiobookManifest(job: DownloadManager.Job) {
        if (job.format != BookContentService.Format.AUDIOBOOK) return
        val session = session ?: return
        val url = ServerAddress.normalize(serverAddress) ?: return
        val generation = catalogueGeneration
        val manifest = try {
            AudiobookService(session.client, url, session.tokenProvider).manifest(job.bookUuid)
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            return
        }
        if (catalogueGeneration != generation || this.session !== session) return
        // Every manifest, whatever its track count: a multi-track one is not a
        // way to play the download, but it says the stand-in has no track name
        // to write under. Off the main thread, since this is file I/O.
        withContext(Dispatchers.IO) { BookContentService.saveManifest(manifest, job.bookUuid) }
    }

    /** Which downloaded audiobooks were asked about, and under which account generation. */
    private val manifestBackfillAsked = mutableMapOf<String, Int>()

    /** Books whose last request never got an answer: they go to the end of the next pass, in the order they failed. */
    private val manifestBackfillTimedOut = LinkedHashSet<String>()

    /** Whether a backfill pass is running: a second refresh meanwhile has nothing to add. */
    private var manifestBackfillRunning = false

    /**
     * Keeps the server's manifest for every downloaded audiobook that has none,
     * the first time the server is reachable.
     *
     * A download from before the track list was kept got its copy only when
     * Listen was pressed with the server answering, so a book played offline
     * from the start never had the real track names. One pass at a time.
     *
     * A book the server answered for is marked asked for this account
     * generation when the answer is final: not found, forbidden, a body that
     * will not decode, or a status that is not worth retrying. A status that is
     * (5xx, 429, 408, 425) leaves it unmarked for the next pass. Only a request
     * that never got an answer, or a session the server no longer accepts, ends
     * the pass, since the rest would wait out the same thing; the book that
     * timed out goes to the end of the next pass, so one that always does cannot
     * stand in front of the others.
     */
    internal suspend fun backfillAudiobookManifests(session: Session, generation: Int) {
        if (manifestBackfillRunning) return
        manifestBackfillRunning = true
        try {
            val url = ServerAddress.normalize(serverAddress) ?: return
            val service = AudiobookService(session.client, url, session.tokenProvider)
            // The stat calls and the existence check are file I/O: off the main thread, once for the pass.
            val snapshot = books.toList().map { it.uuid }
            val wanted = withContext(Dispatchers.IO) {
                snapshot.filter {
                    manifestBackfillAsked[it] != generation &&
                        isDownloaded(it, BookContentService.Format.AUDIOBOOK) &&
                        // Decoded, not just present: a kept file that no longer reads is asked for again.
                        BookContentService.savedManifest(it) == null
                }
            }
            // Books that timed out go last, the most recent failure at the very end.
            val wantedSet = wanted.toSet()
            val ordered = wanted.filter { it !in manifestBackfillTimedOut } + manifestBackfillTimedOut.filter { it in wantedSet }
            for (uuid in ordered) {
                if (catalogueGeneration != generation || this.session !== session) return
                val manifest = try {
                    service.manifest(uuid)
                } catch (e: CancellationException) {
                    throw e
                } catch (e: StorytellerError.Transport) {
                    manifestBackfillTimedOut.remove(uuid)
                    manifestBackfillTimedOut.add(uuid)
                    return
                } catch (e: StorytellerError.NotAuthenticated) {
                    return
                } catch (e: Exception) {
                    // Retryable: asked again next pass. Anything else is final for this generation.
                    val retryable = (e as? StorytellerError)?.isRetryable == true
                    if (!retryable && catalogueGeneration == generation && this.session === session) manifestBackfillAsked[uuid] = generation
                    continue
                }
                if (catalogueGeneration != generation || this.session !== session) return
                manifestBackfillAsked[uuid] = generation
                manifestBackfillTimedOut.remove(uuid)
                withContext(Dispatchers.IO) { BookContentService.saveManifest(manifest, uuid) }
            }
        } finally {
            manifestBackfillRunning = false
        }
    }

    /**
     * What a stand-in session needs beyond the file it plays: the server's
     * manifest kept beside the download, if any, and the file's measured length.
     * Whether the manifest describes this file is [StandInMapping.locate]'s to
     * say, per place.
     */
    internal class StandIn(val kept: AudiobookManifest?, val fileLength: Double)

    /** What a start plays by, and for a stand-in what its positions are mapped through. */
    internal class ListeningManifest(val manifest: AudiobookManifest, val standIn: StandIn? = null)

    /**
     * The measured length of a downloaded audiobook's file, kept beside it. On
     * the I/O dispatcher: the first measurement reads the whole file.
     */
    private suspend fun downloadLength(bookUuid: String, file: File): Double? = withContext(Dispatchers.IO) {
        BookContentService.savedMeasuredLength(bookUuid)
            ?: (readerServices?.measurer ?: com.benjaminissa.issareader.playback.AudioFileLength).duration(file)
                ?.also { BookContentService.saveMeasuredLength(it, bookUuid) }
    }

    /**
     * The manifest an audiobook plays by. A downloaded audiobook plays with no
     * server: a kept one-track manifest is the manifest; failing that — a
     * download from before they were kept, or a kept multi-track one — the file
     * stands in for it, measured, when the server cannot be asked. Whenever the
     * server does answer for a downloaded book, its manifest is kept.
     */
    private suspend fun audiobookManifest(book: Book, service: AudiobookService, content: BookContentService): ListeningManifest {
        val downloaded = isDownloaded(book, BookContentService.Format.AUDIOBOOK)
        var kept: AudiobookManifest? = null
        if (downloaded) {
            kept = withContext(Dispatchers.IO) { BookContentService.savedManifest(book.uuid) }
            kept?.takeIf { it.playableTracks.size == 1 }?.let { return ListeningManifest(it) }
        }
        try {
            return ListeningManifest(
                service.manifest(book.uuid).also {
                    if (downloaded) withContext(Dispatchers.IO) { BookContentService.saveManifest(it, book.uuid) }
                },
            )
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if (!downloaded) throw e
            val file = content.localUrl(book, BookContentService.Format.AUDIOBOOK)
            val seconds = downloadLength(book.uuid, file) ?: throw e
            IssaLog.info(
                "audiobook manifest unavailable; playing the download",
                mapOf("book" to book.title, "manifestKept" to (kept != null).toString()),
            )
            return ListeningManifest(
                AudiobookManifest(
                    AudiobookManifest.Metadata(title = mapOf("und" to book.title), duration = seconds),
                    listOf(AudiobookManifest.Track(href = file.name, title = book.title, duration = seconds)),
                ),
                StandIn(kept, seconds),
            )
        }
    }

    /** A manifest over a book's own narration chunks. */
    private class Synthesised(
        val manifest: AudiobookManifest,
        val chapters: List<AudiobookChapter>,
        val files: Map<String, File>,
        val timeline: SmilTimeline,
    )

    /**
     * Builds a manifest over this book's own narration chunks, off the main
     * thread. Null for every way this can honestly fail; the caller falls
     * back to the server's manifest.
     */
    private suspend fun synthesisedListening(book: Book, content: BookContentService): Synthesised? {
        val epubFile = content.localUrl(book, BookContentService.Format.READALOUD)
        val bookId = book.uuid
        val title = book.title
        // The reader's, when a reader is open: the archive is already
        // inflated and the overlay already parsed.
        val openPackage = readers[book.uuid]?.epubPackage
        val openTimeline = readers[book.uuid]?.timeline
        val started = System.nanoTime()
        val measurer = readerServices?.measurer ?: com.benjaminissa.issareader.playback.AudioFileLength
        // Held, not merely awaited: the only handle a removal has on it.
        val extraction = scope.async(Dispatchers.IO) {
            val context = currentCoroutineContext()
            try {
                val source = ReadaloudSource.load(
                    epubFile, bookId, openPackage, openTimeline, isCancelled = { !context.isActive },
                )
                if (source.timeline.isEmpty || source.audioFiles.isEmpty()) {
                    IssaLog.warning("read-along has no narration; playing original", mapOf("book" to title))
                    return@async null
                }
                val cached = ChunkDurations.load(bookId)
                val measured = ChunkDurations.measure(source.audioFiles, cached, measurer)
                // Only when it grew.
                if (measured.size > cached.size) runCatching { ChunkDurations.save(measured, bookId) }
                ChunkManifest.make(source.timeline, source.epubPackage, source.audioFiles, measured, title) to source.timeline
            } catch (e: CancellationException) {
                // Ordinary: a removal revoking an extraction is a thing the
                // reader asked for.
                IssaLog.info("chunk extraction revoked", mapOf("book" to title))
                null
            } catch (e: Exception) {
                IssaLog.failure("chunk manifest", e, mapOf("book" to title))
                null
            }
        }
        listeningExtraction = extraction
        val built = try {
            extraction.await()
        } catch (_: CancellationException) {
            null
        } finally {
            if (listeningExtraction === extraction) listeningExtraction = null
        }
        if (built == null || built.first.manifest.playableTracks.isEmpty()) return null
        IssaLog.info(
            "chunk manifest built",
            mapOf(
                "book" to title,
                "tracks" to built.first.manifest.playableTracks.size.toString(),
                "chapters" to built.first.chapters.size.toString(),
                "ms" to format1((System.nanoTime() - started) / 1e6),
            ),
        )
        return Synthesised(built.first.manifest, built.first.chapters, built.first.files, built.second)
    }

    /** How an attach ended, for the one caller that has somewhere else to go. */
    enum class ListeningAttachment {
        /** Positioned, owned by this call, and playing unless the resume said otherwise. */
        STARTED,

        /** The audio this manifest names would not load; another manifest is worth trying. */
        WOULD_NOT_PLAY,

        /** The slot changed hands while this call was suspended: what is there owns it. */
        SLOT_TAKEN,
    }

    /**
     * Hands a manifest to a coordinator, Now Playing and the position writer,
     * and starts it where the resume ladder says: one tail for both track
     * lists.
     */
    internal suspend fun attachListening(
        manifest: AudiobookManifest,
        source: AudiobookCoordinator.Source,
        chapters: List<AudiobookChapter>,
        timeline: SmilTimeline?,
        manifestKind: ListeningResume.ManifestKind,
        book: Book,
        nowPlaying: NowPlayingController,
        settings: PlaybackSettings,
        standIn: StandIn? = null,
    ): ListeningAttachment {
        // Again, now that the suspensions are over: a read-along tapped during
        // them would otherwise still be playing.
        stopNarration()
        val coordinator = AudiobookCoordinator(
            manifest, source, chapters, AudioPlayer(requireReaderServices().makeMediaBackend()), scope,
        )
        coordinator.player.rate = settings.playbackRate.toFloat()
        // The level belongs to the book, not to the surface it is played from.
        coordinator.player.gain = VolumeTrim.gain(settings.volumeTrim(book.uuid))
        listening = coordinator
        listeningBook = book
        listeningFormat = formatRead(source)
        listeningStandIn = standIn
        listeningTimeline = timeline ?: readers[book.uuid]?.timeline
        listeningPausedAt = null
        // Play and pause both have to reach the widget; and a pause is timed,
        // so Listen pressed again after a long one asks where the book was left.
        coordinator.player.setRateObserver(this) { rate ->
            if (listening === coordinator) {
                listeningPausedAt = if (rate > 0) null else listeningPausedAt ?: elapsedMillis()
            }
            publishListeningSnapshot(book, coordinator, rate > 0)
        }
        nowPlaying.attach(coordinator, book, session, chapterTitle = { coordinator.chapterTitle })
        // Cancelled part-way — the screen that pressed Listen left, or the car's
        // service went — the claim made above is let go of: left in place it
        // shows "Now playing" for a player nothing writes the position of.
        try {
            val resume = resolveListeningStart(book, coordinator, timeline, manifestKind)
            // The slot, after every suspension: identity, because starting the same
            // book twice is exactly the case that has to lose.
            if (listening !== coordinator) return slotChangedHands(book, coordinator, "resolvedStart")
            IssaLog.info(
                "listening started",
                mapOf(
                    "book" to book.title,
                    "from" to resume.reason.rawValue,
                    "atBookTime" to format1(resume.bookTime ?: -1.0),
                    "storedProgress" to format4(book.progress ?: -1.0),
                    "manifestKind" to manifestKind.rawValue,
                    "trackCount" to coordinator.tracks.size.toString(),
                    "source" to if (manifestKind == ListeningResume.ManifestKind.SYNTHESISED) "chunks" else "original",
                ),
            )
            // Before a note plays: an unresolved start plays from zero, and the
            // writer must not persist that zero over a place this app could not find.
            prepareListeningGuard(book, resume.isTrusted)
            val time = resume.bookTime
            if (time != null) {
                val token = coordinator.player.startToken()
                val outcome = coordinator.seekToBookTime(time)
                if (listening !== coordinator) return slotChangedHands(book, coordinator, "seeked")
                when (outcome) {
                    // Unless a pause or an interruption landed while the file was opening.
                    AudiobookCoordinator.MoveOutcome.LANDED -> coordinator.player.playUnlessOvertaken(token)
                    AudiobookCoordinator.MoveOutcome.UNPLAYABLE -> return declined(book, "seekDeclined")
                    // A newer load inside this same coordinator overtook the
                    // resume: nothing to say, and the publish and the writer are
                    // still owed.
                    AudiobookCoordinator.MoveOutcome.SUPERSEDED ->
                        IssaLog.info("listening resume was overtaken by a newer load", mapOf("book" to book.title))
                }
            } else {
                val outcome = coordinator.start(0.0)
                if (listening !== coordinator) return slotChangedHands(book, coordinator, "started")
                when (outcome) {
                    AudiobookCoordinator.MoveOutcome.LANDED -> Unit
                    AudiobookCoordinator.MoveOutcome.UNPLAYABLE -> return declined(book, "nothingLoaded")
                    AudiobookCoordinator.MoveOutcome.SUPERSEDED ->
                        IssaLog.info("listening start was overtaken by a newer load", mapOf("book" to book.title))
                }
            }
            // After the seek, never before: a coordinator one line old reads 0.
            publishListeningSnapshot(book, coordinator)
            watchListeningProgress(book, coordinator)
            // A start finishing over a reader already open on this book.
            considerListeningHandoff(ListeningHandoff.Trigger.LISTENING_STARTED, duringStart = true)
            return ListeningAttachment.STARTED
        } catch (e: CancellationException) {
            if (listening === coordinator) stopListening(nowPlaying)
            throw e
        }
    }

    /** Says out loud that a start produced no audio, and stops before it can look like one that did. */
    private fun declined(book: Book, reason: String): ListeningAttachment {
        IssaLog.warning("listening produced no audio", mapOf("book" to book.title, "reason" to reason))
        listeningError = "That book's audio would not play. Try downloading it again."
        return ListeningAttachment.WOULD_NOT_PLAY
    }

    /**
     * Silences a start that woke up to find the book already somewhere else,
     * and its rate observers. Now Playing is left to whatever took the book.
     */
    private fun slotChangedHands(book: Book, coordinator: AudiobookCoordinator, stage: String): ListeningAttachment {
        coordinator.player.removeRateObservers()
        coordinator.player.pause()
        IssaLog.info("listening slot changed hands while starting", mapOf("book" to book.title, "stage" to stage))
        return ListeningAttachment.SLOT_TAKEN
    }

    /**
     * Stops playback and lets go of everything holding onto it. Order
     * matters: `pause()` notifies its rate observers synchronously, so they go
     * first; and Now Playing holds the coordinator, so it is detached.
     */
    fun stopListening(nowPlaying: NowPlayingController?) {
        listeningProgressTask?.cancel()
        listeningProgressTask = null
        listening?.let { stopping ->
            // Told here, since the observer that would have told it is about to go.
            listeningBook?.let { history.rateChanged(stopping, it, isPlaying = false) }
        }
        listening?.player?.removeRateObservers()
        nowPlaying?.attach(null, null)
        listening?.player?.pause()
        listening?.player?.release()
        listening = null
        listeningBook = null
        listeningFormat = null
        listeningStandIn = null
        listeningTimeline = null
        listeningPausedAt = null
    }

    /**
     * The reader's own stop of the audiobook engine holding a book: the
     * position first, then [stopListening].
     *
     * [stopListening] cancels the writer without writing, and has to: a
     * sign-out must not send a position with a token it has just revoked, a
     * hand-off to the read-along must not write the audio clock over a
     * position that is now on the reader's, and a removal is taking the files
     * the position was read from. A reader pressing Stop is none of those, and
     * the up to fifteen seconds since the writer's last tick were otherwise
     * lost from the server, and from the car's next resume.
     *
     * Paused first, so the sound ends when the reader asked and not when the
     * write has drained a slow network; the position is then the one they
     * stopped at. And for the engine that was asked about: the write
     * suspends, and a hand-off or another book that took the slot meanwhile
     * is not this call's to stop. That is the same coordinator, not only the
     * same book: switching to another book and back installs a new one under
     * the same uuid. Nor a coordinator the reader pressed Play on while the
     * write was out: Stop paused it, so playing again is a later choice.
     *
     * @return whether it stopped the engine: false when it was not this book's,
     *   or the stop was declined for one of those reasons.
     */
    suspend fun stopListeningWritingPosition(bookUuid: String, nowPlaying: NowPlayingController?): Boolean {
        if (listeningBook?.uuid != bookUuid) return false
        val coordinator = listening ?: return false
        coordinator.player.pause()
        beforeWritingListeningPosition?.invoke()
        writeListeningPositionNow()
        if (listening !== coordinator || coordinator.player.isPlaying) return false
        stopListening(nowPlaying)
        return true
    }

    /**
     * Awaited by [stopListeningWritingPosition] between its pause and its
     * write. A test seam, null in production, as [beforeQueueingStatus] is.
     */
    internal var beforeWritingListeningPosition: (suspend () -> Unit)? = null

    /**
     * Stop Narration, from the reader's menu: whatever is narrating this
     * book stops, and the book goes back to the state of one just opened, so
     * the next Play begins from the page. The position and the stored audio
     * anchor are not touched.
     *
     * Refused during a hand-off, as the reader's play button is: until the
     * book has changed engines there is no telling which one a stop should
     * reach, and the next tap acts on the one that owns it.
     */
    /**
     * [stopNarrationForThisBook] on the app's own scope, for the reader's menu:
     * a stop that is writing an audiobook's position must run to the end even
     * if the reader closes during the write.
     */
    fun stopNarrationSoon(model: ReaderModel) {
        scope.launch { stopNarrationForThisBook(model) }
    }

    suspend fun stopNarrationForThisBook(model: ReaderModel) {
        val uuid = model.book.uuid
        if (isHandingOffToReader(uuid)) return
        if (listeningBook?.uuid == uuid) {
            // The audiobook engine holds the book, so that is the thing
            // playing. Its position is written first: this is the reader's own
            // stop, and the writer's last tick can be most of a quarter-minute
            // behind. A stop it declined — a hand-off or a Play that came while
            // the write was out — leaves the reader's narration alone too:
            // clearing it would unload a read-along the hand-off just started.
            if (!stopListeningWritingPosition(uuid, nowPlayingController)) return
        } else if (reader === model) {
            // Only if this book is the one narrating: `stopNarration` stops
            // whichever is.
            stopNarration()
        }
        model.clearNarration()
    }

    /**
     * Writes the listening position back periodically: an hour of listening is
     * as much progress as an hour of reading.
     *
     * @param intervalMillis how long between writes; a test drives it in milliseconds.
     */
    internal fun watchListeningProgress(book: Book, coordinator: AudiobookCoordinator, intervalMillis: Long = 15_000) {
        listeningProgressTask?.cancel()
        listeningLastWritten = -1.0
        listeningProgressTask = scope.launch {
            while (isActive) {
                delay(intervalMillis)
                // Spends things (`consumeSteering`), so a cancel landing in the
                // sleep must not run the body.
                if (!isActive) return@launch
                if (!recordListeningPlace(book, coordinator)) continue
                if (!isActive || listeningBook?.uuid != book.uuid) return@launch
                publishListeningSnapshot(book, coordinator)
            }
        }
    }

    /**
     * The stand-in the slot's session plays by, or null for a session that plays
     * the server's own track list. Set with the attachment and gone with it.
     */
    internal var listeningStandIn: StandIn? = null

    /**
     * The book's media overlay, where the start of its audio had one: what
     * turns a place that was read into a place in the audio.
     */
    private var listeningTimeline: SmilTimeline? = null
        private set

    /** The book progress the listening writer last wrote, or -1 when it has written nothing since it was armed. */
    private var listeningLastWritten: Double = -1.0

    /**
     * Records where the engine in the slot is, as the writer's tick does.
     *
     * A session on the server's own track list writes the position and the
     * anchor. A stand-in maps the file's seconds onto the kept manifest and
     * writes the same, under the track the server names, when that manifest
     * describes the file; otherwise it keeps the place on the device only and
     * writes nothing to the server.
     *
     * @return false when the place had not moved since the last record.
     */
    private suspend fun recordListeningPlace(book: Book, coordinator: AudiobookCoordinator): Boolean {
        val progress = coordinator.bookProgress
        // Only when it actually moved.
        if (abs(progress - listeningLastWritten) <= 0.0005) return false
        listeningLastWritten = progress
        val now = ProgressService.now()
        // No track the server names for this place: nothing is written, and
        // the listener's steer is not spent on a write that will not happen,
        // so a held clock stays held. The widget still hears of the move.
        val (locator, anchor) = listeningPlace(coordinator, now) ?: return true
        history.passing(coordinator, book)
        // A scrub is the listener naming a place; the clock arriving
        // somewhere is not.
        val origin = if (coordinator.consumeSteering()) PositionOrigin.CHOSEN else PositionOrigin.DERIVED
        val accepted = writePosition(locator, now, book.uuid, origin)
        // And the anchor — only for an accepted position, and only if
        // still wanted after the write's suspension.
        if (!currentCoroutineContext().isActive) return true
        if (accepted && anchor != null) runCatchingCancellable { store?.setAudioAnchor(anchor, book.uuid) }
        return true
    }

    /**
     * Where the engine in the slot is, by the track the server names and, once
     * a file is loaded, by the second in it. Null for a stand-in at a place no
     * track of the server's covers.
     */
    internal fun listeningPlace(
        coordinator: AudiobookCoordinator,
        now: Double = ProgressService.now(),
    ): Pair<ReadiumLocator, AudioAnchor?>? {
        val standIn = listeningStandIn ?: return audioLocator(coordinator) to coordinator.currentAnchor
        val kept = standIn.kept ?: return null
        val seconds = coordinator.bookProgress * coordinator.totalDuration
        val place = StandInMapping.locate(kept, seconds, standIn.fileLength) ?: return null
        // A streamed session's anchor is null while no file is loaded.
        val anchor = coordinator.currentAnchor?.let { AudioAnchor(place.track.href, place.offset, now / 1000) }
        return standInLocator(place, kept) to anchor
    }

    /**
     * Takes the audiobook in the slot back to a place in its history: found as
     * a start finds one, and playing on if it was.
     *
     * @return false when the place is nowhere in this audio.
     */
    internal suspend fun returnListening(to: HistoryPlace): Boolean {
        val coordinator = listening ?: return false
        val book = listeningBook ?: return false
        val now = ProgressService.now()
        val time = ListeningResume.resolve(
            // A second later than the place beside it: the two are one place,
            // and the anchor is the exact half.
            to.anchor(now / 1000 + 1), StoredPosition(locator = to.locator, timestamp = now),
            listeningTimeline ?: readers[book.uuid]?.timeline, manifestToReadAgainst(coordinator),
        ).bookTime ?: return false
        val total = coordinator.totalDuration
        if (!total.isFinite() || total <= 0) return false
        coordinator.seekToBookProgress((time / total).asProgression ?: return false)
        if (listening !== coordinator) return false
        // Not waited for: the write ends on the network.
        scope.launch { writeListeningPositionNow() }
        return true
    }

    /**
     * The track list a stored place is read against. A stand-in plays the whole
     * file as one track, whose clock is the file's seconds: when the kept
     * manifest describes the file, seconds into the book are seconds into the
     * file.
     */
    private fun manifestToReadAgainst(coordinator: AudiobookCoordinator): AudiobookManifest {
        val standIn = listeningStandIn ?: return coordinator.manifest
        return standIn.kept?.takeIf { StandInMapping.describes(it, standIn.fileLength) } ?: coordinator.manifest
    }

    /** The server's own file, for the history of the books in it. */
    internal val historyStore: LibraryStore? get() = store

    /** Whether a book's page is in front of the reader now. */
    internal fun isReading(bookUuid: String): Boolean = isForeground && visibleReaderUuid == bookUuid

    /** Whether a place in this book has yet to reach the server. */
    internal suspend fun hasUnsentPlace(bookUuid: String): Boolean =
        mutations?.pending()?.any { it.bookUuid == bookUuid && it.kind == MutationQueue.Kind.POSITION } == true

    /**
     * Writes where the audiobook is, now, as the writer's next tick would —
     * on the writer's terms exactly. For the exit flush.
     */
    private suspend fun writeListeningPositionNow() {
        if (listeningProgressTask == null) return
        val coordinator = listening ?: return
        val book = listeningBook ?: return
        recordListeningPlace(book, coordinator)
    }

    /**
     * Keeps the widget honest while an audiobook plays — only for the engine
     * in the listening slot.
     *
     * @param isPlaying what the player just reported, when driven by a rate change.
     */
    internal fun publishListeningSnapshot(book: Book, coordinator: AudiobookCoordinator, isPlaying: Boolean? = null) {
        if (listening !== coordinator || listeningBook?.uuid != book.uuid) return
        val progress = coordinator.bookProgress
        val total = coordinator.totalDuration
        currentBookPublisher.publish(
            book = book,
            session = session,
            progress = progress,
            chapter = coordinator.chapterTitle,
            remaining = if (total.isFinite() && total > 0) total * (1 - progress) else null,
            isPlaying = isPlaying ?: (coordinator.player.effectiveRate > 0),
            candidate = CurrentBookPublisher.Owner.Listening(book.uuid),
        )
    }

    /** Where an audiobook should resume, and why — with a log line good enough to diagnose the next one. */
    private suspend fun resolveListeningStart(
        book: Book,
        coordinator: AudiobookCoordinator,
        timeline: SmilTimeline?,
        manifestKind: ListeningResume.ManifestKind,
    ): ListeningResume.Resolution {
        val anchor = runCatchingCancellable { store?.audioAnchor(book.uuid) }
        val stored = book.position?.locator
        val overlay = timeline ?: readers[book.uuid]?.timeline
        val standIn = listeningStandIn
        var resolution = ListeningResume.resolve(anchor, book.position, overlay, manifestToReadAgainst(coordinator))
        if (standIn != null) {
            resolution = resolution.copy(bookTime = resolution.bookTime?.coerceIn(0.0, coordinator.totalDuration))
        }
        val fields = mutableMapOf(
            "book" to book.title,
            "manifestKind" to manifestKind.rawValue,
            "trackCount" to coordinator.tracks.size.toString(),
            "firstTrack" to (coordinator.manifest.playableTracks.firstOrNull()?.href ?: "none"),
            "storedScale" to (stored?.let { if (it.isAudioScaled) "audio" else "text" } ?: "none"),
            "storedHrefMatchesTrack" to (
                stored?.let { if (it.isAudioScaled) (coordinator.manifest.trackIndex(it.href) != null).toString() else "n/a" }
                    ?: "n/a"
                ),
            "timeline" to if (overlay == null) "absent" else "present",
        )
        when (resolution.reason) {
            ListeningResume.Reason.ANCHOR_NAMES_UNKNOWN_FILE -> {
                anchor?.let {
                    fields["anchorHref"] = it.audioHref
                    fields["anchorOffset"] = format1(it.offset)
                }
                IssaLog.warning("audio anchor names no track in this manifest", fields)
            }
            ListeningResume.Reason.NO_ANCHOR_STORED -> IssaLog.warning("no audio anchor stored for this book", fields)
            ListeningResume.Reason.ANCHOR_OLDER_THAN_POSITION -> {
                anchor?.let {
                    fields["anchorHref"] = it.audioHref
                    fields["anchorOffset"] = format1(it.offset)
                }
                fields["positionWrittenAt"] = book.position?.writtenAt?.toString() ?: "none"
                IssaLog.warning("audio anchor is older than the stored position", fields)
            }
            ListeningResume.Reason.AUDIO_POSITION_FROM_ANOTHER_MANIFEST -> {
                fields["bookTime"] = format1(resolution.bookTime ?: -1.0)
                IssaLog.warning("stored audio position scaled from another track list", fields)
            }
            else -> Unit
        }
        return resolution
    }

    /**
     * Downloads a book and waits for it, reporting progress as it goes,
     * through the same manager as every other download.
     */
    suspend fun downloadAndWait(book: Book, format: BookContentService.Format, onProgress: (Long, Long) -> Unit): File {
        val session = session ?: throw StorytellerError.NotAuthenticated()
        val downloads = downloads ?: throw StorytellerError.NotAuthenticated()
        val destination = BookContentService(session.client).localUrl(book, format)
        // Through the model: the bytes of an edition inside its undo window
        // are about to be deleted.
        if (isDownloaded(book, format)) return destination
        val job = DownloadManager.Job(book.uuid, format)
        // `download` can refuse to start at all — the Wi-Fi rule — and then
        // there is no state to wait on.
        if (!download(book, format)) {
            throw StorytellerError.Download(downloadRefusals[job] ?: "Couldn't start the download.")
        }
        // The removal `download` took back left the file where it was.
        if (isDownloaded(book, format)) return destination
        var lastWritten = 0L
        var lastTotal = 0L
        while (currentCoroutineContext().isActive) {
            when (val state = downloads.state(job)) {
                DownloadManager.State.Finished -> return destination
                is DownloadManager.State.Failed -> throw StorytellerError.Download(state.reason)
                is DownloadManager.State.Downloading -> {
                    lastWritten = state.bytesWritten
                    lastTotal = state.totalBytes
                    onProgress(state.bytesWritten, state.totalBytes)
                }
                // Not a failure: resuming picks straight back up. Reported in
                // the bytes the callback is defined in.
                is DownloadManager.State.Paused -> onProgress(lastWritten, lastTotal)
                DownloadManager.State.Queued -> Unit
                // Only the reader's Cancel clears a claimed job's state.
                null -> throw StorytellerError.Download(DOWNLOAD_CANCELLED)
            }
            delay(250)
        }
        throw CancellationException("download wait cancelled")
    }

    /**
     * Pending transfers, in a form the Downloads screen can list — and the
     * downloads the Wi-Fi rule held back, as failed rows saying why.
     */
    val downloadsPending: List<Pair<DownloadManager.Job, DownloadManager.State>>
        get() {
            // Never a hidden copy's fetch: the reader did not ask for it (1.12.1).
            val transfers = (downloads?.pending ?: emptyList()).filter { downloadRefusals[it.first] == null && !isSeriesFetch(it.first) }
            val refused = downloadRefusals.map { it.key to DownloadManager.State.Failed(it.value) }
            return (transfers + refused).sortedWith(compareBy({ it.first.bookUuid }, { it.first.format.rawValue }))
        }

    /**
     * Downloads the reader asked for that the Wi-Fi rule held back, and the
     * sentence saying so, by job: the only record that the tap was heard.
     */
    var downloadRefusals: Map<DownloadManager.Job, String> by mutableStateOf(emptyMap())
        private set

    /** Stands in for `reachability.isExpensive` when set. A test seam. */
    internal var meteredNetworkOverride: Boolean? = null
        set(value) {
            field = value
            meteringMayHaveChanged()
        }

    /** Whether the connection is one the Wi-Fi rule holds large downloads back on: metered, or Data Saver. */
    private val isOnMeteredNetwork: Boolean get() = meteredNetworkOverride ?: reachability.isExpensive.value

    /** Takes [manager] as the download manager: the app's, built at launch. */
    fun useDownloads(manager: DownloadManager) {
        downloads = manager
    }

    /**
     * What the model does when [manager] finishes a transfer, and follows of
     * it: the downloaded set read again, an audiobook's manifest kept, and
     * the hidden copies for Ask across a series (1.12.1). Installed by the
     * session's opening; a test that builds its own manager installs it
     * itself.
     */
    internal fun installDownloadHooks(manager: DownloadManager) {
        manager.onFinished = { job ->
            scope.launch {
                // Asked before the refresh: a hidden copy's marker is what says it was one.
                val hidden = job.format == BookContentService.Format.EBOOK && BookContentService.isSeriesHidden(job.bookUuid)
                refreshDownloadedSet()
                keepAudiobookManifest(job)
                if (hidden) seriesFetchFinished(job.bookUuid) else seriesBookLanded(job)
            }
        }
        watchSeriesFetches(manager)
    }

    var wifiOnlyDownloads: Boolean
        get() = downloads?.wifiOnly ?: false
        set(value) {
            downloads?.wifiOnly = value
            // The reader lifting the rule is the wait every refusal names ending.
            if (!value) retryRefusedDownloads()
        }

    /** Starts the downloads the Wi-Fi rule held back, once it no longer holds them, through [resumeDownload]. */
    private fun retryRefusedDownloads() {
        val refused = downloadRefusals.keys.toList()
        if (refused.isEmpty()) return
        IssaLog.info("retrying held-back downloads", mapOf("count" to refused.size.toString()))
        scope.launch {
            for (job in refused) {
                // Only what is still refused.
                if (downloadRefusals[job] == null) continue
                resumeDownload(job)
            }
        }
    }

    private fun meteringMayHaveChanged() {
        if (!isOnMeteredNetwork) {
            retryRefusedDownloads()
            pumpSeriesEbooks()
        }
    }

    /** Follows `reachability.isExpensive`, so a move from cellular to Wi-Fi — not a return from offline — is heard. */
    private fun watchMetering() {
        scope.launch { reachability.isExpensive.drop(1).collect { meteringMayHaveChanged() } }
    }

    /** Restarts a paused or failed transfer, looking the book back up so the free-space check has a size. */
    suspend fun resumeDownload(job: DownloadManager.Job) {
        val book = books.firstOrNull { it.uuid == job.bookUuid }
        if (book == null) {
            cancelPendingRemoval(job)
            downloadRefusals = downloadRefusals - job
            downloads?.start(job)
            return
        }
        download(book, job.format)
    }

    /**
     * Starts a download, refusing early if it plainly will not fit.
     *
     * @return whether a transfer was actually started — or the edition is
     *   simply still here. False means no state will ever exist for this job.
     */
    suspend fun download(book: Book, format: BookContentService.Format): Boolean {
        val downloads = downloads ?: return false
        val expected: Long? = when (format) {
            BookContentService.Format.READALOUD -> book.readaloud?.fileSize
            BookContentService.Format.AUDIOBOOK -> book.audiobook?.fileSize
            BookContentService.Format.EBOOK -> book.ebook?.fileSize
        }
        // Which downloads Wi-Fi only holds back on a metered network is
        // `DownloadManager.holdsForWiFi`'s to say: the refusal below and the
        // transfer's own network constraint both ask it, as the reader's own.
        // Two rules once disagreed, and a small book let through here waited
        // for Wi-Fi at "Starting…". An unknown size, or zero, is not a
        // known-small one: assumed large.
        val job = DownloadManager.Job(book.uuid, format)
        // The ebook wanted for itself while it is a hidden copy for Ask
        // across a series (1.12.1): it becomes an ordinary download. A whole
        // file is used as it is, and a fetch in flight goes on as this one;
        // neither is fetched again.
        if (format == BookContentService.Format.EBOOK && promoteSeriesCopy(book.uuid)) {
            if (isDownloaded(book, format) || downloads.state(job)?.isActive == true) return true
        }
        if (isOnMeteredNetwork && downloads.holdsForWiFi(expected, readersOwn = true)) {
            downloadRefusals = downloadRefusals + (job to "Waiting for Wi-Fi to download this.")
            return false
        }
        downloadRefusals = downloadRefusals - job
        // After the guard, before the transfer.
        val tookBack = cancelPendingRemoval(job)
        // A removal taken back deleted nothing.
        if (tookBack && isDownloaded(book, format)) return true
        // A transfer an earlier build kept off metered networks, for a book
        // the rule now lets through: on mobile data it waits for Wi-Fi however
        // long the reader looks at "Starting…", and `start` would only find it
        // under way and leave it. Made again, the new one may use mobile data,
        // and takes the old one's place in WorkManager. Only one that has
        // received nothing, so restarting costs at most the allowance. Nothing
        // suspends between the cancel and `start` claiming the job again, so a
        // reader waiting on the job never sees it gone.
        if (isOnMeteredNetwork && downloads.isHeldOffMetered(job) && !downloads.holdsForWiFi(expected, readersOwn = true)) {
            IssaLog.info("restarting a download held off metered networks", mapOf("format" to format.rawValue))
            downloads.cancel(job)
        }
        downloads.start(job, expected, readersOwn = true)
        return true
    }

    /** Search, using the store's full-text index when there is one. */
    suspend fun search(query: String): List<Book> {
        val store = store ?: return LibraryDerivation(books).search(query)
        return runCatchingCancellable { store.search(query) } ?: LibraryDerivation(books).search(query)
    }

    // Per-user state

    /**
     * Moves a book to a shelf the reader chose: takes the book out of the
     * rule's filings first, so the rule never overrides a choice made by hand.
     */
    suspend fun setStatus(status: Status, book: Book) {
        autoFiledBookUuids.remove(book.uuid)
        applyStatus(status, book)
    }

    /**
     * Moves a book to a shelf, whoever chose it: locally first, counted in
     * [localWrites] until its row is queued, queued only while it is still the
     * newest write for the book and the catalogue is still the account's.
     */
    private suspend fun applyStatus(status: Status, book: Book) {
        if (session == null) return
        val index = books.indexOfFirst { it.uuid == book.uuid }
        if (index < 0) return
        val generation = catalogueGeneration
        val mark = localWrites.begin(MutationQueue.Kind.STATUS, book.uuid)
        try {
            val updated = books[index].copy(status = status)
            books = books.toMutableList().also { it[index] = updated }
            rebuildDerived()
            persist(updated, generation)
            beforeQueueingStatus?.invoke(book.uuid)
            if (catalogueGeneration != generation) return
            if (!localWrites.isNewest(mark, MutationQueue.Kind.STATUS, book.uuid)) {
                books.firstOrNull { it.uuid == book.uuid }?.let { persist(it, generation) }
                return
            }
            // Queued, not sent directly: a shelf change made offline must survive.
            enqueue(MutationQueue.Kind.STATUS, book.uuid, MutationDrain.StatusPayload(status.uuid), MutationDrain.StatusPayload.serializer())
            shelves.forgetSmartShelves(book.uuid)
        } finally {
            // Not after a switch: the records were cleared with the account.
            if (catalogueGeneration == generation) localWrites.end(MutationQueue.Kind.STATUS, book.uuid)
        }
    }

    /** Runs between a status's local save and the queueing of its row. A test seam. */
    internal var beforeQueueingStatus: (suspend (String) -> Unit)? = null

    /**
     * Gives a book its stars, or takes them away. Only the stars: what else the
     * reader has said about it stays.
     */
    suspend fun setRating(value: Double?, book: Book) {
        setPersonalRating((ratings[book.uuid] ?: PersonalRating()).settingStars(value), book)
    }

    /**
     * Saves what a reader thinks of a book: stars, category scores, review.
     * Counted and queued the way [applyStatus] counts and queues a status.
     *
     * Only what changed is sent, so a superseded one still has something to say:
     * a review saved and then a star tapped are changes to two parts. Each adds
     * its parts to [ratingChanges], and the one that queues takes them all, with
     * the values there are now.
     */
    suspend fun setPersonalRating(new: PersonalRating, book: Book) {
        if (session == null) return
        val changed = new.changes(ratings[book.uuid] ?: PersonalRating())
        if (changed.isEmpty()) return
        ratingChanges[book.uuid] = ratingChanges[book.uuid].orEmpty() + changed
        val value = new.takeIf { !it.isEmpty }
        val generation = catalogueGeneration
        val mark = localWrites.begin(MutationQueue.Kind.RATING, book.uuid)
        try {
            ratings = if (value != null) ratings + (book.uuid to value) else ratings - book.uuid
            // Persisted, or a rating set offline vanished at the next cold launch.
            runCatchingCancellable { store?.setRating(value, book.uuid) }
            beforeQueueingRating?.invoke(book.uuid)
            if (catalogueGeneration != generation) return
            if (!localWrites.isNewest(mark, MutationQueue.Kind.RATING, book.uuid)) {
                runCatchingCancellable { store?.setRating(ratings[book.uuid], book.uuid) }
                return
            }
            val fields = ratingChanges.remove(book.uuid) ?: changed
            enqueue(MutationQueue.Kind.RATING, book.uuid, MutationDrain.RatingPayload(new, fields), MutationDrain.RatingPayload.serializer())
            shelves.forgetSmartShelves(book.uuid)
        } finally {
            if (catalogueGeneration == generation) localWrites.end(MutationQueue.Kind.RATING, book.uuid)
        }
    }

    /** Runs between a rating's local save and the queueing of its row. A test seam. */
    internal var beforeQueueingRating: (suspend (String) -> Unit)? = null

    /**
     * Records a position the app has just written, without asking the server,
     * and persists it, so a chapter read offline and then killed comes back
     * where it was.
     */
    suspend fun recordPosition(locator: ReadiumLocator, timestamp: Double, bookUuid: String, unchecked: Boolean = false) =
        updatePosition(bookUuid) { it.adopting(locator, timestamp, unchecked) }

    private suspend fun updatePosition(bookUuid: String, change: (Book) -> Book) {
        val index = books.indexOfFirst { it.uuid == bookUuid }
        if (index < 0) return
        val generation = catalogueGeneration
        val shelvedOn = LibraryArrangement.stage(books[index])
        val updated = change(books[index])
        books = books.toMutableList().also { it[index] = updated }
        // A book with no status is shelved by its position, so this write can
        // move it to another shelf: the whole rebuild then, the cheap one
        // otherwise.
        if (LibraryArrangement.stage(updated) != shelvedOn) rebuildDerived() else rebuildAfterPositionChange()
        persist(updated, generation)
    }

    /**
     * Saves a book this account has just changed, unless the catalogue has
     * stopped being this account's: the check sits immediately before the
     * upsert is submitted.
     */
    private suspend fun persist(book: Book, generation: Int) {
        if (catalogueGeneration != generation) return
        runCatchingCancellable { store?.upsert(book) }
    }

    /** One high-water mark per book and clock, for the life of the session. */
    internal var positionGuards: MutableMap<String, PositionGuard> = mutableMapOf()

    /**
     * Puts one candidate position to this book's guard for that clock,
     * seeding the guard first if it has never been used.
     */
    internal fun admitPosition(locator: ReadiumLocator, origin: PositionOrigin, bookUuid: String): PositionGuard.Decision {
        val book = books.firstOrNull { it.uuid == bookUuid }
        // Keyed by book *and* by clock: a fraction of the text and a fraction
        // of the audio are fractions of different timelines.
        val guardKey = positionGuardKey(bookUuid, locator.isAudioScaled)
        val state = positionGuards[guardKey]?.copy() ?: seededGuard(book, locator.isAudioScaled)
        // Read before `decide`, which is what clears it.
        val wasHeld = state.awaitingChoice
        val decision = state.decide(locator.locations?.totalProgression, origin)
        positionGuards[guardKey] = state
        // A steer names a place in the book, which the other clock cannot be
        // told — but it can be told that what it was holding is no longer true.
        if (origin == PositionOrigin.CHOSEN && decision.isAllowed) {
            val other = positionGuardKey(bookUuid, !locator.isAudioScaled)
            positionGuards[other]?.let { positionGuards[other] = it.forgettingItsMark() }
        }
        // The hold letting go is a trigger of its own.
        if (wasHeld && !state.awaitingChoice && listeningBook?.uuid == bookUuid) {
            considerListeningHandoff(ListeningHandoff.Trigger.LISTENER_STEERED)
        }
        return decision
    }

    /**
     * Arms — or releases — the audio clock's guard as an audiobook starts.
     * When nothing could be resolved, the clock is held until the listener
     * names somewhere: the app genuinely does not know where they were.
     *
     * @param trusted whether `ListeningResume` found a place the app may also write down.
     */
    internal fun prepareListeningGuard(book: Book, trusted: Boolean) {
        val key = positionGuardKey(book.uuid, true)
        val stored = book.position?.locator
        val mark = positionGuards[key]?.highWater ?: seededGuard(book, true).highWater
        if (trusted) {
            startedWithNoPlace = null
            // Released at the mark it already held, never lowered.
            if (positionGuards[key]?.awaitingChoice == true) positionGuards[key] = seededGuard(book, true, mark)
            return
        }
        // A book with no stored position anywhere has nothing to lose, unless
        // the server turns out to hold one ([heedServersPlaces]).
        startedWithNoPlace = book.uuid.takeIf { book.position == null }
        if (book.position == null) return
        positionGuards[key] = seededGuard(book, true, mark, awaitingChoice = true)
        IssaLog.warning(
            "listening resume not exact, derived writes held until the listener steers",
            mapOf(
                "book" to book.uuid,
                "storedScale" to if (stored?.isAudioScaled == true) "audio" else "text",
                "held" to format4(mark),
            ),
        )
    }

    /** The book whose listening began at the front because no place was known for it, here or anywhere. */
    private var startedWithNoPlace: String? = null

    /** Why each clock's last refused write was refused, so a refusal is a line in the log, not a state it repeats. */
    private val refusalsLogged = mutableMapOf<String, String>()

    /** Logs a refusal when it starts, and notes when the clock starts taking writes again. */
    private fun noteRefusal(reason: String?, guardKey: String, fields: () -> Map<String, String>) {
        if (reason == null) {
            if (refusalsLogged.remove(guardKey) != null) IssaLog.info("position writes accepted again", mapOf("guard" to guardKey))
            return
        }
        if (refusalsLogged.put(guardKey, reason) == reason) return
        IssaLog.warning("position write refused", fields())
    }

    /**
     * The single place a reading position is written: the reader's saves and
     * the audiobook's fifteen-second writer both. A refused write is dropped;
     * a write that outlives its account stops, reporting false.
     */
    suspend fun writePosition(locator: ReadiumLocator, timestamp: Double, bookUuid: String, origin: PositionOrigin): Boolean {
        // No queue means no account.
        if (mutations == null) {
            IssaLog.warning("write dropped: no queue", mapOf("book" to bookUuid, "kind" to "position"))
            return false
        }
        val generation = catalogueGeneration
        val guardKey = positionGuardKey(bookUuid, locator.isAudioScaled)
        when (val decision = admitPosition(locator, origin, bookUuid)) {
            PositionGuard.Decision.Allow -> noteRefusal(null, guardKey) { emptyMap() }
            is PositionGuard.Decision.Refuse -> {
                noteRefusal("belowHighWater", guardKey) {
                    mapOf(
                        "book" to bookUuid, "held" to format4(decision.held), "candidate" to format4(decision.candidate),
                        "origin" to origin.rawValue, "reason" to "belowHighWater",
                    )
                }
                return false
            }
            is PositionGuard.Decision.AwaitChoice -> {
                noteRefusal("awaitingChoice", guardKey) {
                    mapOf(
                        "book" to bookUuid, "held" to format4(positionGuards[guardKey]?.highWater ?: 0.0),
                        "candidate" to (decision.candidate?.let(::format4) ?: "none"),
                        "origin" to origin.rawValue, "reason" to "awaitingChoice",
                    )
                }
                return false
            }
        }
        // Only a substantial move earns a line.
        val previous = books.firstOrNull { it.uuid == bookUuid }?.progress
        val candidate = locator.locations?.totalProgression
        if (candidate != null && previous != null && abs(candidate - previous) > 0.02) {
            IssaLog.info(
                "position moved",
                mapOf("book" to bookUuid, "from" to format4(previous), "to" to format4(candidate), "origin" to origin.rawValue),
            )
        }
        // Locally first, then the queue: the queue ends in a drain that can
        // wait on the network, and a page turned offline must be kept.
        val unchecked = placeIsUnchecked(bookUuid)
        recordPosition(locator, timestamp, bookUuid, unchecked)
        if (catalogueGeneration != generation) return false
        if (unchecked) return checkKeptPlace(bookUuid)
        return sendPosition(locator, timestamp, bookUuid)
    }

    /** Queues a place for the server, and files the book as the server would have. */
    private suspend fun sendPosition(locator: ReadiumLocator, timestamp: Double, bookUuid: String): Boolean {
        val generation = catalogueGeneration
        enqueue(
            MutationQueue.Kind.POSITION, bookUuid,
            MutationDrain.PositionPayload(locator, timestamp, edition(locator, bookUuid)),
            MutationDrain.PositionPayload.serializer(),
            supersedes = timestamp,
        )
        if (catalogueGeneration != generation) return false
        advanceStatusIfUnset(locator, bookUuid)
        return catalogueGeneration == generation
    }

    /**
     * Which of a book's files a place is in, for a server that has to be told.
     *
     * What is open says so itself. With nothing open, a place kept here and sent
     * later goes by what it names: a sentence is a read-along's where the book has
     * one, which is how the server reads the older kind of position too.
     */
    internal fun edition(locator: ReadiumLocator, bookUuid: String): BookFormat? {
        val formats = catalogueBook(bookUuid)?.servableFormats.orEmpty()
        if (locator.isAudioScaled) {
            if (listeningBook?.uuid == bookUuid) {
                return if (listeningFormat == BookContentService.Format.READALOUD) BookFormat.READALOUD else BookFormat.AUDIOBOOK
            }
            return listOf(BookFormat.AUDIOBOOK, BookFormat.READALOUD).firstOrNull { it in formats }
        }
        readers[bookUuid]?.openedBookFormat?.let { return it }
        if (locator.sentenceId != null && BookFormat.READALOUD in formats) return BookFormat.READALOUD
        return listOf(BookFormat.EBOOK, BookFormat.READALOUD).firstOrNull { it in formats }
    }

    /** The edition to ask for a book's place in: the one open, or the one it would open in. */
    private fun editionToAskAbout(bookUuid: String): BookFormat? {
        readers[bookUuid]?.openedBookFormat?.let { return it }
        val formats = catalogueBook(bookUuid)?.servableFormats.orEmpty()
        return listOf(BookFormat.READALOUD, BookFormat.EBOOK, BookFormat.AUDIOBOOK).firstOrNull { it in formats }
    }

    /**
     * Whether this book's place on the server is unknown here: nothing is held
     * for it, or only a place written before the server could be asked.
     *
     * "Nothing held" reads the same whether the reader has never opened the
     * book or read half of it on another device since the last refresh, and
     * only the server can say which. A book opened with no signal used to have
     * its front page saved as the newest place, and that replaced the real one
     * on every device once the queue drained (IR-11).
     */
    internal fun placeIsUnchecked(bookUuid: String): Boolean {
        if (session == null) return false
        val book = catalogueBook(bookUuid) ?: return false
        return book.position?.let { it.unchecked == true } ?: true
    }

    /**
     * Asks about the place just written without knowing the server's.
     *
     * @return whether that place still stands.
     */
    private suspend fun checkKeptPlace(bookUuid: String): Boolean {
        val generation = catalogueGeneration
        val kept = catalogueBook(bookUuid)?.position?.timestamp
        askAboutPlace(bookUuid)
        return catalogueGeneration == generation && catalogueBook(bookUuid)?.position?.timestamp == kept
    }

    /** Asks again about every place kept here unsent, until one gets no answer. */
    private suspend fun checkKeptPlaces() {
        for (book in books.filter { it.position?.unchecked == true }) if (!askAboutPlace(book.uuid)) return
    }

    /**
     * Asks the server what place it holds for a book, and settles it with the
     * one here. With no answer the place stays on the device, unsent, and is
     * asked about again: at the next write, when the network comes back, and
     * by every refresh.
     *
     * @return whether the server answered.
     */
    private suspend fun askAboutPlace(bookUuid: String): Boolean {
        val session = session ?: return false
        // As for a drain: nobody knows whose places this token would read.
        if (!identityIsKnown(session)) {
            retryIdentityIfFailed()
            return false
        }
        val generation = catalogueGeneration
        var answered = false
        var theirs: StoredPosition? = null
        val edition = editionToAskAbout(bookUuid)
        BoundedWait.run(latestPlaceWait, scope) {
            runCatchingCancellable {
                theirs = ProgressService(session.client).current(bookUuid, edition)
                answered = true
            }
        }
        if (catalogueGeneration != generation) return false
        if (!answered) {
            IssaLog.info("place kept on this device: the server has not said what it holds", mapOf("book" to bookUuid))
            return false
        }
        history.serverPlaced(bookUuid, theirs)
        settlePlace(bookUuid, theirs)
        return true
    }

    /** Takes in what the server says it holds for a book, null for nothing, where that was unknown here. */
    internal suspend fun settlePlace(bookUuid: String, theirs: StoredPosition?) {
        if (!placeIsUnchecked(bookUuid)) return
        val generation = catalogueGeneration
        val before = catalogueBook(bookUuid) ?: return
        val after = before.settling(theirs)
        if (after == before) return
        heedServersPlaces(listOf(before), listOf(after))
        updatePosition(bookUuid) { it.settling(theirs) }
        if (catalogueGeneration == generation) sendSettledPlaces(listOf(before), listOf(after))
    }

    /**
     * Where the server's place has taken over from none here, or from one
     * written without knowing it, whatever is open is somewhere else in the
     * book. The page asks its reader, holding its saves until they answer; the
     * audiobook writes nothing more until its listener chooses a place.
     *
     * Not suspending, and called with the catalogue's change: a page turned in
     * between would be saved over the place its reader has not been told of.
     */
    private fun heedServersPlaces(before: List<Book>, after: List<Book>) {
        val now = after.associateBy { it.uuid }
        for (old in before) {
            if (old.position != null && old.position?.unchecked != true) continue
            val book = now[old.uuid] ?: continue
            val place = book.position ?: continue
            if (place.timestamp == old.position?.timestamp) continue
            if (old.position != null) {
                IssaLog.info(
                    "the server's place taken over one written without it",
                    mapOf(
                        "book" to old.uuid, "here" to (old.progress?.let(::format4) ?: "none"),
                        "server" to (place.locator.totalProgression?.let(::format4) ?: "none"),
                    ),
                )
                // The marks were set by the place that gave way, and so was the
                // audio anchor: newer than the server's place, it would start
                // the next listen from where this one was.
                for (audio in listOf(false, true)) positionGuards.remove(positionGuardKey(old.uuid, audio))
                scope.launch(start = CoroutineStart.UNDISPATCHED) {
                    runCatchingCancellable { store?.deleteAudioAnchor(old.uuid) }
                }
            }
            readers[old.uuid]?.checkLatestPlace(owing = place)
            if (listeningBook?.uuid == old.uuid && (old.position != null || startedWithNoPlace == old.uuid)) {
                prepareListeningGuard(book, trusted = false)
            }
        }
    }

    /** Sends the places kept on this device that an answer from the server has let stand. */
    private suspend fun sendSettledPlaces(before: List<Book>, after: List<Book>) {
        val generation = catalogueGeneration
        val now = after.associateBy { it.uuid }
        for (old in before) {
            val kept = old.position?.takeIf { it.unchecked == true } ?: continue
            val place = now[old.uuid]?.position ?: continue
            if (place.unchecked == true || place.timestamp != kept.timestamp) continue
            // Read on since, and that place has gone ahead of this one.
            if (catalogueBook(old.uuid)?.position?.timestamp != kept.timestamp) continue
            sendPosition(place.locator, place.timestamp, old.uuid)
            if (catalogueGeneration != generation) return
        }
    }

    /**
     * Files a book the way the server would have, where the server will not:
     * 3.x cannot advance a book with no status at all (see `StatusAdvance`).
     * Until the server holds it, forward only, and only on a change.
     */
    private suspend fun advanceStatusIfUnset(locator: ReadiumLocator, bookUuid: String) {
        // Restoring the server's rule needs the permission the status route
        // is gated on; only an explicit refusal stops it.
        val user = (session?.state?.value as? Session.State.SignedIn)?.user
        if (user?.permissions?.bookDownload == false) return
        val generation = catalogueGeneration
        var unfiledOnServer = false
        if (bookUuid in autoFiledBookUuids) {
            // A filing still on its way into the queue is as unsent as one in it.
            var queued = bookUuid in localWrites.inFlight(MutationQueue.Kind.STATUS)
            if (!queued) {
                val fence = unsentFence()
                if (catalogueGeneration != generation) return
                queued = keepsLocal(MutationQueue.Kind.STATUS, bookUuid, fence)
            }
            if (queued) {
                // Asked again after the suspension: a status chosen by hand
                // meanwhile takes the book out.
                unfiledOnServer = bookUuid in autoFiledBookUuids
            } else {
                autoFiledBookUuids.remove(bookUuid)
            }
        }
        val book = bookByUuid[bookUuid] ?: return
        if (book.status != null && !unfiledOnServer) return
        val serverGeneration = session?.capabilities?.value?.generation
        val known = if (statuses.isEmpty()) books.mapNotNull { it.status } else statuses
        val next = StatusAdvance.statusToSet(locator, if (unfiledOnServer) null else book.status, serverGeneration, known)
            ?: return
        if (advanceRank(next) <= advanceRank(book.status)) return
        IssaLog.info(
            "status set after a position write",
            mapOf("book" to bookUuid, "status" to next.name, "generation" to (serverGeneration?.rawValue ?: "undetermined")),
        )
        autoFiledBookUuids.add(bookUuid)
        applyStatus(next, book)
    }

    /** Books the rule filed, until their status is seen to have left the queue. Only in memory. */
    private val autoFiledBookUuids = mutableSetOf<String>()

    /**
     * Status and rating changes this device has made, for the two questions
     * asked of a change the server may not hold yet: is it still on its way
     * into the queue, and has a newer one for the same book begun since? The
     * serial is never reset; the records go with the account.
     */
    private class LocalWrites {
        private class Record(var serial: Int, var inFlight: Int)

        private var serial = 0
        private val records = mutableMapOf<MutationQueue.Kind, MutableMap<String, Record>>()

        /** Where the serial stands. */
        val mark: Int get() = serial

        /** Counts a write in, stamped as the newest for its book. */
        fun begin(kind: MutationQueue.Kind, bookUuid: String): Int {
            serial += 1
            val forKind = records.getOrPut(kind) { mutableMapOf() }
            val inFlight = forKind[bookUuid]?.inFlight ?: 0
            forKind[bookUuid] = Record(serial, inFlight + 1)
            return serial
        }

        /** Counts a write out, once its row is in the queue or it has given up. */
        fun end(kind: MutationQueue.Kind, bookUuid: String) {
            val record = records[kind]?.get(bookUuid) ?: return
            record.inFlight = maxOf(0, record.inFlight - 1)
        }

        /** Whether no write of this kind has begun for the book since the one stamped [mark]. */
        fun isNewest(mark: Int, kind: MutationQueue.Kind, bookUuid: String): Boolean =
            (records[kind]?.get(bookUuid)?.serial ?: mark) <= mark

        /** Books with a write of this kind between its begin and its end. */
        fun inFlight(kind: MutationQueue.Kind): Set<String> =
            records[kind]?.filterValues { it.inFlight > 0 }?.keys?.toSet() ?: emptySet()

        /** Books with a write of this kind begun after [mark]. */
        fun books(kind: MutationQueue.Kind, mark: Int): Set<String> =
            records[kind]?.filterValues { it.serial > mark }?.keys?.toSet() ?: emptySet()

        /** Forgets every book, and keeps the serial. */
        fun removeAll() {
            records.clear()
        }
    }

    private val localWrites = LocalWrites()

    /**
     * Re-reads one book after something changed it server-side, keeping an
     * unsent status as [refreshLibrary] keeps one, and re-seeding the guards
     * from the answer.
     */
    suspend fun refresh(book: Book) {
        val session = session ?: return
        if (books.none { it.uuid == book.uuid }) return
        val generation = catalogueGeneration
        val fence = unsentFence()
        val askedAt = ProgressService.now()
        val fetched = runCatchingCancellable { LibraryService(session.client).book(book.uuid) } ?: return
        // The book carries its place as the older kind of position, and on a
        // server that keeps another beside it, either can be the newer.
        val edition = editionToAskAbout(book.uuid)
        val fresh = if (edition == null) {
            fetched
        } else {
            fetched.copy(position = ProgressService(session.client).newest(book.uuid, edition, fetched.position))
        }
        if (catalogueGeneration != generation) return
        // Resolved after the suspension: `books` can be replaced during it.
        val index = books.indexOfFirst { it.uuid == book.uuid }
        if (index < 0) return
        val reconciledFrom = books[index]
        val updated = reconciledFrom.reconciled(fresh, keepingStatus = keepsLocal(MutationQueue.Kind.STATUS, book.uuid, fence))
        books = books.toMutableList().also { it[index] = updated }
        heedServersPlaces(listOf(reconciledFrom), listOf(updated))
        history.serverAnswered(listOf(reconciledFrom), answer = listOf(fresh), after = listOf(updated), askedAt)
        reseedGuards(listOf(updated))
        // Most appearances learn nothing: only a changed book pays for the rebuild.
        if (updated != reconciledFrom) rebuildDerived()
        sendSettledPlaces(listOf(reconciledFrom), listOf(updated))
    }

    // Last in the class body, after every property it touches: Kotlin runs
    // initialisers in the order they are written, and a rebuild run from the
    // top of the class found the derived shelves' state not yet created.
    init {
        reachability.onBecameOnline = { scope.launch { cameBackOnline() } }
        // A property initialiser does not rebuild, so without this the first
        // frame renders empty facets and an unarranged shelf.
        rebuildDerived()
        watchMetering()
    }

    companion object {
        internal const val LAST_SERVER_KEY = "issa.lastServer"
        private const val LIBRARY_MODE_KEY = "issa.library.mode"

        /** How many times a hidden fetch for Ask across a series is made before its book leaves the list. */
        internal const val SERIES_FETCH_ATTEMPTS = 3

        /** [seriesFetchFailures], by book (1.12.1). Emptied with the list, on every account's exit. */
        private const val SERIES_FETCH_FAILURES_KEY = "issa.ask.seriesHiddenFailures"
        private val SERIES_FETCH_FAILURES_SERIALIZER = MapSerializer(String.serializer(), Int.serializer())

        /** How long the removal toast stands, in milliseconds. */
        const val REMOVAL_UNDO_WINDOW_MILLIS = 6_000L

        /**
         * What a wait for a download fails with when the reader cancelled it:
         * the one failure an open does not look for another edition after.
         */
        const val DOWNLOAD_CANCELLED = "Download cancelled."

        /** A sentence a person can act on, with the recovery hint appended. */
        fun message(error: Throwable): String = describe(error)

        /** Every address worth trying for what someone typed. See `ServerAddress`. */
        fun candidateServerUrls(input: String): List<URI> = ServerAddress.candidates(input)

        fun normalizeServerUrl(input: String): URI? = ServerAddress.normalize(input)

        /**
         * Which candidate actually has a Storyteller behind it: a short,
         * unauthenticated probe of `server/public`, with a timeout, because a
         * port with nothing listening hangs rather than failing. Null when
         * several were tried and none answered; a lone candidate is taken at
         * its word without a probe, unless [probesAlone]: an address that is not
         * the stored one has to be heard from before it is believed.
         */
        internal suspend fun firstReachable(
            candidates: List<URI>,
            timeoutSeconds: Long = PROBE_TIMEOUT_SECONDS,
            probesAlone: Boolean = false,
            client: OkHttpClient = ApiClient.sharedHttpClient,
        ): Reached? {
            if (candidates.size <= 1 && !probesAlone) return candidates.firstOrNull()?.let { Reached(it, it) }
            for (candidate in candidates) {
                val heard = probe(candidate, timeoutSeconds, client) ?: continue
                if (heard.isReachable) return Reached(candidate, heard.movedTo ?: candidate)
            }
            return null
        }

        /** How long a probe waits for a server before counting it as not there. */
        internal const val PROBE_TIMEOUT_SECONDS = 6L

        /**
         * The candidate that answered, and the address to use for it: itself,
         * or the HTTPS one it leads to (`ServerAddress.movedToHttps`).
         */
        internal data class Reached(val asked: URI, val url: URI)

        /** What a probe heard. */
        private class Heard(val status: Int, movedTo: URI?) {
            /** Whether it is a server worth signing in to: any status from 200 to 499. */
            val isReachable = status in 200..499

            /** The HTTPS address it was sent on to, on the same host. */
            val movedTo = movedTo?.takeIf { isReachable }
        }

        /** The status `server/public` at [url] answered. See [probe]. */
        internal suspend fun probeStatus(
            url: URI,
            timeoutSeconds: Long,
            base: OkHttpClient,
            followRedirects: Boolean = true,
        ): Int? = probe(url, timeoutSeconds, base, followRedirects)?.status

        /**
         * What `server/public` at [url] answered, or null when no HTTP
         * response came back at all: refused, timed out, a TLS failure. Sent
         * with no token and no cookie: the shared client carries neither.
         *
         * @param followRedirects false for the rescue's probes, where a
         *   redirect is itself the answer: followed to somewhere unreachable,
         *   it read as silence from an HTTPS address that had in fact answered.
         */
        private suspend fun probe(
            url: URI,
            timeoutSeconds: Long,
            base: OkHttpClient,
            followRedirects: Boolean = true,
        ): Heard? = withContext(Dispatchers.IO) {
            // The shared client's threads and connections with the probe's own
            // timeouts: a client of its own per probe started a dispatcher and
            // a pool for one request, and the connection that answered was
            // thrown away just before the sign-in that follows would reuse it.
            val client = base.newBuilder()
                .callTimeout(timeoutSeconds, TimeUnit.SECONDS)
                .connectTimeout(timeoutSeconds, TimeUnit.SECONDS)
                .followRedirects(followRedirects)
                .followSslRedirects(followRedirects)
                .build()
            try {
                val target = url.toString().trimEnd('/') + ServerAddress.PROBE_PATH
                // Read and closed here, on this thread, whole.
                client.newCall(Request.Builder().url(target).get().build()).execute().use { response ->
                    Heard(response.code, ServerAddress.movedToHttps(url, answeredAt = response.request.url.toUri()))
                }
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                null
            }
        }

        /**
         * No server answered at [tried]: said with the addresses, because a
         * device holding the wrong one could not tell otherwise.
         */
        /** A saved sign-in the server no longer takes, at the address the reader chose: they sign in again from the form. */
        internal fun savedSignInRefusedMessage(server: URI): String =
            "Your saved sign-in for $server is no longer accepted. Sign in again."

        internal fun unreachableMessage(tried: List<URI>): String =
            "Couldn't reach a Storyteller server at ${tried.joinToString(" or ")}. " +
                "Check the address, and that you're on the same network as the server."

        /** Where the last signed-in account for a server is remembered. */
        internal fun accountKey(url: URI): String = "issa.account.$url"

        /** Where the name of the library kept for a server is remembered, when it is not the server's address. */
        private fun libraryNameKey(url: URI): String = "issa.library.$url"

        /** Whether deleting one edition takes the audiobook engine with it. */
        fun removalSilencesListening(reading: BookContentService.Format?, removing: BookContentService.Format?): Boolean {
            removing ?: return true
            reading ?: return false
            return reading == removing
        }

        /** And whether it takes the read-along with it: narration is only ever built from the `.readaloud` package. */
        fun removalSilencesNarration(removing: BookContentService.Format?): Boolean =
            removing == null || removing == BookContentService.Format.READALOUD

        /** The key a position guard is filed under: the book, and which clock the position is on. */
        fun positionGuardKey(bookUuid: String, isAudioScaled: Boolean): String = "$bookUuid#${if (isAudioScaled) "audio" else "text"}"

        /**
         * A guard for one of a book's two clocks, seeded from what the book
         * says about that clock — and with the duration, without which the
         * guard's absolute bound does not exist.
         */
        fun seededGuard(book: Book?, isAudioScaled: Boolean, highWater: Double? = null, awaitingChoice: Boolean = false): PositionGuard {
            val narration = book?.let(LibraryArrangement::duration) ?: 0.0
            val seed = book?.position?.locator?.takeIf { it.isAudioScaled == isAudioScaled }?.totalProgression ?: 0.0
            return PositionGuard(highWater ?: seed, if (narration > 0) narration else null, awaitingChoice)
        }

        /** Which downloaded edition a source reads, if any. */
        private fun formatRead(source: AudiobookCoordinator.Source): BookContentService.Format? = when (source) {
            is AudiobookCoordinator.Source.Files -> BookContentService.Format.READALOUD
            is AudiobookCoordinator.Source.Local -> BookContentService.Format.AUDIOBOOK
            is AudiobookCoordinator.Source.Streaming -> null
        }

        /** How far along the rule's own statuses a book is: none, then Reading, then Read. */
        private fun advanceRank(status: Status?): Int = when (status?.name) {
            Status.readName -> 2
            Status.readingName -> 1
            else -> 0
        }

        /**
         * The locator a stand-in writes for a place mapped onto the server's
         * manifest: the track as the server names it, with its type, the
         * progression within the track and the whole book's.
         */
        internal fun standInLocator(place: StandInMapping.Place, manifest: AudiobookManifest): ReadiumLocator {
            val duration = place.track.duration ?: 0.0
            return ReadiumLocator(
                href = place.track.href,
                type = place.track.type ?: "audio/mpeg",
                title = manifest.title(place.track, place.trackIndex),
                locations = ReadiumLocator.Locations(
                    fragments = ReadiumLocator.timeFragment(place.offset)?.let { listOf(it) },
                    progression = (if (duration > 0) place.offset / duration else 0.0).asProgression ?: 0.0,
                    totalProgression = place.totalProgression,
                ),
            )
        }

        /**
         * A locator for a position inside an audiobook: the track as the href,
         * the chapter the listener is in as the title, and `totalProgression`,
         * which every other client reads to show percent complete.
         */
        fun audioLocator(coordinator: AudiobookCoordinator): ReadiumLocator {
            val tracks = coordinator.tracks
            val index = min(coordinator.trackIndex, maxOf(tracks.size - 1, 0))
            val track = tracks.getOrNull(index)
            val trackStart = coordinator.manifest.startTime(index)
            val trackDuration = track?.duration ?: 0.0
            val seconds = coordinator.bookProgress * coordinator.totalDuration - trackStart
            val within = if (trackDuration > 0) seconds / trackDuration else 0.0
            val chapter = coordinator.chapterTitle
            return ReadiumLocator(
                href = track?.href ?: "",
                type = track?.type ?: "audio/mpeg",
                title = track?.let { if (chapter.isEmpty()) coordinator.manifest.title(it, index) else chapter },
                locations = ReadiumLocator.Locations(
                    // The seconds, which is all Storyteller 3 goes by.
                    fragments = ReadiumLocator.timeFragment(maxOf(seconds, 0.0))?.let { listOf(it) },
                    progression = within.asProgression ?: 0.0,
                    totalProgression = coordinator.bookProgress,
                ),
            )
        }

        private fun format1(value: Double) = String.format(Locale.ROOT, "%.1f", value)
        private fun format4(value: Double) = String.format(Locale.ROOT, "%.4f", value)
    }
}

/** Swift's spelling of where a position came from, for the log. */
internal val PositionOrigin.rawValue: String get() = name.lowercase()

/** `try?`: the value, or null on any failure but cancellation, which is passed on. */
internal inline fun <T> runCatchingCancellable(block: () -> T): T? = try {
    block()
} catch (e: CancellationException) {
    throw e
} catch (_: Exception) {
    null
}
