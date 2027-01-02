package com.benjaminissa.issareader.app

import android.content.ComponentCallbacks2
import android.content.Context
import android.os.Handler
import android.os.LocaleList
import android.os.Looper
import androidx.compose.runtime.snapshots.Snapshot
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.ProcessLifecycleOwner
import com.benjaminissa.issareader.app.ask.AIKeys
import com.benjaminissa.issareader.app.ask.AndroidEmbeddingEnvironment
import com.benjaminissa.issareader.app.ask.AndroidOnDeviceSpeech
import com.benjaminissa.issareader.app.ask.AndroidSpeechVoiceCapture
import com.benjaminissa.issareader.app.ask.ChatGptSignIn
import com.benjaminissa.issareader.app.ask.AskCoordinator
import com.benjaminissa.issareader.app.ask.AskNotificationRouter
import com.benjaminissa.issareader.app.ask.AskNotifier
import com.benjaminissa.issareader.app.ask.AskVoiceSession
import com.benjaminissa.issareader.app.ask.GeminiNanoPlatform
import com.benjaminissa.issareader.app.ask.LiteRtSearchModel
import com.benjaminissa.issareader.app.ask.MicrophonePermission
import com.benjaminissa.issareader.app.ask.NetworkCost
import com.benjaminissa.issareader.app.ask.PlayModelPack
import com.benjaminissa.issareader.app.ask.SearchModel
import com.benjaminissa.issareader.app.ask.SearchModelDownloadWork
import com.benjaminissa.issareader.app.download.WorkManagerTransferBackend
import com.benjaminissa.issareader.ask.AskIndexStore
import com.benjaminissa.issareader.ask.android.LiteRtEmbeddingModel
import com.benjaminissa.issareader.app.catalogs.CatalogLibrary
import com.benjaminissa.issareader.app.local.LocalBooksRoute
import com.benjaminissa.issareader.app.local.LocalBooksWiring
import com.benjaminissa.issareader.app.local.LocalDevice
import com.benjaminissa.issareader.app.local.LocalLibrary
import com.benjaminissa.issareader.app.lookup.EnglishDictionary
import com.benjaminissa.issareader.app.media.AppMedia
import com.benjaminissa.issareader.app.media.CarRate
import com.benjaminissa.issareader.app.model.AppModel
import com.benjaminissa.issareader.app.model.BrowserSignInModel
import com.benjaminissa.issareader.app.model.CoverCache
import com.benjaminissa.issareader.app.model.CurrentBookPublisher
import com.benjaminissa.issareader.app.model.DeviceSignInModel
import com.benjaminissa.issareader.app.model.LauncherShortcutBackend
import com.benjaminissa.issareader.app.model.NowPlayingController
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.app.model.ShortcutPublisher
import com.benjaminissa.issareader.app.model.TerminationSequence
import com.benjaminissa.issareader.app.platform.AndroidReachability
import com.benjaminissa.issareader.app.platform.AuthTabBrowser
import com.benjaminissa.issareader.app.platform.KeystoreTokenStorage
import com.benjaminissa.issareader.app.platform.OpenAiBrowserAuth
import com.benjaminissa.issareader.app.platform.SharedPreferencesKeyValueStore
import com.benjaminissa.issareader.app.reader.ReaderServices
import com.benjaminissa.issareader.app.widget.CurrentBookWidget
import com.benjaminissa.issareader.core.CurrentBookSnapshotStore
import com.benjaminissa.issareader.core.StorageRoot
import com.benjaminissa.issareader.core.opds.CatalogStore
import com.benjaminissa.issareader.core.networking.TokenProviding
import com.benjaminissa.issareader.core.diagnostics.IssaLog
import com.benjaminissa.issareader.core.download.BookContentService
import com.benjaminissa.issareader.core.download.DownloadManager
import com.benjaminissa.issareader.core.model.Book
import com.benjaminissa.issareader.core.networking.ApiClient
import com.benjaminissa.issareader.core.networking.ServerAddress
import com.benjaminissa.issareader.core.sync.LibraryService
import com.benjaminissa.issareader.core.sync.ProgressDevice
import com.benjaminissa.issareader.playback.MediaBackend
import com.benjaminissa.issareader.playback.MicrophoneSession
import com.benjaminissa.issareader.playback.android.AndroidDurationMeasurer
import com.benjaminissa.issareader.playback.android.AndroidMediaSupport
import com.benjaminissa.issareader.playback.android.ExoMediaBackend
import com.benjaminissa.issareader.playback.android.MicrophoneFocus
import com.benjaminissa.issareader.render.android.ReaderFonts
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.launch
import java.io.File
import java.net.URI

/**
 * The app's long-lived objects, and the one place it is started from: Swift's
 * `AppServices`.
 *
 * Built in [IssaApplication.onCreate], so it exists however the process was
 * started — the launcher, a widget tap, a download worker, or Android Auto
 * binding the media service with no activity at all. The car finds a working
 * app: a restored session, a library, and somewhere to start a book.
 *
 * Main-thread only.
 *
 * @param makeMediaBackend a fresh playback engine: ExoPlayer, over the app's
 *   own HTTP client, so streams share its connection pool and TLS settings.
 */
class AppGraph(
    val context: Context,
    val makeMediaBackend: () -> MediaBackend = { ExoMediaBackend(context, ApiClient.sharedHttpClient) },
) {
    /** The main thread's scope. Its dispatcher posts, as the coordinators require. */
    val mainScope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.Main)

    init {
        configureStorage(context)
    }

    /** The small preferences: `UserDefaults`, as `SharedPreferences`, which the backup rules include. */
    val defaults = SharedPreferencesKeyValueStore(context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE))
        .also { ProgressDevice.store = it }

    /** The sign-in tokens, sealed by the Keystore, in no-backup storage. */
    val keychain = KeystoreTokenStorage(File(context.noBackupFilesDir, "Tokens"))

    val reachability: AndroidReachability = AndroidReachability.start(context)
    val settings = PlaybackSettings(defaults)
    val nowPlaying = NowPlayingController(mainScope)

    /** The widget's one writer. */
    val publisher = CurrentBookPublisher(
        scope = mainScope,
        reload = { mainScope.launch { runCatching { CurrentBookWidget.reload(context) } } },
    )

    /** The faces a page is set in. */
    val fonts = ReaderFonts(context)

    /** The faces the reader imported, registered into [fonts]. */
    val customFonts = com.benjaminissa.issareader.app.model.CustomFonts(fonts)

    /** "Add a font…", for Settings and a book's own sheet alike. */
    val fontImport = com.benjaminissa.issareader.app.model.FontImport(customFonts, context.contentResolver)

    /** The dictionary Look Up answers from. Read the first time a word is looked up. */
    val dictionary: EnglishDictionary by lazy { EnglishDictionary.bundled(context) }

    /** What each reader needs that is not about its book. */
    val readerServices = ReaderServices(
        scope = mainScope,
        fonts = fonts,
        makeMediaBackend = makeMediaBackend,
        scale = context.resources.displayMetrics.density.toDouble(),
        measurer = AndroidDurationMeasurer(),
    )

    /** What this phone's player can decode, for a book added from the reader's own files. */
    val mediaSupport = AndroidMediaSupport()

    /** Chrome's Auth Tab, which the browser sign-in route opens. `MainActivity` attaches it. */
    val authTab = AuthTabBrowser(context)

    /** The launcher's recently opened books. */
    val shortcuts = ShortcutPublisher(LauncherShortcutBackend(context), defaults)

    /**
     * The books added from the reader's own files. `Local/` is under
     * `StorageRoot`, outside the backup rules; the device store goes in
     * `Store/` beside every server's.
     */
    val local: LocalLibrary = LocalLibrary(
        scope = mainScope,
        mediaSupport = mediaSupport,
        contentResolver = context.contentResolver,
        measurer = AndroidDurationMeasurer(),
        // The reader's OPDS catalogs. The list is a file under `StorageRoot`;
        // each password is sealed under a Keystore alias of its own, in
        // no-backup storage beside the server's sign-in token and the AI keys
        // and apart from both, so no store can open another's files. A
        // download waits in the cache directory, which the system may clear.
        catalogs = CatalogLibrary(
            store = CatalogStore(
                secrets = KeystoreTokenStorage(
                    File(context.noBackupFilesDir, CATALOG_PASSWORDS),
                    KeystoreTokenStorage.AndroidKeystoreKey(CATALOG_KEYSTORE_ALIAS),
                ),
            ),
            scope = mainScope,
        ),
    )

    /**
     * Where the one window is in the local books' flow: the book whose reader
     * is presented over it, and whether the list stands in for sign-in. Swift
     * keeps one per window in `RootView`; Android has one window, so the
     * graph holds it for the root and the screens alike.
     */
    val localBooksRoute: LocalBooksRoute = LocalBooksRoute(defaults)

    /** Exit bookkeeping: the background flush, so two overlapping ones do not run twice. */
    val termination = TerminationSequence()

    val app: AppModel = AppModel(
        keychain = keychain,
        defaults = defaults,
        reachability = reachability,
        scope = mainScope,
    )

    /**
     * The download manager, built now rather than at the first connect: its
     * WorkManager backend has to exist before any worker runs, and a transfer
     * carried on from an earlier process runs as soon as the app starts. It is
     * pointed at the server and the token when `connect` runs.
     */
    val downloads: DownloadManager = DownloadManager(
        baseUrl = ServerAddress.normalize(defaults.getString("issa.lastServer") ?: "") ?: URI("http://localhost/"),
        tokens = NoToken,
        preferences = defaults,
        dispatcher = Dispatchers.Main,
        destinationFor = { job -> BookContentService.localUrl(BookContentService.defaultDirectory(), job.bookUuid, job.format) },
        makeBackend = { events -> WorkManagerTransferBackend(context, ApiClient.sharedHttpClient, events) },
        awaitsReconfigure = true,
    )

    /**
     * The media session's and Android Auto's half of the app: the host the
     * service reaches the app through, the car's comings and goings, the
     * car's covers, and the binding that keeps the service up while a book
     * plays.
     */
    val media: AppMedia by lazy { AppMedia(this) }

    /** "Your answer is ready", when the app is not in front. */
    val askNotifier = AskNotifier(context)

    /**
     * The reader's own AI keys, and their ChatGPT sign-in: sealed under their
     * own Keystore alias, in no-backup storage beside the server's sign-in
     * token and apart from it. The registrations — provider and model, never
     * the key, the tokens or the account — are preferences.
     */
    val aiKeys = AIKeys(
        keyStore = KeystoreTokenStorage(
            File(context.noBackupFilesDir, AIKeys.DIRECTORY),
            KeystoreTokenStorage.AndroidKeystoreKey(AIKeys.KEYSTORE_ALIAS),
        ),
        defaults = defaults,
        // A ChatGPT session this store revokes is revoked on the app's own scope.
        revoker = AIKeys.revoking(mainScope),
    )

    /** Sign in with ChatGPT's browser and loopback listener. `MainActivity` attaches itself, for the page to open over. */
    val openAiAuth = OpenAiBrowserAuth(context)

    /**
     * Ask's optional search model, one for the process: two would load the
     * same 300 MB twice. Its file is in `AskModels/` under `StorageRoot` —
     * beside `Ask/`, not in it, so signing out of a server does not delete a
     * download every server shares — and the engine's compiled weights are in
     * the cache directory, which the system may clear. Building it reads one
     * file's size and loads nothing.
     *
     * The file comes from Google Play's asset pack where Play installed the
     * app and can deliver it, and from this project's GitHub Release
     * otherwise ([PlayModelPack]); nothing asks Play anything until the
     * reader taps Download.
     */
    val searchModel: SearchModel = LiteRtSearchModel(
        LiteRtEmbeddingModel(
            modelDirectory = File(StorageRoot.directory("AskModels"), LiteRtEmbeddingModel.MODEL_ID),
            cacheDirectory = context.cacheDir,
            pack = PlayModelPack(context, fileName = LiteRtEmbeddingModel.FILE_NAME),
            isOnline = { NetworkCost.current(context).isOnline },
        ),
    )

    /**
     * The search model's download, built now for the reason [downloads] is:
     * its worker has to find it however the process was started, and one an
     * earlier process left unfinished runs as soon as the app does.
     */
    val searchModelDownloads = SearchModelDownloadWork(context, searchModel, mainScope)

    /**
     * The system's question about the microphone, which the Ask sheet puts
     * when a voice turn asks: one for the turn and the sheet to share.
     */
    val microphonePermission: MicrophonePermission = MicrophonePermission.of(context)

    /**
     * Ask by voice: the one turn of the app, on the system's on-device
     * recogniser and nothing else. Built at launch and costing nothing: it
     * asks the system whether there is such a recogniser only when a screen
     * wants to know, and opens the microphone only when the reader taps it.
     */
    val askVoice: AskVoiceSession = AskVoiceSession(
        capture = AndroidSpeechVoiceCapture(
            speech = AndroidOnDeviceSpeech(context),
            permission = microphonePermission,
            scope = mainScope,
            systemLocales = {
                val locales = LocaleList.getDefault()
                List(locales.size()) { locales[it] }
            },
        ),
        microphone = MicrophoneSession(MicrophoneFocus(context), mainScope),
        scope = mainScope,
    )

    /**
     * Every question in flight, above the reader: `AppModel.readerDidClose`
     * evicts a reader's model the moment its screen goes away, and an answer
     * has to outlive that.
     *
     * Built at launch and costing nothing: [GeminiNanoPlatform] keeps a
     * context and nothing else, and the coordinator calls it — and so ML Kit
     * — only once the reader has turned Ask on. The index directory is
     * `Ask/` under `StorageRoot`, configured above, outside the backup rules.
     */
    val ask: AskCoordinator = AskCoordinator(
        settings = settings,
        platform = GeminiNanoPlatform(context),
        defaults = defaults,
        scope = mainScope,
        store = AskIndexStore(),
        notifier = askNotifier,
        installState = SharedPreferencesKeyValueStore(context.getSharedPreferences(INSTALL_PREFERENCES, Context.MODE_PRIVATE)),
        isInPlaceUpgrade = { isInPlaceUpgrade(context) },
        keys = aiKeys,
        chatGpt = ChatGptSignIn(browser = openAiAuth),
        searchModel = searchModel,
        searchModelDownloads = searchModelDownloads,
        networkCost = { NetworkCost.current(context) },
        embeddingEnvironment = AndroidEmbeddingEnvironment(context),
        voice = askVoice,
        microphonePermission = microphonePermission,
    )

    /** What a tapped Ask notification opens: the book, and its answer's sheet. */
    val askNotifications = AskNotificationRouter(ask, app, local)

    private var started = false

    /** Starts the app. Idempotent. */
    fun start() {
        if (started) return
        started = true
        sendSnapshotApplyNotifications()
        BookContentService.migrateFromCachesIfNeeded()
        // Before the first page is set, or a book in an imported face opens in
        // the fallback and the setting looks forgotten.
        customFonts.registerAll()
        // A search model download abandoned a week ago, or by another
        // version, gives its megabytes back. Off the main thread: it reads
        // and deletes files.
        mainScope.launch(Dispatchers.IO) { runCatching { searchModel.discardStaleDownload() } }
        val installed = runCatching { context.packageManager.getPackageInfo(context.packageName, 0) }.getOrNull()
        IssaLog.info(
            "app launched",
            mapOf(
                "version" to installed?.versionName.orEmpty(),
                "build" to installed?.longVersionCode?.toString().orEmpty(),
                "os" to "Android ${android.os.Build.VERSION.RELEASE}",
                // What works on one phone can fail on another by its maker:
                // the export names both, and Diagnostics says so beside it.
                "phoneMaker" to android.os.Build.MANUFACTURER.orEmpty(),
                "phoneModel" to android.os.Build.MODEL.orEmpty(),
            ),
        )
        app.useDownloads(downloads)
        app.readerServices = readerServices
        app.currentBookPublisher = publisher
        app.shortcuts = shortcuts
        nowPlaying.configure(settings)
        // Playback starts and stops from places with no screen to thread this
        // through: a car list item, the reader closing.
        app.nowPlayingController = nowPlaying
        nowPlaying.history = app.history
        // What the copy deck calls this device: "On this phone", "On this tablet".
        LocalDevice.noun = if (context.resources.configuration.smallestScreenWidthDp >= 600) "tablet" else "phone"
        // Deleting a download has to take that book's question index with it.
        app.ask = ask
        // Set at launch rather than when the first question is asked: a
        // notification tapped from a cold launch arrives before any sheet has
        // ever been opened.
        app.answerLinks = askNotifications::open
        LocalBooksWiring.connect(app, local, settings, ask = ask)
        // The car, its covers and the media session: before the restore, so a
        // car already connected is the surface from the first book on.
        media.start()
        observeLibraryForShortcuts()
        observeProcessLifecycle()
        app.startRestore()
    }

    /** A new browser sign-in for the server the app is connected to. */
    fun browserSignIn(serverUrl: URI): BrowserSignInModel =
        BrowserSignInModel(serverUrl, mainScope, authTab) { authTab.isSupported }

    /** A new pairing-code sign-in for the server the app is connected to. */
    fun deviceSignIn(serverUrl: URI): DeviceSignInModel = DeviceSignInModel(serverUrl, mainScope)

    // What Android Auto needs, which it cannot reach on its own: somewhere to
    // start a book, chapters, covers, and which surface the controls belong to.

    /**
     * Starts a book from the car. Reported back rather than logged: a row
     * that silently does nothing at 70 mph is indistinguishable from a crash.
     *
     * @param waitForServer false for a button's Play with nothing loaded: see
     *   `MediaHost.startListening`.
     * @return the sentence to show, or null when it started.
     */
    suspend fun startListeningFromCar(bookUuid: String, waitForServer: Boolean = true): String? {
        val book = app.books.firstOrNull { it.uuid == bookUuid } ?: return "That book is no longer in your library."
        app.startListening(book, nowPlaying, settings, waitForServer)
        return app.listeningError
    }

    /** Through the rates a driver actually wants, wrapping around: there is no menu in a car. */
    fun cycleRateFromCar() = CarRate.cycle(settings, nowPlaying)

    /**
     * A small square cover for a car's list row, by the book where the
     * catalogue has it, so a 3.x server is asked by content hash.
     */
    suspend fun carCover(bookUuid: String): ByteArray? {
        val session = app.session ?: return null
        val service = LibraryService(session.client)
        val book: Book? = app.bookByUuid[bookUuid]
        return runCatching {
            if (book != null) {
                service.coverData(book, LibraryService.CoverShape.SQUARE, pixelWidth = 240)
            } else {
                service.coverData(bookUuid, LibraryService.CoverShape.SQUARE, pixelWidth = 240)
            }
        }.getOrNull()
    }

    /** The car connecting and going: Now Playing picks a command map, the model decides hand-offs. */
    fun setCarConnected(connected: Boolean) {
        val surface = if (connected) com.benjaminissa.issareader.playback.ControlSurface.CAR else com.benjaminissa.issareader.playback.ControlSurface.PHONE
        nowPlaying.setSurface(surface)
        app.setControlSurface(surface)
        // A car connecting is a reason to read the disk again: the offline
        // shelf filters on nothing but the downloaded set.
        if (connected) app.refreshDownloadedSet()
    }

    /** Replaces the launcher's shortcuts whenever the library changes. */
    private fun observeLibraryForShortcuts() {
        mainScope.launch {
            androidx.compose.runtime.snapshotFlow { app.books }.collectLatest { books ->
                if (app.phase == AppModel.Phase.READY && books.isNotEmpty()) shortcuts.update(books)
            }
        }
    }

    /**
     * The app going to and coming back from the background, process-wide:
     * `ProcessLifecycleOwner` tracks activities only, so a car session does
     * not pin the app as foreground.
     */
    private fun observeProcessLifecycle() {
        ProcessLifecycleOwner.get().lifecycle.addObserver(
            object : DefaultLifecycleObserver {
                override fun onStart(owner: LifecycleOwner) {
                    app.setForeground(true)
                    // A transfer can complete while backgrounded.
                    app.refreshDownloadedSet()
                    // Held questions are asked now that Gemini Nano will
                    // answer; availability is read again only while Ask is on.
                    ask.appDidBecomeActive()
                }

                override fun onStop(owner: LifecycleOwner) {
                    app.setForeground(false)
                    ask.appDidEnterBackground()
                    flushOnBackground()
                }
            },
        )
    }

    /**
     * Saves the open books and sends the backlog as the app goes to the
     * background. Android gives a backgrounded process time without an
     * assertion; the flush runs to completion, and a second request while one
     * is running waits for it rather than starting another.
     */
    fun flushOnBackground() {
        val flush: suspend () -> Unit = { app.flushOpenReaders() }
        if (termination.begin(flush) != TerminationSequence.Request.LATER) return
        mainScope.launch {
            try {
                flush()
            } finally {
                termination.replyOnce {}
            }
        }
    }

    /**
     * Releases decoded covers under memory pressure; the files stay.
     *
     * @param level `onTrimMemory`'s. The app's screens merely going out of
     *   sight is not pressure, so the search model — unloaded then already,
     *   unless a question is using it — is asked for only by the others.
     */
    fun trimMemory(level: Int = ComponentCallbacks2.TRIM_MEMORY_COMPLETE) {
        CoverCache.shared.releaseDecodedCovers()
        if (level != ComponentCallbacks2.TRIM_MEMORY_UI_HIDDEN) ask.handleMemoryPressure()
    }

    /**
     * Compose applies a snapshot write outside any composition only when
     * someone sends the apply notifications, which its UI does every frame.
     * The media service and the car read this app's state through
     * `snapshotFlow` with no UI at all, so the notifications are sent here,
     * on the main thread, whenever a global write happens.
     */
    private fun sendSnapshotApplyNotifications() {
        val handler = Handler(Looper.getMainLooper())
        var pending = false
        Snapshot.registerGlobalWriteObserver {
            if (pending) return@registerGlobalWriteObserver
            pending = true
            handler.post {
                pending = false
                Snapshot.sendApplyNotifications()
            }
        }
    }

    companion object {
        const val PREFERENCES = "issa"

        /**
         * Whether this app was updated in place, not installed afresh. The package
         * manager stamps the time the package was first installed on this device
         * and the time it was last updated; they are equal until an update lands.
         * A restore from backup is a fresh install — the same stamps — however old
         * the preferences it brings back, which is what tells it from an upgrade.
         */
        internal fun isInPlaceUpgrade(context: Context): Boolean = runCatching {
            val info = context.packageManager.getPackageInfo(context.packageName, 0)
            info.lastUpdateTime > info.firstInstallTime
        }.getOrDefault(false)

        /** Preferences about this install, which the backup rules exclude. */
        const val INSTALL_PREFERENCES = "issa.install"

        /** The folder in `noBackupFilesDir` an OPDS catalog's sealed password is written to, one file per catalog. */
        const val CATALOG_PASSWORDS = "CatalogPasswords"

        /** The Keystore alias the catalogs' passwords are sealed under, and nothing else is. */
        const val CATALOG_KEYSTORE_ALIAS = "issa.catalogs"

        /**
         * Says where the app's files live, before anything writes.
         *
         * The root is `filesDir`: the backup rules (`data_extraction_rules.xml`)
         * include only `Store/` and `datastore/` under it, and shared
         * preferences, so downloads, extracted narration, books from the
         * reader's files, Ask indexes and the log under the same root are
         * never backed up. Tokens are in `noBackupFilesDir`. The cover cache is
         * in `cacheDir`, which the system may reclaim.
         */
        fun configureStorage(context: Context) {
            StorageRoot.configure(root = context.filesDir, caches = context.cacheDir, isPurgeable = false)
            CurrentBookSnapshotStore.configure(File(context.filesDir, "Widget"))
        }
    }
}

/** The token provider of a manager no session has been handed to yet. */
private object NoToken : TokenProviding {
    override suspend fun currentToken(): String? = null
    override suspend fun invalidate() = Unit
}
